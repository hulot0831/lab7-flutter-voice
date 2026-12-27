# -*- coding: utf-8 -*-
"""B1 自动化测试：独立临时 SQLite 库 + mock 模型响应，不加载真实模型与语音引擎。

覆盖（对应 START.md「B1 本轮执行」）：
1. P74 四张表与字段；
2. 会议/翻译/生活记录三类 POST 写入与响应；
3. 关闭后重开数据库，JSON 数组列读回为 list；
4. limit/offset 分页、q 检索、生活分类筛选、/api/lifelogs/stats；
5. 三类记录详情、按 id 删除、重复删除 404；
6. 非法分页/分类/id/请求体/路由的 400/404 与统一 error/code；
7. B8 回归：用基线 server.csv 六行回放 /api/bench/submit 与 /api/bench/report，
   并验证 item_id='zh-01' 以 TEXT 落库。

运行：
  cd ~/lab7-flutter-voice
  lab6/.venv/bin/python -B -u lab7_basic/test_b1_records.py
"""
import asyncio
import csv
import json
import sqlite3
import sys
import tempfile
import traceback
from pathlib import Path

from aiohttp import web
from aiohttp.test_utils import TestClient, TestServer

import api
from records import Store
from run import cer

BASELINE_CSV = Path(api.__file__).resolve().parent / 'fixtures' / 'server.csv'

P74_COLUMNS = {
    'meetings': ['id', 'title', 'created_at', 'duration_ms', 'asr_engine', 'transcript',
                 'summary', 'decisions_json', 'actions_json', 'keywords_json'],
    'translations': ['id', 'created_at', 'source_lang', 'target_lang', 'source_text',
                     'target_text', 'asr_engine'],
    'lifelogs': ['id', 'created_at', 'raw_text', 'title', 'category', 'tags_json', 'mood',
                 'actions_json', 'asr_engine'],
    'bench_runs': ['id', 'created_at', 'device', 'platform', 'engine', 'kind', 'item_id',
                   'ref_text', 'text', 'first_ms', 'total_ms', 'audio_ms', 'bytes', 'cer',
                   'rtf', 'notes'],
}

PASS = 0
FAILURES = []


def check(label, condition, detail=''):
    global PASS
    if condition:
        PASS += 1
        print('PASS  ' + label, flush=True)
    else:
        FAILURES.append((label, detail))
        print('FAIL  ' + label + ('  | ' + detail if detail else ''), flush=True)


def section(title):
    print('\n=== ' + title + ' ===', flush=True)


async def fake_speech_app():
    # 不加载 Sherpa/Tingting，仅提供一个干净的 aiohttp Application 供 build 挂路由
    return web.Application()


async def fake_generate(session, name, prompt, text, folder):
    # 结构与 tasks.validate 要求一致
    if name == 'meeting':
        return {
            'summary': '测试会议小结',
            'decisions': ['决议一'],
            'actions': [{'task': '写报告', 'owner': '小王', 'due': '周五'}],
            'keywords': ['进度', '风险'],
        }
    if name == 'zh_en':
        return {'source': 'zh', 'target': 'en', 'translation': 'hello world'}
    if name == 'en_zh':
        return {'source': 'en', 'target': 'zh', 'translation': '你好世界'}
    return {
        'title': '晨跑五公里',
        'category': '健康',
        'tags': ['运动', '晨跑'],
        'mood': '愉快',
        'actions': ['早点休息'],
    }


# build() 在调用时按 api 模块全局名解析这两个入口，替换后即全程 mock
api.speech_app = fake_speech_app
api.generate = fake_generate


# ---------------------------------------------------------------- schema / store

def test_schema(db_path):
    section('1. P74 四张表与字段')
    con = sqlite3.connect(db_path)
    try:
        names = {r[0] for r in con.execute(
            "SELECT name FROM sqlite_master WHERE type='table'")}
        check('meetings/translations/lifelogs/bench_runs 四表存在',
              set(P74_COLUMNS) <= names, 'actual=' + ','.join(sorted(names)))
        for table, expected in P74_COLUMNS.items():
            actual = [r[1] for r in con.execute(f'PRAGMA table_info({table})')]
            missing = [c for c in expected if c not in actual]
            check(f'{table} 含 P74 全部公共字段', not missing,
                  'missing=' + ','.join(missing) + ' actual=' + ','.join(actual))
    finally:
        con.close()


