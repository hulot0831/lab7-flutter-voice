"""Local course-compatible API subset for the Mac, with device transport disabled.

B1 起业务记录写入 records.Store 管理的四张 SQLite 表（课件 P74：
meetings / translations / lifelogs / bench_runs）。历史 runs 目录中的旧
lab7.db 不迁移、不修改；B8 的 /api/bench/submit 与 /api/bench/report
请求/响应及 CSV/HTML 导出契约保持不变，item_id 按 TEXT 保存（支持 zh-01）。
"""
import math
import re
from pathlib import Path
from time import perf_counter

from aiohttp import web

from corpus import CORPUS_IDS, SOURCE_NOTE, WAV_DIR, manifest as corpus_manifest
from records import Store, normalize_category
from run import cer, compute_rtf, report
from tasks import CATEGORIES, MODEL, generate
from voice import elapsed, speech_app

BASELINE = '20261221-223318-169267'
PROMPTS = {
    'meeting': '生成会议纪要，字段 summary 字符串，decisions 和 keywords 为字符串数组，actions 为含 task、owner、due 的对象数组。',
    'translate': '检测原文语种，翻译为另一种语言。source 和 target 必须用 zh 或 en，translation 为译文字符串。',
    'lifelog': '整理生活记录，字段 title、category、mood 为字符串，tags 和 actions 为数组。category 只能选择一个：'+'、'.join(CATEGORIES)
}

_CJK_RE = re.compile(r'[一-鿿]')
_LATIN_RE = re.compile(r'[A-Za-z]')
RETRY_HINT = '你上一次输出无法解析。请只输出一个合法 JSON 对象，不要 Markdown 代码块、解释或多余文字。'

# C2-B 明确的对比实验模式：只有带这些 test_mode 的上报允许客观缺失的计时字段为 null；
# 不带 test_mode 的 B1/B8 旧客户端继续走严格正数校验，契约不变。
C2B_TEST_MODES = frozenset({
    'server_wav_batch',              # 仅服务端批量 WAV /api/asr?format=wav（无首字观测）
    'server_ws_pace',                # 服务端 WS 20ms 实时节奏回放
    'read_aloud_device_separate',    # 非同音频朗读 · 端侧分组
    'read_aloud_server_separate',    # 非同音频朗读 · 服务器分组
    'tts_compare',                   # 端侧/服务器 TTS 同句对比
    # D1：严格同音频 8 条×2 配对，同一去头 PCM 以相同 640B/20ms 节奏分别回放。
    'd1_same_audio_local_sherpa',    # 本机 Sherpa（engine=app，bytes=0，端侧离线推理）
    'd1_same_audio_server_ws',       # 服务器 Sherpa WS（engine=server，实际上行 PCM 字节）
})

# list_bench_rows 合并行中由服务端维护、不属于 B8 规范 payload 的附加键。
_BENCH_META_KEYS = frozenset({'id', 'created_at', 'notes', 'batch_id', 'test_mode'})


def _bench_payload(merged_row: dict) -> dict:
    """从合并行还原 B8 规范 14 键 payload（供筛选视图生成同构 CSV/HTML）。"""
    return {k: v for k, v in merged_row.items() if k not in _BENCH_META_KEYS}


def detect_lang(text):
    """P72：按 CJK/拉丁字符占比返回 zh/en；无字母信息时默认 zh。"""
    cjk = len(_CJK_RE.findall(text or ''))
    latin = len(_LATIN_RE.findall(text or ''))
    if cjk == 0 and latin == 0:
        return 'zh'
    return 'zh' if cjk >= latin else 'en'


def _str_list(value):
    if not isinstance(value, list):
        return []
    result = []
    for item in value:
        text = str(item).strip()
        if text:
            result.append(text)
    return result


