// C1 原生工程幂等配置脚本：bootstrap.sh / bootstrap.ps1 在 flutter create
// 重建平台脚手架后统一调用，恢复 macOS / Android / iOS 的网络、麦克风与
// 局域网明文 HTTP 配置。可重复执行，已存在的键不会重复插入。
//
// 用法：dart run scripts/configure_native.dart   （在 lab7_basic/app 目录）
import 'dart:io';

void main() {
  final script = File.fromUri(Platform.script).absolute;
  final appDir = Platform.environment['LAB7_APP_DIR'] != null
      ? Directory(Platform.environment['LAB7_APP_DIR']!)
      : script.parent.parent;
  if (!File('${appDir.path}/pubspec.yaml').existsSync()) {
    stderr.writeln('[configure_native] 未找到 pubspec.yaml，app 目录推断错误: ${appDir.path}');
    exit(2);
  }
  print('[configure_native] app dir = ${appDir.path}');

  // ---------- macOS entitlements：出站网络 + 麦克风 ----------
  for (final name in ['DebugProfile.entitlements', 'Release.entitlements']) {
    final f = File('${appDir.path}/macos/Runner/$name');
    _insertKeysBeforeDictClose(f, {
      'com.apple.security.network.client': true,
      'com.apple.security.device.audio-input': true,
    });
  }
  // macOS Info.plist：应用显示名 + 麦克风/语音识别用途说明（C2-A 起真实录音）
  _insertPlistKeys(File('${appDir.path}/macos/Runner/Info.plist'), {
    'CFBundleDisplayName': 'Voice Lab',
    'NSMicrophoneUsageDescription': '用于会议、翻译与生活记录的语音输入：采集 16kHz 单声道 PCM 并发送至所选识别引擎。',
    'NSSpeechRecognitionUsageDescription': '用于端侧系统语音识别，将语音实时转换为会议、翻译与生活记录文本。',
  });

  // ---------- iOS：麦克风 / 语音识别 / 本地网络 / 局域网明文 HTTP（开发期） ----------
  final iosInfo = File('${appDir.path}/ios/Runner/Info.plist');
  _insertPlistKeys(iosInfo, {
    'NSMicrophoneUsageDescription': '用于会议、翻译与生活记录的语音输入。',
    'NSSpeechRecognitionUsageDescription': '用于将语音转换为会议与翻译文本。',
    'NSLocalNetworkUsageDescription':
        '用于在您确认的可信私人局域网内连接实验后端，传输语音识别与指标数据；不会访问公共互联网上的明文服务。',
  });
  _ensureIosAts(iosInfo);

  // C3-B：flutter create 重建 ios/ 脚手架后，恢复定制 AppDelegate
  // （cn.lab7.voice_lab/device_info 通道的 iOS getDeviceInfo 实现）。
  final appDelegate = File('${appDir.path}/ios/Runner/AppDelegate.swift');
  _ensureIosAppDelegateSwift(appDelegate);

  // ---------- Android：网络/录音权限、明文 HTTP、应用名 ----------
  final manifest = File('${appDir.path}/android/app/src/main/AndroidManifest.xml');
  _configureAndroidManifest(manifest);

  // C3-A：flutter create 重建 android/ 脚手架后，恢复定制 MainActivity
  // （device_info 通道 + getRecognitionServices 诊断），保证从空平台目录重建不丢能力。
  final mainActivity = File(
      '${appDir.path}/android/app/src/main/kotlin/cn/lab7/voice_lab/MainActivity.kt');
  _ensureMainActivityKt(mainActivity);

  print('[configure_native] 完成。');
}

