"""B3 ESP32 设备网关（独立 WebSocket 端口 8775）。

协议依据（已核对 lab6/firmware/main/ws.c 与 app_main.c，不修改固件）：
- 设备上线后发送文本 hello：
  {"type":"hello","device":"esp32s3","deviceId":"esp32s3-<mac>",
   "secret":"...","version":"1.1","sample_rate":16000}
- 服务端回 {"type":"ready","protocol_version":"1.1","sample_rate":16000}。
- 下行播报必须使用固件真实支持的音频通道：
  tts_start(JSON) → 若干二进制 PCM 帧（16kHz/16bit/单声道，建议 640B=20ms）
  → tts_end(JSON)；板端播放缓冲排空后回 {"type":"playback_done"}。
- 固件文本分支不处理下行 {"type":"text"}，因此本网关不向板子发 text 播报。
- 设备上行二进制为麦克风 PCM；B3 链路是「手机生成文本→服务器合成→板端播放」，
  上行音频仅做字节计数，不接入 ASR 对话管线。

本模块同时被正式 main.py 与 B3 设备模拟测试复用；模拟设备的测试结果不得
标记为真实 ESP32 播报验收。
"""
from __future__ import annotations

import asyncio
import json
import os
import time
from typing import Optional

from aiohttp import WSMsgType, web

PROTOCOL_VERSION = '1.1'
SAMPLE_RATE = 16000
FRAME_BYTES = 640  # 20 ms @ 16 kHz / 16 bit / mono
# 按约 0.85 倍实时速度下发，给板端抖动缓冲留余量（与 Lab6 dialog 一致）。
PACE_SECONDS = (FRAME_BYTES / 32000.0) * 0.85


class DeviceConn:
    def __init__(self, ws: web.WebSocketResponse, device_id: str, hello: dict):
        self.ws = ws
        self.device_id = device_id
        self.hello = hello or {}
        self.connected_at = time.time()
        self.last_seen = self.connected_at
        self.send_lock = asyncio.Lock()
        self.playback_done = asyncio.Event()
        # 诊断计数
        self.frames_sent = 0
        self.bytes_sent = 0
        self.playback_done_count = 0
        self.uplink_bytes = 0
        self.last_uplink_text = ''

    def snapshot(self) -> dict:
        return {
            'device_id': self.device_id,
            'device': str(self.hello.get('device', '') or 'unknown'),
            'version': str(self.hello.get('version', '') or ''),
            'sample_rate': int(self.hello.get('sample_rate', SAMPLE_RATE) or SAMPLE_RATE),
            'connected_s': round(time.time() - self.connected_at, 1),
            'last_seen_s': round(time.time() - self.last_seen, 1),
            'frames_sent': self.frames_sent,
            'bytes_sent': self.bytes_sent,
            'playback_done_count': self.playback_done_count,
            'uplink_bytes': self.uplink_bytes,
            'last_uplink_text': self.last_uplink_text[:120],
        }


class DeviceRegistry:
    """device_id -> 当前连接；同 id 重连时旧连接被顶替，断连只清理自己。"""

    def __init__(self):
        self._devices: dict[str, DeviceConn] = {}
        self._lock = asyncio.Lock()

    async def register(self, conn: DeviceConn) -> Optional[DeviceConn]:
        async with self._lock:
            old = self._devices.get(conn.device_id)
            self._devices[conn.device_id] = conn
            return old

    async def unregister(self, conn: DeviceConn) -> None:
        async with self._lock:
            if self._devices.get(conn.device_id) is conn:
                self._devices.pop(conn.device_id, None)

    def get(self, device_id: str) -> Optional[DeviceConn]:
        return self._devices.get(device_id)

    def all(self) -> list[DeviceConn]:
        return list(self._devices.values())

    def ids(self) -> list[str]:
        return sorted(self._devices)

    def snapshot(self) -> list[dict]:
        return [self._devices[k].snapshot() for k in sorted(self._devices)]


