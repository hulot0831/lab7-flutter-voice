# -*- coding: utf-8 -*-
"""B2 自动化测试：模型容错 / 自建语料 / 双端 submit / CER·RTF / 双端报告。

隔离原则：
- 全部 HTTP 用例跑在临时目录 + 临时 SQLite 库（tempfile.TemporaryDirectory），
  不写 lab7_basic/lab7.db，也不碰 runs/ 历史实测数据；
- 模型与语音引擎全部 mock（api.speech_app / api.generate），不加载真实模型；
- 语料 WAV 读取 lab7_basic/corpus/wav（B2 新建的固定自建资产，只读）。

运行：
  cd ~/lab7-flutter-voice
  lab6/.venv/bin/python -B -u lab7_basic/test_b2_records.py
"""
import asyncio
import csv
import io
import json
import sqlite3
import sys
import tempfile
import traceback
import urllib.parse
import wave
from pathlib import Path

from aiohttp import web
from aiohttp.test_utils import TestClient, TestServer

import api
import corpus as corpus_mod
from run import cer, compute_rtf, group_stats, tokenize
from tasks import extract_json_object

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


async def fake_speech_app():
    return web.Application()


class ScriptedGenerate:
    """按调用次序返回脚本结果；元素为 Exception 时抛出，为 dict 时返回。"""

    def __init__(self):
        self.calls = []
        self.script = None

    def reset(self, script):
        self.calls = []
        self.script = script

    async def __call__(self, session, name, prompt, text, folder):
        index = len(self.calls)
        self.calls.append({'name': name, 'prompt': prompt, 'text': text})
        if isinstance(self.script, list):
            item = self.script[min(index, len(self.script) - 1)]
        else:
            item = self.script
        if isinstance(item, BaseException):
            raise item
        if callable(item):
            item = item(name, text)
        if isinstance(item, BaseException):
            raise item
        return item


scripted = ScriptedGenerate()
api.speech_app = fake_speech_app
api.generate = scripted


# ------------------------------------------------------------ 1. 纯函数

def test_pure_functions():
    section('B2-1 JSON 提取 / CER / RTF / 分组统计纯函数')

    obj = extract_json_object('{"a": 1, "b": "中文"}')
    check('extract 裸 JSON', obj == {'a': 1, 'b': '中文'}, str(obj))

    fenced = extract_json_object('好的，结果如下：\n```json\n{"summary": "会议", "actions": []}\n```\n以上。')
    check('extract ```json 围栏（含解释文字）',
          fenced == {'summary': '会议', 'actions': []}, str(fenced)[:160])

    fence_no_lang = extract_json_object('```\n{"x": [1, 2]}\n```')
    check('extract 无语言标记围栏', fence_no_lang == {'x': [1, 2]}, str(fence_no_lang))

    braces = extract_json_object('prefix {"k": {"n": 2}, "s": "a}b"} suffix')
    check('extract 花括号平衡截取（字符串内含 }）',
          braces == {'k': {'n': 2}, 's': 'a}b'}, str(braces))

    for bad in ('', 'not json at all', '{"a": '):
        try:
            extract_json_object(bad)
            check('extract 非法输出抛 ValueError: ' + bad[:12], False, '未抛异常')
        except ValueError:
            check('extract 非法输出抛 ValueError: ' + bad[:12], True)

    check("CER 中文替换字 今天开会/今天散会 = 0.25",
          cer('今天开会', '今天散会') == 0.25, str(cer('今天开会', '今天散会')))
    check('CER 中文标点/空白规范化后全对 = 0.0',
          cer('你好，世界！', '你好 世界') == 0.0, str(cer('你好，世界！', '你好 世界')))
    en_cer = cer('the quick brown fox', 'the quick red fox', lang='en')
    check('CER 英文按词替换 = 0.25', en_cer == 0.25, str(en_cer))
    en_auto = cer('The Quick Brown Fox.', 'the quick brown fox')
    check('CER 英文自动语种+大小写标点规范化 = 0.0', en_auto == 0.0, str(en_auto))
    check('CER 中文整句错误可非零（去标点）',
          cer('我们明天上午开会', '我们明天下午散会') > 0,
          str(cer('我们明天上午开会', '我们明天下午散会')))

    check('tokenize 中文按字且丢弃标点',
          tokenize('Hi，你好！') == ['hi', '你', '好'], str(tokenize('Hi，你好！')))
    check('compute_rtf(2000,1000) = 2.0', compute_rtf(2000, 1000) == 2.0)
    try:
        compute_rtf(100, 0)
        check('compute_rtf audio=0 抛 ValueError', False)
    except ValueError:
        check('compute_rtf audio=0 抛 ValueError', True)

    rows = [
        {'engine': 'app', 'kind': 'asr', 'first_ms': 100, 'total_ms': 2000,
         'audio_ms': 1000, 'rtf': 2.0, 'cer': 0.25, 'bytes': 0},
        {'engine': 'app', 'kind': 'asr', 'first_ms': 200, 'total_ms': 4000,
         'audio_ms': 1000, 'rtf': 4.0, 'cer': 0.0, 'bytes': 0},
        {'engine': 'server', 'kind': 'tts', 'first_ms': 50, 'total_ms': 500,
         'audio_ms': 1000, 'rtf': 0.5, 'cer': '', 'bytes': 32000},
    ]
    groups, missing = group_stats(rows)
    gasr = next(g for g in groups if g['engine'] == 'app' and g['kind'] == 'asr')
    gtts = next(g for g in groups if g['engine'] == 'server' and g['kind'] == 'tts')
    check('group_stats app/asr n=2 且 total 均值/中位数=3000/3000',
          gasr['n'] == 2 and gasr['total_ms_mean'] == 3000.0
          and gasr['total_ms_median'] == 3000.0, str(gasr))
    check('group_stats app/asr rtf 均值=3.0、cer 均值=0.125、bytes 均值=0',
          gasr['rtf_mean'] == 3.0 and gasr['cer_mean'] == 0.125
          and gasr['bytes_mean'] == 0.0, str(gasr))
    check('group_stats server/tts cer 聚合为空串（不适用）',
          gtts['cer_mean'] == '' and gtts['cer_median'] == '', str(gtts))
    miss_keys = {(m['engine'], m['kind']) for m in missing}
    check('group_stats missing 含 app/tts 与 server/asr',
          ('app', 'tts') in miss_keys and ('server', 'asr') in miss_keys, str(miss_keys))


