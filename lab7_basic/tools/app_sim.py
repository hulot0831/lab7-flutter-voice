#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""B3 手机客户端模拟器：对【实际运行】的 Lab7 服务跑通四条业务链路。

⚠️ 本工具是 PC 上的 HTTP/WS 客户端模拟器，不是真实手机，也不代表 Flutter 或
   三套原生客户端已经完成；写入 bench_runs 的 app 端数据带有 app-sim /
   SIMULATED 标识，不得在实验报告中写成真机实测。

四条链路（--all 全部执行）：
  1) 会议：POST /api/meeting/summarize → GET /api/meetings/{id} 回读；
  2) 翻译：中→英、英→中、同语言短路（same_language）+ 列表；
  3) 生活记录：POST /api/lifelog/parse（枚举/数组校验）→ 详情 + 统计；
  4) 语音对比：取语料 → /api/tts 合成 → /api/asr?format=wav 识别 →
     双端（server 实测 + 明确标注 SIMULATED 的 app 行）/api/bench/submit →
     GET /api/bench/report 导出。

附加探测：POST /api/device/say（可选 --device-id）；无设备时 delivered=0 属 B10 正常。

用法：
  cd <repo>
  lab6/.venv/bin/python lab7_basic/tools/app_sim.py --all
  lab6/.venv/bin/python lab7_basic/tools/app_sim.py --all --base http://127.0.0.1:8776
