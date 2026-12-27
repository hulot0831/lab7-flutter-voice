#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Lab7 B3 课程 B1–B10 自检：对【实际监听端口】的真实 HTTP/WS 服务逐项验收。

与 lab7_basic/check.py（进程内 TestServer 蓝本）不同，本脚本通过真实网络访问
由 main.py 启动的常驻服务，验证“实际启动的服务”。

两种用法：
  1) 自动起停（默认）：selfcheck 自己 subprocess 启动 main.py，结束时只终止
     自己启动的这个子进程（绝不按端口/进程名扫描查杀其他进程）：
       lab6/.venv/bin/python lab7_basic/scripts/selfcheck.py --mode mock
       lab6/.venv/bin/python lab7_basic/scripts/selfcheck.py --mode real
  2) 对接已启动服务（--no-spawn）：
       lab6/.venv/bin/python lab7_basic/main.py --mock &
       lab6/.venv/bin/python lab7_basic/scripts/selfcheck.py --mode mock --no-spawn

证据：
  lab7_basic/evidence/B3/selfcheck_<mode>_<ts>.{json,log} 与 *_latest.*；
  自启服务日志 selfcheck_<mode>_server_<ts>.log。

注意：B10 的“定向投递”阶段使用脚本内置 aiohttp 模拟设备（SIMULATED），
只证明 8775 协议链路与 PCM 帧；不是真实 ESP32 播报验收。
"""
from __future__ import annotations

import argparse
import asyncio
import json
import os
import sqlite3
import subprocess
import sys
import time
import wave
from datetime import datetime
from pathlib import Path

from aiohttp import ClientSession, ClientTimeout, WSMsgType

SCRIPT = Path(__file__).resolve()
LAB7_DIR = SCRIPT.parents[1]
EVIDENCE_DIR = LAB7_DIR / 'evidence' / 'B3'
CORPUS_WAV = LAB7_DIR / 'corpus' / 'wav' / 'zh_01.wav'
MAIN_PY = LAB7_DIR / 'main.py'

B_ITEMS = {
    'B1': 'health 返回引擎、协议版本与设备端口',
    'B2': '/api/asr 返回文本与 ms/audio_ms/rtf/bytes',
    'B3': '/ws/asr 收到 ready→partial/segment→final',
    'B4': '/api/tts 返回 PCM 且计时响应头齐全',
    'B5': '会议纪要返回可解析 JSON 并落库',
    'B6': '中→英、英→中语种检测正确且译文非空',
    'B7': '生活记录分类落在枚举内、标签为数组',
    'B8': '提交指标后生成 CSV/HTML，CER 计算正确（含非零 CER 与双端指标）',
    'B9': '非法请求返回 4xx 与统一错误体',
    'B10': '无设备时 /api/device/say delivered=0（另含模拟设备定向投递验证）',
}


class Recorder:
    def __init__(self, mode: str):
        self.mode = mode
        self.ts = datetime.now().strftime('%Y%m%d-%H%M%S')
        self.lines: list[str] = []
        self.results: list[dict] = []
        self.context: dict = {}

    def emit(self, line: str):
        print(line, flush=True)
        self.lines.append(line)

    def record(self, bid: str, ok: bool, detail: str = '', checks: list | None = None):
        status = 'PASS' if ok else 'FAIL'
        self.emit(f'{bid} {status}  {B_ITEMS[bid]}  {("- " + detail) if detail else ""}')
        self.results.append({'id': bid, 'name': B_ITEMS[bid], 'pass': ok,
                             'detail': detail, 'checks': checks or []})

    def write_files(self):
        EVIDENCE_DIR.mkdir(parents=True, exist_ok=True)
        json_path = EVIDENCE_DIR / f'selfcheck_{self.mode}_{self.ts}.json'
        log_path = EVIDENCE_DIR / f'selfcheck_{self.mode}_{self.ts}.log'
        payload = {'mode': self.mode, 'timestamp': self.ts,
                   'summary': f'{sum(r["pass"] for r in self.results)}/10 PASS',
                   'results': self.results, 'context': self.context}
        json_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding='utf-8')
        header = [f'Lab7 B3 selfcheck mode={self.mode} ts={self.ts}',
                  f'command: {" ".join(sys.argv)}', '']
        log_path.write_text('\n'.join(header + self.lines) + '\n', encoding='utf-8')
        latest_json = EVIDENCE_DIR / f'selfcheck_{self.mode}_latest.json'
        latest_log = EVIDENCE_DIR / f'selfcheck_{self.mode}_latest.log'
        latest_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding='utf-8')
        latest_log.write_text('\n'.join(header + self.lines) + '\n', encoding='utf-8')
        return json_path, log_path, latest_json, latest_log


def http_to_ws(base: str, path: str) -> str:
    return base.rstrip('/').replace('http://', 'ws://').replace('https://', 'wss://') + path


def group_engine_names(groups) -> set:
    """run.report 的 groups 是按 engine/kind 聚合的 dict 列表。"""
    if isinstance(groups, dict):
        return set(groups.keys())
    if isinstance(groups, list):
        return {str(g.get('engine')) for g in groups if isinstance(g, dict)}
    return set()


async def wait_health(base: str, timeout_s: float, rec: Recorder, proc=None):
    deadline = time.time() + timeout_s
    last = ''
    async with ClientSession(timeout=ClientTimeout(total=5)) as session:
        while time.time() < deadline:
            if proc is not None and proc.poll() is not None:
                raise RuntimeError(f'自启 main.py 提前退出 code={proc.returncode}')
            try:
                async with session.get(base + '/api/health') as resp:
                    if resp.status == 200:
                        return await resp.json()
                    last = f'HTTP {resp.status}'
            except Exception as exc:  # noqa: BLE001
                last = type(exc).__name__ + ': ' + str(exc)[:120]
            await asyncio.sleep(1.0)
    raise TimeoutError(f'等待 /api/health 超时({timeout_s}s): {last}')


def read_wav_pcm(path: Path) -> bytes:
    with wave.open(str(path), 'rb') as wf:
        return wf.readframes(wf.getnframes())


# ---------------- B1–B10 ----------------

async def check_b1(session, base, mode, health, rec: Recorder):
    checks = []
    def add(name, ok, detail=''):
        checks.append({'name': name, 'pass': bool(ok), 'detail': str(detail)[:300]})
    add('protocol_version==1.1', health.get('protocol_version') == '1.1', health.get('protocol_version'))
    add('device_port==8775', health.get('device_port') == 8775, health.get('device_port'))
    engines = health.get('engines') or {}
    add('engines.asr/tts/llm 存在', all(engines.get(k) for k in ('asr', 'tts', 'llm')), engines)
    add('devices 为列表', isinstance(health.get('devices'), list))
    add('uptime 为数值', isinstance(health.get('uptime'), (int, float)))
    if mode == 'mock':
        add('mock 模式标记', health.get('mode') == 'mock' and engines.get('llm') == 'mock-scripted',
            (health.get('mode'), engines.get('llm')))
    else:
        add('real 模式引擎为 Qwen3.5-2B', 'Qwen3.5-2B' in str(engines.get('llm', '')),
            engines.get('llm'))
    ok = all(c['pass'] for c in checks)
    rec.record('B1', ok, '协议/端口/引擎字段齐全' if ok else '见 checks', checks)
    return ok


async def check_b2(session, base, rec):
    wav_bytes = CORPUS_WAV.read_bytes()
    async with session.post(base + '/api/asr?format=wav', data=wav_bytes,
                            headers={'Content-Type': 'audio/wav'}) as resp:
        status = resp.status
        body = await resp.json(content_type=None)
    checks = [
        {'name': 'HTTP 200', 'pass': status == 200, 'detail': status},
        {'name': 'text 非空', 'pass': bool(str(body.get('text', '')).strip()), 'detail': body.get('text')},
    ]
    for key in ('ms', 'audio_ms', 'rtf', 'bytes'):
        checks.append({'name': f'字段 {key} 为数值',
                       'pass': isinstance(body.get(key), (int, float)), 'detail': body.get(key)})
    ok = all(c['pass'] for c in checks)
    rec.record('B2', ok, f"text={body.get('text')!r} ms={body.get('ms')} "
                         f"audio_ms={body.get('audio_ms')} rtf={body.get('rtf')}", checks)
    rec.context['b2_asr'] = body
    return ok


async def check_b3(base, rec):
    """真实 WS 流式：start → 640B PCM 帧 → stop，收集 ready/partial|segment/final。"""
    pcm = read_wav_pcm(CORPUS_WAV)
    types_seen = []
    final_text = ''
    error = ''
    try:
        async with ClientSession(timeout=ClientTimeout(total=60)) as session:
            async with session.ws_connect(http_to_ws(base, '/ws/asr')) as ws:
                await ws.send_json({'type': 'start', 'sample_rate': 16000})
                # 按 20ms 帧流式发送，帧间小睡模拟实时上行
                for pos in range(0, len(pcm), 640):
                    await ws.send_bytes(pcm[pos:pos + 640])
                    await asyncio.sleep(0.002)
                await ws.send_json({'type': 'stop'})
                deadline = time.time() + 30
                while time.time() < deadline:
                    msg = await asyncio.wait_for(ws.receive(), timeout=30)
                    if msg.type == WSMsgType.TEXT:
                        data = json.loads(msg.data)
                        mtype = data.get('type')
                        types_seen.append(mtype)
                        if mtype == 'final':
                            final_text = data.get('text', '')
                            break
                    elif msg.type in (WSMsgType.CLOSE, WSMsgType.CLOSED, WSMsgType.ERROR):
                        error = f'ws closed type={msg.type}'
                        break
    except Exception as exc:  # noqa: BLE001
        error = type(exc).__name__ + ': ' + str(exc)[:200]
    has_ready = 'ready' in types_seen
    has_mid = 'segment' in types_seen or 'partial' in types_seen
    has_final = 'final' in types_seen
    checks = [
        {'name': '收到 ready', 'pass': has_ready, 'detail': types_seen},
        {'name': '收到 segment/partial', 'pass': has_mid, 'detail': types_seen},
        {'name': '收到 final', 'pass': has_final, 'detail': final_text},
        {'name': '无连接异常', 'pass': not error, 'detail': error},
    ]
    ok = all(c['pass'] for c in checks)
    rec.record('B3', ok, f'types={types_seen} final={final_text!r}', checks)
    rec.context['b3_ws_types'] = types_seen
    return ok


async def check_b4(session, base, rec):
    async with session.post(base + '/api/tts',
                            json={'text': 'B4 自检：语音合成计时响应头检查。'}) as resp:
        status = resp.status
        pcm = await resp.read()
        headers = {k.lower(): v for k, v in resp.headers.items()}
    checks = [
        {'name': 'HTTP 200', 'pass': status == 200, 'detail': status},
        {'name': 'PCM 非空且偶数长度', 'pass': len(pcm) > 0 and len(pcm) % 2 == 0,
         'detail': len(pcm)},
    ]
    for key in ('x-tts-first-ms', 'x-tts-ms', 'x-audio-ms', 'x-rtf'):
        checks.append({'name': f'响应头 {key}', 'pass': key in headers,
                       'detail': headers.get(key)})
    ok = all(c['pass'] for c in checks)
    rec.record('B4', ok, f'pcm_bytes={len(pcm)} headers='
                         f"first={headers.get('x-tts-first-ms')} total={headers.get('x-tts-ms')} "
                         f"audio={headers.get('x-audio-ms')} rtf={headers.get('x-rtf')}", checks)
    rec.context['b4_tts'] = {'bytes': len(pcm), **{k: headers.get(k) for k in
                             ('x-tts-first-ms', 'x-tts-ms', 'x-audio-ms', 'x-rtf')}}
    return ok


async def check_b5(session, base, rec):
    transcript = ('自检会议：第一项确认 B1 到 B10 全部通过；第二项确认设备下行使用 PCM 帧；'
                  '第三项由服务端负责人今天完成证据归档。')
    async with session.post(base + '/api/meeting/summarize',
                            json={'title': 'B5 自检会', 'transcript': transcript,
                                  'asr_engine': 'selfcheck'}) as resp:
        status = resp.status
        body = await resp.json(content_type=None)
    mid = body.get('id')
    async with session.get(base + f'/api/meetings/{mid}') as resp2:
        detail_status = resp2.status
        detail = await resp2.json(content_type=None)
    checks = [
        {'name': 'POST 200 且有 id', 'pass': status == 200 and isinstance(mid, int), 'detail': status},
        {'name': 'summary 非空', 'pass': bool(str(body.get('summary', '')).strip()),
         'detail': body.get('summary')},
        {'name': 'decisions/actions/keywords 为数组',
         'pass': all(isinstance(body.get(k), list) for k in ('decisions', 'actions', 'keywords')),
         'detail': {k: type(body.get(k)).__name__ for k in ('decisions', 'actions', 'keywords')}},
        {'name': 'actions 元素含 task/owner/due',
         'pass': all({'task', 'owner', 'due'} <= set(a) for a in body.get('actions', [])
                     if isinstance(a, dict)), 'detail': body.get('actions')},
        {'name': 'GET 详情 200 且落库 id 一致',
         'pass': detail_status == 200 and detail.get('id') == mid
         and bool(detail.get('summary')), 'detail': (detail_status, detail.get('id'))},
        {'name': 'degraded 为布尔', 'pass': isinstance(body.get('degraded'), bool),
         'detail': body.get('degraded')},
    ]
    ok = all(c['pass'] for c in checks)
    rec.record('B5', ok, f"id={mid} degraded={body.get('degraded')} "
                         f"summary={str(body.get('summary'))[:60]}", checks)
    return ok


async def check_b6(session, base, rec):
    async with session.post(base + '/api/translate',
                            json={'text': '请问图书馆几点开门？', 'target': 'en'}) as r1:
        zh_en = await r1.json(content_type=None)
        s1 = r1.status
    async with session.post(base + '/api/translate',
                            json={'text': 'The library opens at nine.', 'target': 'zh'}) as r2:
        en_zh = await r2.json(content_type=None)
        s2 = r2.status
    cjk = any('一' <= ch <= '鿿' for ch in str(en_zh.get('translation', '')))
    checks = [
        {'name': '中→英 200', 'pass': s1 == 200, 'detail': s1},
        {'name': '中→英 target=en 且含拉丁字母',
         'pass': zh_en.get('target') == 'en'
         and any('a' <= c.lower() <= 'z' for c in str(zh_en.get('translation', ''))),
         'detail': zh_en.get('translation')},
        {'name': '英→中 200', 'pass': s2 == 200, 'detail': s2},
        {'name': '英→中 target=zh 且含中文', 'pass': en_zh.get('target') == 'zh' and cjk,
         'detail': en_zh.get('translation')},
    ]
    ok = all(c['pass'] for c in checks)
    rec.record('B6', ok, f"zh→en: {zh_en.get('translation')!r} | en→zh: {en_zh.get('translation')!r}",
               checks)
    return ok


async def check_b7(session, base, rec):
    async with session.post(base + '/api/lifelog/parse',
                            json={'text': '今天晚上跑步三十分钟，心情很好。'}) as resp:
        status = resp.status
        body = await resp.json(content_type=None)
    categories = {'工作', '学习', '健康', '家庭', '财务', '旅行', '其他'}
    checks = [
        {'name': 'POST 200 且有 id', 'pass': status == 200 and isinstance(body.get('id'), int),
         'detail': status},
        {'name': 'category 在七分类枚举内', 'pass': body.get('category') in categories,
         'detail': body.get('category')},
        {'name': 'tags 为数组', 'pass': isinstance(body.get('tags'), list), 'detail': body.get('tags')},
        {'name': 'title 非空', 'pass': bool(str(body.get('title', '')).strip()),
         'detail': body.get('title')},
    ]
    ok = all(c['pass'] for c in checks)
    rec.record('B7', ok, f"category={body.get('category')} tags={body.get('tags')}", checks)
    return ok


async def check_b8(session, base, mode, data_dir: Path | None, rec):
    # 1) 非零 CER 精确断言：cer('今天开会','今天散会') == 0.25
    cer_row = {
        'engine': 'app', 'kind': 'asr', 'item_id': f'b8-cer-{rec.ts}',
        'platform': 'selfcheck', 'device': 'selfcheck-b8-cer',
        'ref_text': '今天开会', 'text': '今天散会',
        'first_ms': 100.0, 'total_ms': 100.0, 'audio_ms': 1000.0, 'bytes': 0,
        'model': 'selfcheck-cer-fixture',
        'notes': 'B8 非零 CER 固定夹具：改 1/4 个中文字，期望 CER=0.25',
    }
    async with session.post(base + '/api/bench/submit', json=cer_row) as resp:
        cer_status = resp.status
        cer_body = await resp.json(content_type=None)
    cer_value = cer_body.get('cer')

    # 2) 双端指标：再报一条 server 行（app 行即上面的 CER 夹具）
    server_row = {
        'engine': 'server', 'kind': 'asr', 'item_id': f'b8-server-{rec.ts}',
        'platform': 'selfcheck', 'device': 'selfcheck-b8-server',
        'ref_text': '今天开会', 'text': '今天开会',
        'first_ms': 210.5, 'total_ms': 210.5, 'audio_ms': 1000.0, 'bytes': 32000,
        'model': 'selfcheck-server-fixture',
        'notes': 'B8 双端指标固定夹具（server）',
    }
    async with session.post(base + '/api/bench/submit', json=server_row) as resp:
        srv_status = resp.status
        srv_body = await resp.json(content_type=None)

    # 3) 导出报告
    async with session.get(base + '/api/bench/report') as resp:
        rep_status = resp.status
        report = await resp.json(content_type=None)
    groups = report.get('groups') or []
    group_engines = group_engine_names(groups)

    # 4) 落盘文件检查（自启模式知道 data_dir；--no-spawn 尝试常规目录）
    disk_checks = []
    check_dir = data_dir or (LAB7_DIR / 'runtime' / mode)
    if check_dir.exists():
        for name in (f'compare_{check_dir.name}.csv', f'compare_{check_dir.name}.html',
                     f'compare_{check_dir.name}_groups.csv'):
            path = check_dir / name
            disk_checks.append({'name': f'报告文件落盘 {name}',
                                'pass': path.is_file() and path.stat().st_size > 0,
                                'detail': path.stat().st_size if path.exists() else 'missing'})
        html_path = check_dir / f'compare_{check_dir.name}.html'
        if html_path.is_file():
            html = html_path.read_text(encoding='utf-8', errors='ignore')
            disk_checks.append({'name': 'HTML 含柱状图元素(rect class=bar)',
                                'pass': "class='bar'" in html or 'class="bar"' in html
                                or '<rect' in html, 'detail': f'{len(html)} chars'})
    else:
        disk_checks.append({'name': '数据目录可检查', 'pass': False, 'detail': str(check_dir)})

    checks = [
        {'name': 'CER 夹具提交 200', 'pass': cer_status == 200, 'detail': cer_status},
        {'name': '非零 CER==0.25', 'pass': cer_value == 0.25, 'detail': cer_value},
        {'name': 'server 行提交 200', 'pass': srv_status == 200 and srv_body.get('ok') is True,
         'detail': srv_status},
        {'name': 'report 200 且 count≥2', 'pass': rep_status == 200 and report.get('count', 0) >= 2,
         'detail': report.get('count')},
        {'name': '分组含 app 与 server',
         'pass': {'app', 'server'} <= group_engines, 'detail': sorted(group_engines)},
    ] + disk_checks
    ok = all(c['pass'] for c in checks)
    rec.record('B8', ok, f'CER(今天开会/今天散会)={cer_value} group_engines={sorted(group_engines)} '
                         f'count={report.get("count")}', checks)
    rec.context['b8'] = {'cer': cer_value, 'groups': groups, 'report_files': {
        k: report.get(k) for k in ('csv', 'html', 'groups_csv', 'count')}}
    return ok


async def check_b9(session, base, rec):
    cases = [
        ('POST /api/meeting/summarize 空体 →400', 'POST', '/api/meeting/summarize', {}, 400),
        ('POST /api/translate 非法 target →400', 'POST', '/api/translate',
         {'text': 'x', 'target': 'fr'}, 400),
        ('POST /api/bench/submit 非法 engine →400', 'POST', '/api/bench/submit',
         {'engine': 'phone'}, 400),
        ('GET /api/meetings/999999 →404', 'GET', '/api/meetings/999999', None, 404),
    ]
    checks = []
    for label, method, path, payload, expected in cases:
        if method == 'POST':
            async with session.post(base + path, json=payload) as resp:
                status = resp.status
                try:
                    body = await resp.json(content_type=None)
                except Exception:  # noqa: BLE001
                    body = {}
        else:
            async with session.get(base + path) as resp:
                status = resp.status
                body = await resp.json(content_type=None)
        good = status == expected and isinstance(body, dict) and 'code' in body and 'error' in body
        checks.append({'name': label, 'pass': good,
                       'detail': f'status={status} body={str(body)[:160]}'})
    ok = all(c['pass'] for c in checks)
    rec.record('B9', ok, '400/400/400/404 与统一错误体' if ok else '见 checks', checks)
    return ok


async def check_b10(session, base, device_base, rec):
    # 阶段 A：不依赖当前是否有真机——请求一个不存在的指定设备，必然 delivered=0
    absent_id = f'__b10_absent_{rec.ts}__'
    async with session.post(base + '/api/device/say',
                            json={'text': 'B10 无设备断言', 'deviceId': absent_id}) as resp:
        status = resp.status
        body = await resp.json(content_type=None)
    async with session.get(base + '/api/health') as resp:
        health = await resp.json(content_type=None)
    checks = [
        {'name': 'say HTTP 200', 'pass': status == 200, 'detail': status},
        {'name': '不存在设备 delivered=0', 'pass': body.get('delivered') == 0, 'detail': body},
        {'name': 'health.devices 为列表', 'pass': isinstance(health.get('devices'), list),
         'detail': type(health.get('devices')).__name__},
    ]

    # 若当前整体无设备，再验证广播 delivered=0（课程 B10 原断言）
    if health.get('device_count') == 0:
        async with session.post(base + '/api/device/say', json={'text': 'B10 广播无设备'}) as resp:
            broadcast = await resp.json(content_type=None)
        checks.append({'name': '无任何设备时广播 delivered=0',
                       'pass': broadcast.get('delivered') == 0, 'detail': broadcast})

    # 阶段 B：内置模拟设备走真实 8775 端口验证定向 PCM 投递（明确 SIMULATED）
    sim_id = f'selfcheck-sim-{rec.ts}'
    sim_detail = ''
    sim_ok = False
    sim_ws = None
    try:
        sim_session = ClientSession(timeout=ClientTimeout(total=90))
        sim_ws = await sim_session.ws_connect(http_to_ws(device_base, '/ws'))
        await sim_ws.send_json({'type': 'hello', 'device': 'esp32s3-sim-selfcheck',
                                'deviceId': sim_id, 'version': '1.1', 'sample_rate': 16000})
        ready_msg = await asyncio.wait_for(sim_ws.receive(), timeout=10)
        ready = json.loads(ready_msg.data)
        got = {'start': 0, 'end': 0, 'binary': 0, 'bytes': 0, 'max_frame': 0, 'meta': None}

        async def collect():
            while True:
                msg = await asyncio.wait_for(sim_ws.receive(), timeout=60)
                if msg.type == WSMsgType.TEXT:
                    data = json.loads(msg.data)
                    if data.get('type') == 'tts_start':
                        got['start'] += 1
                        got['meta'] = data
                    elif data.get('type') == 'tts_end':
                        got['end'] += 1
                        await sim_ws.send_json({'type': 'playback_done'})
                        return
                elif msg.type == WSMsgType.BINARY:
                    got['binary'] += 1
                    got['bytes'] += len(msg.data)
                    got['max_frame'] = max(got['max_frame'], len(msg.data))
                elif msg.type in (WSMsgType.CLOSE, WSMsgType.CLOSED, WSMsgType.ERROR):
                    raise RuntimeError('sim device ws closed during delivery')

        collector = asyncio.create_task(collect())
        await asyncio.sleep(0.1)
        async with session.post(base + '/api/device/say',
                                json={'text': 'B10 模拟设备定向播报：服务器合成 PCM，模拟板端收帧。',
                                      'deviceId': sim_id}) as resp:
            say_status = resp.status
            say_body = await resp.json(content_type=None)
        await collector
        sim_ok = (
            ready.get('type') == 'ready' and ready.get('protocol_version') == '1.1'
            and say_status == 200 and say_body.get('delivered') == 1
            and say_body.get('devices') == [sim_id]
            and got['start'] == 1 and got['end'] == 1 and got['binary'] >= 1
            and 0 < got['max_frame'] <= 640
            and say_body['results'][0].get('playback_done') is True)
        sim_detail = (f"SIMULATED 设备 {sim_id}: frames={got['binary']} bytes={got['bytes']} "
                      f"max_frame={got['max_frame']} playback_done="
                      f"{say_body.get('results', [{}])[0].get('playback_done')} "
                      f"downlink={say_body.get('downlink')}")
        checks.append({'name': '模拟设备定向投递成功（非真实 ESP32 验收）',
                       'pass': sim_ok, 'detail': sim_detail})
        rec.context['b10_sim_device'] = {'simulated': True, 'device_id': sim_id,
                                         'say': say_body, 'frames': got}
        await sim_ws.close()
        await sim_session.close()
    except Exception as exc:  # noqa: BLE001
        sim_detail = type(exc).__name__ + ': ' + str(exc)[:200]
        checks.append({'name': '模拟设备定向投递成功（非真实 ESP32 验收）',
                       'pass': False, 'detail': sim_detail})
        try:
            if sim_ws is not None:
                await sim_ws.close()
        except Exception:
            pass

    ok = all(c['pass'] for c in checks)
    rec.record('B10', ok, '无设备 delivered=0；' + sim_detail, checks)
    return ok


def query_db_counts(mode: str, data_dir: Path | None, rec: Recorder):
    db_path = (data_dir / 'lab7.db') if data_dir else (LAB7_DIR / 'runtime' / mode / 'lab7.db')
    if not db_path.is_file():
        rec.emit(f'DB  查询跳过：{db_path} 不存在')
        return
    try:
        uri = f'file:{db_path}?mode=ro'
        with sqlite3.connect(uri, uri=True) as db:
            counts = {}
            for table in ('meetings', 'translations', 'lifelogs', 'bench_runs'):
                try:
                    counts[table] = db.execute(f'SELECT COUNT(*) FROM {table}').fetchone()[0]
                except sqlite3.Error:
                    counts[table] = 'table-missing'
        rec.context['db'] = {'path': str(db_path), 'counts': counts}
        rec.emit(f'DB  查询 {db_path}: {counts}')
    except Exception as exc:  # noqa: BLE001
        rec.emit(f'DB  查询失败: {type(exc).__name__}: {exc}')


# ---------------- 进程编排 ----------------

async def run(args) -> int:
    rec = Recorder(args.mode)
    EVIDENCE_DIR.mkdir(parents=True, exist_ok=True)
    base = f'http://{args.host}:{args.app_port}'
    device_base = f'http://{args.host}:{args.device_port}'
    data_dir = Path(args.data_dir).resolve() if args.data_dir else \
        LAB7_DIR / 'runtime' / args.mode

    proc = None
    server_log = None
    if args.spawn:
        cmd = [sys.executable, '-B', '-u', str(MAIN_PY)]
        if args.mode == 'mock':
            cmd.append('--mock')
        cmd += ['--host', args.host, '--app-port', str(args.app_port),
                '--device-port', str(args.device_port)]
        if args.data_dir:
            cmd += ['--data-dir', args.data_dir]
        log_path = EVIDENCE_DIR / f'selfcheck_{args.mode}_server_{rec.ts}.log'
        server_log = open(log_path, 'wb')
        rec.emit('SPAWN  ' + ' '.join(cmd))
        rec.emit('SPAWN  server log -> ' + str(log_path))
        proc = subprocess.Popen(cmd, cwd=str(LAB7_DIR.parent), stdout=server_log,
                                stderr=subprocess.STDOUT)
        rec.context['spawn'] = {'pid': proc.pid, 'cmd': cmd, 'server_log': str(log_path)}
    else:
        rec.emit(f'NO-SPAWN 对接已启动服务 {base}（设备口 {args.device_port}）')

    exit_code = 1
    try:
        health = await wait_health(base, 240 if args.mode == 'real' else 60, rec, proc)
        rec.context['health'] = health
        rec.emit(f'HEALTH mode={health.get("mode")} engines={health.get("engines")} '
                 f'device_enabled={health.get("device_enabled")} '
                 f'device_count={health.get("device_count")}')

        timeout = ClientTimeout(total=180)
        async with ClientSession(timeout=timeout) as session:
            results = []
            results.append(await check_b1(session, base, args.mode, health, rec))
            results.append(await check_b2(session, base, rec))
            results.append(await check_b3(base, rec))
            results.append(await check_b4(session, base, rec))
            results.append(await check_b5(session, base, rec))
            results.append(await check_b6(session, base, rec))
            results.append(await check_b7(session, base, rec))
            results.append(await check_b8(session, base, args.mode, data_dir, rec))
            results.append(await check_b9(session, base, rec))
            results.append(await check_b10(session, base, device_base, rec))
        passed = sum(1 for r in rec.results if r['pass'])
        rec.emit('')
        rec.emit(f'B1-B10 SUMMARY  {passed}/10 PASS  (mode={args.mode})')
        if passed == 10:
            rec.emit('ALL B1-B10 PASS')
            exit_code = 0
        else:
            failed = [r['id'] for r in rec.results if not r['pass']]
            rec.emit('FAILED ITEMS: ' + ', '.join(failed))
            exit_code = 1
        query_db_counts(args.mode, data_dir, rec)
    except Exception as exc:  # noqa: BLE001
        rec.emit('SELFCHECK ERROR: ' + type(exc).__name__ + ': ' + str(exc))
        if proc is not None and server_log is not None:
            server_log.flush()
            try:
                tail = Path(server_log.name).read_text(errors='ignore')[-2000:]
                rec.emit('--- server log tail ---\n' + tail)
            except Exception:
                pass
        exit_code = 2
    finally:
        if proc is not None:
            rec.emit(f'STOP 仅终止本自检启动的子进程 pid={proc.pid}')
            proc.terminate()
            try:
                proc.wait(timeout=8)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=5)
            rec.emit(f'STOP 子进程已退出 code={proc.returncode}')
        if server_log is not None:
            server_log.close()
        json_path, log_path, latest_json, latest_log = rec.write_files()
        print(f'\n证据: {json_path}\n      {log_path}\n      {latest_json}\n      {latest_log}',
              flush=True)
    return exit_code


def main():
    p = argparse.ArgumentParser(description='Lab7 B3 B1–B10 对实际服务自检')
    p.add_argument('--mode', choices=('mock', 'real'), default='mock')
    p.add_argument('--base-url', default=None, help='兼容参数：覆盖 host/app-port')
    p.add_argument('--host', default='127.0.0.1')
    p.add_argument('--app-port', type=int, default=8776)
    p.add_argument('--device-port', type=int, default=8775)
    p.add_argument('--data-dir', default=None, help='默认 lab7_basic/runtime/<mode>')
    p.add_argument('--no-spawn', action='store_true', help='不自行启动 main.py，对接已有服务')
    args = p.parse_args()
    args.spawn = not args.no_spawn
    if args.base_url:
        # 仅解析 http://host:port 形式
        tail = args.base_url.split('://', 1)[-1]
        host_port = tail.split('/', 1)[0]
        if ':' in host_port:
            args.host, port_s = host_port.rsplit(':', 1)
            args.app_port = int(port_s)
        else:
            args.host = host_port
    try:
        return asyncio.run(run(args))
    except KeyboardInterrupt:
        return 130


if __name__ == '__main__':
    sys.exit(main())
