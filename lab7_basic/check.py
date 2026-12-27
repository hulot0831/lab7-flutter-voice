"""Independent B1–B10 checks against local HTTP/WS endpoints."""
import asyncio
import csv
import json
import sys
import traceback
from datetime import datetime
from pathlib import Path
from aiohttp.test_utils import TestClient, TestServer
from api import build, BASELINE
from run import dump, cer
from tasks import CATEGORIES, local_model, validate

RUNS = Path(__file__).resolve().parent/'runs'
SOURCE = RUNS.parent/'fixtures'


async def checks(client, folder):
    source = json.loads((SOURCE/'tasks.json').read_text())
    wav = (SOURCE.parent/'corpus/wav/zh_01.wav').read_bytes()
    results = {}

    async def call(path, status=200, **kwargs):
        async with client.request('POST' if kwargs else 'GET','/api/'+path,**kwargs) as r:
            payload = await r.json()
            assert r.status == status, (path,r.status,payload)
            return payload

    async def health():
        h = await call('health')
        assert all(h['engines'][k] for k in ('asr','tts','llm'))
        assert h['protocol_version'] and h['device_port']==8775 and not h['devices']
        return h

    async def batch():
        import wave
        with wave.open(str(SOURCE.parent/'corpus/wav/zh_01.wav')) as w:
            size = w.getnframes()*2
        data = await call('asr?format=wav',data=wav)
        assert data['text'].strip() and data['bytes']==size and data['audio_ms']==size/32
        assert data['ms']>0 and abs(data['ms']/data['audio_ms']-data['rtf'])<1e-5
        return data

    async def stream():
        import wave
        with wave.open(str(SOURCE.parent/'corpus/wav/zh_01.wav')) as w:
            pcm = w.readframes(w.getnframes())
        events = []
        async with client.ws_connect('/ws/asr') as ws:
            await ws.send_json(dict(type='start',sample_rate=16000))
            events.append(await ws.receive_json(timeout=5))
            assert events[0]['type']=='ready'
            for pos in range(0,len(pcm),640):
                await ws.send_bytes(pcm[pos:pos+640].ljust(640,b'\0'))
            await ws.send_json(dict(type='stop'))
            while events[-1]['type']!='final':
                events.append(await ws.receive_json(timeout=10))
        assert events[-1]['text'].strip()
        assert any(e['type'] in ('segment','partial') and e['text'] for e in events[1:-1])
        return events

    async def synthesis():
        async with client.post('/api/tts',json={'text':source['zh_en']['input']}) as r:
            audio = await r.read()
            assert r.status==200 and audio and not len(audio)%2 and r.content_type=='application/octet-stream'
            heads = {k:float(r.headers[k]) for k in ('X-TTS-First-Ms','X-TTS-Ms','X-Audio-Ms','X-RTF')}
            assert 0<heads['X-TTS-First-Ms']<=heads['X-TTS-Ms']
            assert heads['X-Audio-Ms']==len(audio)/32 and heads['X-RTF']>0
            (folder/'B4.pcm').write_bytes(audio)
            return heads

    # B1：原 records(JSON) 表已拆为 P74 四张表，落库结果改由详情接口读回断言
    collections = {'meeting':'meetings','translate':'translations','lifelog':'lifelogs'}
    array_fields = {'meeting':('decisions','actions','keywords'),
                    'translate':(), 'lifelog':('tags','actions')}

    async def business(name,path,**data):
        value = await call(path,json=data)
        validate(name,value)
        detail = await call(f'{collections[name]}/{value["id"]}')
        assert detail['id'] == value['id']
        for key in array_fields[name]:
            assert isinstance(detail[key],list), (name,key,detail[key])
        if name == 'meeting':
            assert detail['summary'] == value['summary']
        elif name == 'translate':
            assert detail['target_text'] == value['translation']
            assert detail['target_lang'] == data['target']
        else:
            assert detail['title'] == value['title']
            assert detail['category'] in CATEGORIES
        return value

    async def translate():
        return [await business(n,'translate',text=source[n]['input'],target=n[-2:])
                for n in ('zh_en','en_zh')]

    async def bench():
        with (SOURCE/'server.csv').open(encoding='utf-8-sig') as f:
            rows = list(csv.DictReader(f))
        assert len(rows)==6 and cer('今天开会','今天散会')==0.25
        for row in rows:
            payload = {k:v for k,v in row.items() if k not in ('cer','rtf')}
            measured = await call('bench/submit',json=payload)
            assert str(measured['cer'])==row['cer'] and float(row['rtf'])==measured['rtf']
        files = await call('bench/report')
        with (folder/files['csv']).open(encoding='utf-8-sig') as f:
            exported = list(csv.DictReader(f))
        assert files['count']==len(exported)==6
        assert all(a==b for a,b in zip(rows,exported))
        assert (folder/files['html']).read_text().count('<meter')==6
        return dict(files,source=BASELINE,cer_test=0.25)

    async def bad():
        errors = [await call('translate',400,json=dict(target='xx',text='测试')),
                  await call('meeting/summarize',400,json={}),
                  await call('lifelog/parse',400,data=b'{'),
                  await call('unknown',404)]
        assert all(e['error'] and e['code']==n for e,n in zip(errors,[400,400,400,404]))
        return errors

    async def device():
        d = await call('device/say',json=dict(text='测试'))
        assert d['delivered']==0 and not (await call('health'))['devices']
        return d

    jobs = [health,batch,stream,synthesis,
            lambda:business('meeting','meeting/summarize',transcript=source['meeting']['input']),
            translate,lambda:business('lifelog','lifelog/parse',text=source['lifelog']['input']),
            bench,bad,device]
    for i,job in enumerate(jobs,1):
        name = f'B{i}'
        try:
            dump(folder/(name+'.json'),await job())
            results[name] = 'PASS'
        except Exception:
            (folder/(name+'.err')).write_text(traceback.format_exc())
            results[name] = 'FAIL'
        print(name,results[name],flush=True)
        (folder/'status.txt').write_text('Lab7 本地兼容自检 | 设备通道关闭 | B8 数据源 '+BASELINE+'\n'+
                                         '\n'.join(f'{k} {v}' for k,v in results.items())+'\n')
    return int('FAIL' in results.values())


async def main():
    folder = RUNS/('B_'+datetime.now().strftime('%Y%m%d-%H%M%S-%f'))
    folder.mkdir(parents=True)
    print('Lab7 本地兼容自检',folder,flush=True)
    try:
        async with local_model(folder) as session:
            async with TestClient(TestServer(await build(folder,session))) as client:
                return await checks(client,folder)
    except Exception:
        (folder/'startup.err').write_text(traceback.format_exc())
        print('启动失败，见 startup.err')
        return 1


if __name__=='__main__':
    if not __debug__:
        sys.exit('请关闭 Python 优化模式后执行自检')
    sys.exit(asyncio.run(main()))