async def test_writes(client):
    section('2. 三类记录 POST 写入')
    ids = {}

    r = await client.post('/api/meeting/summarize', json={
        'title': '周会', 'transcript': '我们讨论项目进度', 'asr_engine': 'Sherpa'})
    b = await r.json()
    ids['meeting'] = b.get('id')
    check('POST meeting 200 且返回整数 id', r.status == 200 and isinstance(b.get('id'), int),
          f'status={r.status} body={str(b)[:220]}')
    check('meeting 响应含 summary 与三个数组',
          b.get('summary') == '测试会议小结'
          and isinstance(b.get('decisions'), list)
          and isinstance(b.get('actions'), list)
          and isinstance(b.get('keywords'), list), str(b)[:220])
    check('meeting 响应保留 ms/degraded/input',
          isinstance(b.get('ms'), (int, float)) and b.get('degraded') is False
          and b.get('input') == '我们讨论项目进度', str(b)[:220])

    r = await client.post('/api/translate', json={'text': '你好', 'target': 'en'})
    b = await r.json()
    ids['translation'] = b.get('id')
    check('POST translate(zh→en) 200 且译文正确',
          r.status == 200 and isinstance(b.get('id'), int)
          and b.get('translation') == 'hello world', f'status={r.status} body={str(b)[:220]}')

    r = await client.post('/api/lifelog/parse', json={'text': '今天晨跑五公里'})
    b = await r.json()
    ids['lifelog'] = b.get('id')
    check('POST lifelog 200 且分类/tags 正确',
          r.status == 200 and isinstance(b.get('id'), int)
          and b.get('category') == '健康' and b.get('tags') == ['运动', '晨跑']
          and isinstance(b.get('actions'), list), f'status={r.status} body={str(b)[:220]}')
    return ids


def test_reopen(db_path):
    section('3. 重开数据库与 JSON 数组反序列化 / 服务端归一')
    store = Store(db_path)
    try:
        meetings, mt = store.list_meetings(limit=10)
        check('重开后 meetings 恰好 1 行', mt == 1 and len(meetings) == 1, f'total={mt}')
        m = meetings[0] if meetings else {}
        check('meeting 三个 JSON 数组读回为 list 且内容一致',
              m.get('decisions') == ['决议一']
              and m.get('actions') == [{'task': '写报告', 'owner': '小王', 'due': '周五'}]
              and m.get('keywords') == ['进度', '风险']
              and m.get('summary') == '测试会议小结', str(m)[:280])

        translations, tt = store.list_translations()
        t = translations[0] if translations else {}
        check('重开后 translations 1 行且语种/原文/译文正确',
              tt == 1 and t.get('source_lang') == 'zh' and t.get('target_lang') == 'en'
              and t.get('source_text') == '你好' and t.get('target_text') == 'hello world',
              str(t)[:240])

        lifelogs, lt = store.list_lifelogs()
        l = lifelogs[0] if lifelogs else {}
        check('重开后 lifelogs 1 行且 tags/actions 为 list',
              lt == 1 and l.get('category') == '健康' and l.get('tags') == ['运动', '晨跑']
              and l.get('actions') == ['早点休息'], str(l)[:240])

        lid = store.insert_lifelog(raw_text='归一验证', category='银河分类',
                                   tags={'a': 1}, actions='不是数组')
        row = store.get_lifelog(lid)
        check('枚举外分类强制为「其他」，非数组 tags/actions 归一为 []',
              row is not None and row['category'] == '其他'
              and row['tags'] == [] and row['actions'] == [], str(row)[:220])
        store.delete_lifelog(lid)
    finally:
        store.close()


def seed_data(db_path):
    # 直接经 Store 构造分页/检索/筛选数据
    store = Store(db_path)
    try:
        for i in range(1, 6):
            store.insert_meeting(
                title=f'分页会议{i}', transcript=f'普通讨论内容{i}',
                summary=('小结中包含斑马检索词' if i <= 2 else '常规小结'),
                decisions=[], actions=[], keywords=[])
        store.insert_lifelog(raw_text='处理工单与邮件', title='工作记录',
                             category='工作', tags=['工单'], mood='平稳', actions=['回复邮件'])
        store.insert_lifelog(raw_text='学习 SQLite 索引', title='学习笔记',
                             category='学习', tags=['数据库'], mood='专注', actions=[])
        store.insert_lifelog(raw_text='夜跑五公里', title='第二次跑步',
                             category='健康', tags=['跑步'], mood='略累', actions=['拉伸'])
        store.insert_lifelog(raw_text='随手一记', title='异常分类归一',
                             category='火星分类', tags='不是数组', mood='', actions=None)
    finally:
        store.close()


# ---------------------------------------------------------------- HTTP 查询