"""
from __future__ import annotations

import argparse
import asyncio
import io
import json
import sys
import wave

from aiohttp import ClientSession, ClientTimeout

PASS = 0
FAILURES = []
INFOS = []


def check(label, condition, detail=''):
    global PASS
    if condition:
        PASS += 1
        print('APP_SIM  PASS  ' + label, flush=True)
    else:
        FAILURES.append((label, detail))
        print('APP_SIM  FAIL  ' + label + ('  | ' + str(detail)[:240] if detail else ''),
              flush=True)


def info(label, detail=''):
    INFOS.append((label, detail))
    print('APP_SIM  INFO  ' + label + ('  | ' + str(detail)[:240] if detail else ''),
          flush=True)


def wrap_wav(pcm: bytes) -> bytes:
    buf = io.BytesIO()
    with wave.open(buf, 'wb') as wf:
        wf.setparams((1, 2, 16000, 0, 'NONE', 'not compressed'))
        wf.writeframes(pcm)
    return buf.getvalue()


class AppSim:
    def __init__(self, base: str, device_id: str | None):
        self.base = base.rstrip('/')
        self.device_id = device_id
        self.http: ClientSession | None = None

    async def __aenter__(self):
        self.http = ClientSession(timeout=ClientTimeout(total=180))
        return self

    async def __aexit__(self, *exc):
        await self.http.close()

    async def post_json(self, path, payload):
        async with self.http.post(self.base + path, json=payload) as resp:
            body = await resp.json(content_type=None)
            return resp.status, body

    async def get_json(self, path):
        async with self.http.get(self.base + path) as resp:
            body = await resp.json(content_type=None)
            return resp.status, body

    # ---------- 链路 1：会议 ----------

    async def flow_meeting(self):
        print('\n--- 链路 1/4：会议纪要 ---', flush=True)
        transcript = ('今天上午项目组开了端侧语音实验联调会。第一，服务端固定使用 8776 与 8775 两个端口；'
                      '第二，设备播报采用 tts_start、PCM 二进制帧和 tts_end 的协议；'
                      '第三，周五前由服务端负责人完成 B1 到 B10 自检，硬件组安排真机回归。')
        status, body = await self.post_json('/api/meeting/summarize', {
            'title': 'app_sim 联调周会', 'transcript': transcript, 'asr_engine': 'app-sim'})
        check('会议 POST 返回 200', status == 200, (status, body))
        mid = body.get('id')
        check('会议返回 id', isinstance(mid, int), body)
        check('summary 非空字符串', isinstance(body.get('summary'), str) and bool(body['summary']),
              body.get('summary'))
        check('decisions 为数组', isinstance(body.get('decisions'), list))
        check('actions 为数组且含 task/owner/due',
              isinstance(body.get('actions'), list)
              and (not body['actions'] or all(
                  {'task', 'owner', 'due'} <= set(a) for a in body['actions'])),
              body.get('actions'))
        check('keywords 为数组', isinstance(body.get('keywords'), list))
        check('返回 degraded 标志', 'degraded' in body and isinstance(body['degraded'], bool),
              body.get('degraded'))
        info('会议纪要 degraded=%s' % body.get('degraded'),
             '；'.join(body.get('decisions', [])[:2]))

        status2, detail = await self.get_json(f'/api/meetings/{mid}')
        check('会议详情 GET 200 且 id 一致',
              status2 == 200 and detail.get('id') == mid
              and bool(detail.get('summary')), (status2, detail)[:1] if False else (status2, detail.get('id')))

    # ---------- 链路 2：翻译 ----------

    async def flow_translate(self):
        print('\n--- 链路 2/4：中英翻译 ---', flush=True)
        status, zh_en = await self.post_json('/api/translate', {
            'text': '请问最近的地铁站怎么走？', 'target': 'en', 'asr_engine': 'app-sim'})
        check('中→英 POST 200', status == 200, (status, zh_en))
        check('中→英 target=en 且译文非空',
              zh_en.get('target') == 'en' and bool(str(zh_en.get('translation', '')).strip()),
              zh_en)
        check('中→英返回 id', isinstance(zh_en.get('id'), int))
        info('中→英译文', zh_en.get('translation'))

        status, en_zh = await self.post_json('/api/translate', {
            'text': 'The laboratory opens at nine tomorrow morning.', 'target': 'zh'})
        has_cjk = any('一' <= ch <= '鿿' for ch in str(en_zh.get('translation', '')))
        check('英→中 POST 200', status == 200, (status, en_zh))
        check('英→中 target=zh 且含中文字符', en_zh.get('target') == 'zh' and has_cjk,
              en_zh.get('translation'))
        info('英→中译文', en_zh.get('translation'))

        status, same = await self.post_json('/api/translate', {
            'text': '今天天气很好，适合联调。', 'target': 'zh'})
        check('同语言 zh→zh 短路 same_language=True',
              status == 200 and same.get('same_language') is True
              and same.get('translation') == '今天天气很好，适合联调。', same)

        status, listing = await self.get_json('/api/translations?limit=10')
        check('翻译列表 GET 200 且 items 为数组',
              status == 200 and isinstance(listing.get('items'), list)
              and listing.get('count', 0) >= 3, (status, listing.get('count')))

    # ---------- 链路 3：生活记录 ----------

    async def flow_lifelog(self):
        print('\n--- 链路 3/4：生活记录 ---', flush=True)
        status, body = await self.post_json('/api/lifelog/parse', {
            'text': '今天晚上在操场慢跑了五公里，用时三十分钟，心情很好。'})
        check('生活记录 POST 200', status == 200, (status, body))
        lid = body.get('id')
        check('生活记录返回 id', isinstance(lid, int), body)
        check('title 非空', isinstance(body.get('title'), str) and bool(body['title']),
              body.get('title'))
        categories = {'工作', '学习', '健康', '家庭', '财务', '旅行', '其他'}
        check('category 落在七分类枚举内', body.get('category') in categories, body.get('category'))
        check('tags 为数组', isinstance(body.get('tags'), list), body.get('tags'))
        check('actions 为数组', isinstance(body.get('actions'), list))
        info('生活记录分类=%s 标题=%s' % (body.get('category'), body.get('title')))

        status, detail = await self.get_json(f'/api/lifelogs/{lid}')
        check('生活记录详情 GET 200 且 id 一致',
              status == 200 and detail.get('id') == lid, (status, detail.get('id')))

        status, stats = await self.get_json('/api/lifelogs/stats')
        check('生活记录统计 GET 200', status == 200 and isinstance(stats, dict),
              (status, str(stats)[:160]))

    # ---------- 链路 4：语音对比 ----------

    async def flow_voice(self):
        print('\n--- 链路 4/4：语音对比（TTS→ASR→双端 submit→report） ---', flush=True)
        status, corpus = await self.get_json('/api/bench/corpus')
        check('语料清单 GET 200 且 count=8',
              status == 200 and corpus.get('count') == 8
              and len(corpus.get('items', [])) == 8, (status, corpus.get('count')))
        item = corpus['items'][0]
        cid, ref = item['item_id'], item['ref_text']
        info('选用语料', f'{cid} {ref}')

        # 4.1 服务器 TTS（真实模式=Tingting；mock 模式=确定性正弦）
        async with self.http.post(self.base + '/api/tts', json={'text': ref}) as resp:
            tts_status = resp.status
            pcm = await resp.read()
            headers = {k.lower(): v for k, v in resp.headers.items()}
        check('TTS POST 200 且返回非空 PCM(偶数长度)',
              tts_status == 200 and len(pcm) > 0 and len(pcm) % 2 == 0,
              (tts_status, len(pcm)))
        for h in ('x-tts-first-ms', 'x-tts-ms', 'x-audio-ms', 'x-rtf'):
            check(f'TTS 响应头 {h} 存在', h in headers, headers.get(h))
        first_ms = float(headers.get('x-tts-first-ms', 0) or 0)
        total_ms = float(headers.get('x-tts-ms', 0) or 0)
        audio_ms = float(headers.get('x-audio-ms', 0) or 0)
        info('TTS 指标', f'first={first_ms}ms total={total_ms}ms audio={audio_ms}ms bytes={len(pcm)}')

        # 4.2 服务器一次性 ASR（把 PCM 包成 WAV）
        wav = wrap_wav(pcm)
        async with self.http.post(self.base + '/api/asr?format=wav', data=wav,
                                  headers={'Content-Type': 'audio/wav'}) as resp:
            asr_status = resp.status
            asr = await resp.json(content_type=None)
        check('ASR POST 200 且文本非空',
              asr_status == 200 and bool(str(asr.get('text', '')).strip()),
              (asr_status, asr))
        for key in ('ms', 'audio_ms', 'rtf', 'bytes'):
            check(f'ASR 响应含 {key}', key in asr, asr)
        info('ASR 识别结果', asr.get('text'))

        # 4.3 上报 server 端 ASR 实测行（真实经过 /api/tts + /api/asr）
        server_row = {
            'engine': 'server', 'kind': 'asr', 'item_id': cid,
            'platform': 'python-app-sim', 'device': 'app_sim_http_client',
            'ref_text': ref, 'text': asr['text'],
            'first_ms': max(float(asr['ms']), 0.001), 'total_ms': max(float(asr['ms']), 0.001),
            'audio_ms': float(asr['audio_ms']), 'bytes': int(asr['bytes']),
            'model': 'server /api/asr (Sherpa or mock)',
            'notes': 'tools/app_sim.py 模拟手机客户端：经服务器 TTS→WAV→/api/asr 往返的实测行',
        }
        status, submitted = await self.post_json('/api/bench/submit', server_row)
        check('submit server/asr 200 且返回 id', status == 200 and isinstance(submitted.get('id'), int),
              (status, submitted))
        check('server/asr CER 已由服务端计算', 'cer' in submitted, submitted.get('cer'))

        # 4.4 上报 server 端 TTS 行（kind=tts，CER 留空）
        tts_row = {
            'engine': 'server', 'kind': 'tts', 'item_id': cid + '-tts',
            'platform': 'python-app-sim', 'device': 'app_sim_http_client',
            'ref_text': ref, 'text': ref,
            'first_ms': max(first_ms, 0.001), 'total_ms': max(total_ms, first_ms, 0.001),
            'audio_ms': max(audio_ms, 0.001), 'bytes': len(pcm),
            'model': 'server /api/tts (say Tingting or mock-sine)',
            'notes': 'tools/app_sim.py TTS 计时响应头实测行',
        }
        status, tts_submitted = await self.post_json('/api/bench/submit', tts_row)
        check('submit server/tts 200', status == 200 and tts_submitted.get('ok') is True,
              (status, tts_submitted))

        # 4.5 明确标注 SIMULATED 的 app（端侧）行：真实手机未接入，不冒充实测
        simulated_app_text = ref.replace('明天上午', '今天下午', 1)
        if simulated_app_text == ref:
            simulated_app_text = ref[:-1] + '。' if ref.endswith('。') else ref + '。'
        app_row = {
            'engine': 'app', 'kind': 'asr', 'item_id': cid,
            'platform': 'android-app-sim', 'device': 'app_sim_ondevice_SIMULATED',
            'ref_text': ref, 'text': simulated_app_text,
            'first_ms': 120.0, 'total_ms': 120.0,
            'audio_ms': float(asr['audio_ms']), 'bytes': 0,
            'model': 'SIMULATED-on-device-engine',
            'notes': ('SIMULATED by tools/app_sim.py — 非真实手机/端侧引擎测量；'
                      '仅用于演示 app 端 payload（bytes=0）与双端报告分组。'),
        }
        status, app_submitted = await self.post_json('/api/bench/submit', app_row)
        check('submit app/asr(SIMULATED) 200', status == 200 and app_submitted.get('ok') is True,
              (status, app_submitted))
        check('app 行 bytes=0 且 CER 非负',
              app_submitted.get('bytes') == 0 and isinstance(app_submitted.get('cer'), (int, float)),
              app_submitted.get('cer'))

        # 4.6 导出双端报告
        status, report = await self.get_json('/api/bench/report')
        check('report GET 200 且 count≥3',
              status == 200 and report.get('count', 0) >= 3, (status, report))
        raw_groups = report.get('groups') or []
        if isinstance(raw_groups, dict):
            group_engines = set(raw_groups.keys())
        else:
            group_engines = {str(g.get('engine')) for g in raw_groups if isinstance(g, dict)}
        check('报告分组包含 app 与 server',
              {'app', 'server'} <= group_engines, sorted(group_engines))
        check('报告返回 csv/html/groups_csv 文件名',
              all(report.get(k) for k in ('csv', 'html', 'groups_csv')), report)
        info('报告文件', f"{report.get('csv')} / {report.get('html')} / {report.get('groups_csv')}")
        info('分组统计', json.dumps(raw_groups, ensure_ascii=False)[:400])

    # ---------- 附加：设备联动探测 ----------

    async def flow_device_probe(self):
        print('\n--- 附加：POST /api/device/say 设备联动探测 ---', flush=True)
        payload = {'text': 'app_sim 设备联动探测：手机生成，服务器合成，设备播放。'}
        if self.device_id:
            payload['deviceId'] = self.device_id
        status, body = await self.post_json('/api/device/say', payload)
        check('device/say HTTP 200 且含 delivered',
              status == 200 and isinstance(body.get('delivered'), int), (status, body))
        if body.get('delivered'):
            info('设备投递成功', json.dumps(body, ensure_ascii=False)[:400])
        else:
            info('当前无真实/模拟设备在线 → delivered=0（符合 B10 无设备断言）',
                 body.get('reason'))


async def run(args) -> int:
    print('=' * 78)
    print('APP_SIM — 手机客户端模拟器（PC HTTP 客户端，不是真实手机验收）')
    print('目标服务: ' + args.base)
    print('=' * 78)
    async with AppSim(args.base, args.device_id) as sim:
        # 先确认服务可达并打印模式，避免把连接错误误记为业务失败
        try:
            status, health = await sim.get_json('/api/health')
        except Exception as exc:  # noqa: BLE001
            print('APP_SIM  FATAL 无法连接服务 %s: %r' % (args.base, exc), flush=True)
            print('请先启动: lab6/.venv/bin/python lab7_basic/main.py --mock', flush=True)
            return 2
        if status != 200:
            print('APP_SIM  FATAL /api/health 非 200: %s' % status, flush=True)
            return 2
        print('APP_SIM  health: mode=%s engines.llm=%s device_enabled=%s devices=%d'
              % (health.get('mode'), (health.get('engines') or {}).get('llm'),
                 health.get('device_enabled'), health.get('device_count', 0)), flush=True)

        await sim.flow_meeting()
        await sim.flow_translate()
        await sim.flow_lifelog()
        await sim.flow_voice()
        await sim.flow_device_probe()

    total = PASS + len(FAILURES)
    print('\n' + '=' * 78)
    print('APP_SIM TOTAL=%d PASS=%d FAIL=%d' % (total, PASS, len(FAILURES)))
    if FAILURES:
        for label, detail in FAILURES:
            print('APP_SIM FAILED:', label, '|', detail)
    print('提醒: app_sim 是客户端模拟器；SIMULATED app 行不是真实手机测量。')
    print('=' * 78)
    return 1 if FAILURES else 0


def main():
    parser = argparse.ArgumentParser(description='Lab7 B3 手机客户端模拟器（四条业务链路）')
    parser.add_argument('--all', action='store_true', help='执行全部四条链路（当前默认即全部）')
    parser.add_argument('--base', default='http://127.0.0.1:8776', help='APP 服务基址')
    parser.add_argument('--device-id', default=None, help='可选：定向播报的设备 id')
    args = parser.parse_args()
    return asyncio.run(run(args))


if __name__ == '__main__':
    sys.exit(main())
