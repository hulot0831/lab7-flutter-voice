# -*- coding: utf-8 -*-
"""B3 独立设备模拟测试：对真实 TCP 端口跑设备网关协议（非进程内假对象）。

⚠️ 显著标注：本文件全部“ESP32 设备”都是 aiohttp WebSocket 客户端模拟的
   模拟设备（sim-*），用于验证服务端注册/定向/广播/断线/PCM 帧逻辑。
   这不是真实 ESP32 硬件播报验收；真机验收需板子接入 8775 后另行留证。

覆盖：
  1) hello → ready、设备注册、GET /api/devices 在线列表；
  2) 指定设备播报：tts_start → 二进制 PCM 帧(≤640B) → tts_end → playback_done；
  3) 定向投递隔离（目标外设备收不到任何音频帧）；
  4) 广播（所有在线设备收到完整音频帧序列）；
  5) 无目标/无设备时 delivered=0 与原因字段；
  6) 断线清理与同 deviceId 重连顶替旧连接；
  7) 经真实 HTTP 端口 POST /api/device/say 的全栈接线、400 错误体、
     /api/health 设备状态（端口使用随机高位端口，避免与正式服务冲突）。

运行：
  cd ~/lab7-flutter-voice
  lab6/.venv/bin/python -B -u lab7_basic/test_b3_devices.py
"""
import asyncio
import json
import socket
import sys
import tempfile
import traceback
from pathlib import Path

from aiohttp import ClientSession, WSMsgType, web

import api
import mock_stack
from devices import DeviceGateway, DeviceRegistry, build_device_app

SIM_NOTICE = ('DEVICE SIMULATION TEST — 模拟设备（aiohttp WS client, sim-*），'
              '不是真实 ESP32 硬件播报验收')

PASS = 0
FAILURES = []


def check(label, condition, detail=''):
    global PASS
    if condition:
        PASS += 1
        print('PASS  ' + label, flush=True)
    else:
        FAILURES.append((label, detail))
        print('FAIL  ' + label + ('  | ' + str(detail) if detail else ''), flush=True)


def section(title):
    print('\n=== ' + title + ' ===', flush=True)


def free_tcp_port():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


async def start_runner(app, port):
    runner = web.AppRunner(app, access_log=None)
    await runner.setup()
    await web.TCPSite(runner, '127.0.0.1', port).start()
    return runner


class SimDevice:
    """模拟一块按固件协议行事的 ESP32：发 hello、校验 ready、收音频帧并回 done。"""

    def __init__(self, session, port, device_id):
        self.session = session
        self.port = port
        self.device_id = device_id
        self.ws = None
        self.ready = None

    async def connect(self):
        self.ws = await self.session.ws_connect(f'ws://127.0.0.1:{self.port}/ws')
        await self.ws.send_json({
            'type': 'hello', 'device': 'esp32s3-sim', 'deviceId': self.device_id,
            'secret': '', 'version': '1.1', 'sample_rate': 16000})
        msg = await asyncio.wait_for(self.ws.receive(), timeout=3)
        assert msg.type == WSMsgType.TEXT, f'ready not text: {msg.type}'
        self.ready = json.loads(msg.data)
        return self.ready

    async def collect_until_end(self, timeout=8.0, auto_done=True):
        """接收一轮播报，直到 tts_end；收到 tts_end 后模拟板端回 playback_done。"""
        result = {'starts': 0, 'ends': 0, 'binary': 0, 'bytes': 0, 'max_frame': 0,
                  'start_meta': None, 'closed': False, 'close_code': None,
                  'close_payload': None, 'texts': []}
        while True:
            msg = await asyncio.wait_for(self.ws.receive(), timeout=timeout)
            if msg.type == WSMsgType.TEXT:
                data = json.loads(msg.data)
                mtype = data.get('type')
                if mtype == 'tts_start':
                    result['starts'] += 1
                    result['start_meta'] = data
                elif mtype == 'tts_end':
                    result['ends'] += 1
                    if auto_done:
                        await self.ws.send_json({'type': 'playback_done'})
                    return result
                else:
                    result['texts'].append(mtype)
            elif msg.type == WSMsgType.BINARY:
                result['binary'] += 1
                result['bytes'] += len(msg.data)
                result['max_frame'] = max(result['max_frame'], len(msg.data))
            elif msg.type in (WSMsgType.CLOSE, WSMsgType.CLOSED, WSMsgType.ERROR):
                result['closed'] = True
                result['close_code'] = getattr(self.ws, 'close_code', None)
                # aiohttp 客户端把关闭码放在 CLOSE 消息的 data 上
                if isinstance(msg.data, int):
                    result['close_payload'] = msg.data
                return result

    async def silence(self, duration=0.5):
        """断言在 duration 内没有任何消息（用于定向隔离）。"""
        try:
            msg = await asyncio.wait_for(self.ws.receive(), timeout=duration)
            return False, msg
        except asyncio.TimeoutError:
            return True, None

    async def close(self):
        if self.ws is not None and not self.ws.closed:
            await self.ws.close()


