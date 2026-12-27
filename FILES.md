# 逐文件说明


## 目录导航

| 入口 | 内容 |
|---|---|
| [demo/README.md](demo/README.md) | 应用界面、真机测试与开发环境截图 |
| [evidence/README.md](evidence/README.md) | 服务自检、语音回退与真板播报记录 |
| [lab6/README.md](lab6/README.md) | ESP32-S3 固件、语音引擎与基础配置 |
| [lab7_basic/README.md](lab7_basic/README.md) | Flutter 应用、三端原生客户端与 Python 服务端 |
| [reports/README.md](reports/README.md) | 双端语音指标、四端对照表与 HTML 报告 |

## 仓库根目录

| 文件 | 用途 |
|---|---|
| [.gitignore](.gitignore) | 排除模型、构建和本地数据 |
| [DEMO.md](DEMO.md) | 演示顺序和验收导航 |
| [FILES.md](FILES.md) | 逐文件索引 |
| [README.md](README.md) | 运行指南 |

## demo

| 文件 | 用途 |
|---|---|
| [android_after.png](demo/android_after.png) | 荣耀原生占位服务回退 |
| [ark_after.jpeg](demo/ark_after.jpeg) | 鸿蒙英文听写回退 |
| [ark_bench.jpeg](demo/ark_bench.jpeg) | 鸿蒙三句测量 |
| [ark_health.jpeg](demo/ark_health.jpeg) | 鸿蒙连接状态 |
| [ark_summary.jpeg](demo/ark_summary.jpeg) | 鸿蒙固定样本纪要 |
| [bootstrap.png](demo/bootstrap.png) | 平台重建与测试节选 |
| [checks.png](demo/checks.png) | 真实模型十项自检 |
| [compare.png](demo/compare.png) | 同音频 HTML 浏览效果 |
| [honor_compare.png](demo/honor_compare.png) | 荣耀八对识别结果 |
| [ios_after.png](demo/ios_after.png) | Swift 听写回退 |
| [ios_compare.png](demo/ios_compare.png) | iPhone 配对结果 |
| [ios_fallback.png](demo/ios_fallback.png) | Flutter 撤权提示 |
| [k_bench.png](demo/k_bench.png) | Kotlin 三句测量 |
| [k_health.png](demo/k_health.png) | Kotlin 连接状态 |
| [k_meeting.png](demo/k_meeting.png) | 荣耀现场纪要 |
| [mac_life.png](demo/mac_life.png) | Mac 生活分类 |
| [mac_meeting.png](demo/mac_meeting.png) | Mac 会议纪要 |
| [mac_restart.png](demo/mac_restart.png) | Mac 重启恢复 |
| [mac_settings.png](demo/mac_settings.png) | Mac 地址保存 |
| [mac_translation.png](demo/mac_translation.png) | Mac 翻译与朗读 |
| [permissions.png](demo/permissions.png) | 重建平台授权字段 |
| [swift_result.png](demo/swift_result.png) | Swift 健康检查、纪要和三句测量 |
| [tts_offline.png](demo/tts_offline.png) | 断网重播状态 |
| [tts_online.png](demo/tts_online.png) | 在线合成六条结果 |

## evidence

| 文件 | 用途 |
|---|---|
| [board_listening.txt](evidence/board_listening.txt) | 真板听者确认 |
| [board_meeting.json](evidence/board_meeting.json) | 纪要音频投递回执 |
| [board_translation.json](evidence/board_translation.json) | 译文音频投递回执 |
| [fallback_android.txt](evidence/fallback_android.txt) | 荣耀的占位服务处理 |
| [fallback_harmony.txt](evidence/fallback_harmony.txt) | 鸿蒙语言探测结果 |
| [fallback_ios.txt](evidence/fallback_ios.txt) | Swift 权限回退说明 |
| [listening.txt](evidence/listening.txt) | 主观评分及离线听感 |
| [native_build.txt](evidence/native_build.txt) | 各平台构建日志摘录 |
| [native_sql.txt](evidence/native_sql.txt) | 原生测量分组与会议查询 |
| [permissions.txt](evidence/permissions.txt) | 重建平台授权字段 |
| [regression.txt](evidence/regression.txt) | 干净目录重建与单测 |
| [selfcheck_mock.txt](evidence/selfcheck_mock.txt) | 模拟自检明细 |
| [selfcheck_real.txt](evidence/selfcheck_real.txt) | 真实模型自检明细 |