class DeviceGateway:
    """合成文本并按固件协议把 PCM 投递到指定/全部在线设备。"""

    def __init__(self, registry: DeviceRegistry, tts=None, *, pace: bool = True):
        self.registry = registry
        self.tts = tts  # 需实现 async stream(text) -> bytes chunks（MacSayTTS 或 MockTTS）
        self.pace = pace

    async def _synthesize(self, text: str) -> bytes:
        if self.tts is None:
            raise RuntimeError('device TTS is not configured')
        chunks = []
        async for chunk in self.tts.stream(text):
            if chunk:
                chunks.append(bytes(chunk))
        pcm = b''.join(chunks)
        if not pcm:
            raise RuntimeError('device TTS produced empty PCM')
        return pcm

    async def _deliver_one(self, conn: DeviceConn, pcm: bytes) -> dict:
        conn.playback_done.clear()
        frames = 0
        async with conn.send_lock:
            await conn.ws.send_json({
                'type': 'tts_start',
                'format': 'pcm_s16le',
                'sample_rate': SAMPLE_RATE,
            })
            for pos in range(0, len(pcm), FRAME_BYTES):
                frame = pcm[pos:pos + FRAME_BYTES]
                await conn.ws.send_bytes(frame)
                frames += 1
                conn.frames_sent += 1
                conn.bytes_sent += len(frame)
                if self.pace:
                    await asyncio.sleep(PACE_SECONDS)
            await conn.ws.send_json({'type': 'tts_end'})
        done = False
        # 板端至少播放约 0.2s 才会回 playback_done；超时不视为发送失败。
        timeout = max(5.0, len(pcm) / 32000.0 + 8.0)
        try:
            await asyncio.wait_for(conn.playback_done.wait(), timeout=timeout)
            done = True
        except asyncio.TimeoutError:
            done = False
        return {
            'device_id': conn.device_id,
            'frames': frames,
            'bytes': len(pcm),
            'playback_done': done,
        }

    async def say(self, text: str, device_id: Optional[str] = None) -> dict:
        text = (text or '').strip()
        if not text:
            raise ValueError('text is required')
        requested = (device_id or '').strip()
        if requested:
            conn = self.registry.get(requested)
            targets = [conn] if conn is not None else []
        else:
            targets = self.registry.all()
            requested = '*'
        if not targets:
            return {
                'ok': True, 'delivered': 0, 'requested': requested,
                'devices': [], 'results': [],
                'reason': 'device not online' if device_id else 'no online device',
            }
        pcm = await self._synthesize(text)
        settled = await asyncio.gather(
            *[self._deliver_one(conn, pcm) for conn in targets],
            return_exceptions=True)
        results, delivered, device_ids = [], 0, []
        for conn, item in zip(targets, settled):
            if isinstance(item, Exception):
                results.append({'device_id': conn.device_id, 'ok': False,
                                'error': type(item).__name__ + ': ' + str(item)[:160]})
            else:
                delivered += 1
                device_ids.append(conn.device_id)
                results.append(dict(item, ok=True))
        return {
            'ok': delivered == len(targets),
            'delivered': delivered,
            'requested': requested,
            'devices': device_ids,
            'results': results,
            'audio_bytes': len(pcm),
            'sample_rate': SAMPLE_RATE,
            'audio_format': 'pcm_s16le_16k_mono',
            'downlink': 'tts_start+binary+pcm+tts_end',
        }


def build_device_app(registry: DeviceRegistry, gateway: Optional[DeviceGateway] = None) -> web.Application:
    app = web.Application()
    app['registry'] = registry
    app['gateway'] = gateway
    shared_secret = os.environ.get('LAB7_DEVICE_SECRET', '').strip()

    async def list_devices(_req):
        return web.json_response({'count': len(registry.ids()), 'devices': registry.snapshot()})

    async def device_ws(req):
        ws = web.WebSocketResponse(heartbeat=30, max_msg_size=2 * 1024 * 1024)
        await ws.prepare(req)
        conn: Optional[DeviceConn] = None
        try:
            async for msg in ws:
                if msg.type == WSMsgType.TEXT:
                    try:
                        data = json.loads(msg.data)
                    except (ValueError, TypeError):
                        continue
                    if not isinstance(data, dict):
                        continue
                    mtype = data.get('type')
                    if mtype == 'hello':
                        device_id = str(data.get('deviceId') or data.get('device_id') or '').strip()
                        if not device_id:
                            device_id = f'anon-{id(ws):x}'
                        if shared_secret and str(data.get('secret', '')) != shared_secret:
                            await ws.send_json({'type': 'error', 'error': 'bad secret'})
                            await ws.close(code=4401, message=b'bad secret')
                            return ws
                        conn = DeviceConn(ws, device_id, data)
                        old = await registry.register(conn)
                        if old is not None and old.ws is not ws:
                            try:
                                await old.ws.close(code=1008, message=b'replaced by same deviceId')
                            except Exception:
                                pass
                        await ws.send_json({
                            'type': 'ready',
                            'protocol_version': PROTOCOL_VERSION,
                            'sample_rate': SAMPLE_RATE,
                            'deviceId': device_id,
                        })
                    elif conn is None:
                        if mtype == 'ping':
                            await ws.send_json({'type': 'pong'})
                        continue
                    else:
                        conn.last_seen = time.time()
                        if mtype == 'playback_done':
                            conn.playback_done_count += 1
                            conn.playback_done.set()
                        elif mtype == 'ping':
                            await ws.send_json({'type': 'pong'})
                        elif mtype == 'pong':
                            pass
                        elif mtype == 'text':
                            conn.last_uplink_text = str(data.get('text', '') or '')[:500]
                        # 其余上行类型（asr/state/capture 等）在 B3 链路中无需处理。
                elif msg.type == WSMsgType.BINARY and conn is not None:
                    conn.uplink_bytes += len(msg.data)
        finally:
            if conn is not None:
                await registry.unregister(conn)
        return ws

    app.router.add_get('/ws', device_ws)
    app.router.add_get('/ws/device', device_ws)
    app.router.add_get('/api/devices', list_devices)
    return app
