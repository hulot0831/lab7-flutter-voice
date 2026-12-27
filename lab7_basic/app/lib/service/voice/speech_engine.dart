/// 语音引擎抽象（实验手册 SpeechEngine 角色）。
/// 两个实现：
///   - ServerSpeechEngine：/ws/asr 流式识别 + POST /api/tts 合成播放；
///   - DeviceSpeechEngine：speech_to_text + flutter_tts 端侧系统能力。
/// 后续 SherpaSpeechEngine 也实现本接口；不支持外部 PCM 的引擎
/// [supportsPcmInput] 必须返回 false，且不得与录音器同时占用麦克风。
library;

import 'dart:typed_data';

import 'speech_models.dart';

/// ASR 会话事件回调。所有回调由引擎实现保证在主 isolate 异步触发。
class AsrCallbacks {
  final void Function()? onReady;
  final void Function(String partial)? onPartial;
  final void Function(String segment)? onSegment;
  final void Function(String finalText)? onFinal;

  /// 异步错误（含麦克风/语音识别权限拒绝）。[permissionDenied] 用于 UI 给出授权指引。
  final void Function(String message, {bool permissionDenied})? onError;

  const AsrCallbacks({
    this.onReady,
    this.onPartial,
    this.onSegment,
    this.onFinal,
    this.onError,
  });
}

/// 引擎停止时返回的识别文本与引擎细节；计时/字节由 VoiceSession 统一补齐。
class AsrTranscript {
  final String text;
  final String engineDetail;
  final int? serverElapsedMs;
  final int? serverBytes;

  /// D1：服务器 final 帧回传的实际接收 PCM SHA256（本地 Sherpa 为 null）。
  final String? serverSha256;

  const AsrTranscript({
    required this.text,
    required this.engineDetail,
    this.serverElapsedMs,
    this.serverBytes,
    this.serverSha256,
  });
}

abstract class SpeechEngine {
  VoiceEngineKind get kind;

  /// 稳定标识：server / device / sherpa（预留）。
  String get id;

  /// 界面展示的实际引擎名（探测后可含具体实现/音色）。
  String get displayName;

  /// 是否支持外部喂入 PCM 帧（服务器 WS 与未来 Sherpa=true；speech_to_text=false）。
  bool get supportsPcmInput;

  /// 最近一次 ASR 会话实际上行的 PCM 字节数（不支持上行的引擎恒为 0）。
  int get uploadedBytes;

  /// 最近一次 ASR/TTS 能力探测的人类可读细节（探测前为“尚未探测”）。
  String get asrProbeDetail;
  String get ttsProbeDetail;

  /// ASR 能力独立探测（不抛异常，失败返回 false 并填充 detail）。
  Future<bool> probeAsr();

  /// TTS 能力独立探测。
  Future<bool> probeTts();

  /// 启动一次识别会话。[localeId] 形如 zh_CN / en_US。
  Future<void> startAsr({required AsrCallbacks callbacks, String localeId = 'zh_CN'});

  /// 喂入一帧 PCM（仅 [supportsPcmInput]=true 的引擎有效）。
  void feedPcm(Uint8List frame);

  /// 停止采集/识别并等待最终文本。
  Future<AsrTranscript> stopAsr();

  /// 异常取消（不保证返回结果），用于页面退出/用户放弃。
  Future<void> cancelAsr();

  /// 合成并播放一段文本，播放结束（或被 [stopSpeak] 停止）后返回计时结果。
  Future<TtsResult> speak(
    String text, {
    String languageTag = 'zh-CN',
    double rate = 1.0,
  });

  /// 停止当前播放（若有）。
  Future<void> stopSpeak();

  Future<void> dispose();
}
