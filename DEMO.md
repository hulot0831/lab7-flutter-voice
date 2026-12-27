# 实验演示与验收索引

[应用截图](demo/) · [验收记录](evidence/) · [编号附录](附录汇总/)

## 演示顺序

1. 启动真实服务，打开设置页，检查地址、语音权限和引擎状态。切换偏好，重启后复核。Mac 截图用 9999 错误端口展示持久化，实际服务默认为 8776。
2. 在会议页朗读“今天开会决定由小王在周五前提交实验报告”，校对转写并生成纪要。在翻译页执行中英互译和朗读，再输入一条运动记录，查看分类与历史。
3. 对比页选严格同音频，按 20 ms 一帧送入两侧。再运行同句 TTS 和现场朗读，按批次导出 HTML。禁用系统听写权限后检查实际引擎提示。
4. 三个独立客户端按[原生说明](lab7_basic/native/README.md)复现。端侧不可用时先提示再由用户确认上传。

## 验收材料

| 编号 | 证据 |
|---|---|
| B1–B10 | [模拟自检](evidence/selfcheck_mock.txt)、[真实模型自检](evidence/selfcheck_real.txt)、[结果截图](demo/checks.png)。B10 包含未连接时零投递及模拟设备回执 |
| C1 | Mac [会议](demo/mac_meeting.png)、[翻译](demo/mac_translation.png)、[生活](demo/mac_life.png)，[荣耀](demo/honor_compare.png)、[iOS](demo/ios_compare.png)、[构建与启动节选](evidence/native_build.txt) |
| C2、C3 | [重建输出](demo/bootstrap.png)、[权限配置](demo/permissions.png)。输出图由实际日志和重建后的配置节选排版 |
| C4 | [iOS 实机撤权回退](demo/ios_fallback.png)。桌面端未另取同场回退截图 |
| C5 | [Mac 保存](demo/mac_settings.png)、[冷启动](demo/mac_restart.png) |
| C6 | [荣耀数据](reports/compare_honor_asr.csv)、[iPhone 数据](reports/compare_iphone_asr.csv)、[HTML 展示](demo/compare.png) |
| E1–E3 | [Kotlin](demo/k_health.png)、[ArkTS](demo/ark_health.jpeg)、[Swift 组合联测](demo/swift_result.png)、[会议和分组查询](evidence/native_sql.txt)。Swift 联测仅在真实健康检查通过后继续 |
| E4 | [Android](demo/android_after.png)、[鸿蒙](demo/ark_after.jpeg)、[iOS](demo/ios_after.png) 的回退提示及 evidence 中的 fallback 摘录 |
| E5、E6 | [四端数据](reports/compare_four.csv)、[复算脚本](reports/compare.py)、[差异分析](lab7_basic/native/README.md)。完整选型论证随小组报告提交 |

## 对比口径

双机各八对同音频，两侧逐句文本相同，逐句 CER 算术均值 9.92%。同音频实时回放包含送帧等待。四端表取前三条整段 WAV，平均 CER 8.58%。iPhone 现场朗读分两次录音，单列在 [现场数据](reports/compare_iphone_reading.csv)。本机语音零上传只针对实验服务器。手机合成的启动事件与服务器首块 PCM 计时点不同。断网重播三句各出声一次，页面显示的六次失败含三次指标上报和三次远端合成。详见[听感记录](evidence/listening.txt)。

## 真板播报

ESP-IDF 5.5，ESP32-S3-N16R8。固件沿用 Lab6，已清除本地无线配置。需要自行构建时在 lab6/firmware 运行 `idf.py set-target esp32s3` 和 `idf.py menuconfig`，在 Lab5 Voice 里填入自己的热点和 `ws://<Mac地址>:8765`，用 `idf.py build` 构建。已有同协议固件可直接使用。

退出其他实验服务，在可信热点使用 `python lab7_basic/scripts/board_playback.py <Mac地址>`。脚本只在指定地址开放旧设备路径，将固定的会议纪要和译文通过本机 /api/device/say 发送给唯一在线设备。现场听者确认两句完整出声。[会议回执](evidence/board_meeting.json) · [译文回执](evidence/board_translation.json)
