/// EngineManager（实验手册角色）：统一管理 ASR/TTS 的服务器端与端侧实现、
/// 引擎偏好持久化、可用性探测、“端侧不可用→服务器”的自动回退，
/// 以及全局唯一的录音器与朗读状态（防止多段播放重叠）。
library;

import 'package:flutter/foundation.dart';

import '../../common/api_client.dart';
import '../settings_service.dart';
import 'device_speech_engine.dart';
import 'pcm_recorder.dart';
import 'server_speech_engine.dart';
import 'sherpa_speech_engine.dart';
import 'speech_engine.dart';
import 'speech_models.dart';

class EngineManager extends ChangeNotifier {
  final SettingsService settings;
  final ApiClient api;
  final SpeechEngine server;
  final SpeechEngine device;

  /// D1：独立的本机 Sherpa 离线引擎（与系统语音 [device] 严格区分，
  /// 仅用于严格同音频回放；不参与“端侧不可用→服务器”的回退链）。
  final SpeechEngine sherpa;
  final AudioInputRecorder recorder;

  VoiceEngineKind _asrPref;
  VoiceEngineKind _ttsPref;
  double _speechRate;
  bool _uploadAudio;

  EngineProbe _probe = EngineProbe.initial();
  bool probing = false;
  String? lastNotice;

  bool speaking = false;
  String? speakingLabel;

  EngineManager(
    this.settings,
    this.api, {
    SpeechEngine? serverEngine,
    SpeechEngine? deviceEngine,
    SpeechEngine? sherpaEngine,
    AudioInputRecorder? recorder,
  })  : server = serverEngine ?? ServerSpeechEngine(api),
        device = deviceEngine ?? DeviceSpeechEngine(),
        sherpa = sherpaEngine ?? SherpaSpeechEngine(),
        recorder = recorder ?? PcmRecorder(),
        _asrPref = settings.asrEngine,
        _ttsPref = settings.ttsEngine,
        _speechRate = settings.speechRate,
        _uploadAudio = settings.uploadAudio;

  // ---------- 偏好 ----------
  VoiceEngineKind get asrPref => _asrPref;
  VoiceEngineKind get ttsPref => _ttsPref;
  double get speechRate => _speechRate;
  bool get uploadAudio => _uploadAudio;
  EngineProbe get probe => _probe;

  /// 实际生效的 ASR 引擎：偏好端侧但探测不可用时回退服务器（结果必须按服务器计）。
  VoiceEngineKind get effectiveAsr {
    if (_asrPref == VoiceEngineKind.device && !_probe.asrAvailable) return VoiceEngineKind.server;
    return _asrPref;
  }

  VoiceEngineKind get effectiveTts {
    if (_ttsPref == VoiceEngineKind.device && !_probe.ttsAvailable) return VoiceEngineKind.server;
    return _ttsPref;
  }

  bool get asrFallbackActive => _asrPref == VoiceEngineKind.device && !_probe.asrAvailable;
  bool get ttsFallbackActive => _ttsPref == VoiceEngineKind.device && !_probe.ttsAvailable;

  String? get asrFallbackReason => asrFallbackActive ? _probe.asrDetail : null;
  String? get ttsFallbackReason => ttsFallbackActive ? _probe.ttsDetail : null;

  /// 启动后调用：读取持久化偏好已在构造完成，这里只做端侧能力探测（永不抛出）。
  Future<void> init() => refreshDeviceProbe();

  Future<void> refreshDeviceProbe() async {
    probing = true;
    notifyListeners();
    final asrOk = await device.probeAsr();
    final ttsOk = await device.probeTts();
    _probe = EngineProbe(
      asrAvailable: asrOk,
      ttsAvailable: ttsOk,
      asrDetail: device.asrProbeDetail,
      ttsDetail: device.ttsProbeDetail,
      checkedAt: DateTime.now(),
    );
    probing = false;
    notifyListeners();
  }

  Future<void> setAsrPref(VoiceEngineKind kind) async {
    _asrPref = kind;
    await settings.setAsrEngine(kind);
    if (kind == VoiceEngineKind.device && !_probe.asrAvailable && !probing) {
      // 用户显式选择端侧但尚无能力结论：立即探测一次，UI 据结果显示回退原因。
      await refreshDeviceProbe();
    }
    notifyListeners();
  }

  Future<void> setTtsPref(VoiceEngineKind kind) async {
    _ttsPref = kind;
    await settings.setTtsEngine(kind);
    if (kind == VoiceEngineKind.device && !_probe.ttsAvailable && !probing) {
      await refreshDeviceProbe();
    }
    notifyListeners();
  }

  Future<void> setSpeechRate(double rate) async {
    _speechRate = rate.clamp(SettingsService.minSpeechRate, SettingsService.maxSpeechRate);
    await settings.setSpeechRate(_speechRate);
    notifyListeners();
  }

  Future<void> setUploadAudio(bool value) async {
    _uploadAudio = value;
    await settings.setUploadAudio(value);
    notifyListeners();
  }

  /// 统一朗读入口：按生效 TTS 引擎分发，回退时在结果中如实标记。
  Future<TtsResult> speak(String text, {required String languageTag}) async {
    if (text.trim().isEmpty) {
      throw ArgumentError('朗读内容为空');
    }
    final useDevice = effectiveTts == VoiceEngineKind.device;
    final fallback = ttsFallbackActive;
    final reason = ttsFallbackReason;
    speaking = true;
    speakingLabel = useDevice ? '端侧朗读' : '服务器朗读';
    notifyListeners();
    try {
      final TtsResult result;
      if (useDevice) {
        result = await device.speak(text, languageTag: languageTag, rate: _speechRate);
      } else {
        result = await server.speak(text, languageTag: languageTag, rate: _speechRate);
      }
      if (fallback) {
        return TtsResult(
          kind: result.kind,
          engineDetail: result.engineDetail,
          voice: result.voice,
          clientPlayMs: result.clientPlayMs,
          pcm: result.pcm,
          firstChunkMs: result.firstChunkMs,
          synthMs: result.synthMs,
          audioMs: result.audioMs,
          rtf: result.rtf,
          requestMs: result.requestMs,
          startEventMs: result.startEventMs,
          stopped: result.stopped,
          fellBack: true,
          fallbackReason: reason,
        );
      }
      return result;
    } finally {
      speaking = false;
      speakingLabel = null;
      notifyListeners();
    }
  }

  /// 停止全部可能的播放（当前只有一个生效引擎在响，双调安全）。
  Future<void> stopSpeaking() async {
    await server.stopSpeak();
    await device.stopSpeak();
    speaking = false;
    speakingLabel = null;
    notifyListeners();
  }

  /// 当前 ASR 是否允许向服务器发送录音：隐私开关关闭时硬禁止，不允许绕过。
  bool get serverUploadAllowed => _uploadAudio;

  @override
  void dispose() {
    server.dispose();
    device.dispose();
    sherpa.dispose();
    recorder.dispose();
    super.dispose();
  }
}
