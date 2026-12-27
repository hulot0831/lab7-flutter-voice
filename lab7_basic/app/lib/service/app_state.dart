import 'package:flutter/foundation.dart';

import '../model/health_info.dart';
import 'api_service.dart';
import 'device_profile.dart';
import 'settings_service.dart';
import '../common/api_client.dart';
import '../common/api_exception.dart';
import 'voice/engine_manager.dart';
import 'voice/voice_session.dart';

/// 全局应用状态：持有服务器设置、唯一 ApiService、最近一次 health 结果，
/// 以及 C2-A 的语音引擎管理器 [voice] 与全局唯一 ASR 会话 [asr]。
/// EngineBar、设置页与各业务页都监听它；修改服务器地址后立即重新检测。
class AppState extends ChangeNotifier {
  final SettingsService settings;
  final ApiService api;
  final EngineManager voice;
  late final VoiceSession asr;

  /// C3-A：真实机型/系统版本标识（可在设置页手动更正）。
  late final DeviceProfile deviceProfile;

  HealthInfo? health;
  bool checking = false;
  String? healthError;
  DateTime? lastChecked;

  AppState._({
    required this.settings,
    required this.api,
    required this.voice,
    required bool autoCheck,
  }) {
    asr = VoiceSession(voice);
    deviceProfile = DeviceProfile(settings);
    // 本地通道识别，不依赖网络；失败会安全回退，不阻塞启动。
    deviceProfile.detect();
    voice.addListener(notifyListeners);
    if (autoCheck) checkHealth();
  }

  /// 正常入口：未注入 [apiService]/[engineManager] 时按设置创建真实实现。
  /// 测试可注入 FakeApi 与假引擎管理器。
  factory AppState(
    SettingsService settings, {
    bool autoCheck = true,
    ApiService? apiService,
    EngineManager? engineManager,
  }) {
    final svc = apiService ?? ApiService(ApiClient(settings.baseUrl));
    final engines = engineManager ?? EngineManager(settings, svc.client);
    return AppState._(
      settings: settings,
      api: svc,
      voice: engines,
      autoCheck: autoCheck,
    );
  }

  String get baseUrl => settings.baseUrl;

  Future<void> updateBaseUrl(String url) async {
    final error = SettingsService.validateBaseUrl(url);
    if (error != null) throw ApiException(400, error);
    await settings.setBaseUrl(url);
    api.client.baseUrl = url.trim();
    await checkHealth();
    notifyListeners();
  }

  Future<void> checkHealth() async {
    checking = true;
    healthError = null;
    notifyListeners();
    try {
      health = await api.health();
      lastChecked = DateTime.now();
    } on ApiException catch (e) {
      health = null;
      healthError = e.message;
    } catch (e) {
      health = null;
      healthError = '$e';
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    voice.removeListener(notifyListeners);
    asr.dispose();
    voice.dispose();
    api.client.dispose();
    super.dispose();
  }
}