# ------------------------------------------------------------ 2. 容错 HTTP

async def test_tolerance(client):
    section('B2-2 三类业务模型容错：重试一次 / 降级 / 同语言')

    # meeting：首次异常 → 第二次成功（恰好重试 1 次）
    scripted.reset([RuntimeError('bad json'),
                    {'summary': '重试后的会议小结', 'decisions': ['d1'],
                     'actions': [{'task': '写报告', 'owner': '小王', 'due': '周五'}],
                     'keywords': ['双端', '指标']}])
    r = await client.post('/api/meeting/summarize', json={'transcript': '我们开了一个短会讨论进度'})
    b = await r.json()
    check('meeting 首次失败重试后 200 且 degraded=False',
          r.status == 200 and b.get('degraded') is False
          and b.get('summary') == '重试后的会议小结', str(b)[:220])
    check('meeting 恰好调用模型 2 次且第二次提示收紧 JSON',
          len(scripted.calls) == 2 and 'JSON' in scripted.calls[1]['prompt'],
          f"calls={len(scripted.calls)}")
    mid = b.get('id')
    r = await client.get(f'/api/meetings/{mid}')
    got = await r.json()
    check('meeting 降级外结果已落库并可 GET 详情',
          r.status == 200 and got.get('summary') == '重试后的会议小结'
          and got.get('keywords') == ['双端', '指标'], str(got)[:220])

    # meeting：两次都失败 → 降级
    scripted.reset(RuntimeError('model down'))
    r = await client.post('/api/meeting/summarize',
                          json={'transcript': '本次会议讨论了预算和进度安排。'})
    b = await r.json()
    check('meeting 持续失败 → 200 degraded=True 且数组为空',
          r.status == 200 and b.get('degraded') is True
          and isinstance(b.get('summary'), str) and bool(b['summary'])
          and b.get('decisions') == [] and b.get('actions') == []
          and b.get('keywords') == [] and isinstance(b.get('id'), int), str(b)[:260])
    check('meeting 降级前共尝试 2 次', len(scripted.calls) == 2, str(len(scripted.calls)))
    r = await client.get(f"/api/meetings/{b['id']}")
    check('meeting 降级记录同样落库可查', r.status == 200, str(r.status))

    # lifelog：持续失败 → 降级分类「其他」
    scripted.reset(RuntimeError('boom'))
    r = await client.post('/api/lifelog/parse', json={'text': '今天晚上去操场跑步五公里'})
    b = await r.json()
    check('lifelog 持续失败 → degraded=True、category=其他、tags/actions 为数组',
          r.status == 200 and b.get('degraded') is True and b.get('category') == '其他'
          and b.get('tags') == [] and b.get('actions') == [] and bool(b.get('title')),
          str(b)[:260])

    # lifelog：枚举外分类归一、非字符串数组成员字符串化
    scripted.reset({'title': '一条记录', 'category': '火星分类',
                    'tags': ['运动', 42, '   '], 'mood': '平静', 'actions': ['拉伸']})
    r = await client.post('/api/lifelog/parse', json={'text': '下午做了拉伸'})
    b = await r.json()
    check('lifelog 枚举外 category 归一为其他、tags 清洗为字符串数组',
          r.status == 200 and b.get('degraded') is False and b.get('category') == '其他'
          and b.get('tags') == ['运动', '42'] and b.get('actions') == ['拉伸'], str(b)[:260])

    # translate：同语言 zh→zh 短路，不调用模型
    scripted.reset(RuntimeError('same-language path must not call model'))
    r = await client.post('/api/translate', json={'text': '我们测试同语言直通处理', 'target': 'zh'})
    b = await r.json()
    check('translate zh→zh 同语言短路 same_language=True 且不调模型',
          r.status == 200 and b.get('same_language') is True
          and b.get('degraded') is False and b.get('translation') == '我们测试同语言直通处理'
          and b.get('source') == 'zh' and b.get('target') == 'zh'
          and len(scripted.calls) == 0, str(b)[:260] + f' calls={len(scripted.calls)}')

    # translate：en→en 同语言
    r = await client.post('/api/translate',
                          json={'text': 'this is an english sentence', 'target': 'en'})
    b = await r.json()
    check('translate en→en 同语言短路',
          r.status == 200 and b.get('same_language') is True
          and b.get('translation') == 'this is an english sentence'
          and len(scripted.calls) == 0, str(b)[:220])

    # translate：zh→en 正常调用，same_language=False
    scripted.reset({'source': 'zh', 'target': 'en', 'translation': 'hello world'})
    r = await client.post('/api/translate', json={'text': '你好世界', 'target': 'en'})
    b = await r.json()
    check('translate zh→en 正常 same_language=False',
          r.status == 200 and b.get('same_language') is False
          and b.get('translation') == 'hello world' and b.get('degraded') is False,
          str(b)[:220])

    # translate：跨语言但模型持续失败 → 降级回声 + degraded
    scripted.reset(RuntimeError('llm down'))
    r = await client.post('/api/translate', json={'text': '翻译服务暂时不可用', 'target': 'en'})
    b = await r.json()
    check('translate zh→en 失败降级：回声原文、degraded=True、same_language=False',
          r.status == 200 and b.get('degraded') is True
          and b.get('same_language') is False and b.get('translation') == '翻译服务暂时不可用'
          and b.get('source') == 'zh' and b.get('target') == 'en', str(b)[:260])

    # translate：非法 target 仍为 400
    r = await client.post('/api/translate', json={'text': 'x', 'target': 'jp'})
    check('translate target=jp → 400', r.status == 400, str(r.status))