async def test_paging_search(client):
    section('4. 分页 / 检索 / 翻译列表')

    r = await client.get('/api/meetings', params={'limit': '2', 'offset': '0'})
    b = await r.json()
    check('meeting 首页 limit=2，count=6',
          r.status == 200 and b.get('count') == 6 and len(b.get('items', [])) == 2,
          str(b)[:240])
    ids = [i['id'] for i in b.get('items', [])]
    check('meeting 列表按 id 倒序', ids == sorted(ids, reverse=True), str(ids))

    r = await client.get('/api/meetings', params={'limit': '2', 'offset': '4'})
    b = await r.json()
    check('meeting offset=4/limit=2 返回 2 条',
          b.get('count') == 6 and len(b.get('items', [])) == 2, str(b)[:200])

    r = await client.get('/api/meetings', params={'limit': '2', 'offset': '5'})
    b = await r.json()
    check('meeting offset=5 返回最后 1 条',
          b.get('count') == 6 and len(b.get('items', [])) == 1, str(b)[:200])

    r = await client.get('/api/meetings', params={'limit': '200'})
    b = await r.json()
    check('meeting limit=200 返回全部 6 条', len(b.get('items', [])) == 6,
          f"n={len(b.get('items', []))}")

    r = await client.get('/api/meetings', params={'q': '斑马'})
    b = await r.json()
    check('meeting q=斑马 命中 2 条',
          b.get('count') == 2 and len(b.get('items', [])) == 2, str(b)[:220])

    r = await client.get('/api/meetings', params={'q': '完全不存在的检索词XYZ'})
    b = await r.json()
    check('meeting q 无命中时 count=0/items=[]',
          b.get('count') == 0 and b.get('items') == [], str(b)[:200])

    r = await client.get('/api/translations')
    b = await r.json()
    check('translation 列表 1 条且译文正确',
          b.get('count') == 1 and b['items'][0]['target_text'] == 'hello world', str(b)[:220])

    r = await client.get('/api/translations', params={'q': 'hello'})
    b = await r.json()
    check('translation q=hello 命中 1 条', b.get('count') == 1, str(b)[:160])

    r = await client.get('/api/translations', params={'q': 'zzzz-not-found'})
    b = await r.json()
    check('translation q 无命中 count=0/items=[]',
          b.get('count') == 0 and b.get('items') == [], str(b)[:160])


async def test_lifelog_filter_stats(client):
    section('5. 生活记录分类筛选与统计')

    r = await client.get('/api/lifelogs', params={'category': '健康'})
    b = await r.json()
    check('category=健康 过滤为 2 条且分类一致',
          b.get('count') == 2 and len(b.get('items', [])) == 2
          and all(i['category'] == '健康' for i in b.get('items', [])), str(b)[:260])

    r = await client.get('/api/lifelogs', params={'category': '工作'})
    b = await r.json()
    check('category=工作 过滤为 1 条',
          b.get('count') == 1 and len(b.get('items', [])) == 1
          and b['items'][0]['title'] == '工作记录', str(b)[:220])

    r = await client.get('/api/lifelogs')
    b = await r.json()
    check('无筛选时 lifelogs 共 5 条', b.get('count') == 5 and len(b.get('items', [])) == 5,
          str(b.get('count')))

    r = await client.get('/api/lifelogs/stats')
    b = await r.json()
    expected = {'工作': 1, '学习': 1, '健康': 2, '家庭': 0, '财务': 0, '旅行': 0, '其他': 1}
    got = {i['category']: i['count'] for i in b.get('items', [])}
    check('stats 返回七分类计数（含 0）且 count=5',
          r.status == 200 and len(b.get('items', [])) == 7 and got == expected
          and b.get('count') == 5, f'got={got} body={str(b)[:220]}')


