import 'package:shared_preferences/shared_preferences.dart';

import 'voice/speech_models.dart';

/// 用户设置：服务器地址、ASR/TTS 引擎偏好、语速与音频上传隐私开关。
/// 全部通过 shared_preferences 持久化，重启后恢复。
class SettingsService {
  static const String defaultBaseUrl = 'http://127.0.0.1:8776';
  static const String _kBaseUrl = 'voice_lab_server_base_url';
  static const String _kAsrEngine = 'voice_lab_asr_engine';
  static const String _kTtsEngine = 'voice_lab_tts_engine';
  static const String _kSpeechRate = 'voice_lab_speech_rate';
  static const String _kUploadAudio = 'voice_lab_upload_audio';
  static const String _kDeviceLabel = 'voice_lab_device_label_override';

  static const double defaultSpeechRate = 1.0;
  static const double minSpeechRate = 0.5;
  static const double maxSpeechRate = 1.5;

  final SharedPreferences prefs;

  SettingsService(this.prefs);

  // ---------- 服务器地址 ----------
  String get baseUrl {
    final v = prefs.getString(_kBaseUrl)?.trim();
    return (v == null || v.isEmpty) ? defaultBaseUrl : v;
  }

  Future<void> setBaseUrl(String url) => prefs.setString(_kBaseUrl, url.trim());

  /// 校验服务器地址：必须是 http/https 且含 host。返回错误文案，null 表示合法。
  static String? validateBaseUrl(String raw) {
    final v = raw.trim();
    if (v.isEmpty) return '地址不能为空';
    final u = Uri.tryParse(v);
    if (u == null || (!u.isScheme('http') && !u.isScheme('https')) || u.host.isEmpty) {
      return '请输入合法地址，例如 http://127.0.0.1:8776';
    }
    if (v.endsWith('/')) return '地址不要以 / 结尾';
    return null;
  }

  // ---------- ASR / TTS 引擎偏好（默认服务器端） ----------
  VoiceEngineKind get asrEngine => VoiceEngineKindX.fromWire(prefs.getString(_kAsrEngine));

  Future<void> setAsrEngine(VoiceEngineKind kind) => prefs.setString(_kAsrEngine, kind.wire);

  VoiceEngineKind get ttsEngine => VoiceEngineKindX.fromWire(prefs.getString(_kTtsEngine));

  Future<void> setTtsEngine(VoiceEngineKind kind) => prefs.setString(_kTtsEngine, kind.wire);

  // ---------- 语速（0.5–1.5，1.0 为正常） ----------
  double get speechRate {
    final v = prefs.getDouble(_kSpeechRate);
    if (v == null) return defaultSpeechRate;
    return v.clamp(minSpeechRate, maxSpeechRate).toDouble();
  }

  Future<void> setSpeechRate(double rate) =>
      prefs.setDouble(_kSpeechRate, rate.clamp(minSpeechRate, maxSpeechRate).toDouble());

  // ---------- 隐私：是否允许上传录音到服务器识别（默认关闭） ----------
  bool get uploadAudio => prefs.getBool(_kUploadAudio) ?? false;

  Future<void> setUploadAudio(bool value) => prefs.setBool(_kUploadAudio, value);

  // ---------- C3-A：bench_records.device 手动确认/更正（null=用自动识别） ----------
  String? get deviceLabelOverride {
    final v = prefs.getString(_kDeviceLabel)?.trim();
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<void> setDeviceLabelOverride(String? value) async {
    final v = value?.trim();
    if (v == null || v.isEmpty) {
      await prefs.remove(_kDeviceLabel);
    } else {
      await prefs.setString(_kDeviceLabel, v);
    }
  }
}