# ------------------------------------------------------------ 3. 语料

async def test_corpus(client):
    section('B2-3 GET /api/bench/corpus 自建 8 条语料与 WAV')
    r = await client.get('/api/bench/corpus')
    b = await r.json()
    ids = [it.get('item_id') for it in b.get('items', [])]
    check('corpus 200 且 count=8、id 固定为 zh_01..zh_08',
          r.status == 200 and b.get('count') == 8
          and ids == [f'zh_{i:02d}' for i in range(1, 9)], str(ids))
    check('来源声明为自建且明确非教师原始语料',
          '自建' in b.get('source', '') and b.get('self_built') is True
          and b.get('teacher_corpus') is False
          and '教师原始语料' not in b.get('source', '')
          and '并非教师' in b.get('source', ''), b.get('source', '')[:200])
    check('清单声明 16kHz/16bit/单声道',
          b.get('sample_rate') == 16000 and b.get('sample_width') == 2
          and b.get('channels') == 1, str({k: b.get(k) for k in ('sample_rate', 'sample_width', 'channels')}))

    for item in b['items']:
        ok_meta = (item.get('available') is True and item.get('ref_text')
                    and item.get('sample_rate') == 16000
                    and item.get('sample_width') == 2 and item.get('channels') == 1
                    and item.get('frames', 0) > 0 and item.get('bytes', 0) > 44)
        check(f"语料 {item['item_id']} 元数据真实完整", ok_meta, str(item)[:200])
        wr = await client.get(item['wav_url'])
        body = await wr.read()
        params_ok = False
        try:
            with wave.open(io.BytesIO(body), 'rb') as wf:
                params_ok = (wf.getnchannels(), wf.getsampwidth(),
                             wf.getframerate(), wf.getnframes()) == (1, 2, 16000, item['frames'])
        except wave.Error:
            params_ok = False
        check(f"语料 {item['item_id']} WAV 200 audio/wav 且头为 1/2/16000",
              wr.status == 200 and wr.headers.get('Content-Type', '').startswith('audio/wav')
              and body[:4] == b'RIFF' and len(body) == item['bytes'] and params_ok,
              f"status={wr.status} ct={wr.headers.get('Content-Type')} len={len(body)}")

    r = await client.get('/api/bench/corpus/zh_99/audio')
    check('未知语料 id → 404', r.status == 404, str(r.status))