## lab6

| 文件 | 用途 |
|---|---|
| [config.yaml](lab6/config.yaml) | 识别端点与线程设置 |

## lab6/firmware

| 文件 | 用途 |
|---|---|
| [CMakeLists.txt](lab6/firmware/CMakeLists.txt) | 固件构建定义 |

## lab6/firmware/main

| 文件 | 用途 |
|---|---|
| [CMakeLists.txt](lab6/firmware/main/CMakeLists.txt) | 固件构建定义 |
| [Kconfig.projbuild](lab6/firmware/main/Kconfig.projbuild) | 热点与服务地址配置菜单 |
| [app_main.c](lab6/firmware/main/app_main.c) | 板端联网、按键和音频任务 |
| [audio.c](lab6/firmware/main/audio.c) | 板端音频收发 |
| [audio.h](lab6/firmware/main/audio.h) | 板端音频收发 |
| [board_config.h](lab6/firmware/main/board_config.h) | 板卡引脚定义 |
| [camera.c](lab6/firmware/main/camera.c) | 摄像头采集 |
| [camera.h](lab6/firmware/main/camera.h) | 摄像头采集 |
| [display.c](lab6/firmware/main/display.c) | 屏幕显示 |
| [display.h](lab6/firmware/main/display.h) | 屏幕显示 |
| [font6x8.h](lab6/firmware/main/font6x8.h) | 屏幕点阵字库 |
| [idf_component.yml](lab6/firmware/main/idf_component.yml) | 固件依赖 |
| [ws.c](lab6/firmware/main/ws.c) | 设备 WebSocket 通道 |
| [ws.h](lab6/firmware/main/ws.h) | 设备 WebSocket 通道 |

## lab6/firmware

| 文件 | 用途 |
|---|---|
| [sdkconfig.defaults](lab6/firmware/sdkconfig.defaults) | 板卡默认配置 |

## lab6/server

| 文件 | 用途 |
|---|---|
| [asr_sherpa.py](lab6/server/asr_sherpa.py) | Sherpa 流式识别封装 |
| [tts.py](lab6/server/tts.py) | 语音合成和采样转换 |

## lab7_basic

| 文件 | 用途 |
|---|---|
| [api.py](lab7_basic/api.py) | REST 业务与指标接口 |

## lab7_basic/app

| 文件 | 用途 |
|---|---|
| [analysis_options.yaml](lab7_basic/app/analysis_options.yaml) | Dart 分析规则 |

## lab7_basic/app/assets/sherpa

| 文件 | 用途 |
|---|---|
| [MODEL_README.md](lab7_basic/app/assets/sherpa/MODEL_README.md) | 模型来源与许可 |

## lab7_basic/app

| 文件 | 用途 |
|---|---|
| [bootstrap.ps1](lab7_basic/app/bootstrap.ps1) | 平台重建与测试节选（PowerShell） |
| [bootstrap.sh](lab7_basic/app/bootstrap.sh) | 平台重建与测试节选（Shell） |

## lab7_basic/app/lib/common

| 文件 | 用途 |
|---|---|
| [api_client.dart](lab7_basic/app/lib/common/api_client.dart) | 网络请求封装 |
| [api_exception.dart](lab7_basic/app/lib/common/api_exception.dart) | 统一错误解析 |
| [date_fmt.dart](lab7_basic/app/lib/common/date_fmt.dart) | 时间显示格式 |

## lab7_basic/app/lib/components

