/// C2-A 语音测试共用假件：不触碰麦克风、插件通道与网络。
///  - [FakeVoiceEngine] 实现 SpeechEngine，记录调用并允许测试驱动回调/最终结果；
///  - [FakeAudioRecorder] 实现 AudioInputRecorder，可在 start/stop 时吐出指定帧；
///  - [buildFakeManager] 组装注入假件的 EngineManager。
library;

import 'dart:typed_data';

import 'package:voice_lab/common/api_client.dart';
import 'package:voice_lab/service/settings_service.dart';
import 'package:voice_lab/service/voice/engine_manager.dart';
import 'package:voice_lab/service/voice/pcm_recorder.dart';
import 'package:voice_lab/service/voice/speech_engine.dart';
import 'package:voice_lab/service/voice/speech_models.dart';

class FakeVoiceEngine implements SpeechEngine {
  @override
  final VoiceEngineKind kind;
  @override
  String id;
  @override
  String displayName;
  @override
  bool supportsPcmInput;

  bool asrAvailable;
  bool ttsAvailable;
  String asrDetailText;
  String ttsDetailText;

  int probeAsrCount = 0;
  int probeTtsCount = 0;
  int startCount = 0;
  int stopCount = 0;
  int cancelCount = 0;
  int speakCount = 0;
  int stopSpeakCount = 0;

  int uploaded = 0;
  final List<int> fedLengths = <int>[];
  final List<String> speakTexts = <String>[];
  final List<String> speakLangs = <String>[];
  String? lastLocale;

  AsrCallbacks? callbacks;
  String finalText;
  String finalEngineDetail;
  int? finalServerMs;
  String? finalServerSha256;
  TtsResult? speakResult;
  Object? startError;

  FakeVoiceEngine({
    this.kind = VoiceEngineKind.server,
    String? id,
    String? displayName,
    this.supportsPcmInput = true,
    this.asrAvailable = true,
    this.ttsAvailable = true,
    this.asrDetailText = 'fake ASR detail',
    this.ttsDetailText = 'fake TTS detail',
    this.finalText = '模拟转写文本',
    String? finalEngineDetail,
    this.finalServerMs = 42,
    this.finalServerSha256,
    this.startError,
  })  : id = id ?? (kind == VoiceEngineKind.server ? 'fake-server' : 'fake-device'),
        displayName = displayName ?? (kind == VoiceEngineKind.server ? 'fake:server' : 'fake:device'),
        finalEngineDetail = finalEngineDetail ?? (kind == VoiceEngineKind.server ? 'fake-server-engine' : 'fake-device-engine');

  @override
  int get uploadedBytes => uploaded;

  @override
  String get asrProbeDetail => asrDetailText;

  @override
  String get ttsProbeDetail => ttsDetailText;

  @override
  Future<bool> probeAsr() async {
    probeAsrCount++;
    return asrAvailable;
  }

  @override
  Future<bool> probeTts() async {
    probeTtsCount++;
    return ttsAvailable;
  }

  @override
  Future<void> startAsr({required AsrCallbacks callbacks, String localeId = 'zh_CN'}) async {
    startCount++;
    this.callbacks = callbacks;
    lastLocale = localeId;
    if (startError != null) throw startError!;
  }

  void emitReady() => callbacks?.onReady?.call();
  void emitPartial(String text) => callbacks?.onPartial?.call(text);
  void emitSegment(String text) => callbacks?.onSegment?.call(text);
  void emitFinal(String text) => callbacks?.onFinal?.call(text);
  void emitError(String message, {bool permissionDenied = false}) =>
      callbacks?.onError?.call(message, permissionDenied: permissionDenied);

  @override
  void feedPcm(Uint8List frame) {
    fedLengths.add(frame.length);
    uploaded += frame.length;
  }