# ------------------------------------------------------------ 4. submit 双端

async def post_json(client, payload):
    r = await client.post('/api/bench/submit', json=payload)
    return r, await r.json()


async def test_submit_dual_end(client, db_path):
    section('B2-4 POST /api/bench/submit app/server 双端与字段兼容')

    app_asr = {
        'engine': 'app', 'kind': 'asr', 'item_id': 'zh_01',
        'platform': 'android', 'device': 'Honor30', 'notes': '荣耀30 现场朗读',
        'ref_text': '今天开会', 'text': '今天散会',
        'bytes': 0, 'audio_ms': 1000.0, 'first_ms': 120.0, 'total_ms': 2000.0,
    }
    r, b = await post_json(client, app_asr)
    check('app ASR bytes=0 字符串 item_id 提交 200，cer=0.25 rtf=2.0',
          r.status == 200 and b.get('ok') is True and isinstance(b.get('id'), int)
          and b.get('engine') == 'app' and b.get('bytes') == 0
          and b.get('item_id') == 'zh_01' and b.get('cer') == 0.25
          and b.get('rtf') == 2.0 and b.get('notes') == '荣耀30 现场朗读', str(b)[:280])

    app_tts = {
        'engine': 'app', 'kind': 'tts', 'item_id': 'zh_02',
        'platform': 'android', 'device': 'Honor30',
        'ref_text': '你好世界', 'text': '你好世界',
        'bytes': 0, 'audio_ms': 800.0, 'first_ms': 90.0, 'total_ms': 700.0,
    }
    r, b = await post_json(client, app_tts)
    check('app TTS bytes=0 提交 200 且 cer 为空串',
          r.status == 200 and b.get('cer') == '' and b.get('rtf') == 0.875
          and b.get('bytes') == 0, str(b)[:240])

    server_asr = {
        'engine': 'server', 'kind': 'asr', 'item_id': 1,
        'platform': 'macos', 'device': 'Mac15,12', 'model': 'Sherpa',
        'ref_text': '测试', 'text': '测试',
        'bytes': 32000, 'audio_ms': 1000.0, 'first_ms': 100.0, 'total_ms': 1500.0,
    }
    r, b = await post_json(client, server_asr)
    check('server ASR 整型 item_id/bytes>0 提交 200，cer=0.0 rtf=1.5',
          r.status == 200 and b.get('item_id') == '1' and b.get('bytes') == 32000
          and b.get('cer') == 0.0 and b.get('rtf') == 1.5, str(b)[:240])

    bad_cases = [
        ('engine=web', dict(app_asr, engine='web')),
        ('bytes=-1', dict(app_asr, bytes=-1)),
        ('缺 ref_text', {k: v for k, v in app_asr.items() if k != 'ref_text'}),
        ('bool item_id', dict(app_asr, item_id=True)),
        ('first>total', dict(app_asr, first_ms=3000.0, total_ms=2000.0)),
        ('kind=va', dict(app_asr, kind='va')),
    ]
    for label, payload in bad_cases:
        r, _ = await post_json(client, payload)
        check(f'非法提交被拒 400：{label}', r.status == 400, f'status={r.status}')

    con = sqlite3.connect(db_path)
    try:
        total = con.execute('SELECT COUNT(*) FROM bench_runs').fetchone()[0]
        app_n, app_bytes, note, typeof = con.execute(
            "SELECT COUNT(*), bytes, notes, typeof(item_id) FROM bench_runs "
            "WHERE engine='app' AND kind='asr' AND item_id='zh_01'").fetchone()
        invalid_app = con.execute(
            "SELECT COUNT(*) FROM bench_runs WHERE engine NOT IN ('app','server') "
            "OR bytes < 0 OR kind NOT IN ('asr','tts')").fetchone()[0]
    finally:
        con.close()
    check('临时库 bench_runs 恰 3 行（6 个非法请求均未落库）', total == 3, f'total={total}')
    check('app ASR 行 bytes=0、notes 独立落列、item_id 为 TEXT',
          app_n == 1 and app_bytes == 0 and note == '荣耀30 现场朗读' and typeof == 'text',
          f'n={app_n} bytes={app_bytes} note={note!r} typeof={typeof}')
    check('库中不存在任何非法 engine/bytes/kind 行', invalid_app == 0, f'bad={invalid_app}')

    # 隔离证据：正式 lab7.db（若存在）只读查询，不含本次测试设备/备注
    formal_db = Path(api.__file__).resolve().parent / 'lab7.db'
    if formal_db.is_file():
        uri = formal_db.as_uri() + '?mode=ro'
        ro = sqlite3.connect(uri, uri=True)
        try:
            leaked = ro.execute(
                "SELECT COUNT(*) FROM bench_runs WHERE device='Honor30' "
                "OR notes LIKE '%荣耀30%'").fetchone()[0]
        finally:
            ro.close()
        check('正式 lab7.db 未被 B2 测试写入（只读校验泄露=0）', leaked == 0, f'leaked={leaked}')
    else:
        check('正式 lab7.db 不存在（测试全程使用临时库）', True)