def normalize_output(kind, raw, text):
    """把模型输出规整为课件契约类型；字段缺失补空值，枚举外分类归「其他」。"""
    if not isinstance(raw, dict):
        raise ValueError('model output is not a JSON object')
    if kind == 'meeting':
        actions = []
        for item in raw.get('actions') or []:
            if isinstance(item, dict):
                actions.append({
                    'task': str(item.get('task', '') or ''),
                    'owner': str(item.get('owner', '') or ''),
                    'due': str(item.get('due', '') or ''),
                })
            elif str(item).strip():
                actions.append({'task': str(item).strip(), 'owner': '', 'due': ''})
        summary = str(raw.get('summary', '') or '').strip()
        return {
            'summary': summary or '（模型未提供摘要，已保留原文）',
            'decisions': _str_list(raw.get('decisions')),
            'actions': actions,
            'keywords': _str_list(raw.get('keywords')),
        }
    if kind == 'lifelog':
        title = str(raw.get('title', '') or '').strip() or text.strip()[:20] or '未命名记录'
        return {
            'title': title,
            'category': normalize_category(raw.get('category')),
            'tags': _str_list(raw.get('tags')),
            'mood': str(raw.get('mood', '') or ''),
            'actions': _str_list(raw.get('actions')),
        }
    return {
        'source': str(raw.get('source', '') or ''),
        'target': str(raw.get('target', '') or ''),
        'translation': str(raw.get('translation', '') or text),
    }


def fallback_output(kind, text, source='', target=''):
    """两次模型尝试均失败后的确定性降级结构（degraded=True）。"""
    stripped = (text or '').strip()
    if kind == 'meeting':
        return {'summary': stripped[:200] or '模型输出不可用，已降级为原文留存。',
                'decisions': [], 'actions': [], 'keywords': []}
    if kind == 'lifelog':
        return {'title': stripped[:20] or '未命名记录', 'category': '其他',
                'tags': [], 'mood': '', 'actions': []}
    same = bool(source) and source == target
    return {'source': source, 'target': target, 'translation': text,
            'same_language': same}


def fail(code, error):
    return web.json_response(dict(code=code, error=error), status=code)


@web.middleware
async def errors(req, handler):
    try:
        return await handler(req)
    except web.HTTPException as exc:
        return fail(exc.status, exc.reason)
    except Exception:
        req.app.logger.exception('API failure')
        return fail(500, 'internal error')


async def body(req):
    try:
        data = await req.json()
        if isinstance(data, dict):
            return data
    except (ValueError, web.HTTPUnsupportedMediaType):
        pass
    raise web.HTTPBadRequest(reason='invalid JSON')


def field(data, key):
    value = data.get(key)
    if not isinstance(value, str) or not value.strip():
        raise web.HTTPBadRequest(reason='invalid '+key)
    return value.strip()


def optional_str(data, key):
    value = data.get(key)
    return value.strip() if isinstance(value, str) else ''


