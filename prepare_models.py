"""下载或导入本地 Sherpa 模型，按 model.sha256 校验并同步到服务端与 Flutter。"""
from pathlib import Path
import sys,hashlib,urllib.request
root=Path(__file__).resolve().parent
dest=[root/'lab6/models/sherpa',root/'lab7_basic/app/assets/sherpa']
base='https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-streaming-zipformer-zh-14M-2023-02-23.tar.bz2'
def install():
    files={line.split()[1]:line.split()[0] for line in (root/'model.sha256').read_text().splitlines()}
    if len(sys.argv)>1:
        data={n:(Path(sys.argv[1])/n).read_bytes() for n in files}
    else:
        import tarfile,tempfile
        with tempfile.TemporaryDirectory() as folder:
            archive=Path(folder)/'model.tar.bz2'
            import subprocess
            subprocess.run(["curl","-fLsS","--retry","2",base,"-o",str(archive)],check=True)
            with tarfile.open(archive) as tar:
                data={Path(m.name).name:tar.extractfile(m).read() for m in tar if m.isfile() and Path(m.name).name in files}
    for name,digest in files.items():
        if name not in data or hashlib.sha256(data[name]).hexdigest()!=digest:
            raise ValueError('模型不匹配 '+name)
    for folder in dest:
        folder.mkdir(parents=True,exist_ok=True)
        for n,b in data.items():
            (folder/n).write_bytes(b)
        print('已校验并安装',folder.relative_to(root))
if __name__=='__main__': install()