# ------------------------------------------------------------ 5. 双端报告

EXPECTED_HEADER = ['item_id', 'platform', 'device', 'engine', 'ref_text', 'kind', 'model',
                   'text', 'first_ms', 'total_ms', 'audio_ms', 'bytes', 'rtf', 'cer']


async def test_report_mixed(client, folder):
    section('B2-5 GET /api/bench/report 双端分组 CSV + 柱状图 HTML（混合端）')
    r = await client.get('/api/bench/report')
    rep = await r.json()
    check('report 200 count=3 且返回 csv/html/groups_csv',
          r.status == 200 and rep.get('count') == 3
          and rep.get('csv', '').endswith('.csv') and rep.get('html', '').endswith('.html')
          and rep.get('groups_csv', '').endswith('_groups.csv'), str(rep)[:300])

    csv_path = folder / rep['csv']
    with csv_path.open(encoding='utf-8-sig', newline='') as f:
        reader = csv.DictReader(f)
        header = reader.fieldnames
        detail = list(reader)
    check('明细 CSV 表头为基线 14 列且 3 行',
          header == EXPECTED_HEADER and len(detail) == 3, f'header={header}')

    groups_path = folder / rep['groups_csv']
    with groups_path.open(encoding='utf-8-sig', newline='') as f:
        greader = csv.DictReader(f)
        gheader = greader.fieldnames
        grows = list(greader)
    need_cols = {'engine', 'kind', 'n', 'total_ms_mean', 'total_ms_median',
                 'rtf_mean', 'rtf_median', 'cer_mean', 'cer_median',
                 'bytes_mean', 'bytes_median', 'first_ms_mean'}
    check('分组 CSV 列含 engine/kind/n 与均值中位数指标',
          need_cols <= set(gheader), f'header={gheader}')
    g_app_asr = next((g for g in grows if g['engine'] == 'app' and g['kind'] == 'asr'), None)
    g_app_tts = next((g for g in grows if g['engine'] == 'app' and g['kind'] == 'tts'), None)
    g_srv_asr = next((g for g in grows if g['engine'] == 'server' and g['kind'] == 'asr'), None)
    check('分组 CSV 含 app/asr（rtf 均值 2.0、cer 0.25、bytes 0）',
          g_app_asr is not None and g_app_asr['n'] == '1'
          and float(g_app_asr['rtf_mean']) == 2.0
          and float(g_app_asr['cer_mean']) == 0.25
          and float(g_app_asr['bytes_mean']) == 0.0, str(g_app_asr))
    check('分组 CSV app/tts 的 CER 留空（不适用）',
          g_app_tts is not None and g_app_tts['cer_mean'] == '', str(g_app_tts))
    check('分组 CSV server/asr bytes=32000',
          g_srv_asr is not None and float(g_srv_asr['bytes_mean']) == 32000.0, str(g_srv_asr))

    html_text = (folder / rep['html']).read_text(encoding='utf-8')
    for token in ('app', 'server', '均值', '中位数', 'RTF', 'CER', '流量',
                  '<svg', "class='bar'", '双端分组', '柱状图'):
        check(f'HTML 含 {token!r}', token in html_text)
    check('HTML 柱状图 rect 数量 >= 5（每组均值柱）', html_text.count('<rect') >= 5,
          f"rect={html_text.count('<rect')}")
    check('HTML 明细 meter 恰为 3 个（每行一个）', html_text.count('<meter') == 3,
          f"meter={html_text.count('<meter')}")
    miss = {(m['engine'], m['kind']) for m in rep.get('missing', [])}
    check('report missing 明确仅 server/tts（其余三组有真实数据）',
          miss == {('server', 'tts')}, str(miss))
    check('HTML 渲染 server/tts 缺失声明且不造假',
          'server / tts' in html_text and '不以模拟数据填充' in html_text, '')

    r = await client.get('/api/bench/report?format=html')
    direct = await r.text()
    check('GET report?format=html 200 直接返回报告页（含柱状图）',
          r.status == 200 and r.content_type == 'text/html'
          and '<svg' in direct and '双端分组' in direct and direct.count('<meter') == 3,
          f'status={r.status} ct={r.content_type} meter={direct.count("<meter")}')