async def build(folder, session, db_path=None, device_gateway=None, engine_info=None,
                speech=None, app_port=None, device_port=None):
    """构造 APP 服务（默认端口 8776/8775 由 main.py 绑定；本函数只产出 aiohttp Application）。

    device_gateway: 可选 devices.DeviceGateway。注入后 /api/device/say 走真实
    注册表与 tts_start → PCM 二进制帧 → tts_end 下行；为 None 时保留 B1/B2
    测试契约（device_enabled=False、delivered=0、reason=device transport disabled）。
    engine_info: 可选引擎状态覆盖（mode/asr/tts/llm/llm_url），供 /api/health 如实展示。
    speech: 可选已构造的语音子 Application（mock 模式注入，避免加载 Sherpa）；
    为 None 时调用模块级 speech_app()（测试可 monkeypatch api.speech_app）。
    app_port/device_port: 实际监听端口，供 /api/health 如实回显（D1 独立端口 8777/8774）；
    缺省保持历史契约 8776/8775。
    """
    health_app_port = 8776 if app_port is None else int(app_port)
    health_device_port = 8775 if device_port is None else int(device_port)
    folder = Path(folder)
    app = speech if speech is not None else await speech_app()
    app.middlewares.append(errors)
    start = perf_counter()
    store = Store(db_path or (folder/'lab7.db'))
    info = dict(engine_info or {})

    async def cleanup(_):
        store.close()
    app.on_cleanup.append(cleanup)

    async def health(req):
        if device_gateway is not None:
            devices = device_gateway.registry.snapshot()
            base_engines = dict(asr='Sherpa', tts='say Tingting', llm=MODEL)
            base_engines.update(info.get('engines') or {})
            payload = dict(
                mode=info.get('mode', 'real'),
                engines=base_engines,
                protocol_version='1.1',
                app_port=health_app_port, device_port=health_device_port,
                device_enabled=True, device_count=len(devices), devices=devices,
                llm_url=info.get('llm_url', ''),
                uptime=elapsed(start)/1000)
        else:
            # B1/B2 进程内测试与旧契约：不暴露真实设备通道
            payload = dict(engines=dict(asr='Sherpa', tts='say Tingting', llm=MODEL),
                protocol_version='1.1',
                app_port=health_app_port, device_port=health_device_port,
                device_enabled=False, devices=[],
                uptime=elapsed(start)/1000)
        return web.json_response(payload)

    async def say(req):
        data = await body(req)
        text = field(data, 'text')
        if device_gateway is None:
            return web.json_response(dict(delivered=0, reason='device transport disabled'))
        target = data.get('deviceId')
        if target is None:
            target = data.get('device_id')
        if target is not None and not isinstance(target, str):
            raise web.HTTPBadRequest(reason='invalid deviceId')
        try:
            result = await device_gateway.say(text, (target or '').strip() or None)
        except ValueError:
            raise web.HTTPBadRequest(reason='invalid text')
        return web.json_response(result)

    async def call_model(kind, name, text):
        """模型调用容错：首次失败（含解析/校验）后收紧提示重试 1 次；
        仍失败则返回确定性降级结构并置 degraded=True。"""
        prompt = PROMPTS[kind]
        if kind == 'translate' and '_' in name:
            src, dst = name.split('_', 1)
            lang_name = {'zh': '中文', 'en': '英文'}
            if src in lang_name and dst in lang_name:
                prompt += (
                    f'本次方向固定为 {src}->{dst}：必须把输入的{lang_name[src]}'
                    f'翻译为自然流畅的{lang_name[dst]}；JSON 中 source 必须是 "{src}"，'
                    f'target 必须是 "{dst}"，translation 必须是{lang_name[dst]}译文，'
                    '不得原样回声输入，也不要输出解释。'
                )
        try:
            raw = await generate(session, name, prompt, text, folder)
            return normalize_output(kind, raw, text), False
        except Exception:
            pass
        try:
            raw = await generate(session, name, prompt + RETRY_HINT, text, folder)
            return normalize_output(kind, raw, text), False
        except Exception:
            source = detect_lang(text) if kind == 'translate' else ''
            target = name.split('_')[1] if kind == 'translate' and '_' in name else ''
            return fallback_output(kind, text, source=source, target=target), True

    async def business(req):
        data = await body(req)
        kind = req.path.split('/')[2]
        text = field(data,'transcript' if kind=='meeting' else 'text')
        name = kind
        target = None
        source = detect_lang(text)
        same_language = False
        if kind == 'translate':
            target = data.get('target')
            if target not in ('zh','en'):
                return fail(400,'invalid target')
            name = 'zh_en' if target=='en' else 'en_zh'
            same_language = source == target
        stamp = perf_counter()
        if kind == 'translate' and same_language:
            # P72：source 与 target 相同时不调用模型，原样返回并打 same_language。
            output = {'source': source, 'target': target,
                      'translation': text, 'same_language': True}
            degraded = False
        else:
            output, degraded = await call_model(kind, name, text)
            if kind == 'translate':
                output['source'] = output.get('source') or source
                output['target'] = target
                output['same_language'] = False
        ms = elapsed(stamp)
        if kind == 'meeting':
            idx = store.insert_meeting(
                title=optional_str(data,'title'),
                duration_ms=data.get('duration_ms'),
                asr_engine=optional_str(data,'asr_engine'),
                transcript=text,
                summary=output.get('summary',''),
                decisions=output.get('decisions',[]),
                actions=output.get('actions',[]),
                keywords=output.get('keywords',[]))
        elif kind == 'translate':
            idx = store.insert_translation(
                source_lang=output.get('source',''),
                target_lang=target,
                source_text=text,
                target_text=output.get('translation',''),
                asr_engine=optional_str(data,'asr_engine'))
        else:
            idx = store.insert_lifelog(
                raw_text=text,
                title=output.get('title',''),
                category=output.get('category'),
                tags=output.get('tags',[]),
                mood=output.get('mood',''),
                actions=output.get('actions',[]),
                asr_engine=optional_str(data,'asr_engine'))
        record = dict(output, input=text, ms=ms, degraded=degraded)
        return web.json_response(dict(record,id=idx))

    async def submit(req):
        d = await body(req)
        # 协议（wire 附录 C / metrics P79）：engine 支持 app 与 server；kind 仅 asr/tts。
        engine = d.get('engine')
        if engine not in ('app', 'server'):
            return fail(400, "engine must be 'app' or 'server'")
        kind = d.get('kind')
        if kind not in ('tts', 'asr'):
            return fail(400, "kind must be 'asr' or 'tts'")
        ref_text = field(d, 'ref_text')
        text = field(d, 'text')
        raw_item_id = d.get('item_id')
        if isinstance(raw_item_id, bool) or not isinstance(raw_item_id, (str, int, float)):
            return fail(400, 'invalid item_id')
        item_id = str(raw_item_id).strip()
        if not item_id:
            return fail(400, 'invalid item_id')
        raw_bytes = d.get('bytes')
        if isinstance(raw_bytes, bool):
            return fail(400, 'invalid bytes')
        # C2-B 实验元数据：批次 / 测试模式 / 客户端幂等键（独立列，不入 14 键 payload）。
        batch_id = optional_str(d, 'batch_id')[:80]
        test_mode = optional_str(d, 'test_mode')[:60]
        client_key = optional_str(d, 'client_key')[:200]
        # 幂等：重试/重复点击携带相同 client_key 时直接返回已落库行，不重复计入。
        if client_key:
            existed = store.find_bench_by_client_key(client_key)
            if existed is not None:
                # _bench_row_dict 出于导出契约不带 client_key，HTTP 响应显式回显，
                # 便于客户端按同一幂等键合并本地记录（避免缺字段时空键互相覆盖）。
                return web.json_response(
                    dict(existed, ok=True, duplicate=True, client_key=client_key))
        try:
            bytes_value = int(raw_bytes)
            if bytes_value < 0:
                raise ValueError
            # B8 旧客户端（不带 C2-B test_mode）保持严格契约：三项计时均为正数，
            # first_ms <= total_ms。带 C2-B 明确测试模式时，允许客观观测不到的
            # first_ms / audio_ms 为 null（如批量 WAV 无首字、端侧 TTS 无音频时长），
            # 缺失即 null，绝不用 0 或总耗时冒充。
            c2b_mode = test_mode in C2B_TEST_MODES

            def metric_optional(key, required_legacy=True):
                if key not in d or d[key] is None:
                    if c2b_mode and not (key == 'total_ms'):
                        return None
                    if required_legacy:
                        raise KeyError(key)
                    return None
                value = float(d[key])
                if not math.isfinite(value) or value <= 0:
                    raise ValueError
                return value

            total_ms = metric_optional('total_ms')
            first_ms = metric_optional('first_ms')
            audio_ms = metric_optional('audio_ms')
            if first_ms is not None and first_ms > total_ms:
                raise ValueError
            rtf = compute_rtf(total_ms, audio_ms) if audio_ms is not None else None
        except (KeyError, ValueError, TypeError, OverflowError):
            return fail(400, 'invalid metric')
        # 规范行：键集合与基线 server.csv 14 列保持一致，notes/批次不进 payload。
        row = {
            'item_id': item_id,
            'platform': optional_str(d, 'platform'),
            'device': optional_str(d, 'device'),
            'engine': engine,
            'ref_text': ref_text,
            'kind': kind,
            'model': optional_str(d, 'model'),
            'text': text,
            'first_ms': first_ms,
            'total_ms': total_ms,
            'audio_ms': audio_ms,
            'bytes': bytes_value,  # 端侧 app 按课件口径上报 0，允许
            'rtf': rtf,
            'cer': cer(ref_text, text) if kind == 'asr' else '',
        }
        notes = optional_str(d, 'notes')
        rid = store.insert_bench(
            row, notes=notes, batch_id=batch_id, test_mode=test_mode, client_key=client_key)
        return web.json_response(dict(
            row, id=rid, ok=True, notes=notes,
            batch_id=batch_id, test_mode=test_mode, client_key=client_key,
            duplicate=False))

    async def export(req):
        # C2-B：支持按批次/模式/平台/设备/引擎/类型筛选；无参数时保持 B8 全量契约。
        filter_keys = ('batch_id', 'test_mode', 'platform', 'device', 'engine', 'kind')
        filters = {k: req.query.get(k, '').strip() for k in filter_keys}
        filters = {k: v for k, v in filters.items() if v}
        all_rows = store.list_bench_rows()
        if not all_rows:
            return fail(400, 'no measurements')
        rows = store.list_bench_rows(filters) if filters else all_rows
        want = req.query.get('format', 'json')

        if filters and not rows:
            if want in ('html', 'csv'):
                return fail(400, 'no measurements for the given filters')
            return web.json_response({
                'csv': '', 'html': '', 'groups_csv': '', 'count': 0,
                'groups': [], 'missing': [], 'rows': [], 'filters': filters})

        if filters:
            # 筛选视图生成到临时目录，只把产物随本次响应返回，不覆盖全量基线报告。
            export_dir = folder / '.filter_export'
            export_dir.mkdir(parents=True, exist_ok=True)
            payloads = [_bench_payload(r) for r in rows]
            note = '，'.join(f'{k}={v}' for k, v in filters.items())
            produced = report(export_dir, payloads, title_note=note)
            if want == 'html':
                return web.Response(
                    body=(export_dir / 'server.html').read_bytes(),
                    content_type='text/html', charset='utf-8')
            if want == 'csv':
                return web.Response(
                    body=(export_dir / 'server.csv').read_bytes(),
                    content_type='text/csv', charset='utf-8',
                    headers={'Content-Disposition':
                             f'attachment; filename="compare_{folder.name}_filtered.csv"'})
            return web.json_response({
                'csv': f'compare_{folder.name}_filtered.csv',
                'html': f'compare_{folder.name}_filtered.html',
                'groups_csv': f'compare_{folder.name}_filtered_groups.csv',
                'count': len(rows),
                'groups': produced['groups'],
                'missing': produced['missing'],
                'rows': rows,
                'filters': filters,
            })

        # 无筛选：B8 原行为——全量 payload 生成 compare_<data_dir>.* 三件套。
        payloads = store.list_bench_payloads()
        produced = report(folder, payloads)
        files = {}
        for ext in ('csv', 'html'):
            dest = folder/f'compare_{folder.name}.{ext}'
            (folder/f'server.{ext}').replace(dest)
            files[ext] = dest.name
        groups_dest = folder/f'compare_{folder.name}_groups.csv'
        produced['groups_csv'].replace(groups_dest)
        if want == 'html':
            # P79：/api/bench/report?format=html 直接返回柱状图报告页
            return web.Response(
                text=(folder / files['html']).read_text(encoding='utf-8'),
                content_type='text/html', charset='utf-8')
        if want == 'csv':
            # C2-B：format=csv 直接下载 UTF-8-BOM 逐行明细 CSV（Excel 友好）。
            return web.Response(
                body=(folder / files['csv']).read_bytes(),
                content_type='text/csv', charset='utf-8',
                headers={'Content-Disposition': f'attachment; filename="{files["csv"]}"'})
        return web.json_response({
            'csv': files['csv'],
            'html': files['html'],
            'groups_csv': groups_dest.name,
            'count': len(payloads),
            'groups': produced['groups'],
            'missing': produced['missing'],
            'rows': all_rows,
            'filters': {},
        })

    # -------- B2 固定自建语料：清单 + 真实 WAV --------

    async def bench_corpus(req):
        return web.json_response({
            'source': SOURCE_NOTE,
            'self_built': True,
            'teacher_corpus': False,
            'sample_rate': 16000,
            'sample_width': 2,
            'channels': 1,
            'count': len(CORPUS_IDS),
            'items': corpus_manifest(),
        })

    async def corpus_audio(req):
        cid = req.match_info['item_id']
        if cid not in CORPUS_IDS:
            return fail(404, 'corpus item not found')
        path = WAV_DIR / f'{cid}.wav'
        if not path.is_file():
            return fail(404, 'corpus audio not built; run lab7_basic/corpus.py --build')
        return web.FileResponse(path, headers={'Content-Type': 'audio/wav'})

    # -------- B1 记录读写：GET 列表 / GET 详情 / DELETE（P70、P74） --------
    crud = {
        'meetings': (store.list_meetings, store.get_meeting, store.delete_meeting),
        'translations': (store.list_translations, store.get_translation, store.delete_translation),
        'lifelogs': (store.list_lifelogs, store.get_lifelog, store.delete_lifelog),
    }

    def parse_paging(req):
        try:
            limit = int(req.query.get('limit','50'))
            offset = int(req.query.get('offset','0'))
        except (TypeError,ValueError):
            return None, fail(400,'invalid limit or offset')
        if not (1 <= limit <= 200) or offset < 0:
            return None, fail(400,'invalid limit or offset')
        return (limit,offset), None

    async def list_records(req):
        kind = req.match_info['kind']
        lister, _, _ = crud[kind]
        paging, error = parse_paging(req)
        if error is not None:
            return error
        limit, offset = paging
        q = req.query.get('q','').strip() or None
        if kind == 'lifelogs':
            category = req.query.get('category','').strip() or None
            if category is not None and category not in CATEGORIES:
                return fail(400,'invalid category')
            items, total = lister(limit=limit, offset=offset, q=q, category=category)
        else:
            items, total = lister(limit=limit, offset=offset, q=q)
        return web.json_response({'items':items,'count':total})

    async def lifelog_stats(req):
        return web.json_response(store.lifelog_stats())

    def parse_id(req):
        try:
            return int(req.match_info['rid'])
        except (KeyError,TypeError,ValueError):
            return None

    async def get_record(req):
        kind = req.match_info['kind']
        _, getter, _ = crud[kind]
        rid = parse_id(req)
        if rid is None:
            return fail(400,'invalid id')
        item = getter(rid)
        if item is None:
            return fail(404,'record not found')
        return web.json_response(item)

    async def delete_record(req):
        kind = req.match_info['kind']
        _, _, deleter = crud[kind]
        rid = parse_id(req)
        if rid is None:
            return fail(400,'invalid id')
        if not deleter(rid):
            return fail(404,'record not found')
        return web.json_response({'ok':True,'id':rid})

    app.add_routes([web.get('/api/health',health), web.post('/api/device/say',say),
        web.post('/api/meeting/summarize',business), web.post('/api/translate',business),
        web.post('/api/lifelog/parse',business), web.post('/api/bench/submit',submit),
        web.get('/api/bench/report',export), web.get('/api/bench/corpus',bench_corpus),
        web.get('/api/bench/corpus/{item_id}/audio',corpus_audio)])

    # 静态 stats 必须在 /api/{kind}/{rid} 动态路由之前注册
    app.router.add_get('/api/lifelogs/stats', lifelog_stats)
    app.router.add_get('/api/{kind:meetings|translations|lifelogs}', list_records)
    app.router.add_get('/api/{kind:meetings|translations|lifelogs}/{rid}', get_record)
    app.router.add_delete('/api/{kind:meetings|translations|lifelogs}/{rid}', delete_record)
    return app
