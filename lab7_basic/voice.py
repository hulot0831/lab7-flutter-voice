"""Local Lab7 speech subset. Reuse the unmodified Lab6 engines."""
import hashlib
import io
import re
import subprocess
import sys
import wave
from pathlib import Path
from time import perf_counter

import yaml
from aiohttp import web, WSMsgType

ROOT = Path(__file__).resolve().parents[1]
LAB = ROOT / 'lab6'
sys.path.insert(0, str(LAB))
from server.asr_sherpa import SherpaStreamASR
from server.tts import MacSayTTS

# C2-A：APP 可按语言选择本机 say 音色（中文 Tingting / 英文 Samantha）。
# 只允许安全的音色短名，防止把任意参数拼进 subprocess。
_VOICE_NAME_RE = re.compile(r'^[A-Za-z0-9_.\- ]{1,40}$')
DEFAULT_TTS_VOICE = 'Tingting'


def elapsed(start):
    return round(1000 * (perf_counter() - start), 3)


def list_say_voices():
    """返回 `say -v '?'` 第一列的音色短名集合；探测失败时返回空集合（跳过校验）。"""
    try:
        proc = subprocess.run(['say', '-v', '?'], capture_output=True,
                              text=True, timeout=10, check=False)
    except (OSError, subprocess.SubprocessError):
        return set()
    names = set()
    for line in proc.stdout.splitlines():
        line = line.strip()
        if line:
            names.add(line.split()[0])
    return names


def wav_bytes(pcm):
    f = io.BytesIO()
    with wave.open(f, 'wb') as w:
        w.setparams((1, 2, 16000, 0, 'NONE', 'not compressed'))
        w.writeframes(pcm)
    return f.getvalue()


async def speech_app():
    cfg = yaml.safe_load((LAB / 'config.yaml').read_text())
    base = SherpaStreamASR(dict(cfg['asr'], model_dir=str(LAB / 'models/sherpa')))
    await base.warm()
    # 默认实例保持 C1/B3 行为：say -v Tingting、speed=1.0。
    default_tts = MacSayTTS({'say_voice': DEFAULT_TTS_VOICE})
    tts_engines = {(DEFAULT_TTS_VOICE, 1.0): default_tts}
    available_voices = list_say_voices()

    def pick_tts(voice_name: str, speed: float) -> MacSayTTS:
        # 同一 (音色, 语速) 复用实例；构造本身无副作用，真正合成仍在 stream()。
        key = (voice_name, round(float(speed), 2))
        engine = tts_engines.get(key)
        if engine is None:
            engine = MacSayTTS({'say_voice': voice_name, 'speed': speed})
            tts_engines[key] = engine
        return engine

    async def tts(req):
        try:
            data = await req.json()
        except ValueError:
            raise web.HTTPBadRequest()
        if not isinstance(data, dict) or not isinstance(data.get('text'), str) or not data['text'].strip():
            raise web.HTTPBadRequest()
        text = data['text']

        # C2-A 可选参数：voice（本机 say 音色短名）与 speed（0.5–1.5）。
        voice_name = data.get('voice') or DEFAULT_TTS_VOICE
        if not isinstance(voice_name, str) or not _VOICE_NAME_RE.match(voice_name):
            raise web.HTTPBadRequest(text='invalid voice')
        if available_voices and voice_name not in available_voices:
            raise web.HTTPBadRequest(text=f'voice unavailable on this host: {voice_name}')
        try:
            speed = float(data.get('speed', 1.0))
        except (TypeError, ValueError):
            raise web.HTTPBadRequest(text='invalid speed')
        if not (0.5 <= speed <= 1.5):
            raise web.HTTPBadRequest(text='speed out of range [0.5, 1.5]')

        engine = pick_tts(voice_name, speed)
        start = perf_counter()
        chunks = []
        first = 0.0
        async for block in engine.stream(text):
            if not chunks:
                first = elapsed(start)
            chunks.append(block)
        total = elapsed(start)
        pcm = b''.join(chunks)
        if not pcm:
            raise web.HTTPInternalServerError(text='empty TTS')
        duration = len(pcm) / 32
        # 四个 X-TTS-* 计时头保持原契约；C2-A 增补实际引擎/音色，便于取证。
        return web.Response(body=pcm, headers={
            'X-TTS-First-Ms': str(first), 'X-TTS-Ms': str(total),
            'X-Audio-Ms': str(duration), 'X-RTF': str(total / duration),
            'X-TTS-Engine': f'MacSayTTS:{voice_name}',
            'X-TTS-Voice': voice_name,
            'X-TTS-Speed': str(round(speed, 2))})

    async def asr(req):
        data = await req.read()
        if req.query.get('format') == 'wav':
            with wave.open(io.BytesIO(data)) as w:
                if w.getparams()[:3] != (1, 2, 16000):
                    raise web.HTTPBadRequest()
                data = w.readframes(w.getnframes())
        if not data or len(data) % 2:
            raise web.HTTPBadRequest()
        start = perf_counter()
        text = await base.new_session().transcribe(data)
        ms = elapsed(start)
        return web.json_response(dict(text=text, ms=ms, audio_ms=len(data)/32,
                                      rtf=ms*32/len(data), bytes=len(data)))

    async def stream(req):
        ws = web.WebSocketResponse()
        await ws.prepare(req)
        init = await ws.receive_json()
        if init.get('type') != 'start' or init.get('sample_rate') != 16000:
            await ws.close(code=1008)
            return ws
        rec = base.new_session()
        segments, previous = [], ''
        # D1 严格同音频核对：累计本会话实际收到的二进制 PCM 字节数与 SHA256，
        # 在 final 帧回传，供 App 与发送端同一 PCM 的长度/摘要逐字节比对。
        recv_bytes = 0
        recv_sha = hashlib.sha256()
        await ws.send_json({'type': 'ready'})
        start = perf_counter()
        async for msg in ws:
            if msg.type == WSMsgType.BINARY:
                pcm = msg.data
                recv_bytes += len(pcm)
                recv_sha.update(pcm)
                segment = rec.feed(pcm)
                if segment:
                    segments.append(segment)
                    await ws.send_json(dict(type='segment', text=segment))
                    previous = ''
                elif rec._stream is not None:
                    partial = rec._rec.get_result(rec._stream).strip()
                    if partial and partial != previous:
                        await ws.send_json(dict(type='partial', text=partial))
                        previous = partial
            elif msg.type == WSMsgType.TEXT and msg.json().get('type') == 'stop':
                tail = await rec.flush()
                if tail:
                    segments.append(tail)
                    await ws.send_json(dict(type='segment', text=tail))
                await ws.send_json(dict(
                    type='final', text=''.join(segments), ms=elapsed(start),
                    bytes=recv_bytes, sha256=recv_sha.hexdigest()))
                break
        return ws

    app = web.Application()
    app.add_routes([web.post('/api/tts', tts), web.post('/api/asr', asr),
                    web.get('/ws/asr', stream)])
    return app