async def test_report_server_only():
    section('B2-6 仅 server 数据时 app 缺失如实显示 + 空报告 400')
    tmp = tempfile.TemporaryDirectory(prefix='b2_server_only_')
    try:
        folder = Path(tmp.name)
        db_path = folder / 'server_only.db'
        app = await api.build(folder, object(), db_path=db_path)
        async with TestClient(TestServer(app)) as client:
            r = await client.get('/api/bench/report')
            check('空 bench_runs → report 400 no measurements',
                  r.status == 400, str(r.status))

            payload = {
                'engine': 'server', 'kind': 'asr', 'item_id': 'srv-1',
                'platform': 'macos', 'device': 'Mac15,12', 'model': 'Sherpa',
                'ref_text': '服务端语料', 'text': '服务端语料',
                'bytes': 32000, 'audio_ms': 1000.0, 'first_ms': 80.0, 'total_ms': 1200.0,
            }
            r, b = await post_json(client, payload)
            check('server-only 种子行提交 200', r.status == 200 and b.get('rtf') == 1.2, str(b)[:200])

            r = await client.get('/api/bench/report')
            rep = await r.json()
            check('server-only report 200 count=1', r.status == 200 and rep.get('count') == 1, str(rep)[:200])
            miss = {(m['engine'], m['kind']) for m in rep.get('missing', [])}
            check('missing 包含 app/asr、app/tts、server/tts（app 端无数据）',
                  {('app', 'asr'), ('app', 'tts'), ('server', 'tts')} <= miss, str(miss))
            html_text = (folder / rep['html']).read_text(encoding='utf-8')
            check('HTML 明确写出 app/asr 与 app/tts 缺失',
                  '缺少 app / asr' in html_text and '缺少 app / tts' in html_text
                  and '尚未收到该端该类型的真实上报' in html_text, '')
            with (folder / rep['groups_csv']).open(encoding='utf-8-sig', newline='') as f:
                grows = list(csv.DictReader(f))
            check('分组 CSV 只有 server/asr 一行，无任何 app 伪造行',
                  len(grows) == 1 and grows[0]['engine'] == 'server'
                  and grows[0]['kind'] == 'asr', str(grows)[:200])
    finally:
        tmp.cleanup()