| 文件 | 用途 |
|---|---|
| [common.dart](lab7_basic/app/lib/components/common.dart) | 共享界面组件 |
| [engine_bar.dart](lab7_basic/app/lib/components/engine_bar.dart) | 引擎偏好切换栏 |
| [voice_widgets.dart](lab7_basic/app/lib/components/voice_widgets.dart) | 录音和朗读控件 |

## lab7_basic/app/lib

| 文件 | 用途 |
|---|---|
| [main.dart](lab7_basic/app/lib/main.dart) | Flutter 入口 |

## lab7_basic/app/lib/model

| 文件 | 用途 |
|---|---|
| [bench_metric.dart](lab7_basic/app/lib/model/bench_metric.dart) | 逐条指标模型 |
| [bench_report.dart](lab7_basic/app/lib/model/bench_report.dart) | 统计报表解析 |
| [corpus.dart](lab7_basic/app/lib/model/corpus.dart) | 语料条目数据模型 |
| [health_info.dart](lab7_basic/app/lib/model/health_info.dart) | 健康检查模型 |
| [lifelog.dart](lab7_basic/app/lib/model/lifelog.dart) | 生活条目模型 |
| [meeting.dart](lab7_basic/app/lib/model/meeting.dart) | 会议纪要模型 |
| [translation.dart](lab7_basic/app/lib/model/translation.dart) | 翻译记录模型 |

## lab7_basic/app/lib/pages

| 文件 | 用途 |
|---|---|
| [compare_page.dart](lab7_basic/app/lib/pages/compare_page.dart) | 批次测试与导出页 |
| [home_shell.dart](lab7_basic/app/lib/pages/home_shell.dart) | 五页导航 |
| [life_page.dart](lab7_basic/app/lib/pages/life_page.dart) | 生活记录时间线 |
| [meeting_detail_page.dart](lab7_basic/app/lib/pages/meeting_detail_page.dart) | 会议详情 |
| [meeting_page.dart](lab7_basic/app/lib/pages/meeting_page.dart) | 录音、转写与纪要 |
| [settings_page.dart](lab7_basic/app/lib/pages/settings_page.dart) | 连接、权限与语音偏好 |
| [translate_page.dart](lab7_basic/app/lib/pages/translate_page.dart) | 翻译及朗读 |

## lab7_basic/app/lib/service

| 文件 | 用途 |
|---|---|
| [api_service.dart](lab7_basic/app/lib/service/api_service.dart) | 业务与对比接口 |
| [app_state.dart](lab7_basic/app/lib/service/app_state.dart) | 应用共享状态 |

## lab7_basic/app/lib/service/bench

| 文件 | 用途 |
|---|---|
| [bench_runner.dart](lab7_basic/app/lib/service/bench/bench_runner.dart) | 测试队列、停止与续跑 |
| [wav_codec.dart](lab7_basic/app/lib/service/bench/wav_codec.dart) | 音频格式转换 |

## lab7_basic/app/lib/service

| 文件 | 用途 |
|---|---|
| [device_profile.dart](lab7_basic/app/lib/service/device_profile.dart) | 设备和语音服务枚举 |
| [settings_service.dart](lab7_basic/app/lib/service/settings_service.dart) | 本机偏好持久化 |

## lab7_basic/app/lib/service/voice

| 文件 | 用途 |
|---|---|
| [device_speech_engine.dart](lab7_basic/app/lib/service/voice/device_speech_engine.dart) | 系统语音适配 |
| [engine_manager.dart](lab7_basic/app/lib/service/voice/engine_manager.dart) | 引擎选择与回退 |
| [live_transcript.dart](lab7_basic/app/lib/service/voice/live_transcript.dart) | 实时转写合并 |
| [pcm_framer.dart](lab7_basic/app/lib/service/voice/pcm_framer.dart) | PCM 定长分帧 |
| [pcm_player.dart](lab7_basic/app/lib/service/voice/pcm_player.dart) | PCM 播放 |
| [pcm_recorder.dart](lab7_basic/app/lib/service/voice/pcm_recorder.dart) | 麦克风采集 |
| [server_speech_engine.dart](lab7_basic/app/lib/service/voice/server_speech_engine.dart) | 远程语音适配 |
| [sherpa_speech_engine.dart](lab7_basic/app/lib/service/voice/sherpa_speech_engine.dart) | 内置 Sherpa 推理 |
| [speech_engine.dart](lab7_basic/app/lib/service/voice/speech_engine.dart) | 统一语音接口 |
| [speech_models.dart](lab7_basic/app/lib/service/voice/speech_models.dart) | 语音事件及数据类型 |
| [voice_session.dart](lab7_basic/app/lib/service/voice/voice_session.dart) | 录音会话与资源释放 |
| [wav_codec.dart](lab7_basic/app/lib/service/voice/wav_codec.dart) | 音频格式转换 |

