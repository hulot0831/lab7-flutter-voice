"""TTS 引擎：Piper / SAPI / macOS say / edge-tts / mock，统一输出 16 kHz s16le 单声道。

edge-tts 是在线拓展：回答文本会发送到在线服务；其 MP3 必须先解码为 PCM16 再下发。
"""
from __future__ import annotations

import asyncio
import math
import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

import numpy as np


def _resample_to_16k(samples: np.ndarray, orig_rate: int) -> np.ndarray:
    if orig_rate == 16000:
        return samples
    from math import gcd

    from scipy.signal import resample_poly

    g = gcd(16000, orig_rate)
    return resample_poly(samples, 16000 // g, orig_rate // g)


def _wav_to_pcm16k(path: str) -> bytes:
    import soundfile as sf

    data, rate = sf.read(path, dtype="float32", always_2d=False)
    if data.ndim > 1:
        data = data.mean(axis=1)
    data = _resample_to_16k(data, rate)
    data = np.clip(data, -1.0, 1.0)
    return (data * 32767.0).astype(np.int16).tobytes()


class PiperTTS:
    def __init__(self, cfg: dict):
        self.voice = cfg.get("voice", "models/piper/zh_CN-huayan-medium.onnx")
        self.speed = float(cfg.get("speed", 1.0))

    def _piper_exe(self) -> str:
        """优先用 PATH 中的 piper，否则用 tools/piper 下的本地解压版本。"""
        found = shutil.which("piper")
        if found:
            return found
        tools = Path(__file__).resolve().parent.parent / "tools" / "piper"
        for cand in (tools / "piper" / "piper.exe", tools / "piper.exe"):
            if cand.exists():
                return str(cand)
        raise FileNotFoundError(
            "未找到 piper 可执行文件，请运行 scripts/download_models.ps1 或把 piper 加入 PATH"
        )

    def _synthesize_sync(self, text: str) -> bytes:
        if not Path(self.voice).exists():
            raise FileNotFoundError(
                f"未找到 Piper 音色：{self.voice}，请先运行 scripts/download_models.ps1"
            )
        with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as f:
            out = f.name
        try:
            cmd = [self._piper_exe(), "--model", self.voice, "--output_file", out]
            if self.speed != 1.0:
                cmd += ["--length_scale", f"{1.0 / self.speed:.3f}"]
            proc = subprocess.run(
                cmd,
                input=text.encode("utf-8"),
                stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE,
                timeout=60,
            )
            if proc.returncode != 0:
                raise RuntimeError(f"piper 失败: {proc.stderr.decode('utf-8', 'ignore')[:300]}")
            return _wav_to_pcm16k(out)
        finally:
            try:
                os.unlink(out)
            except OSError:
                pass

    async def stream(self, text: str):
        pcm = await asyncio.get_running_loop().run_in_executor(None, self._synthesize_sync, text)
        # 以 100 ms 为一块下发，便于客户端低延迟播放
        step = 3200
        for i in range(0, len(pcm), step):
            yield pcm[i:i + step]


class SapiTTS:
    """Windows 自带语音，离线可用，音质一般，作为无需下载模型的兜底。"""

    def __init__(self, cfg: dict):
        self.rate = int(cfg.get("sapi_rate", 180))

    def _synthesize_sync(self, text: str) -> bytes:
        import pyttsx3

        with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as f:
            out = f.name
        try:
            engine = pyttsx3.init()
            engine.setProperty("rate", self.rate)
            for v in engine.getProperty("voices"):
                if "Chinese" in (v.name or "") or "zh" in (getattr(v, "id", "") or ""):
                    engine.setProperty("voice", v.id)
                    break
            engine.save_to_file(text, out)
            engine.runAndWait()
            return _wav_to_pcm16k(out)
        finally:
            try:
                os.unlink(out)
            except OSError:
                pass

    async def stream(self, text: str):
        pcm = await asyncio.get_running_loop().run_in_executor(None, self._synthesize_sync, text)
        for i in range(0, len(pcm), 3200):
            yield pcm[i:i + 3200]


class EdgeTTS:
    """edge-tts 在线神经音色；网络失败明确报错，不伪装成离线合成成功。"""

    # 在线合成按整段回答一次完成：减少连接数，也避免第二句失败造成半截语音
    batch_sentences = True

    def __init__(self, cfg: dict):
        edge = cfg.get("edge", {})
        self.voice = edge.get("voice", "zh-CN-XiaoxiaoNeural")
        self.rate = int(edge.get("rate", 0))
        self.pitch = int(edge.get("pitch", 0))
        self.volume = int(edge.get("volume", 0))
        self.timeout_s = float(edge.get("timeout_s", 45))

    @staticmethod
    def _decode_mp3_sync(mp3: bytes) -> bytes:
        import soundfile as sf

        with tempfile.TemporaryDirectory() as d:
            src = str(Path(d) / "edge.mp3")
            dst = str(Path(d) / "edge.wav")
            Path(src).write_bytes(mp3)
            proc = subprocess.run(
                ["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", src, dst],
                capture_output=True, timeout=30,
            )
            if proc.returncode != 0:
                raise RuntimeError(f"edge MP3 解码失败: {proc.stderr.decode('utf-8', 'ignore')[:300]}")
            data, rate = sf.read(dst, dtype="float32", always_2d=True)
            if rate != 16000 or data.shape[1] != 1:
                raise RuntimeError(f"edge 解码格式异常: rate={rate}, channels={data.shape[1]}")
            return (np.clip(data[:, 0], -1.0, 1.0) * 32767.0).astype(np.int16).tobytes()

    async def synthesize(self, text: str, *, voice: str | None = None,
                         rate: int | None = None, pitch: int | None = None,
                         volume: int | None = None) -> bytes:
        import edge_tts

        last_error: Exception | None = None
        for attempt in range(3):
            communicate = edge_tts.Communicate(
                text,
                voice or self.voice,
                rate=f"{self.rate if rate is None else rate:+d}%",
                pitch=f"{self.pitch if pitch is None else pitch:+d}Hz",
                volume=f"{self.volume if volume is None else volume:+d}%",
            )

            async def collect():
                audio = bytearray()
                async for chunk in communicate.stream():
                    if chunk["type"] == "audio":
                        audio.extend(chunk["data"])
                return bytes(audio)

            try:
                mp3 = await asyncio.wait_for(collect(), timeout=self.timeout_s)
                if not mp3:
                    raise RuntimeError("edge-tts 未返回音频")
                return await asyncio.get_running_loop().run_in_executor(None, self._decode_mp3_sync, mp3)
            except Exception as exc:  # noqa: BLE001
                last_error = exc
                # 在线服务偶发重置：退避重试，最终失败仍明确报错，不静默换音色
                if attempt < 2:
                    await asyncio.sleep(1.0 + attempt * 2.0)
        raise RuntimeError(f"edge-tts 合成失败（已重试 3 次）: {last_error}")

    async def stream(self, text: str):
        pcm = await self.synthesize(text)
        for i in range(0, len(pcm), 3200):
            yield pcm[i:i + 3200]


class MockTTS:
    """生成一段提示音，模拟每个句子的语音时长。"""

    async def stream(self, text: str):
        duration = min(1.2, max(0.25, len(text) * 0.05))
        rate = 16000
        n = int(rate * duration)
        t = np.arange(n) / rate
        wave = 0.15 * np.sin(2 * math.pi * 620 * t)
        pcm = (wave * 32767).astype(np.int16).tobytes()
        for i in range(0, len(pcm), 3200):
            yield pcm[i:i + 3200]


class MacSayTTS:
    """macOS 自带 say：无需下载音色模型的离线 TTS，直接产出 16 kHz s16le。

    课程默认用 Piper；macOS 上没有 piper 可执行文件与音色模型时，
    用系统 say（中文音色 Tingting）作为等价实现，接口与 PiperTTS 一致。
    """

    def __init__(self, cfg: dict):
        self.voice = cfg.get("say_voice", "Tingting")
        self.speed = float(cfg.get("speed", 1.0))

    def _synthesize_sync(self, text: str) -> bytes:
        import soundfile as sf

        with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as f:
            out = f.name
        try:
            cmd = [
                "say", "-v", self.voice, "-r", str(int(180 * self.speed)),
                "--data-format=LEI16@16000", "-o", out, text,
            ]
            proc = subprocess.run(cmd, capture_output=True, timeout=60)
            if proc.returncode != 0:
                raise RuntimeError(f"say 失败: {proc.stderr.decode('utf-8', 'ignore')[:300]}")
            data, rate = sf.read(out, dtype="float32", always_2d=False)
            if data.ndim > 1:
                data = data.mean(axis=1)
            if rate != 16000:
                raise RuntimeError(f"say 输出采样率异常: {rate}")
            return (np.clip(data, -1.0, 1.0) * 32767.0).astype(np.int16).tobytes()
        finally:
            try:
                os.unlink(out)
            except OSError:
                pass

    async def stream(self, text: str):
        pcm = await asyncio.get_running_loop().run_in_executor(None, self._synthesize_sync, text)
        for i in range(0, len(pcm), 3200):
            yield pcm[i:i + 3200]


def build_tts(cfg: dict, mock: bool):
    if mock or cfg.get("engine") == "mock":
        return MockTTS()
    engine = cfg.get("engine", "piper")
    if engine == "sapi":
        return SapiTTS(cfg)
    if engine == "say":
        return MacSayTTS(cfg)
    if engine in ("edge", "edge-tts"):
        return EdgeTTS(cfg)
    return PiperTTS(cfg)