async def test_c2b_client_key_idempotent():
    section('B2-C2B client_key 响应回显 + 幂等重放不新增行（C2-B 真机回归）')
    tmp = tempfile.TemporaryDirectory(prefix='b2_c2b_idem_')
    try:
        folder = Path(tmp.name)
        db_path = folder / 'c2b_idem.db'
        app = await api.build(folder, object(), db_path=db_path)
        async with TestClient(TestServer(app)) as client:
            payload = {
                'item_id': 'zh_01', 'platform': 'macos',
                'device': 'c2b-test', 'engine': 'server', 'kind': 'asr',
                'model': 'server:/api/asr?format=wav',
                'ref_text': '明天上午九点，项目组讨论进度。',
                'text': '明天上午九点项目组讨论进度',
                'bytes': 200050, 'audio_ms': 6250.1875,
                'first_ms': None, 'total_ms': 226.699,
                'batch_id': 'c2b_batch_x', 'test_mode': 'server_wav_batch',
                'client_key': 'c2b_batch_x|server_wav_batch|zh_01|server|asr',
            }
            r, b = await post_json(client, payload)
            check('首次 submit 200 且响应回显 client_key/batch_id/test_mode',
                  r.status == 200 and b.get('ok') is True
                  and b.get('duplicate') is False
                  and b.get('client_key') == payload['client_key']
                  and b.get('batch_id') == 'c2b_batch_x'
                  and b.get('test_mode') == 'server_wav_batch', str(b)[:300])
            first_id = b.get('id')

            # 模拟客户端重试/重复点击：相同 client_key 重放，必须命中幂等返回同一行。
            r, b2 = await post_json(client, payload)
            check('相同 client_key 重放返回 duplicate=true 且同一 id 并回显键',
                  r.status == 200 and b2.get('duplicate') is True
                  and b2.get('id') == first_id
                  and b2.get('client_key') == payload['client_key'], str(b2)[:300])

            # 不同指标内容但同键：仍返回首次落库行，不覆盖、不新增。
            changed = dict(payload, text='被篡改的第二次内容', total_ms=999.0)
            r, b3 = await post_json(client, changed)
            check('同键异体重放仍幂等（不覆盖首行）',
                  r.status == 200 and b3.get('duplicate') is True
                  and b3.get('id') == first_id and b3.get('text') == payload['text']
                  and float(b3.get('total_ms')) == 226.699, str(b3)[:300])

        con = sqlite3.connect(db_path)
        try:
            n_key = con.execute(
                "SELECT COUNT(*) FROM bench_runs WHERE client_key=?",
                (payload['client_key'],)).fetchone()[0]
            n_all = con.execute("SELECT COUNT(*) FROM bench_runs").fetchone()[0]
            row = con.execute(
                "SELECT batch_id, test_mode, text, total_ms FROM bench_runs "
                "WHERE client_key=?", (payload['client_key'],)).fetchone()
        finally:
            con.close()
        check('DB 中该键恰 1 行且全表恰 1 行（重放不新增）',
              n_key == 1 and n_all == 1, f'n_key={n_key} n_all={n_all}')
        check('DB 行保留首次批次/模式/内容',
              row == ('c2b_batch_x', 'server_wav_batch', payload['text'], 226.699),
              str(row))
    finally:
        tmp.cleanup()


