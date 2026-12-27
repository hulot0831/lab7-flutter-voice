"""Mac-only preflight for Lab7. Run with lab6/.venv/bin/python -B lab7_basic/run.py."""
import asyncio
import csv
import html
import json
import math
import platform
import re
import statistics
import subprocess
import sys
import traceback
from datetime import datetime
from pathlib import Path
from time import perf_counter
from aiohttp.test_utils import TestServer, TestClient
from voice import ROOT, elapsed, speech_app, wav_bytes

SAMPLES = [
    '今天开会决定由小王周五前提交实验报告。',
    '请问去图书馆的路怎么走？',
    '今天晚上在公园跑步三十分钟，心情很好。',
]
NOTE = ('Mac 本机服务端预实验 · 自拟合成语料 · 未测手机端或 Flutter。'
        'Tingting 整句合成后分块，首包为服务端首次产出 PCM。'
        'Sherpa 流式识别按 20 ms 回放，首字为客户端首条非空文本。'
        '总耗时含本地往返，RTF 含回放，流量仅计 PCM。CER 去标点与空白，按字计算。')


def dump(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2))


def tokenize(text, lang=None):
    """统一规范化 + 分词：中文按字（CJK 单字；连续字母数字算一个词），英文按词。

    标点、空白在两种语言下均丢弃；lang 可显式传 'zh'/'en'，缺省按是否含
    CJK 字符自动判定。
    """
    s = str(text).lower()
    if lang is None:
        lang = 'zh' if re.search(r'[一-鿿]', s) else 'en'
    if lang == 'zh':
        return re.findall(r'[一-鿿]|[a-z0-9]+', s)
    return re.findall(r'[a-z0-9]+', s)


def cer(ref, hyp, lang=None):
    """字/词错误率 = 编辑距离 / 参考长度，结果保留 5 位小数。"""
    a = tokenize(ref, lang)
    b = tokenize(hyp, lang)
    if not a:
        return 0.0
    prev = list(range(len(b)+1))
    for i, x in enumerate(a, 1):
        cur = [i]
        for j, y in enumerate(b, 1):
            cur.append(min(cur[-1]+1, prev[j]+1, prev[j-1]+(x != y)))
        prev = cur
    return round(prev[-1]/len(a), 5)


def compute_rtf(total_ms, audio_ms):
    """RTF = 处理总耗时 / 音频时长；audio_ms 必须为正。"""
    audio = float(audio_ms)
    if not math.isfinite(audio) or audio <= 0:
        raise ValueError('audio_ms must be a positive finite number')
    return round(float(total_ms)/audio, 5)


async def benchmark(client, folder, i, ref):
    start = perf_counter()
    async with client.post('/api/tts', json={'text': ref}) as r:
        r.raise_for_status()
        pcm = await r.read()
        total = elapsed(start)
        headers = {k: float(r.headers[k]) for k in
                   ('X-TTS-First-Ms', 'X-TTS-Ms', 'X-Audio-Ms', 'X-RTF')}
    assert pcm and len(pcm) % 2 == 0 and headers['X-Audio-Ms'] == len(pcm)/32
    wav = wav_bytes(pcm)
    (folder / f'{i}.wav').write_bytes(wav)
    async with client.post('/api/asr?format=wav', data=wav) as r:
        r.raise_for_status()
        batch = await r.json()
    assert batch['text'] and batch['bytes'] == len(pcm) and batch['audio_ms'] == len(pcm)/32
    assert batch['ms'] > 0 and batch['rtf'] > 0
    padded = pcm + bytes(-len(pcm) % 640)
    events = []
    async with client.ws_connect('/ws/asr') as ws:
        await ws.send_json(dict(type='start', sample_rate=16000))
        ready = await ws.receive_json(timeout=5)
        assert ready['type'] == 'ready'
        events.append(ready)
        t = perf_counter()

        async def send():
            for offset in range(0, len(padded), 640):
                await asyncio.sleep(max(0, t+(offset+640)/32000-perf_counter()))
                await ws.send_bytes(padded[offset:offset+640])
            await ws.send_json(dict(type='stop'))

        async def receive():
            while True:
                event = await ws.receive_json(timeout=20)
                event['received_ms'] = elapsed(t)
                events.append(event)
                if event['type'] == 'final':
                    return

        await asyncio.gather(send(), receive())
    dump(folder / f'{i}.json', dict(ref=ref, tts=headers, batch=batch, stream=events))
    assert any(e['type'] in ('partial','segment') and e['text'] for e in events)
    text = events[-1]['text']
    assert text
    first = next(e['received_ms'] for e in events if e.get('text'))
    meta = dict(item_id=i, platform='macos', device=json.loads((folder/"environment.json").read_text())["machine"], engine='server', ref_text=ref)

    def row(kind, model, value, size, first_ms, total_ms, error=''):
        return dict(meta, kind=kind, model=model, text=value, first_ms=first_ms, total_ms=total_ms,
                    audio_ms=size/32, bytes=size, rtf=round(total_ms*32/size, 5), cer=error)

    return [row('tts', 'say Tingting', ref, len(pcm), headers['X-TTS-First-Ms'], total),
            row('asr', 'Sherpa', text, len(padded), first, events[-1]['received_ms'], cer(ref,text))]


