# 原生客户端复现与四端比较

先按[根目录说明](../../README.md)启动真实服务。三个工程都提供会议、对比、设置。服务器地址使用 8776 端口，先检测服务，再生成会议纪要，最后测量前三条固定语料。设置页可检查实际语音引擎。

* **Android** 在 android 下执行 `./gradlew assembleDebug`，运行 `adb install -r app/build/outputs/apk/debug/app-debug.apk`。USB 反向转发 8776 后使用本机地址。荣耀会议实测用麦克风和流式识别，之后增加的样本按钮仅做编译验证。
* **iOS** 在 Xcode 打开 ios/VoiceNative.xcodeproj，选择自己的团队和设备，使用 Release 构建。允许本地网络，设置中填写服务地址。点击固定样本联测会用 zh_02 识别并保存纪要，再执行对比。project.rb 可在安装 xcodeproj 后重建工程。
* **HarmonyOS** 在 DevEco Studio 打开 harmony 或执行 `bash build.sh`。API 26 模拟器使用 http://10.0.2.2:8776。执行 `hdc install -r entry/build/default/outputs/default/entry-default-unsigned.hap`，再执行 `hdc shell aa start -a EntryAbility -b cn.lab7.voiceark`。切换系统听写语言至 en-US 可在本次环境复现回退。

## 对照结果

每个客户端取 zh_01 至 zh_03。三个原生端先预热一次，Flutter 引用 Mac 已归档批次前三条。计时从发送 WAV 至收到识别响应。此接口仅返回终稿，表中没有首字时间。完整流式延迟另见双机同音频 CSV。

| 客户端 | 状态与系统能力 | 实测环境与构建 | 总耗时均值 ms | 平均 RTF | 平均 CER |
|---|---|---|---:|---:|---:|
| Flutter | 共享业务层、插件及平台通道 | Mac 调试版，另在两台手机运行 | 146.49 | 0.02393 | 8.58% |
| ArkTS | ArkUI 状态、CoreSpeechKit | API 26 模拟器，无签名 HAP | 142.33 | 0.02323 | 8.58% |
| Kotlin | Compose 状态、SpeechRecognizer | 荣耀 30，调试 APK | 171.68 | 0.02833 | 8.58% |
| Swift | SwiftUI 状态、Speech | iPhone 15，开发签名 Release | 151.46 | 0.02446 | 8.58% |

1. Flutter 一份界面和协议覆盖三个系统。独立客户端分别维护录音、请求和错误状态，改动同一个字段需要在多份代码中同步验证。业务行数按 lib 与三端业务源文件的物理行统计，见下表。
2. 荣耀只提供占位识别服务，iOS 需要分别处理麦克风和识别授权，鸿蒙模拟器中文可启动但英文参数被拒绝。使用者都能在回退时看到提示并自行决定是否上传。
3. 三条识别文本逐字一致。Flutter 记录 588528 字节完整 WAV，其他端记录 588396 字节 PCM，差额等于三个 44 字节的文件头。USB、Wi-Fi 和模拟器网络不同，不能据此给框架做速度排名。

| 工程 | 业务源文件数 | 物理行数（含注释和空行） |
|---|---:|---:|
| Flutter | 39 | 10754 |
| ArkTS | 2 | 192 |
| Kotlin | 1 | 182 |
| Swift | 1 | 192 |