async def test_c2b_report_csv_download():
    section('B2-C2B /api/bench/report?format=csv 全量与筛选下载（C2-B 真机 500 回归）')
    tmp = tempfile.TemporaryDirectory(prefix='b2_c2b_csv_')
    try:
        folder = Path(tmp.name)
        db_path = folder / 'c2b_csv.db'
        app = await api.build(folder, object(), db_path=db_path)
        async with TestClient(TestServer(app)) as client:
            async def seed(batch, item, key, first_ms, total_ms, audio_ms, nbytes):
                payload = {
                    'item_id': item, 'platform': 'macos',
                    'device': 'c2b-csv', 'engine': 'server', 'kind': 'asr',
                    'model': 'Sherpa',
                    'ref_text': '明天上午九点，项目组在三楼会议室讨论进度。',
                    'text': '明天上午九点项目组在三楼会议室讨论进度',
                    'bytes': nbytes, 'audio_ms': audio_ms,
                    'first_ms': first_ms, 'total_ms': total_ms,
                    'batch_id': batch, 'test_mode': 'server_ws_pace',
                    'client_key': key,
                }
                r, b = await post_json(client, payload)
                check(f'种子行 {key} 提交 200', r.status == 200 and b.get('ok') is True, str(b)[:200])

            await seed('c2b_csv_b', 'zh_01', 'c2b_csv_b|server_ws_pace|zh_01|server|asr',
                       476.0, 7317.0, 6250.1875, 200006)
            await seed('c2b_csv_b', 'zh_02', 'c2b_csv_b|server_ws_pace|zh_02|server|asr',
                       835.0, 7529.0, 6594.0, 211008)
            await seed('c2b_csv_other', 'zh_03',
                       'c2b_csv_other|server_ws_pace|zh_03|server|asr',
                       824.0, 6323.0, 5543.1875, 177382)

            # 全量 format=csv：旧实现 content_type 带 charset 触发 aiohttp ValueError → 500
            r = await client.get('/api/bench/report?format=csv')
            raw = await r.read()
            check('全量 format=csv HTTP 200 且 Content-Type 为 text/csv; charset=utf-8',
                  r.status == 200 and r.content_type == 'text/csv'
                  and 'text/csv' in r.headers.get('Content-Type', '')
                  and 'utf-8' in r.headers.get('Content-Type', ''),
                  f'status={r.status} ct={r.headers.get("Content-Type")}')
            check('全量 CSV 带 UTF-8 BOM 与 attachment 文件名',
                  raw.startswith(b'\xef\xbb\xbf')
                  and 'attachment' in r.headers.get('Content-Disposition', '')
                  and r.headers.get('Content-Disposition', '').endswith('.csv"'),
                  r.headers.get('Content-Disposition', ''))
            with io.StringIO(raw.decode('utf-8-sig')) as fh:
                rows = list(csv.DictReader(fh))
            check('全量 CSV 表头 14 列且 3 行',
                  list(rows[0].keys()) == EXPECTED_HEADER and len(rows) == 3,
                  f'n={len(rows)}')

            # 筛选 format=csv：同样不得 500，且只含该批次 2 行
            r = await client.get(
                '/api/bench/report?' + urllib.parse.urlencode(
                    {'batch_id': 'c2b_csv_b', 'format': 'csv'}))
            raw = await r.read()
            check('筛选 format=csv HTTP 200（修复前 500）',
                  r.status == 200 and r.content_type == 'text/csv',
                  f'status={r.status}')
            with io.StringIO(raw.decode('utf-8-sig')) as fh:
                frows = list(csv.DictReader(fh))
            check('筛选 CSV 恰 2 行且均属 c2b_csv_b（zh_01/zh_02）',
                  len(frows) == 2 and [x['item_id'] for x in frows] == ['zh_01', 'zh_02']
                  and all(x['engine'] == 'server' and x['kind'] == 'asr' for x in frows),
                  str([x['item_id'] for x in frows]))
            check('筛选 CSV 保留真实 first_ms/total_ms（无空值冒充）',
                  frows[0]['first_ms'] == '476.0' and frows[0]['total_ms'] == '7317.0'
                  and frows[1]['first_ms'] == '835.0',
                  str(frows[0]))

            # 相邻分支不回归：筛选 JSON 与筛选 HTML 仍正常
            r = await client.get('/api/bench/report?batch_id=c2b_csv_b')
            rep = await r.json()
            check('筛选 JSON count=2 且 filters 回显',
                  r.status == 200 and rep.get('count') == 2
                  and rep.get('filters', {}).get('batch_id') == 'c2b_csv_b', str(rep)[:200])
            r = await client.get('/api/bench/report?batch_id=c2b_csv_b&format=html')
            html_text = await r.text()
            check('筛选 HTML 200 且含 2 个 meter 与批次注记',
                  r.status == 200 and html_text.count('<meter') == 2
                  and 'c2b_csv_b' in html_text, f'status={r.status}')
    finally:
        tmp.cleanup()


# ------------------------------------------------------------ 编排

async def run():
    test_pure_functions()
    tmp = tempfile.TemporaryDirectory(prefix='b2_records_')
    try:
        folder = Path(tmp.name)
        db_path = folder / 'b2.db'
        app = await api.build(folder, object(), db_path=db_path)
        async with TestClient(TestServer(app)) as client:
            await test_tolerance(client)
            await test_corpus(client)
            await test_submit_dual_end(client, db_path)
            await test_report_mixed(client, folder)
        await test_report_server_only()
        await test_c2b_client_key_idempotent()
        await test_c2b_report_csv_download()
    finally:
        tmp.cleanup()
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
    return code


if __name__ == '__main__':
    sys.exit(main())
