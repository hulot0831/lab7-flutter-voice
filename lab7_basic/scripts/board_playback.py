"""Expose only the Lab6 board websocket. Business endpoints stay on loopback."""
import asyncio,sys,json,time,re
from pathlib import Path
from aiohttp import web,ClientSession
root=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(root))
from service import running_stack
from devices import build_device_app

async def run(host):
    stamp=time.strftime('%Y%m%d-%H%M%S')
    folder=root/'evidence'/'board'/stamp
    folder.mkdir(parents=True)
    async with running_stack(mode='real',data_dir=root/'runtime'/('board_'+stamp)) as stack:
        device=build_device_app(stack.registry,stack.gateway)
        handler=next(r.handler for r in device.router.routes() if r.method=='GET' and r.resource.canonical=='/ws')
        app=web.Application()
        app.router.add_get('/',handler)
        runner=web.AppRunner(app,access_log=None)
        await runner.setup()
        try:
            await web.TCPSite(runner,host,8765).start()
            print('waiting for one ESP32-S3',flush=True)
            for _ in range(100):
                ids=stack.registry.ids()
                if ids:break
                await asyncio.sleep(1)
            if len(ids)!=1 or not re.fullmatch('esp32s3-[a-fA-F0-9]+',ids[0]):raise RuntimeError('Expected one ESP32-S3')
            async with ClientSession() as client:
                for name,phrase in [('meeting','会议决定由小王在周五前提交实验报告。'),('translation','明天上午九点图书馆开门。')]:
                    async with client.post('http://127.0.0.1:8776/api/device/say',json={'text':phrase,'deviceId':ids[0]}) as res:
                        obj=await res.json()
                        log=json.dumps(dict(text=phrase,response=obj),ensure_ascii=False,indent=2).replace(ids[0],'esp32s3-redacted')
                        (folder/(name+'.json')).write_text(log)
                        print(log,flush=True)
                        if obj.get('delivered')!=1 or not obj['results'][0].get('playback_done'):raise RuntimeError('No playback receipt')
                    await asyncio.sleep(2)
        finally:
            await runner.cleanup()
if __name__=='__main__': asyncio.run(run(sys.argv[1]))