async def test_detail_delete(client, ids):
    section('6. 详情 / 删除 / 重复删除')
    specs = [
        ('meeting', 'meetings', ids.get('meeting'), {'summary': '测试会议小结'}),
        ('translation', 'translations', ids.get('translation'), {'target_text': 'hello world'}),
        ('lifelog', 'lifelogs', ids.get('lifelog'), {'category': '健康'}),
    ]
    for name, collection, rid, expect in specs:
        if not isinstance(rid, int):
            check(f'{name} 详情/删除（缺少写入 id）', False, f'id={rid!r}')
            continue

        r = await client.get(f'/api/{collection}/{rid}')
        b = await r.json()
        fields_ok = all(b.get(k) == v for k, v in expect.items())
        check(f'GET /api/{collection}/{{id}} 200 且字段正确',
              r.status == 200 and b.get('id') == rid and fields_ok,
              f'status={r.status} body={str(b)[:240]}')

        r = await client.delete(f'/api/{collection}/{rid}')
        b = await r.json()
        check(f'DELETE /api/{collection}/{{id}} 200',
              r.status == 200 and b.get('ok') is True and b.get('id') == rid,
              f'status={r.status} body={str(b)[:180]}')

        r = await client.get(f'/api/{collection}/{rid}')
        b = await r.json()
        check(f'删除后 GET /api/{collection}/{{id}} → 404',
              r.status == 404 and b.get('code') == 404 and bool(b.get('error')),
              f'status={r.status} body={str(b)[:180]}')

        r = await client.delete(f'/api/{collection}/{rid}')
        b = await r.json()
        check(f'重复 DELETE /api/{collection}/{{id}} → 404',
              r.status == 404 and b.get('code') == 404,
              f'status={r.status} body={str(b)[:180]}')


async def assert_error(label, response, expected):
    try:
        body = await response.json()
    except Exception:
        body = None
    ok = (response.status == expected and isinstance(body, dict)
          and body.get('code') == expected and bool(body.get('error')))
    check(label, ok, f'status={response.status} body={str(body)[:180]}')


async def test_bad_params(client):
    section('7. 非法参数与统一错误格式')

    await assert_error('limit=abc → 400',
                       await client.get('/api/meetings?limit=abc'), 400)
    await assert_error('limit=0 → 400',
                       await client.get('/api/meetings?limit=0'), 400)
    await assert_error('limit=999（超 200）→ 400',
                       await client.get('/api/meetings?limit=999'), 400)
    await assert_error('offset=-1 → 400',
                       await client.get('/api/meetings?offset=-1'), 400)
    await assert_error('lifelogs category 非枚举 → 400',
                       await client.get('/api/lifelogs?category=火星分类'), 400)
    await assert_error('详情 id 非数字 → 400',
                       await client.get('/api/meetings/abc'), 400)
    await assert_error('不存在的详情 id → 404',
                       await client.get('/api/meetings/999999'), 404)
    await assert_error('POST translate target=fr → 400',
                       await client.post('/api/translate', json={'text': 'x', 'target': 'fr'}), 400)
    await assert_error('POST meeting 空对象 → 400',
                       await client.post('/api/meeting/summarize', json={}), 400)
    await assert_error('POST lifelog 非法 JSON 体 → 400',
                       await client.post('/api/lifelog/parse', data=b'{',
                                         headers={'Content-Type': 'application/json'}), 400)
    await assert_error('未知路由 /api/no/such/path → 404',
                       await client.get('/api/no/such/path'), 404)


async def test_smoke(client):
    section('8. 既有接口兼容冒烟')
    r = await client.get('/api/health')
    b = await r.json()
    check('health 200 且引擎/协议字段保持',
          r.status == 200 and b.get('engines', {}).get('llm') == api.MODEL
          and b.get('protocol_version') == '1.1' and b.get('device_port') == 8775,
          str(b)[:220])

    r = await client.post('/api/device/say', json={'text': '测试'})
    b = await r.json()
    check('device/say 仍返回 delivered=0（通道关闭）',
          r.status == 200 and b.get('delivered') == 0, str(b)[:180])


# ---------------------------------------------------------------- B8 回归