/// 在 entitlements/plist 的最后一个 </dict> 前插入 `<key>..</key><true/>`。
void _insertKeysBeforeDictClose(File f, Map<String, bool> boolKeys) {
  if (!f.existsSync()) {
    stderr.writeln('[configure_native] 跳过（不存在）: ${f.path}');
    return;
  }
  var xml = f.readAsStringSync();
  var changed = false;
  final insert = StringBuffer();
  boolKeys.forEach((key, value) {
    if (xml.contains('<key>$key</key>')) return;
    insert.writeln('\t<key>$key</key>');
    insert.writeln('\t<${value ? 'true' : 'false'}/>');
    changed = true;
  });
  if (changed) {
    xml = xml.replaceFirst(RegExp(r'\n</dict>\s*</plist>\s*$'), '\n$insert</dict>\n</plist>\n');
    f.writeAsStringSync(xml);
    final segs = f.uri.pathSegments.where((s) => s.isNotEmpty).toList();
    print('[configure_native] 更新 ${segs.length >= 2 ? segs.sublist(segs.length - 2).join('/') : f.path}');
  }
}

/// 插入字符串型 plist 键（若键不存在）。
void _insertPlistKeys(File f, Map<String, String> stringKeys) {
  if (!f.existsSync()) {
    stderr.writeln('[configure_native] 跳过（不存在）: ${f.path}');
    return;
  }
  var xml = f.readAsStringSync();
  var changed = false;
  // 已存在的键：值不一致时更新（如麦克风文案随轮次演进），保持幂等。
  stringKeys.forEach((key, value) {
    final keyPattern = RegExp('(<key>${RegExp.escape(key)}</key>\\s*<string>)[^<]*(</string>)');
    final match = keyPattern.firstMatch(xml);
    if (match != null) {
      if (match.group(0)!.contains('>$value<')) return;
      xml = xml.replaceFirst(keyPattern, '${match.group(1)}$value${match.group(2)}');
      changed = true;
    }
  });
  final insert = StringBuffer();
  stringKeys.forEach((key, value) {
    if (xml.contains('<key>$key</key>')) return;
    insert.writeln('\t<key>$key</key>');
    insert.writeln('\t<string>$value</string>');
    changed = true;
  });
  if (changed) {
    xml = xml.replaceFirst(RegExp(r'\n</dict>\s*</plist>\s*$'), '\n$insert</dict>\n</plist>\n');
    f.writeAsStringSync(xml);
    print('[configure_native] 更新 ${f.uri.pathSegments.last}');
  }
}

/// iOS ATS（C3-B 收紧）：仅保留 NSAllowsLocalNetworking，允许访问非限定域名、
/// `.local` 域名与 IP 字面量的局域网明文 HTTP；**不使用**
/// NSAllowsArbitraryLoads 全局放开。对历史脚本写入的“双 true”配置做幂等收敛：
/// 删除 NSAllowsArbitraryLoads，并确保 ATS 字典内含 NSAllowsLocalNetworking。
/// 注意：iOS 17+ 直连固定局域网 IP 若仍被拦截，应按当时所选网络的具体 IP/CIDR
/// 在 NSExceptionDomains 中做最小例外（属于部署期配置，见 C3-B 证据）。
void _ensureIosAts(File f) {
  if (!f.existsSync()) return;
  var xml = f.readAsStringSync();
  final original = xml;

  // 移除历史版本写入的全局任意加载例外（精确键 + true 形态）。
  xml = xml.replaceAll(
      RegExp(r'\n[ \t]*<key>NSAllowsArbitraryLoads</key>\s*<true/>'), '');

  if (!xml.contains('<key>NSAppTransportSecurity</key>')) {
    const block = '''
	<key>NSAppTransportSecurity</key>
	<dict>
		<key>NSAllowsLocalNetworking</key>
		<true/>
	</dict>
''';
    xml = xml.replaceFirst(
        RegExp(r'\n</dict>\s*</plist>\s*$'), '\n$block</dict>\n</plist>\n');
  } else if (!xml.contains('<key>NSAllowsLocalNetworking</key>')) {
    xml = xml.replaceFirstMapped(
      RegExp(r'(<key>NSAppTransportSecurity</key>\s*<dict>)'),
      (m) =>
          '${m.group(1)}\n\t\t<key>NSAllowsLocalNetworking</key>\n\t\t<true/>',
    );
  }

  if (xml != original) {
    f.writeAsStringSync(xml);
    print('[configure_native] iOS Info.plist ATS 已收敛为仅局域网（NSAllowsLocalNetworking，无 ArbitraryLoads）');
  }
}