GROUP_METRICS = ('first_ms', 'total_ms', 'audio_ms', 'rtf', 'cer', 'bytes')
GROUP_METRIC_LABELS = {
    'first_ms': '首字/首包延迟 ms', 'total_ms': '总耗时 ms', 'audio_ms': '音频时长 ms',
    'rtf': 'RTF', 'cer': 'CER', 'bytes': '流量 bytes',
}
EXPECTED_GROUPS = (('app', 'asr'), ('app', 'tts'), ('server', 'asr'), ('server', 'tts'))
GROUP_FIELDS = ['engine', 'kind', 'n'] + [
    f'{m}_{stat}' for m in GROUP_METRICS for stat in ('mean', 'median')]


def _numbers(rows, key):
    values = []
    for r in rows:
        try:
            v = float(r.get(key, ''))
        except (TypeError, ValueError):
            continue
        if math.isfinite(v):
            values.append(v)
    return values


def group_stats(rows):
    """仅依据真实上报行按 (engine, kind) 分组聚合；不补任何模拟值。"""
    buckets = {}
    for r in rows:
        key = (str(r.get('engine', '') or ''), str(r.get('kind', '') or ''))
        buckets.setdefault(key, []).append(r)
    groups = []
    for engine, kind in sorted(buckets):
        entry = {'engine': engine, 'kind': kind, 'n': len(buckets[(engine, kind)])}
        for metric in GROUP_METRICS:
            values = _numbers(buckets[(engine, kind)], metric)
            entry[f'{metric}_mean'] = round(statistics.fmean(values), 5) if values else ''
            entry[f'{metric}_median'] = round(statistics.median(values), 5) if values else ''
        groups.append(entry)
    present = {(g['engine'], g['kind']) for g in groups}
    missing = [{'engine': e, 'kind': k} for e, k in EXPECTED_GROUPS if (e, k) not in present]
    return groups, missing


def write_groups_csv(folder, groups):
    path = folder / 'server_groups.csv'
    with path.open('w', encoding='utf-8-sig', newline='') as f:
        writer = csv.DictWriter(f, fieldnames=GROUP_FIELDS)
        writer.writeheader()
        for g in groups:
            writer.writerow({k: g.get(k, '') for k in GROUP_FIELDS})
    return path


def _fmt(v, pct=False):
    if v == '' or v is None:
        return '—'
    return f'{float(v):.2%}' if pct else f'{float(v):.3f}'


def bar_chart_svg(title, groups, field, pct=False, width=560, bar_h=30, gap=14):
    """纯 SVG 柱状图：柱子只来自 groups 真实聚合值；无值时显式标注缺失。"""
    pairs = [(f"{g['engine']}/{g['kind']}", g[field]) for g in groups if g.get(field) != '']
    head = f'<h3>{html.escape(title)}（均值）</h3>'
    if not pairs:
        return head + '<p class="missing">该指标暂无真实数据，未绘制柱形。</p>'
    vmax = max(v for _, v in pairs) or 1.0
    label_w, value_w, chart_w = 120, 96, width - 240
    height = len(pairs) * (bar_h + gap) + 10
    parts = [head, f"<svg width='{width}' height='{height}' role='img' aria-label='{html.escape(title)}柱状图'>"]
    for i, (label, value) in enumerate(pairs):
        y = i * (bar_h + gap) + 4
        w = max(2, int(chart_w * float(value) / vmax))
        color = '#2e7d32' if label.startswith('app/') else '#1565c0'
        shown = f'{float(value):.2%}' if pct else (
            f'{float(value):.1f}' if field.endswith('_ms') or field == 'bytes_mean' else f'{float(value):.3f}')
        parts.append(f"<text x='0' y='{y + bar_h * 0.68:.0f}' font-size='13' fill='#153349'>{html.escape(label)}</text>")
        parts.append(f"<rect class='bar' x='{label_w}' y='{y}' width='{w}' height='{bar_h}' rx='4' fill='{color}'></rect>")
        parts.append(f"<text x='{label_w + w + 6}' y='{y + bar_h * 0.68:.0f}' font-size='13' fill='#153349'>{shown}</text>")
    parts.append('</svg>')
    return ''.join(parts)


