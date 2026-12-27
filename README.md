# Lab 7 · Voice Lab 跨平台语音应用

同一套 Flutter 代码在荣耀 30、iPhone 15 和 macOS 上运行。会议页把录音转写为可编辑文本，再提取决议和行动项。翻译页支持中英互译与朗读。生活页提供结构化记录和检索。对比页与设置页用于测试语音引擎及授权回退。

[逐文件说明](FILES.md) · [验收与演示](DEMO.md) · [接口协议](lab7_basic/protocol_app.md) · [原生工程与四端对照](lab7_basic/native/README.md) · [实验数据](reports/) · [实测截图](demo/)

[附录汇总](附录汇总/README.md) · 附录1～11 按正文编号列出双端数据、原生验证、服务自检、真板回执和断网听感。

[图 6 完整报告](reports/compare_iphone_all_24.html)（下载后用浏览器打开） · [逐行数据](reports/compare_iphone_all_24.csv) · [八组同音频对照](reports/compare_iphone_asr.html)

全量报告包含额外两条专项记录。计算同音频字错误率时只使用八组配对数据。归档 HTML 已修正旧版 Mac 预实验说明，表格和图表保持原样。


| 目录 | 内容 |
|---|---|
| [lab7_basic/app](lab7_basic/app) | Flutter 五页界面、音频流、端侧识别和测试。平台目录按脚本重建 |
| [lab7_basic](lab7_basic) | Python 服务、SQLite、设备网关、固定语料、启动和自检脚本 |
| [lab7_basic/native](lab7_basic/native) | Kotlin、SwiftUI、ArkTS 三个独立工程 |
| [lab6](lab6) | 服务复用的两个语音模块、精简配置及 ESP32-S3 固件源码 |
| [reports](reports) | 对比 HTML、CSV、四端复算及文档导出脚本。HTML 下载后用浏览器打开 |
| [evidence](evidence) | 验收日志摘录、数据库查询结果、真板回执和听感记录 |

## 启动服务

在仓库根目录执行。服务端以 macOS、Python 3.13 为测试环境。默认只监听本机，业务端口 8776，设备端口 8775。自检会自动启动并关闭自己的服务，运行前请留出两个端口。

```sh
python3 -m venv lab6/.venv
source lab6/.venv/bin/activate
python -m pip install -r requirements.txt
python lab7_basic/scripts/selfcheck.py --mode mock
python lab7_basic/main.py --mock
```

真实模式使用 Sherpa Streaming Zipformer 中文识别、macOS Tingting 和 Samantha 语音，以及 Qwen3.5-2B-Q4_K_M。与参考环境中的 Piper 和 Qwen3-1.7B 有差异。先退出 mock，再运行下列命令。将 llama-server 加入 PATH，并放置模型文件 `models/Qwen3.5-2B-Q4_K_M.gguf`，也可复用本机 8080 或 8081 上兼容的 llama-server。

```sh
python prepare_models.py
python lab7_basic/scripts/selfcheck.py --mode real
python lab7_basic/main.py --real
```

准备脚本下载并校验四个模型文件，同时写入服务与 Flutter 资源目录。已有模型时可运行 `python prepare_models.py /path/to/sherpa`。仓库不保存模型、密钥或运行数据库。

## 重建 Flutter

Flutter 3.50.3 / Dart 3.14.3。即使使用 mock，打包前也应准备 Sherpa 资源。macOS 需要 Xcode、CocoaPods。Android 需要 SDK 和 JDK。

```sh
cd lab7_basic/app
bash bootstrap.sh --check
flutter test
flutter run -d macos
```

PowerShell 可在同一目录运行 `pwsh -File bootstrap.ps1 -Check`。两个入口均已在 Mac 干净目录重建。Windows 主机未经实测。Android 真机用 `adb reverse tcp:8776 tcp:8776`，服务地址填 `http://127.0.0.1:8776`。iPhone 需要选择自己的开发团队签名。仅在可信网络中使用 `--host <Mac局域网地址>`，服务无登录验证，用完及时关闭。

## 复算与导出

```sh
python reports/compare.py
python reports/export.py
python reports/export.py lab7_basic/runtime/real/lab7.db
```

第二条命令将对比表写入本地 Word 附录，第三条另导出会议纪要。需要 PDF 时可在 Word 或 LibreOffice 中另存。导出文件放在 exports，课程报告和个人材料单独提交。

![荣耀端同音频实验](demo/honor_compare.png)
