"""Run local text tasks directly against llama.cpp without starting either design gateway."""
import asyncio
import shutil
import json
import re
import socket
import sqlite3
import subprocess
import traceback
from contextlib import asynccontextmanager, closing

from aiohttp import ClientError, ClientSession, ClientTimeout
from voice import ROOT

MODEL = 'Qwen3.5-2B-Q4_K_M.gguf'
CATEGORIES = '工作 学习 健康 家庭 财务 旅行 其他'.split()

_JSON_FENCE = re.compile(r'```(?:json|JSON)?\s*(.*?)\s*```', re.S)


def extract_json_object(content):
    """从模型输出提取 JSON 对象：直接解析 → ```json 围栏 → 平衡花括号截取。"""
    if isinstance(content, (dict, list)):
        return content
    if not isinstance(content, str) or not content.strip():
        raise ValueError('模型输出为空或不是文本')
    text = content.strip()
    try:
        return json.loads(text)
    except json.JSONDecodeError:
        pass
    fence = _JSON_FENCE.search(text)
    if fence:
        try:
            return json.loads(fence.group(1).strip())
        except json.JSONDecodeError:
            pass
    start = text.find('{')
    if start >= 0:
        depth = 0
        in_str = False
        escape = False
        for i in range(start, len(text)):
            ch = text[i]
            if in_str:
                if escape:
                    escape = False
                elif ch == '\\':
                    escape = True
                elif ch == '"':
                    in_str = False
                continue
            if ch == '"':
                in_str = True
            elif ch == '{':
                depth += 1
            elif ch == '}':
                depth -= 1
                if depth == 0:
                    return json.loads(text[start:i + 1])
    raise ValueError('模型输出中未找到可解析的 JSON 对象')


@asynccontextmanager
async def local_model(folder):
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        port = s.getsockname()[1]
    cmd = [shutil.which('llama-server') or str(ROOT/'.tools/llama/bin/llama-server'), '-m', str(ROOT/'models'/MODEL),
           '--alias', 'qwen3.5-2b', '--host', '127.0.0.1', '--port', str(port),
           '-c', '2048', '-ngl', '99', '--no-webui', '-np', '1']
    with (folder/'llama.log').open('w') as log:
        proc = subprocess.Popen(cmd, stdout=log, stderr=subprocess.STDOUT)
        try:
            async with ClientSession(f'http://127.0.0.1:{port}', timeout=ClientTimeout(total=60)) as session:
                for _ in range(60):
                    if proc.poll() is not None:
                        raise RuntimeError('llama-server exited, see llama.log')
                    try:
                        async with session.get('/health', timeout=2) as check:
                            if check.status == 200:
                                break
                    except (ClientError, TimeoutError):
                        pass
                    await asyncio.sleep(0.5)
                else:
                    raise TimeoutError('llama-server startup')
                yield session
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()


def validate(name, result):
    if name == 'meeting':
        assert result['summary'].strip()
        assert all(isinstance(result[k], list) for k in ('decisions','actions','keywords'))
        assert result['actions'] and all({'task','owner','due'} <= a.keys() for a in result['actions'])
    elif name == 'lifelog':
        assert result['title'].strip() and result['category'] in CATEGORIES
        assert isinstance(result['tags'], list) and isinstance(result['actions'], list)
    else:
        src, dst = name.split('_')
        assert result['source'] == src and result['target'] == dst
        assert re.search('[一-鿿]' if dst == 'zh' else '[A-Za-z]', result['translation'])


async def generate(session, name, prompt, text, folder):
    # B3 实测：会议 JSON（summary+decisions+多条 actions+keywords）在 384 tokens
    # 下会被截断成非法 JSON 并触发降级；按任务给足预算。翻译/短记录维持 384。
    token_budget = {'meeting': 1024, 'lifelog': 512}.get(name, 384)
    for attempt in (1, 2):
        body = dict(model='qwen3.5-2b', temperature=0, max_tokens=token_budget,
                    chat_template_kwargs={'enable_thinking': False},
                    response_format={'type': 'json_object'},
                    messages=[dict(role='system', content='只输出一个合法 JSON 对象。'+prompt),
                              dict(role='user', content=text)])
        # 限制语言字段，避免模型将译文写入 target 而漏掉 translation。
        if name in ('en_zh', 'zh_en'):
            src, dst = name.split('_')
            schema = dict(type='object', additionalProperties=False,
                          properties=dict(source=dict(type='string', enum=[src]),
                                          target=dict(type='string', enum=[dst]),
                                          translation=dict(type='string', minLength=1)),
                          required=['source', 'target', 'translation'])
            body['response_format'] = dict(type='json_schema',
                                           json_schema=dict(name='translation', schema=schema))
        async with session.post('/v1/chat/completions', json=body) as res:
            res.raise_for_status()
            content = (await res.json())['choices'][0]['message']['content']
        (folder/f'{name}-{attempt}.txt').write_text(content or '')
        try:
            result = extract_json_object(content)
            # B3 真实 Qwen3.5-2B 实测：会议 JSON 其余字段合法但偶发漏掉
            # keywords 键。与 api.normalize_output 的容错对齐：缺键补空数组，
            # 避免整次会议业务因一个可默认字段被打入 degraded 降级。
            if name == 'meeting' and isinstance(result, dict):
                result.setdefault('keywords', [])
            validate(name, result)
            return result
        except (AssertionError, ValueError, TypeError, KeyError, AttributeError):
            if attempt == 2:
                raise
            prompt += '请严格按指定字段、语言代码和数组类型输出，不得遗漏。'


async def run_tasks(folder):
    def source(i, fallback):
        path = folder/f'{i}.json'
        if path.exists():
            text = json.loads(path.read_text())['stream'][-1]['text']
            if text:
                return text, 'Sherpa'
        return fallback, 'text'

    translation = '检测原文语种，翻译为另一种语言。source 和 target 必须用 zh 或 en，translation 为译文字符串。'
    jobs = [
        ('meeting', '生成会议纪要，字段 summary 字符串，decisions 和 keywords 为字符串数组，actions 为含 task、owner、due 的对象数组。', *source(1,'今天开会决定由小王周五前提交实验报告。')),
        ('zh_en', translation, *source(2,'请问去图书馆的路怎么走？')),
        ('en_zh', translation, 'The library opens at nine tomorrow morning.', 'text'),
        ('lifelog','整理生活记录，字段 title、category、mood 为字符串，tags 和 actions 为数组。category 只能选择一个：'+'、'.join(CATEGORIES), *source(3,'今天晚上在公园跑步三十分钟，心情很好。'))]
    summary, records = [], {}
    async with local_model(folder) as session:
        with closing(sqlite3.connect(folder/'tasks.sqlite')) as db:
            db.execute('CREATE TABLE records (name TEXT PRIMARY KEY, data TEXT NOT NULL)')
            for name, prompt, text, source_type in jobs:
                try:
                    output = await generate(session, name, prompt, text, folder)
                    item = dict(model=MODEL, source_type=source_type, input=text, output=output)
                    with db:
                        db.execute('INSERT INTO records VALUES (?,?)', (name,json.dumps(item,ensure_ascii=False)))
                    records[name] = item
                    summary.append(name+' OK')
                except Exception:
                    (folder/f'{name}.err').write_text(traceback.format_exc())
                    summary.append(name+' FAIL')
    with closing(sqlite3.connect(folder/'tasks.sqlite')) as db:
        assert {k:json.loads(v) for k,v in db.execute('SELECT * FROM records')} == records
    (folder/'tasks.json').write_text(json.dumps(records, ensure_ascii=False, indent=2))
    return summary
