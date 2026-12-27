/// 实验设备标识：
///  - Android C3-A（荣耀 30 / HarmonyOS 4.2.0.121 等）通过原生 MethodChannel
///    读取厂商、品牌、机型、兼容 Android 版本/API 与 HarmonyOS 版本；
///  - iOS C3-B（iPhone 15 等）通过同一通道读取 utsname.machine 硬件标识、
///    systemName/systemVersion；不读取 UIDevice.name / identifierForVendor；
///  - 桌面/测试环境回退到 dart:io 的操作系统与版本串；
///  - 不读取、不保存序列号 / ANDROID_ID / UDID 等持久设备标识；
///  - 用户可在设置页手动确认或更正最终写入 bench_records.device 的展示串，
///    覆盖值经 shared_preferences 持久化，仅影响之后提交的记录。
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'settings_service.dart';

class DeviceProfile extends ChangeNotifier {
  final SettingsService settings;

  DeviceProfile(this.settings);

  static const MethodChannel _channel =
      MethodChannel('cn.lab7.voice_lab/device_info');

  /// C3-A：枚举系统 `android.speech.RecognitionService`（仅 Android）。
  /// 返回原生侧组装的原始 Map（services/recognitionAvailable/
  /// onDeviceRecognitionAvailable/sdkInt）；非 Android、旧 APK 无此方法或
  /// 通道异常时返回 null，调用方必须安全退回旧的 initialize/locales 探测。
  static Future<Map<String, dynamic>?> queryRecognitionServices() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMapMethod<String, dynamic>(
          'getRecognitionServices');
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  bool _detecting = false;
  bool get detecting => _detecting;

  /// 原生通道返回的原始字段（仅用于设置页明细展示）。
  Map<String, dynamic>? _info;
  Map<String, dynamic>? get info => _info;

  String? _detectedLabel;
  String? get detectedLabel => _detectedLabel;

  /// 实际写入记录的 device：手动覆盖优先，其次自动识别，最后安全回退。
  String get effectiveLabel {
    final override = settings.deviceLabelOverride;
    if (override != null && override.isNotEmpty) return override;
    final d = _detectedLabel;
    if (d != null && d.isNotEmpty) return d;
    return _fallbackLabel();
  }

  bool get hasOverride => settings.deviceLabelOverride != null;

  /// 启动时调用一次；任何通道/平台异常都不得影响 App 启动。
  Future<void> detect() async {
    if (_detecting) return;
    _detecting = true;
    notifyListeners();
    try {
      if (Platform.isAndroid) {
        final raw = await _channel.invokeMapMethod<String, dynamic>('getDeviceInfo');
        _info = raw == null ? null : Map<String, dynamic>.unmodifiable(raw);
        _detectedLabel = composeAndroidLabel(raw);
      } else if (Platform.isIOS) {
        // C3-B：iOS 原生侧仅提供 machine（iPhone15,4 等）/model/系统名与版本。
        final raw = await _channel.invokeMapMethod<String, dynamic>('getDeviceInfo');
        _info = raw == null ? null : Map<String, dynamic>.unmodifiable(raw);
        _detectedLabel = composeIosLabel(raw);
      } else {
        _detectedLabel = _composeDesktopLabel();
      }
    } catch (_) {
      _info = null;
      _detectedLabel = _fallbackLabel();
    } finally {
      _detecting = false;
      notifyListeners();
    }
  }

  /// 保存用户确认/更正后的标识；传 null 恢复自动识别。
  Future<void> saveOverride(String? label) async {
    await settings.setDeviceLabelOverride(label);
    notifyListeners();
  }

  // ---------- 标签组合 ----------

  String _composeDesktopLabel() {
    final os = Platform.operatingSystem;
    final ver = Platform.operatingSystemVersion.trim();
    return ver.isEmpty ? os : '$os · $ver';
  }

  String _fallbackLabel() {
    try {
      // C3-B：iOS 通道异常时给出可人工确认的保守串，不回退成内核版本。
      if (Platform.isIOS) return 'iOS · 设备信息待人工确认';
      return '${Platform.operatingSystem} · voice_lab C3-A';
    } catch (_) {
      return 'voice_lab C3-A';
    }
  }