## lab7_basic/app

| 文件 | 用途 |
|---|---|
| [pubspec.lock](lab7_basic/app/pubspec.lock) | 锁定 Flutter 依赖版本 |
| [pubspec.yaml](lab7_basic/app/pubspec.yaml) | Flutter 依赖与资源 |

## lab7_basic/app/scripts

| 文件 | 用途 |
|---|---|
| [configure_native.dart](lab7_basic/app/scripts/configure_native.dart) | 重建三端权限和原生通道 |

## lab7_basic/app/test

| 文件 | 用途 |
|---|---|
| [api_client_test.dart](lab7_basic/app/test/api_client_test.dart) | 接口异常测试 |
| [bench_metric_test.dart](lab7_basic/app/test/bench_metric_test.dart) | 指标校验测试 |
| [bench_runner_test.dart](lab7_basic/app/test/bench_runner_test.dart) | 批次控制测试 |
| [model_parsing_test.dart](lab7_basic/app/test/model_parsing_test.dart) | 报表模型解析测试 |
| [voice_core_test.dart](lab7_basic/app/test/voice_core_test.dart) | 引擎选择和音频测试 |
| [voice_fakes.dart](lab7_basic/app/test/voice_fakes.dart) | 语音测试替身 |
| [voice_session_test.dart](lab7_basic/app/test/voice_session_test.dart) | 录音状态机测试 |
| [voice_widget_test.dart](lab7_basic/app/test/voice_widget_test.dart) | 语音组件测试 |
| [widget_test.dart](lab7_basic/app/test/widget_test.dart) | 五页导航测试 |

## lab7_basic

| 文件 | 用途 |
|---|---|
| [check.py](lab7_basic/check.py) | 进程内兼容性检查 |
| [corpus.py](lab7_basic/corpus.py) | 语料清单及音频生成 |

## lab7_basic/corpus/wav

| 文件 | 用途 |
|---|---|
| [zh_01.wav](lab7_basic/corpus/wav/zh_01.wav) | 自建固定语料 zh_01，16 kHz 单声道 |
| [zh_02.wav](lab7_basic/corpus/wav/zh_02.wav) | 自建固定语料 zh_02，16 kHz 单声道 |
| [zh_03.wav](lab7_basic/corpus/wav/zh_03.wav) | 自建固定语料 zh_03，16 kHz 单声道 |
| [zh_04.wav](lab7_basic/corpus/wav/zh_04.wav) | 自建固定语料 zh_04，16 kHz 单声道 |
| [zh_05.wav](lab7_basic/corpus/wav/zh_05.wav) | 自建固定语料 zh_05，16 kHz 单声道 |
| [zh_06.wav](lab7_basic/corpus/wav/zh_06.wav) | 自建固定语料 zh_06，16 kHz 单声道 |
| [zh_07.wav](lab7_basic/corpus/wav/zh_07.wav) | 自建固定语料 zh_07，16 kHz 单声道 |
| [zh_08.wav](lab7_basic/corpus/wav/zh_08.wav) | 自建固定语料 zh_08，16 kHz 单声道 |

## lab7_basic

| 文件 | 用途 |
|---|---|
| [devices.py](lab7_basic/devices.py) | 设备注册、投递与回执 |

## lab7_basic/fixtures