  @override
  Future<AsrTranscript> stopAsr() async {
    stopCount++;
    // 模拟真实 WS 引擎：只有服务器假件回传 bytes/sha256；本机 Sherpa 假件保持 null/0。
    final isServer = kind == VoiceEngineKind.server && id != 'fake-sherpa';
    return AsrTranscript(
      text: finalText,
      engineDetail: finalEngineDetail,
      serverElapsedMs: finalServerMs,
      serverBytes: isServer ? uploaded : 0,
      serverSha256: isServer ? finalServerSha256 : null,
    );
  }

  @override
  Future<void> cancelAsr() async {
    cancelCount++;
  }

  @override
  Future<TtsResult> speak(
    String text, {
    String languageTag = 'zh-CN',
    double rate = 1.0,
    String? voiceOverride,
  }) async {
    speakCount++;
    speakTexts.add(text);
    speakLangs.add(languageTag);
    return speakResult ??
        TtsResult(
          kind: kind,
          engineDetail: 'fake:$id',
          voice: languageTag,
          clientPlayMs: 12,
        );
  }

  @override
  Future<void> stopSpeak() async {
    stopSpeakCount++;
  }

  @override
  Future<void> dispose() async {}
}

class FakeAudioRecorder implements AudioInputRecorder {
  bool recording = false;
  int startCount = 0;
  int stopCount = 0;
  int cancelCount = 0;

  void Function(Uint8List frame)? sink;
  final List<Uint8List> emitted = <Uint8List>[];

  /// start() 成功后立即同步吐出的帧（模拟录音回调）。
  List<Uint8List> framesOnStart = <Uint8List>[];

  /// stop() 时先吐出的余帧（模拟 PcmRecorder.flush 的不足 640B 尾帧）。
  List<Uint8List> framesOnStop = <Uint8List>[];

  /// stop() 返回的完整录音 PCM。
  Uint8List pcmOnStop = Uint8List(0);

  Object? startError;
  bool permissionGranted = true;
  int permissionCheckCount = 0;

  @override
  bool get isRecording => recording;

  @override
  Future<bool> hasPermission() async {
    permissionCheckCount++;
    return permissionGranted;
  }

  @override
  Future<void> start({
    required void Function(Uint8List frame) onFrame,
    void Function(Object error)? onError,
  }) async {
    startCount++;
    sink = onFrame;
    if (startError != null) throw startError!;
    recording = true;
    for (final f in framesOnStart) {
      emitted.add(f);
      onFrame(f);
    }
  }

  void emit(Uint8List frame) {
    emitted.add(frame);
    sink?.call(frame);
  }

  @override
  Future<Uint8List> stop() async {
    stopCount++;
    for (final f in framesOnStop) {
      emitted.add(f);
      sink?.call(f);
    }
    recording = false;
    return pcmOnStop;
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
    recording = false;
  }

  @override
  Future<void> dispose() async {}
}

/// 组装全部依赖均为假件的 EngineManager（不创建任何真实插件对象）。
EngineManager buildFakeManager(
  SettingsService settings, {
  FakeVoiceEngine? server,
  FakeVoiceEngine? device,
  FakeVoiceEngine? sherpa,
  FakeAudioRecorder? recorder,
}) {
  return EngineManager(
    settings,
    ApiClient('http://127.0.0.1:8776'),
    serverEngine: server ?? FakeVoiceEngine(kind: VoiceEngineKind.server),
    deviceEngine: device ??
        FakeVoiceEngine(
          kind: VoiceEngineKind.device,
          supportsPcmInput: false,
          asrAvailable: false,
          ttsAvailable: false,
        ),
    sherpaEngine: sherpa ??
        FakeVoiceEngine(
          kind: VoiceEngineKind.device,
          id: 'fake-sherpa',
          displayName: 'fake:local-sherpa',
          finalEngineDetail: 'fake-local-sherpa-engine',
          finalServerMs: null,
        ),
    recorder: recorder ?? FakeAudioRecorder(),
  );
}