  /// C3-B：本次目标真机 iPhone 15 系列的营销名映射；未收录的 machine 标识
  /// （如更新的 iPhone17,x）一律原样显示，绝不编造机型，用户可在设置页覆盖。
  @visibleForTesting
  static const Map<String, String> iosMarketingNames = {
    'iPhone15,4': 'iPhone 15',
    'iPhone15,5': 'iPhone 15 Plus',
    'iPhone16,1': 'iPhone 15 Pro',
    'iPhone16,2': 'iPhone 15 Pro Max',
  };

  /// 组合 iOS 标签。典型结果：
  /// `iPhone 15（iPhone15,4） · iOS 18.2`；
  /// 未收录机型：`iPhone17,1 · iOS 26.0`；字段缺失时保守降级。
  @visibleForTesting
  static String composeIosLabel(Map<dynamic, dynamic>? d) {
    if (d == null) return 'iOS · 设备信息待人工确认';
    final machine = (d['machine'] ?? '').toString().trim();
    final model = (d['model'] ?? '').toString().trim();
    final systemName = (d['systemName'] ?? '').toString().trim();
    final systemVersion = (d['systemVersion'] ?? '').toString().trim();
    final osName = systemName.isNotEmpty ? systemName : 'iOS';

    final marketing = iosMarketingNames[machine];
    final String org;
    if (marketing != null && machine.isNotEmpty) {
      org = '$marketing（$machine）';
    } else if (machine.isNotEmpty) {
      org = machine;
    } else if (model.isNotEmpty) {
      org = model;
    } else {
      org = 'iOS 设备';
    }

    final system = systemVersion.isNotEmpty
        ? '$osName $systemVersion'
        : '系统版本待人工确认';
    return '$org · $system';
  }

  /// 从 Build.DISPLAY / INCREMENTAL 中提取四段版本号（如 4.2.0.121）。
  static final RegExp _fullVersionRe = RegExp(r'(\d+\.\d+\.\d+\.\d+)');

  @visibleForTesting
  static String? extractFullVersion(String? text) {
    if (text == null) return null;
    final m = _fullVersionRe.firstMatch(text);
    return m?.group(1);
  }

  /// 组合 Android 标签。荣耀 30 在 HarmonyOS 4.2 下典型结果：
  /// `HONOR BMH-AN10 · HarmonyOS 4.2.0.121（兼容 Android 12 / API 31）`。
  /// 任一关键字段缺失时降级为可确认的保守串，绝不编造机型或版本。
  @visibleForTesting
  static String composeAndroidLabel(Map<dynamic, dynamic>? d) {
    if (d == null) return 'Android · 设备信息待人工确认';
    final manufacturer = (d['manufacturer'] ?? '').toString().trim();
    final brand = (d['brand'] ?? '').toString().trim();
    final model = (d['model'] ?? '').toString().trim();
    final release = (d['androidRelease'] ?? '').toString().trim();
    final sdk = d['sdkInt']?.toString().trim() ?? '';
    final harmony = (d['harmonyVersion'] ?? '').toString().trim();
    final display = (d['display'] ?? '').toString();
    final incremental = (d['incremental'] ?? '').toString();

    // 机型名：优先 brand + model（HONOR BMH-AN10）；brand 与 manufacturer
    // 相同时不重复；都缺失时保留 manufacturer 或占位。
    final orgParts = <String>[];
    if (brand.isNotEmpty) orgParts.add(brand);
    if (model.isNotEmpty && model != brand) orgParts.add(model);
    if (orgParts.isEmpty && manufacturer.isNotEmpty) orgParts.add(manufacturer);
    if (orgParts.isEmpty) orgParts.add('Android 设备');
    final org = orgParts.join(' ');

    final compat = <String>[
      if (release.isNotEmpty) 'Android $release',
      if (sdk.isNotEmpty && sdk != '0') 'API $sdk',
    ].join(' / ');

    final harmonyFull = extractFullVersion(display) ??
        extractFullVersion(incremental) ??
        (harmony.isNotEmpty ? harmony : null);

    final system = harmonyFull != null
        ? 'HarmonyOS $harmonyFull'
        : (compat.isNotEmpty ? compat : '系统版本待人工确认');

    final suffix = harmonyFull != null && compat.isNotEmpty ? '（兼容 $compat）' : '';
    return '$org · $system$suffix';
  }
}