| 文件 | 用途 |
|---|---|
| [server.csv](lab7_basic/fixtures/server.csv) | 回归测试用六行基准值 |
| [tasks.json](lab7_basic/fixtures/tasks.json) | 回归测试用业务输入 |

## lab7_basic

| 文件 | 用途 |
|---|---|
| [main.py](lab7_basic/main.py) | 服务端命令行入口 |
| [mock_stack.py](lab7_basic/mock_stack.py) | 模拟语音和业务服务 |

## lab7_basic/native

| 文件 | 用途 |
|---|---|
| [README.md](lab7_basic/native/README.md) | 三个原生工程构建与差异分析 |

## lab7_basic/native/android/app

| 文件 | 用途 |
|---|---|
| [build.gradle.kts](lab7_basic/native/android/app/build.gradle.kts) | Compose 构建配置 |

## lab7_basic/native/android/app/src/main

| 文件 | 用途 |
|---|---|
| [AndroidManifest.xml](lab7_basic/native/android/app/src/main/AndroidManifest.xml) | 安卓权限与入口 |

## lab7_basic/native/android/app/src/main/java/cn/lab7/nativevoice

| 文件 | 用途 |
|---|---|
| [MainActivity.kt](lab7_basic/native/android/app/src/main/java/cn/lab7/nativevoice/MainActivity.kt) | 原生会议、对比和设置 |

## lab7_basic/native/android

| 文件 | 用途 |
|---|---|
| [gradle.properties](lab7_basic/native/android/gradle.properties) | Gradle 属性 |

## lab7_basic/native/android/gradle/wrapper

| 文件 | 用途 |
|---|---|
| [gradle-wrapper.jar](lab7_basic/native/android/gradle/wrapper/gradle-wrapper.jar) | Gradle 引导组件 |
| [gradle-wrapper.properties](lab7_basic/native/android/gradle/wrapper/gradle-wrapper.properties) | Gradle 引导组件 |

## lab7_basic/native/android

| 文件 | 用途 |
|---|---|
| [gradlew](lab7_basic/native/android/gradlew) | Gradle 启动器 |
| [settings.gradle.kts](lab7_basic/native/android/settings.gradle.kts) | Kotlin 项目与依赖仓库 |

## lab7_basic/native/harmony/AppScope

| 文件 | 用途 |
|---|---|
| [app.json5](lab7_basic/native/harmony/AppScope/app.json5) | 鸿蒙包信息 |

## lab7_basic/native/harmony/AppScope/resources/base/element

| 文件 | 用途 |
|---|---|
| [string.json](lab7_basic/native/harmony/AppScope/resources/base/element/string.json) | 鸿蒙界面文本 |

## lab7_basic/native/harmony/AppScope/resources/base/media

| 文件 | 用途 |
|---|---|
| [icon.svg](lab7_basic/native/harmony/AppScope/resources/base/media/icon.svg) | 应用图标 |

## lab7_basic/native/harmony

| 文件 | 用途 |
|---|---|
| [build-profile.json5](lab7_basic/native/harmony/build-profile.json5) | 鸿蒙构建目标 |
| [build.sh](lab7_basic/native/harmony/build.sh) | 鸿蒙 HAP 构建脚本（Shell） |

## lab7_basic/native/harmony/entry

| 文件 | 用途 |
|---|---|
| [build-profile.json5](lab7_basic/native/harmony/entry/build-profile.json5) | 鸿蒙构建目标 |
| [hvigorfile.ts](lab7_basic/native/harmony/entry/hvigorfile.ts) | Hvigor 构建任务 |
| [oh-package.json5](lab7_basic/native/harmony/entry/oh-package.json5) | 鸿蒙包依赖 |

## lab7_basic/native/harmony/entry/src/main/ets/entryability

| 文件 | 用途 |
|---|---|
| [EntryAbility.ets](lab7_basic/native/harmony/entry/src/main/ets/entryability/EntryAbility.ets) | 鸿蒙应用入口 |

## lab7_basic/native/harmony/entry/src/main/ets/pages

