"""B3 离线 mock 引擎栈：不加载任何真实模型，不访问网络。

用途：
  * main.py --mock 启动一套可完整走通 B1–B10 的服务（TTS 为确定性正弦 PCM，
    ASR/LLM 为脚本化确定性返回），数据库与报告落在 runtime/mock/，与 real 隔离；
  * tools/app_sim.py、scripts/selfcheck.py --mock、设备模拟测试共用同一套行为。

所有 mock 产物在 API 响应中带 engine="mock" / degraded 字段，禁止冒充真实模型结果。
"""
from __future__ import annotations

import asyncio
import math
import struct
import time
from aiohttp import web

from voice import elapsed, wav_bytes

SAMPLE_RATE = 16000
BYTES_PER_SEC = 32000

# 与 corpus.py 一致的固定识别结果，保证 B8 非零 CER 可断言（与“今天开会”差 1/4 字）
MOCK_ASR_TEXT = "今天散会"

MOCK_MEETING = {
    "summary": "[MOCK] 会议讨论了本周联调计划，确认服务端口与设备下行协议。",
    "decisions": ["[MOCK] APP 端口固定 8776，设备端口固定 8775。",
                  "[MOCK] 设备播报采用 tts_start + PCM 二进制帧 + tts_end。"],
    "actions": [
        {"task": "[MOCK] 完成服务端 B3 自检", "owner": "服务端", "due": "周五"},
        {"task": "[MOCK] 安排真机回归", "owner": "硬件组", "due": "下周"},
    ],
    "keywords": ["MOCK", "端口", "tts_start", "PCM", "联调"],
}
MOCK_ZH_EN = ("The meeting confirmed the ports and the device downlink protocol.", "en")
MOCK_EN_ZH = ("会议确认了端口和设备下行协议。", "zh")
MOCK_LIFELOG = {
    "category": "工作",
    "content": "[MOCK] 完成了 Lab7 服务端联调检查",
    "occurred_at": "今天",
    "location": "实验室",
}


class MockTTS:
    """确定性 16k/16bit/mono 正弦音，时长随字数变化；接口与 lab6 MacSayTTS 对齐。"""

    voice = "mock-sine-220hz"

    def synthesize(self, text: str) -> bytes:
        chars = max(1, len(text or ""))
        seconds = min(4.0, 0.25 + chars * 0.05)
        n = int(SAMPLE_RATE * seconds)
        amp = 9000
        freq = 220.0
        frames = bytearray()
        # 每 20ms 一块，避免长文本一次性大数组
        block = int(SAMPLE_RATE * 0.02)
        for start in range(0, n, block):
            count = min(block, n - start)
            for i in range(count):
                idx = start + i
                # 首尾 10ms 淡入淡出，减少爆音
                fade = min(1.0, idx / 160.0, (n - idx) / 160.0)
                v = int(amp * fade * math.sin(2 * math.pi * freq * idx / SAMPLE_RATE))
                frames += struct.pack("<h", v)
        return bytes(frames)

    async def stream(self, text: str):
        pcm = self.synthesize(text)
        step = 6400  # 200ms
        for i in range(0, len(pcm), step):
            yield pcm[i:i + step]
            await asyncio.sleep(0)


def build_mock_speech_app() -> web.Application:
    """复刻 voice.speech_app 的三个路由与响应头，但全部离线确定性返回。"""

    async def tts(request):
        data = await request.json()
        text = str(data.get("text") or "").strip()
        if not text:
            return web.json_response({"error": "empty text", "code": 400}, status=400)
        start = time.perf_counter()
        pcm = MockTTS().synthesize(text)
        first_ms = elapsed(start)
        total_ms = elapsed(start)
        audio_ms = round(len(pcm) / BYTES_PER_SEC * 1000, 2)
        return web.Response(body=pcm, content_type="application/octet-stream", headers={
            "X-TTS-First-Ms": str(first_ms), "X-TTS-Ms": str(total_ms),
            "X-Audio-Ms": str(audio_ms), "X-RTF": str(round(total_ms / max(audio_ms, 1), 4)),
            "X-TTS-Engine": "mock-sine",
        })

    async def asr(request):
        data = await request.read()
        if not data:
            return web.json_response({"error": "empty audio", "code": 400}, status=400)
        # 与 voice.py 一致：?format=wav 时 body 是 WAV，PCM 长度去掉 44 字节头
        pcm_len = max(0, len(data) - 44) if request.query.get("format") == "wav" else len(data)
        audio_ms = round(pcm_len / BYTES_PER_SEC * 1000, 2)
        return web.json_response({
            "text": MOCK_ASR_TEXT, "ms": 1.0, "audio_ms": audio_ms,
            "rtf": round(1.0 / max(audio_ms, 1), 4), "bytes": pcm_len, "engine": "mock",
        })

    async def asr_ws(request):
        ws = web.WebSocketResponse(max_msg_size=2 * 1024 * 1024)
        await ws.prepare(request)
        started = False
        pcm_bytes = 0
        try:
            async for msg in ws:
                if msg.type != web.WSMsgType.TEXT:
                    if msg.type == web.WSMsgType.BINARY and started:
                        pcm_bytes += len(msg.data)
                    continue
                import json
                try:
                    data = json.loads(msg.data)
                except ValueError:
                    continue
                kind = data.get("type")
                if kind == "start":
                    started = True
                    pcm_bytes = 0
                    await ws.send_json({"type": "ready", "mode": "mock", "partial": True,
                                        "sample_rate": data.get("sample_rate", 16000)})
                elif kind == "stop" and started:
                    await ws.send_json({"type": "segment", "text": MOCK_ASR_TEXT,
                                        "speaker": "mock", "final": True})
                    await ws.send_json({"type": "final", "text": MOCK_ASR_TEXT,
                                        "bytes": pcm_bytes, "engine": "mock"})
        finally:
            await ws.close()
        return ws

    app = web.Application()
    app.router.add_post("/api/tts", tts)
    app.router.add_post("/api/asr", asr)
    app.router.add_get("/ws/asr", asr_ws)
    return app


async def mock_generate(session, name, prompt, text, folder):
    """与 api.call_model 约定一致的四业务脚本化返回（不使用 session/网络）。

    注意 api.business 对翻译会把任务名从 translate 改名为 zh_en / en_zh，
    因此这里必须按 zh_en/en_zh 两个 name 分支返回。
    """
    await asyncio.sleep(0)
    if name == "meeting":
        return dict(MOCK_MEETING)
    if name in ("translate", "zh_en", "en_zh"):
        if name == "zh_en":
            return {"translation": MOCK_ZH_EN[0], "source": "zh", "target": "en",
                    "engine": "mock"}
        if name == "en_zh":
            return {"translation": MOCK_EN_ZH[0], "source": "en", "target": "zh",
                    "engine": "mock"}
        # 兼容直接以 translate 调用的场景：按源文本是否含中文判定方向
        has_cjk = any("一" <= ch <= "鿿" for ch in text)
        return {"translation": MOCK_ZH_EN[0] if has_cjk else MOCK_EN_ZH[0],
                "source": "zh" if has_cjk else "en",
                "target": "en" if has_cjk else "zh", "engine": "mock"}
    if name == "lifelog":
        return dict(MOCK_LIFELOG)
    raise ValueError(f"unknown mock task: {name}")