async def test_bench_regression(folder_text):
    section('9. B8 指标写入/导出回归（独立临时库）')
    folder = Path(folder_text)
    db_path = folder / 'bench.db'
    app = await api.build(folder, object(), db_path=db_path)
    async with TestClient(TestServer(app)) as client:
        with BASELINE_CSV.open(encoding='utf-8-sig', newline='') as f:
            rows = list(csv.DictReader(f))
        check('基线 server.csv 存在且为 6 行', len(rows) == 6,
              f'path={BASELINE_CSV} n={len(rows)}')
        check("cer('今天开会','今天散会') == 0.25",
              cer('今天开会', '今天散会') == 0.25, str(cer('今天开会', '今天散会')))

        for row in rows:
            payload = {k: v for k, v in row.items() if k not in ('cer', 'rtf')}
            r = await client.post('/api/bench/submit', json=payload)
            b = await r.json()
            ok = (r.status == 200 and isinstance(b, dict)
                  and str(b.get('cer')) == row['cer']
                  and float(row['rtf']) == b.get('rtf'))
            check(f"B8 回放 item_id={row['item_id']} kind={row['kind']} "
                  f"cer={row['cer']} rtf={row['rtf']}", ok,
                  f'status={r.status} body={str(b)[:220]}')

        r = await client.get('/api/bench/report')
        rep = await r.json()
        check('GET /api/bench/report 200 且 count=6',
              r.status == 200 and rep.get('count') == 6
              and rep.get('csv', '').endswith('.csv') and rep.get('html', '').endswith('.html'),
              str(rep)[:220])

        if r.status == 200:
            with (folder / rep['csv']).open(encoding='utf-8-sig', newline='') as f:
                exported = list(csv.DictReader(f))
            same = len(exported) == 6 and all(a == b for a, b in zip(rows, exported))
            check('导出 compare CSV 6 行且与基线逐格一致', same,
                  'exported=' + json.dumps(exported, ensure_ascii=False)[:500])
            html_text = (folder / rep['html']).read_text(encoding='utf-8')
            check('导出 HTML 恰好含 6 个 <meter>', html_text.count('<meter') == 6,
                  f"meter={html_text.count('<meter')}")

        zh_row = {
            'platform': 'macOS', 'device': 'mac-local-test', 'engine': 'server',
            'kind': 'asr', 'ref_text': '今天开会', 'text': '今天散会', 'model': 'mock-model',
            'item_id': 'zh-01', 'bytes': 32000, 'audio_ms': 1000.0,
            'first_ms': 100.0, 'total_ms': 2000.0,
        }
        r = await client.post('/api/bench/submit', json=zh_row)
        b = await r.json()
        check("字符串 item_id='zh-01' 经 HTTP 提交 200 且响应原样保留",
              r.status == 200 and isinstance(b, dict) and b.get('item_id') == 'zh-01'
              and b.get('cer') == 0.25 and b.get('rtf') == 2.0, str(b)[:240])

        bad = dict(zh_row)
        bad['item_id'] = '   '
        r = await client.post('/api/bench/submit', json=bad)
        check('空白 item_id → 400', r.status == 400, f'status={r.status}')

        con = sqlite3.connect(db_path)
        try:
            total = con.execute('SELECT COUNT(*) FROM bench_runs').fetchone()[0]
            n, typeof, iid = con.execute(
                "SELECT COUNT(*), typeof(item_id), item_id FROM bench_runs "
                "WHERE item_id='zh-01'").fetchone()
            cols = [r[1] for r in con.execute('PRAGMA table_info(bench_runs)')]
        finally:
            con.close()
        check('bench_runs 共 7 行（6 基线 + zh-01）', total == 7, f'total={total}')
        check("zh-01 以 TEXT 类型落库", n == 1 and typeof == 'text' and iid == 'zh-01',
              f'n={n} typeof={typeof} id={iid}')
        missing = [c for c in P74_COLUMNS['bench_runs'] if c not in cols]
        check('bench_runs 落库结构含 P74 全部公共列', not missing,
              'missing=' + ','.join(missing))


# ---------------------------------------------------------------- 编排

def guard_sync(label, func, *args):
    try:
        func(*args)
    except Exception:
        check(label + ' 执行未抛出异常', False, traceback.format_exc(limit=5))


async def guard_async(label, func, *args):
    try:
        await func(*args)
    except Exception:
        check(label + ' 执行未抛出异常', False, traceback.format_exc(limit=5))


async def run():
    tmp = tempfile.TemporaryDirectory(prefix='b1_records_')
    bench_tmp = tempfile.TemporaryDirectory(prefix='b1_bench_')
    ids = {}
    try:
        folder = Path(tmp.name)
        db_path = folder / 'b1.db'
        app = await api.build(folder, object(), db_path=db_path)
        async with TestClient(TestServer(app)) as client:
            guard_sync('schema', test_schema, db_path)
            try:
                ids = await test_writes(client)
            except Exception:
                check('三类写入执行未抛出异常', False, traceback.format_exc(limit=5))
            guard_sync('reopen', test_reopen, db_path)
            guard_sync('seed', seed_data, db_path)
            await guard_async('paging', test_paging_search, client)
            await guard_async('lifelog', test_lifelog_filter_stats, client)
            await guard_async('detail-delete', test_detail_delete, client, ids)
            await guard_async('bad-params', test_bad_params, client)
            await guard_async('smoke', test_smoke, client)
        await guard_async('bench', test_bench_regression, bench_tmp.name)
    finally:
        tmp.cleanup()
        bench_tmp.cleanup()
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
        print('---- failure details ----', flush=True)
        for label, detail in FAILURES:
            print('FAILED: ' + label, flush=True)
            if detail:
                print('    ' + detail.replace('\n', '\n    ')[:1500], flush=True)
    sys.exit(code if code in (0, 1) else 2)


if __name__ == '__main__':
    main()