| 文件 | 用途 |
|---|---|
| [Index.ets](lab7_basic/native/harmony/entry/src/main/ets/pages/Index.ets) | ArkUI 页面和语音引擎 |

## lab7_basic/native/harmony/entry/src/main

| 文件 | 用途 |
|---|---|
| [module.json5](lab7_basic/native/harmony/entry/src/main/module.json5) | 鸿蒙模块权限 |

## lab7_basic/native/harmony/entry/src/main/resources/base/element

| 文件 | 用途 |
|---|---|
| [color.json](lab7_basic/native/harmony/entry/src/main/resources/base/element/color.json) | 启动背景色 |
| [string.json](lab7_basic/native/harmony/entry/src/main/resources/base/element/string.json) | 鸿蒙界面文本 |

## lab7_basic/native/harmony/entry/src/main/resources/base/profile

| 文件 | 用途 |
|---|---|
| [main_pages.json](lab7_basic/native/harmony/entry/src/main/resources/base/profile/main_pages.json) | 页面路由 |

## lab7_basic/native/harmony/hvigor

| 文件 | 用途 |
|---|---|
| [hvigor-config.json5](lab7_basic/native/harmony/hvigor/hvigor-config.json5) | Hvigor 工具链版本 |

## lab7_basic/native/harmony

| 文件 | 用途 |
|---|---|
| [hvigorfile.ts](lab7_basic/native/harmony/hvigorfile.ts) | Hvigor 构建任务 |
| [oh-package.json5](lab7_basic/native/harmony/oh-package.json5) | 鸿蒙包依赖 |

## lab7_basic/native/ios

| 文件 | 用途 |
|---|---|
| [Info.plist](lab7_basic/native/ios/Info.plist) | iOS 权限和网络声明 |
| [VoiceNative.swift](lab7_basic/native/ios/VoiceNative.swift) | SwiftUI 客户端 |

## lab7_basic/native/ios/VoiceNative.xcodeproj

| 文件 | 用途 |
|---|---|
| [project.pbxproj](lab7_basic/native/ios/VoiceNative.xcodeproj/project.pbxproj) | 重建 Xcode 工程 |

## lab7_basic/native/ios

| 文件 | 用途 |
|---|---|
| [project.rb](lab7_basic/native/ios/project.rb) | 重建 Xcode 工程 |

## lab7_basic

| 文件 | 用途 |
|---|---|
| [protocol_app.md](lab7_basic/protocol_app.md) | HTTP 与 WebSocket 契约 |
| [records.py](lab7_basic/records.py) | SQLite 四表读写 |
| [run.py](lab7_basic/run.py) | 服务端预实验入口 |

## lab7_basic/scripts

| 文件 | 用途 |
|---|---|
| [board_check.py](lab7_basic/scripts/board_check.py) | 串口连接诊断 |
| [board_playback.py](lab7_basic/scripts/board_playback.py) | 兼容旧固件的定向播报 |
| [selfcheck.py](lab7_basic/scripts/selfcheck.py) | B1–B10 自检 |

## lab7_basic

| 文件 | 用途 |
|---|---|
| [selfcheck.ps1](lab7_basic/selfcheck.ps1) | B1–B10 自检（PowerShell） |
| [selfcheck.sh](lab7_basic/selfcheck.sh) | B1–B10 自检（Shell） |
| [service.py](lab7_basic/service.py) | 双通道服务生命周期 |
| [start.ps1](lab7_basic/start.ps1) | 启动后端（PowerShell） |
| [start.sh](lab7_basic/start.sh) | 启动后端（Shell） |
| [stop.ps1](lab7_basic/stop.ps1) | 停止本项目服务（PowerShell） |
| [stop.sh](lab7_basic/stop.sh) | 停止本项目服务（Shell） |
| [tasks.py](lab7_basic/tasks.py) | 模型接口与输出校验 |
| [test_b1_records.py](lab7_basic/test_b1_records.py) | 存储及逐格回归 |
| [test_b2_records.py](lab7_basic/test_b2_records.py) | 容错、指标和导出测试 |
| [test_b3_devices.py](lab7_basic/test_b3_devices.py) | 设备模拟测试 |