/// 幂等确保 C3-B 定制 AppDelegate.swift 位于 ios/Runner/。
///
/// `flutter create .` 重建 ios/ 脚手架后，默认 AppDelegate（Flutter 3.50
/// 隐式引擎模板）不含 `cn.lab7.voice_lab/device_info` 通道的 iOS 实现。
/// 策略与 Android MainActivity 一致：文件已存在且同时含通道 marker 与
/// 隐式引擎 marker 时【原样保留】；仅当文件缺失或被还原成无 marker 模板时，
/// 才写入随本脚本维护的权威副本 [_appDelegateSwift]。
void _ensureIosAppDelegateSwift(File f) {
  const channelMarker = 'cn.lab7.voice_lab/device_info';
  const engineMarker = 'FlutterImplicitEngineBridge';
  if (f.existsSync()) {
    final current = f.readAsStringSync();
    if (current.contains(channelMarker) && current.contains(engineMarker)) {
      print('[configure_native] AppDelegate.swift 已含 iOS 设备通道，保留现状');
      return;
    }
    stderr.writeln(
        '[configure_native] 警告：${f.path} 存在但缺少 C3-B 定制标记，写入权威副本（原文件非定制版本）');
  } else {
    f.parent.createSync(recursive: true);
  }
  f.writeAsStringSync(_appDelegateSwift);
  print('[configure_native] 写入 ios/Runner/AppDelegate.swift（C3-B 设备通道权威副本）');
}

void _configureAndroidManifest(File f) {
  if (!f.existsSync()) {
    stderr.writeln('[configure_native] 跳过（不存在）: ${f.path}');
    return;
  }
  var xml = f.readAsStringSync();
  final original = xml;

  const permissions = [
    'android.permission.INTERNET',
    'android.permission.RECORD_AUDIO',
  ];
  final permInsert = StringBuffer();
  for (final p in permissions) {
    if (!xml.contains('android:name="$p"')) {
      permInsert.writeln('    <uses-permission android:name="$p"/>');
    }
  }
  if (permInsert.isNotEmpty) {
    xml = xml.replaceFirstMapped(RegExp(r'(<manifest[^>]*>\s*)'),
        (m) => '${m.group(1)}${permInsert.toString()}');
  }

  // 应用显示名与局域网明文 HTTP（开发期）。
  xml = xml.replaceAll('android:label="voice_lab"', 'android:label="Voice Lab"');
  if (!xml.contains('android:usesCleartextTraffic')) {
    xml = xml.replaceFirstMapped(
      RegExp(r'(<application\b[^>]*?)>'),
      (m) => '${m.group(1)}\n        android:usesCleartextTraffic="true">',
    );
  }

  // C3-A：Android 11+ 包可见性。speech_to_text 绑定 RecognitionService、
  // flutter_tts 绑定 TTS_SERVICE，重建脚手架后也必须保证 queries 存在。
  xml = _ensureQueryAction(xml, 'android.speech.RecognitionService');
  xml = _ensureQueryAction(xml, 'android.intent.action.TTS_SERVICE');

  if (xml != original) {
    f.writeAsStringSync(xml);
    print('[configure_native] 更新 AndroidManifest.xml');
  }
}

/// 幂等确保 `<queries>` 中存在指定 action 的 `<intent>`；
/// 若 manifest 完全没有 `<queries>`，则在 `</manifest>` 前新建整块。
String _ensureQueryAction(String xml, String action) {
  if (xml.contains('android:name="$action"')) return xml;
  final block = '        <intent>\n'
      '            <action android:name="$action"/>\n'
      '        </intent>\n';
  final queriesClose = RegExp(r'([ \t]*)</queries>');
  if (queriesClose.hasMatch(xml)) {
    return xml.replaceFirstMapped(queriesClose, (m) => '$block${m.group(0)}');
  }
  final queriesBlock = '    <queries>\n$block    </queries>\n';
  return xml.replaceFirst(RegExp(r'</manifest>\s*$'), '$queriesBlock</manifest>\n');
}