def report(folder, rows, title_note=''):
    # 1) 逐行明细 CSV：字段顺序与首行 payload 一致（B1 基线 14 列逐格对齐）。
    #    C2-B 允许 first_ms/audio_ms/rtf 为 None（批量 WAV 无首字、端侧 TTS 无音频时长），
    #    csv 模块把 None 写成空单元格，即“缺失”，不以 0 代替。
    with (folder/'server.csv').open('w', encoding='utf-8-sig', newline='') as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)

    # 2) 双端分组聚合 CSV（均值/中位数），数据全部来自 bench_runs payload。
    groups, missing = group_stats(rows)
    groups_path = write_groups_csv(folder, groups)

    # 3) 逐行明细表（保留每行恰好一个 <meter>，供 B1/B8 回归断言）。
    #    None 指标统一渲染为 “—”，不得用总耗时冒充批量接口观测不到的首字延迟。
    table = '<tr><th>项目<th>参考文本<th>输出<th>首字/首包 ms<th>总耗时 ms<th>RTF<th>CER'
    for r in rows:
        err = '' if r.get('cer') in ('', None) else f"{float(r['cer']):.1%}"
        rtf_value = r.get('rtf')
        meter_value = float(rtf_value) if rtf_value not in ('', None) else 0.0
        table += (f"<tr><td>{html.escape(str(r.get('kind','')))} {html.escape(str(r.get('item_id','')))}"
                  f"<td>{html.escape(str(r.get('ref_text','')))}"
                  f"<td>{html.escape(str(r.get('text','')))}"
                  f"<td>{_fmt(r.get('first_ms'))}<td>{_fmt(r.get('total_ms'))}"
                  f" <meter max='2' value='{meter_value}'></meter><td>{_fmt(rtf_value)}<td>{err}")

    # 4) 双端分组汇总表。
    ghead = ('<tr><th>端 engine<th>类型 kind<th>样本 n'
             '<th>首延迟均值<th>首延迟中位数<th>总耗时均值<th>总耗时中位数'
             '<th>音频均值<th>音频中位数<th>RTF 均值<th>RTF 中位数'
             '<th>CER 均值<th>CER 中位数<th>流量均值<th>流量中位数')
    grow = ''
    for g in groups:
        grow += (
            f"<tr><td>{html.escape(g['engine'])}<td>{html.escape(g['kind'])}<td>{g['n']}"
            f"<td>{_fmt(g['first_ms_mean'])}<td>{_fmt(g['first_ms_median'])}"
            f"<td>{_fmt(g['total_ms_mean'])}<td>{_fmt(g['total_ms_median'])}"
            f"<td>{_fmt(g['audio_ms_mean'])}<td>{_fmt(g['audio_ms_median'])}"
            f"<td>{_fmt(g['rtf_mean'])}<td>{_fmt(g['rtf_median'])}"
            f"<td>{_fmt(g['cer_mean'], pct=True)}<td>{_fmt(g['cer_median'], pct=True)}"
            f"<td>{_fmt(g['bytes_mean'])}<td>{_fmt(g['bytes_median'])}")
    group_table = f'<table class="groups">{ghead}{grow}</table>' if grow else '<p class="missing">bench_runs 中暂无任何上报行。</p>'

    missing_html = ''.join(
        f"<p class='missing'>缺少 {html.escape(m['engine'])} / {html.escape(m['kind'])} "
        "分组：尚未收到该端该类型的真实上报，报告不以模拟数据填充。</p>"
        for m in missing)

    charts = (
        bar_chart_svg('总耗时', groups, 'total_ms_mean')
        + bar_chart_svg('首字/首包延迟', groups, 'first_ms_mean')
        + bar_chart_svg('RTF', groups, 'rtf_mean')
        + bar_chart_svg('CER（ASR）', groups, 'cer_mean', pct=True)
        + bar_chart_svg('流量 bytes', groups, 'bytes_mean')
    )

    generated = datetime.now().strftime('%Y-%m-%d %H:%M:%S')
    (folder/'server.html').write_text(
        '<meta charset="utf-8"><title>Lab7 · 双端语音指标报告</title><style>'
        'body{font:16px system-ui;margin:4%;color:#153349}'
        'td,th{padding:8px 12px;border-bottom:1px solid #ccd;text-align:left}'
        'table{border-collapse:collapse;margin:12px 0 28px}'
        '.groups td,.groups th{font-size:13px;padding:6px 8px}'
        '.missing{color:#9a5b00;background:#fff6e0;border-left:4px solid #e0a800;padding:8px 12px}'
        '.charts{display:flex;flex-wrap:wrap;gap:24px}.chart-card{border:1px solid #d8e0e8;border-radius:10px;padding:12px 16px}'
        '</style>'
        f'<h1>Lab7 双端语音指标报告 · {len(rows)} 条真实上报</h1>'
        + (f'<p class="missing">筛选视图：{html.escape(title_note)}；分组均值仅基于本次筛选行，'
           '不同测试模式（批量 WAV / WS 节奏 / 朗读 / TTS）的计时口径不得混合比较。</p>'
           if title_note else '')
        + f'<p>生成时间：{generated} · 数据来源：lab7.db 的 bench_runs 表（payload_json 原样回放）。'
        '逐行 CSV 与本 HTML 由同一份记录生成；app 端侧 bytes=0 为课件口径，不代表缺失；'
        '显示 “—” 的指标表示该接口/引擎客观未观测到，未以 0 或模拟值填充。</p>'
        '<p>计时口径随测试模式变化。请按批次核对平台、模型和语料，分开比较定速回放、批量识别与现场朗读。</p>'
        f'<h2>双端分组汇总（均值 / 中位数）</h2>{missing_html}{group_table}'
        f'<h2>柱状图（各组均值，仅真实数据）</h2><div class="charts">{charts}</div>'
        f'<h2>逐行明细</h2><table>{table}</table>',
        encoding='utf-8')
    return {'csv': folder/'server.csv', 'html': folder/'server.html',
            'groups_csv': groups_path, 'groups': groups, 'missing': missing}