## lab7_basic/tools

| 文件 | 用途 |
|---|---|
| [app_sim.py](lab7_basic/tools/app_sim.py) | 客户端链路模拟 |

## lab7_basic

| 文件 | 用途 |
|---|---|
| [voice.py](lab7_basic/voice.py) | 语音识别和合成路由 |

## 仓库根目录

| 文件 | 用途 |
|---|---|
| [model.sha256](model.sha256) | 模型文件校验值 |
| [prepare_models.py](prepare_models.py) | 下载校验与分发语音模型 |

## reports

| 文件 | 用途 |
|---|---|
| [compare.py](reports/compare.py) | 从四个批次复算合表 |
| [compare_four.csv](reports/compare_four.csv) | 四端同句明细 |
| [compare_honor_asr.csv](reports/compare_honor_asr.csv) | 荣耀同音频 ASR |
| [compare_honor_asr.html](reports/compare_honor_asr.html) | 荣耀同音频 ASR 可视化报告 |
| [compare_honor_tts.csv](reports/compare_honor_tts.csv) | 荣耀三组合成计时 |
| [compare_iphone_all_24.csv](reports/compare_iphone_all_24.csv) | iPhone 15 全量 24 条原始指标 |
| [compare_iphone_all_24.html](reports/compare_iphone_all_24.html) | 图 6 完整报告，含 16 条同音频识别、6 条合成与 2 条专项记录 |
| [compare_iphone_asr.csv](reports/compare_iphone_asr.csv) | iPhone 同音频 ASR |
| [compare_iphone_asr.html](reports/compare_iphone_asr.html) | iPhone 同音频 ASR 可视化报告 |
| [compare_iphone_reading.csv](reports/compare_iphone_reading.csv) | iPhone 分次朗读 |
| [compare_iphone_tts.csv](reports/compare_iphone_tts.csv) | iPhone 三组合成计时 |
| [compare_iphone_tts.html](reports/compare_iphone_tts.html) | iPhone 三组合成计时 可视化报告 |
| [export.py](reports/export.py) | 生成 Word 附录和会议纪要 |

## reports/input

| 文件 | 用途 |
|---|---|
| [ark.csv](reports/input/ark.csv) | 鸿蒙原始三条 |
| [flutter.csv](reports/input/flutter.csv) | Flutter 原始三条 |
| [kotlin.csv](reports/input/kotlin.csv) | Kotlin 原始三条 |
| [swift.csv](reports/input/swift.csv) | Swift 原始三条 |

## 仓库根目录

| 文件 | 用途 |
|---|---|
| [requirements.txt](requirements.txt) | Python 依赖 |

## 附录汇总

| 文件 | 简介 |
|---|---|
| [附录目录](附录汇总/README.md) | 逐项证据索引 |
| [附录1](附录汇总/附录1.md) | 荣耀 30 同音频识别与语音合成 |
| [附录2](附录汇总/附录2.md) | iPhone 15 同音频识别与语音合成 |
| [附录3](附录汇总/附录3.md) | iPhone 15 现场朗读与会议纪要 |
| [附录4](附录汇总/附录4.md) | Kotlin 客户端与荣耀 30 真机 |
| [附录5](附录汇总/附录5.md) | ArkTS 客户端与鸿蒙模拟器 |
| [附录6](附录汇总/附录6.md) | 原生客户端会议转写与纪要 |
| [附录7](附录汇总/附录7.md) | SwiftUI 真机与四端批量对照 |
| [附录8](附录汇总/附录8.md) | 系统架构、服务自检与跨平台配置 |
| [附录9](附录汇总/附录9.md) | E4 原生客户端听写回退 |
| [附录10](附录汇总/附录10.md) | ESP32-S3 真板播报与回执 |
| [附录11](附录汇总/附录11.md) | 荣耀 30 听感与断网验证 |