async def wait_until(predicate, timeout=2.0, interval=0.05):
    loop = asyncio.get_running_loop()
    deadline = loop.time() + timeout
    while loop.time() < deadline:
        if predicate():
            return True
        await asyncio.sleep(interval)
    return predicate()


async def run():
    print('#' * 78)
    print('# ' + SIM_NOTICE)
    print('# 本测试不连接、不烧录、不代表任何真实 ESP32 硬件。')
    print('#' * 78)

    device_port = free_tcp_port()
    app_port = free_tcp_port()
    registry = DeviceRegistry()
    gateway = DeviceGateway(registry, mock_stack.MockTTS(), pace=False)
    device_runner = await start_runner(build_device_app(registry, gateway), device_port)

    tmp = tempfile.TemporaryDirectory()
    http_session = ClientSession()
    # 所有模拟设备共用一个长连 ClientSession，避免 async with 提前关闭设备 WS
    ws_session = ClientSession()
    sims = []
    app_runner = None
    try:
        # ---------- 1. hello / ready / 注册 / 在线列表 ----------
        section('1. hello→ready、注册、GET /api/devices')
        dev_a = SimDevice(ws_session, device_port, 'sim-esp32-A')
        ready_a = await dev_a.connect()
        sims.append(dev_a)
        check('A ready.type=ready', ready_a.get('type') == 'ready', ready_a)
        check('A ready.protocol_version=1.1',
              ready_a.get('protocol_version') == '1.1', ready_a)
        check('A ready.sample_rate=16000', ready_a.get('sample_rate') == 16000, ready_a)
        check('A ready.deviceId 回显', ready_a.get('deviceId') == 'sim-esp32-A', ready_a)

        dev_b = SimDevice(ws_session, device_port, 'sim-esp32-B')
        await dev_b.connect()
        sims.append(dev_b)

        async with http_session.get(f'http://127.0.0.1:{device_port}/api/devices') as resp:
            check('GET /api/devices 200', resp.status == 200, resp.status)
            listing = await resp.json()
        check('在线 count=2', listing.get('count') == 2, listing)
        ids = sorted(d['device_id'] for d in listing.get('devices', []))
        check('在线列表含 A/B', ids == ['sim-esp32-A', 'sim-esp32-B'], ids)
        snap = next(d for d in listing['devices'] if d['device_id'] == 'sim-esp32-A')
        check('快照含 hello 版本/采样率',
              snap.get('version') == '1.1' and snap.get('sample_rate') == 16000, snap)

        # ---------- 2. 定向投递 + PCM 帧 + playback_done ----------
        section('2. 指定设备播报：tts_start→PCM 帧→tts_end→playback_done')
        collector = asyncio.create_task(dev_a.collect_until_end())
        await asyncio.sleep(0.05)
        result = await gateway.say('定向播报测试：会议三点开始。', 'sim-esp32-A')
        got = await collector
        check('gateway.say delivered=1', result.get('delivered') == 1, result)
        check('目标设备为 A', result.get('devices') == ['sim-esp32-A'], result.get('devices'))
        check('下行协议标注 PCM 序列',
              result.get('downlink') == 'tts_start+binary+pcm+tts_end'
              and result.get('audio_format') == 'pcm_s16le_16k_mono', result)
        check('客户端收到 tts_start 1 次', got['starts'] == 1, got['starts'])
        check('tts_start 声明 pcm_s16le/16000',
              (got['start_meta'] or {}).get('format') == 'pcm_s16le'
              and got['start_meta'].get('sample_rate') == 16000, got['start_meta'])
        check('客户端收到二进制 PCM 帧', got['binary'] >= 1, got['binary'])
        check('每帧 ≤640B（20ms）', 0 < got['max_frame'] <= 640, got['max_frame'])
        check('客户端收到 tts_end 1 次', got['ends'] == 1, got['ends'])
        check('播放字节数与网关一致', got['bytes'] == result['results'][0]['bytes'],
              (got['bytes'], result['results'][0]['bytes']))
        check('板端 playback_done 被服务端确认',
              result['results'][0].get('playback_done') is True, result['results'][0])
        check('注册表诊断计数 frames_sent>0',
              registry.get('sim-esp32-A').frames_sent > 0)

        # ---------- 3. 定向隔离 ----------
        section('3. 定向投递隔离：仅目标 A 收帧，B 静默')
        collector_a = asyncio.create_task(dev_a.collect_until_end())
        await asyncio.sleep(0.05)
        result_a = await gateway.say('只发给 A', 'sim-esp32-A')
        got_a = await collector_a
        silent, bad_msg = await dev_b.silence(0.5)
        check('A 再次收到完整帧序列', got_a['binary'] >= 1 and got_a['ends'] == 1)
        check('B 在定向播报期间无任何消息', silent,
              'B got: %r' % (bad_msg.type if bad_msg else None))
        check('投递结果只含 A', result_a.get('devices') == ['sim-esp32-A'])

        # ---------- 4. 广播 ----------
        section('4. 广播：所有在线设备收到音频帧')
        task_a = asyncio.create_task(dev_a.collect_until_end())
        task_b = asyncio.create_task(dev_b.collect_until_end())
        await asyncio.sleep(0.05)
        broad = await gateway.say('广播通知：演示开始。', None)
        got_broad_a, got_broad_b = await asyncio.gather(task_a, task_b)
        check('广播 delivered=2', broad.get('delivered') == 2, broad)
        check('广播目标集合为 A/B',
              sorted(broad.get('devices', [])) == ['sim-esp32-A', 'sim-esp32-B'],
              broad.get('devices'))
        check('A 收到帧序列', got_broad_a['binary'] >= 1 and got_broad_a['ends'] == 1)
        check('B 收到帧序列', got_broad_b['binary'] >= 1 and got_broad_b['ends'] == 1)

        # ---------- 5. 无设备 delivered=0 ----------
        section('5. 无匹配/无在线设备：delivered=0')
        empty_registry = DeviceRegistry()
        empty_gateway = DeviceGateway(empty_registry, mock_stack.MockTTS(), pace=False)
        miss = await empty_gateway.say('找一个不存在的设备', 'sim-nope')
        check('指定不存在设备 delivered=0', miss.get('delivered') == 0, miss)
        check('原因 device not online', miss.get('reason') == 'device not online', miss)
        none = await empty_gateway.say('空注册表广播', None)
        check('空注册表广播 delivered=0', none.get('delivered') == 0, none)
        check('原因 no online device', none.get('reason') == 'no online device', none)
        try:
            await empty_gateway.say('   ', None)
            check('空文本抛 ValueError', False)
        except ValueError:
            check('空文本抛 ValueError', True)

        # ---------- 6. 断线清理 ----------
        section('6. 断线清理')
        dev_c = SimDevice(ws_session, device_port, 'sim-esp32-C')
        await dev_c.connect()
        check('C 上线后 count=3', len(registry.ids()) == 3, registry.ids())
        await dev_c.close()
        cleaned = await wait_until(lambda: 'sim-esp32-C' not in registry.ids())
        check('C 断开后注册表清理', cleaned, registry.ids())
        async with http_session.get(f'http://127.0.0.1:{device_port}/api/devices') as resp:
            listing2 = await resp.json()
        check('HTTP 列表 count 同步为 2', listing2.get('count') == 2, listing2)

        # ---------- 7. 同 deviceId 重连顶替 ----------
        section('7. 同 deviceId 重连顶替旧连接')
        dup1 = SimDevice(ws_session, device_port, 'sim-dup')
        await dup1.connect()
        old_server_conn = registry.get('sim-dup')
        dup2 = SimDevice(ws_session, device_port, 'sim-dup')
        await dup2.connect()
        replaced = await wait_until(
            lambda: registry.get('sim-dup') is not None
            and registry.get('sim-dup') is not old_server_conn)
        check('注册表指向新服务端连接对象', replaced)
        msg = await asyncio.wait_for(dup1.ws.receive(), timeout=2.0)
        code_seen = msg.data if isinstance(msg.data, int) else dup1.ws.close_code
        check('旧连接收到 CLOSE 帧', msg.type in (WSMsgType.CLOSE, WSMsgType.CLOSED), msg.type)
        check('关闭码 1008（同 id 被顶替）', code_seen == 1008,
              (msg.data, dup1.ws.close_code))
        await dup2.close()
        await wait_until(lambda: 'sim-dup' not in registry.ids())

        # ---------- 8. 经真实 HTTP 端口的全栈接线 ----------
        section('8. HTTP /api/device/say → 网关 → 模拟设备（全栈接线）')
        app = await api.build(
            Path(tmp.name), object(), db_path=Path(tmp.name) / 'b3.db',
            device_gateway=gateway,
            engine_info={'mode': 'mock', 'engines': {'llm': 'mock-scripted'}},
            speech=mock_stack.build_mock_speech_app())
        app_runner = await start_runner(app, app_port)

        dev_http = SimDevice(ws_session, device_port, 'sim-http-01')
        await dev_http.connect()
        collector = asyncio.create_task(dev_http.collect_until_end())
        await asyncio.sleep(0.05)
        url = f'http://127.0.0.1:{app_port}/api/device/say'
        async with http_session.post(url, json={
                'text': '手机生成文本，服务器合成，设备播放。',
                'deviceId': 'sim-http-01'}) as resp:
            check('POST /api/device/say → 200', resp.status == 200, resp.status)
            body = await resp.json()
        got_http = await collector
        check('HTTP 响应 delivered=1', body.get('delivered') == 1, body)
        check('HTTP 响应回传设备 id', body.get('devices') == ['sim-http-01'], body)
        check('模拟设备经设备端口收到 PCM 帧',
              got_http['binary'] >= 1 and got_http['ends'] == 1, got_http)
        check('帧长合规', 0 < got_http['max_frame'] <= 640, got_http['max_frame'])

        async with http_session.post(url, json={'text': 'x', 'deviceId': 'sim-offline'}) as resp:
            check('离线设备 HTTP 200 且 delivered=0', resp.status == 200, resp.status)
            offline = await resp.json()
        check('离线响应 delivered=0', offline.get('delivered') == 0, offline)

        async with http_session.post(url, json={}) as resp:
            check('空 text → 400', resp.status == 400, resp.status)
            err = await resp.json()
        check('统一错误体 {code,error}',
              err.get('code') == 400 and isinstance(err.get('error'), str) and bool(err['error']),
              err)

        async with http_session.get(f'http://127.0.0.1:{app_port}/api/health') as resp:
            health = await resp.json()
        check('health device_enabled=true', health.get('device_enabled') is True, health)
        check('health mode=mock', health.get('mode') == 'mock', health.get('mode'))
        check('health device_count≥1 且含 sim-http-01',
              health.get('device_count', 0) >= 1
              and any(d['device_id'] == 'sim-http-01' for d in health.get('devices', [])),
              health.get('device_count'))

    finally:
        for dev in list(sims):
            try:
                await dev.close()
            except Exception:
                pass
        await ws_session.close()
        await http_session.close()
        if app_runner is not None:
            await app_runner.cleanup()
        await device_runner.cleanup()
        tmp.cleanup()

    print('\n' + '#' * 78)
    print('# ' + SIM_NOTICE)
    print('# 结论仅覆盖服务端设备网关与模拟客户端协议一致性；未做真实 ESP32 播报验收。')
    print('#' * 78)
    return 1 if FAILURES else 0


def main():
    code = 2
    try:
        code = asyncio.run(run())
    except Exception:
        traceback.print_exc()
    total = PASS + len(FAILURES)
    print('\nTOTAL=%d PASS=%d FAIL=%d' % (total, PASS, len(FAILURES)), flush=True)
    if FAILURES:
        for label, detail in FAILURES:
            print('FAILED:', label, '|', detail, flush=True)
    print('NOTICE: 设备由 aiohttp WS 客户端模拟，不是真实 ESP32 硬件验收。', flush=True)
    return code


if __name__ == '__main__':
    sys.exit(main())