/// 幂等确保 C3-A 定制 MainActivity.kt 位于 Flutter 约定的 Kotlin 包路径。
///
/// `flutter create .` 重建 android/ 脚手架后，默认 MainActivity 仅继承
/// FlutterActivity，不含：
///  - `cn.lab7.voice_lab/device_info` 通道的 getDeviceInfo（机型/HarmonyOS）；
///  - getRecognitionServices（枚举系统 RecognitionService，诊断荣耀30 仅含
///    FakeRecognitionService、无真实中文听写 Provider）。
///
/// 策略：文件已存在且同时含两个定制标记时【原样保留】，绝不覆盖真实工程里的
/// 人工修改；仅当文件缺失（空平台目录重建）或被还原成无标记的模板时，才写入
/// 随本脚本维护的权威副本 [_mainActivityKt]。
void _ensureMainActivityKt(File f) {
  const channelMarker = 'cn.lab7.voice_lab/device_info';
  const servicesMarker = 'getRecognitionServices';
  if (f.existsSync()) {
    final current = f.readAsStringSync();
    if (current.contains(channelMarker) && current.contains(servicesMarker)) {
      print('[configure_native] MainActivity.kt 已含设备通道与识别服务枚举，保留现状');
      return;
    }
    stderr.writeln(
        '[configure_native] 警告：${f.path} 存在但缺少 C3 定制标记，写入权威副本（原文件非定制版本）');
  } else {
    f.parent.createSync(recursive: true);
  }
  f.writeAsStringSync(_mainActivityKt);
  print('[configure_native] 写入 android/app/src/main/kotlin/cn/lab7/voice_lab/MainActivity.kt');
}

/// C3-A 定制 MainActivity 的权威副本；与
/// android/app/src/main/kotlin/cn/lab7/voice_lab/MainActivity.kt 保持一致。
/// 仅读取厂商/机型/系统版本与 RecognitionService 声明，不读取 SERIAL/ANDROID_ID。
const String _mainActivityKt = r'''package cn.lab7.voice_lab

import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.speech.SpeechRecognizer
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// C3-A：向 Flutter 侧提供真实机型与系统版本，用于 bench_records.device。
/// 只读取厂商/品牌/机型名、Android 版本/API、Build.DISPLAY 与 HarmonyOS 版本，
/// 明确不读取 SERIAL / ANDROID_ID 等设备标识。
class MainActivity : FlutterActivity() {
    private val channelName = "cn.lab7.voice_lab/device_info"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getDeviceInfo" -> result.success(buildDeviceInfo())
                    // C3-A：枚举系统 RecognitionService，诊断荣耀30 仅含
                    // FakeRecognitionService、缺少真实听写 Provider 的问题。
                    "getRecognitionServices" -> result.success(buildRecognitionServices())
                    else -> result.notImplemented()
                }
            }
    }

    /// 返回 SpeechRecognizer 可解析的 RecognitionService 列表与框架级可用性标记。
    /// 仅读取服务声明（包名/类名/标签/权限/进程），不读取任何用户数据。
    private fun buildRecognitionServices(): Map<String, Any?> {
        val intent = Intent(RECOGNITION_SERVICE_ACTION)
        val resolved = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.queryIntentServices(
                    intent,
                    PackageManager.ResolveInfoFlags.of(0)
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.queryIntentServices(intent, 0)
            }
        } catch (_: Throwable) {
            emptyList()
        }

        val services = resolved.mapNotNull { ri ->
            val si = ri.serviceInfo ?: return@mapNotNull null
            mapOf(
                "package" to si.packageName,
                "service" to si.name,
                "label" to ri.loadLabel(packageManager).toString(),
                "permission" to (si.permission ?: ""),
                "processName" to (si.processName ?: ""),
                "enabled" to si.enabled,
                "exported" to si.exported
            )
        }

        val recognitionAvailable = try {
            SpeechRecognizer.isRecognitionAvailable(this)
        } catch (_: Throwable) {
            false
        }
        val onDeviceAvailable: Boolean? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                SpeechRecognizer.isOnDeviceRecognitionAvailable(this)
            } catch (_: Throwable) {
                false
            }
        } else {
            null
        }

        return mapOf(
            "sdkInt" to Build.VERSION.SDK_INT,
            "recognitionAvailable" to recognitionAvailable,
            "onDeviceRecognitionAvailable" to onDeviceAvailable,
            "services" to services
        )
    }

    companion object {
        // 等价于 RecognitionService.SERVICE_INTERFACE，用字面量避免低版本常量引用歧义。
        private const val RECOGNITION_SERVICE_ACTION = "android.speech.RecognitionService"
    }

    private fun buildDeviceInfo(): Map<String, Any?> {
        // 荣耀 30 升级 HarmonyOS 4.x 后，android.os.Build 仍报告兼容的
        // Android 版本/API；HarmonyOS 营销版本通过系统属性或 BuildEx 反射补全。
        val harmonyVersion = readSystemProperty("hw_sc.build.platform.version")
            ?: readBuildExMethod("getHarmonyVersion")
            ?: readBuildExField("VERSION")
        return mapOf(
            "manufacturer" to Build.MANUFACTURER,
            "brand" to Build.BRAND,
            "model" to Build.MODEL,
            "device" to Build.DEVICE,
            "androidRelease" to Build.VERSION.RELEASE,
            "sdkInt" to Build.VERSION.SDK_INT,
            "incremental" to Build.VERSION.INCREMENTAL,
            "display" to Build.DISPLAY,
            "harmonyVersion" to harmonyVersion,
            "osBrand" to readBuildExMethod("getOsBrand")
        )
    }

    private fun readSystemProperty(key: String): String? = try {
        val cls = Class.forName("android.os.SystemProperties")
        val get = cls.getMethod("get", String::class.java)
        (get.invoke(null, key) as? String)?.takeIf { it.isNotBlank() }
    } catch (_: Throwable) {
        null
    }

    private fun readBuildExMethod(name: String): String? = try {
        val cls = Class.forName("com.huawei.system.BuildEx")
        val method = cls.methods.firstOrNull { it.name == name && it.parameterTypes.isEmpty() }
        (method?.invoke(null) as? String)?.takeIf { it.isNotBlank() }
    } catch (_: Throwable) {
        null
    }

    private fun readBuildExField(name: String): String? = try {
        val cls = Class.forName("com.huawei.system.BuildEx")
        val field = cls.fields.firstOrNull { it.name == name }
        (field?.get(null) as? String)?.takeIf { it.isNotBlank() }
    } catch (_: Throwable) {
        null
    }
}
''';

