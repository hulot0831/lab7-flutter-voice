"""B2 固定自建中文实验语料（8 条参考文本 + 16kHz/16bit/单声道 WAV）。

来源声明（不得冒充教师原始语料）：
- 8 条中文句子由实验者依据会议纪要 / 翻译 / 生活记录 / 指标核验场景自行编写；
- WAV 复用 lab6/server/tts.py 的 MacSayTTS，经 macOS 内置 `say`（Tingting
  普通话语音）离线合成，统一为 16kHz、16bit、单声道 PCM；
- 仅用于本机接口联调与 CER/RTF 指标验证，不是课程下发的教师原始语料。

直接生成/校验音频：
    lab6/.venv/bin/python lab7_basic/corpus.py --build
"""
from __future__ import annotations

import asyncio
import sys
import wave
from pathlib import Path

HERE = Path(__file__).resolve().parent
AIOT = HERE.parent
WAV_DIR = HERE / 'corpus' / 'wav'
SAMPLE_RATE = 16000
SAMPLE_WIDTH = 2
CHANNELS = 1

SOURCE_NOTE = (
    'B2 自建语料：8 条中文参考文本由实验者按会议纪要、翻译、生活记录与指标核验场景编写，'
    '并非教师下发的原始语料；WAV 复用 lab6 MacSayTTS（macOS say / Tingting 普通话语音）'
    '离线合成，格式为 16kHz、16bit、单声道 PCM，仅用于本机接口与 CER/RTF 联调。'
)

# 固定语料：顺序与 item_id 不可随意变更，测试与报告按此 id 追溯。
CORPUS = [
    {'item_id': 'zh_01', 'scene': '会议通知',
     'ref_text': '明天上午九点，项目组在三楼会议室讨论端侧语音实验的进度。'},
    {'item_id': 'zh_02', 'scene': '会议决议',
     'ref_text': '会议决定在周五之前完成双端指标汇总，并由组长提交实验报告。'},
    {'item_id': 'zh_03', 'scene': '会议待办',
     'ref_text': '请整理本次会议的三项待办，标明负责人和截止日期。'},
    {'item_id': 'zh_04', 'scene': '生活记录-运动',
     'ref_text': '今天晚上慢跑了五公里，用时三十二分钟，感觉比上周轻松一些。'},
    {'item_id': 'zh_05', 'scene': '生活记录-饮食',
     'ref_text': '中午和同事在食堂吃了番茄炒蛋、米饭，还喝了一碗紫菜蛋花汤。'},
    {'item_id': 'zh_06', 'scene': '翻译-科技',
     'ref_text': '人工智能正在改变移动应用的开发方式，尤其是在语音识别和实时翻译方面。'},
    {'item_id': 'zh_07', 'scene': '数字与日期',
     'ref_text': '2026年12月23日，实验室新增了8条中文测试语料和对应的参考文本。'},
    {'item_id': 'zh_08', 'scene': '语音辨析',
     'ref_text': '语音识别的准确率取决于发音、环境噪声以及麦克风与说话人的距离。'},
]

CORPUS_IDS = [item['item_id'] for item in CORPUS]


def wav_path(item_id: str) -> Path:
    return WAV_DIR / f'{item_id}.wav'


def wav_info(item_id: str) -> dict:
    """读取真实 WAV 头，返回 bytes / 时长 / 格式；文件缺失时 available=False。"""
    path = wav_path(item_id)
    if not path.is_file():
        return {'available': False, 'bytes': 0, 'duration_ms': 0.0}
    with wave.open(str(path), 'rb') as wf:
        channels, width, rate, frames = wf.getnchannels(), wf.getsampwidth(), wf.getframerate(), wf.getnframes()
    return {
        'available': True,
        'bytes': path.stat().st_size,
        'duration_ms': round(frames * 1000.0 / rate, 2),
        'channels': channels,
        'sample_width': width,
        'sample_rate': rate,
        'frames': frames,
    }


def manifest() -> list[dict]:
    items = []
    for item in CORPUS:
        info = wav_info(item['item_id'])
        items.append({
            'item_id': item['item_id'],
            'scene': item['scene'],
            'ref_text': item['ref_text'],
            'wav_url': f"/api/bench/corpus/{item['item_id']}/audio",
            **info,
        })
    return items


async def build_audio(force: bool = False) -> dict:
    """复用 lab6 MacSayTTS 合成全部 WAV；已存在且格式正确则跳过。"""
    sys.path.insert(0, str(AIOT / 'lab6'))
    from server.tts import MacSayTTS  # 复用既有离线合成能力，不重新下载模型

    WAV_DIR.mkdir(parents=True, exist_ok=True)
    tts = MacSayTTS({'say_voice': 'Tingting'})
    built, skipped = [], []
    for item in CORPUS:
        cid, text = item['item_id'], item['ref_text']
        path = wav_path(cid)
        if not force and path.is_file():
            info = wav_info(cid)
            if (info.get('channels'), info.get('sample_width'), info.get('sample_rate')) == (
                    CHANNELS, SAMPLE_WIDTH, SAMPLE_RATE) and info.get('frames', 0) > 0:
                skipped.append(cid)
                continue
        pcm = b''.join([chunk async for chunk in tts.stream(text)])
        if not pcm:
            raise RuntimeError(f'TTS 合成失败：{cid}')
        with wave.open(str(path), 'wb') as wf:
            wf.setnchannels(CHANNELS)
            wf.setsampwidth(SAMPLE_WIDTH)
            wf.setframerate(SAMPLE_RATE)
            wf.writeframes(pcm)
        built.append(cid)
    return {'built': built, 'skipped': skipped, 'dir': str(WAV_DIR)}


def main() -> int:
    force = '--force' in sys.argv
    result = asyncio.run(build_audio(force=force))
    print('corpus dir:', result['dir'])
    print('built:', ','.join(result['built']) or '(none)')
    print('skipped:', ','.join(result['skipped']) or '(none)')
    for entry in manifest():
        print(entry['item_id'], entry['bytes'], entry['duration_ms'], 'ms', entry['ref_text'][:18])
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