async def run(folder, smoke):
    rows, summary = [], []
    try:
        async with TestClient(TestServer(await speech_app(), host='127.0.0.1')) as client:
            for i, ref in enumerate(SAMPLES[:1] if smoke else SAMPLES, 1):
                try:
                    rows.extend(await benchmark(client, folder, i, ref))
                    report(folder, rows)
                    summary.append(f'语音 {i} OK')
                except Exception:
                    (folder/f'voice-{i}.err').write_text(traceback.format_exc())
                    summary.append(f'语音 {i} FAIL')
    except Exception:
        (folder/'voice.err').write_text(traceback.format_exc())
        summary.append('语音初始化 FAIL')
    if not smoke or "--text" in sys.argv:
        try:
            from tasks import run_tasks
            summary.extend(await run_tasks(folder))
        except Exception:
            (folder/'tasks.err').write_text(traceback.format_exc())
            summary.append('文本模型 FAIL')
    status = ' | '.join(summary)
    (folder/'status.txt').write_text(status+'\n'+NOTE+'\n')
    print(status, folder, sep='\n')
    return int('FAIL' in status)


if __name__ == '__main__':
    smoke = '--smoke' in sys.argv
    folder = ROOT/'lab7_basic'/'runs'/datetime.now().strftime('%Y%m%d-%H%M%S-%f')
    folder.mkdir(parents=True)
    dump(folder/'environment.json', dict(os=platform.mac_ver()[0], arch=platform.machine(),
         machine=subprocess.run(['sysctl','-n','hw.model'], capture_output=True,text=True).stdout.strip() or platform.machine(),
         mode='smoke' if smoke else 'server-only', notes=NOTE))
    sys.exit(asyncio.run(run(folder, smoke)))