/// C3-B iOS 权威 AppDelegate 副本（与 ios/Runner/AppDelegate.swift 保持一致）。
/// 基于 Flutter 3.50 隐式引擎模板（FlutterImplicitEngineDelegate），
/// 额外注册 cn.lab7.voice_lab/device_info 通道的 getDeviceInfo。
/// 仅返回 utsname.machine / model / systemName / systemVersion，
/// 不返回 UIDevice.name、identifierForVendor 或任何 UDID/序列号。
const String _appDelegateSwift = r'''
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // C3-B：与 Android 端同名的设备信息通道（cn.lab7.voice_lab/device_info）。
    let channel = FlutterMethodChannel(
      name: "cn.lab7.voice_lab/device_info",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "getDeviceInfo":
        result(AppDelegate.buildDeviceInfo())
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// 组装 iOS 设备信息 Map；任何读取失败都降级为空串，由 Dart 侧保守显示。
  private static func buildDeviceInfo() -> [String: Any] {
    var systemInfo = utsname()
    uname(&systemInfo)
    // utsname.machine 是固定长度 C 字符元组，用 Mirror 安全拼接至首个 NUL。
    let machine = Mirror(reflecting: systemInfo.machine).children.reduce("") { acc, element in
      guard let value = element.value as? Int8, value != 0 else { return acc }
      return acc + String(UnicodeScalar(UInt8(value)))
    }
    let device = UIDevice.current
    return [
      "platform": "ios",
      "machine": machine,
      "model": device.model,
      "systemName": device.systemName,
      "systemVersion": device.systemVersion,
    ]
  }
}
''';
