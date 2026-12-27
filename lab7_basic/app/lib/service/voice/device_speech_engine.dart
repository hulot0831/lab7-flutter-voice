/// DeviceSpeechEngine：macOS/iOS/Android 系统语音能力。
///  - ASR：speech_to_text（Apple SFSpeechRecognizer / Android SpeechRecognizer），自行占有麦克风，
///    不支持外部 PCM（supportsPcmInput=false），因此不会与 PcmRecorder 同时启动。
///  - TTS：flutter_tts（Darwin 为 AVSpeechSynthesizer；Android/HarmonyOS 兼容框架
///    为系统 TextToSpeech），实际音色由系统选择。
/// ASR/TTS 可用性分别探测；探测与运行时错误都转成中文可操作信息。
library;

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../device_profile.dart';
import 'speech_engine.dart';
import 'speech_models.dart';

/// Android 系统 `RecognitionService` 解析条目的轻量 Dart 映射（仅诊断/能力判定）。
class AndroidRecognitionService {
  final String packageName;
  final String serviceName;
  final String label;
  final String permission;
  final String processName;

  const AndroidRecognitionService({
    required this.packageName,
    required this.serviceName,
    this.label = '',
    this.permission = '',
    this.processName = '',
  });

  factory AndroidRecognitionService.fromMap(Map<dynamic, dynamic> m) {
    String s(Object? v) => v?.toString() ?? '';
    return AndroidRecognitionService(
      packageName: s(m['package']),
      serviceName: s(m['service']),
      label: s(m['label']),
      permission: s(m['permission']),
      processName: s(m['processName']),
    );
  }

  String get component => '$packageName/$serviceName';

  /// 厂商占位/桩/测试服务，或明确不属于听写引擎的基础设施服务
  /// （如荣耀 WiFi QoE 的 HwRouterModelRecognitionService）。
  bool get isStubOrNonDictation {
    final cls = serviceName.toLowerCase();
    final pkg = packageName.toLowerCase();
    final simple = cls.contains('.') ? cls.split('.').last : cls;
    if (simple.contains('fake') ||
        simple.contains('stub') ||
        simple.contains('dummy') ||
        simple.contains('mock')) {
      return true;
    }
    if (cls.contains('hwroutermodelrecognition') ||
        pkg.contains('wifiprobqeservice')) {
      return true;
    }
    return false;
  }
}

/// Android 端侧 ASR Provider 能力判定结论。[usable]=false 时 [reason] 可直接展示。
class AndroidAsrCapability {
  final bool usable;
  final String reason;
  final List<AndroidRecognitionService> services;
  final bool? frameworkRecognitionAvailable;

  const AndroidAsrCapability({
    required this.usable,
    required this.reason,
    required this.services,
    this.frameworkRecognitionAvailable,
  });

  /// 未做枚举（非 Android 或旧原生通道）时的中性结论：不拦截，退回 initialize 探测。
  static const AndroidAsrCapability unknown = AndroidAsrCapability(
    usable: true,
    reason: '',
    services: <AndroidRecognitionService>[],
  );
}

class DeviceSpeechEngine implements SpeechEngine {
  final SpeechToText _stt = SpeechToText();
  final FlutterTts _tts = FlutterTts();

  bool _asrAvailable = false;
  bool _ttsAvailable = false;
  String _asrDetail = '尚未探测';
  String _ttsDetail = '尚未探测';
  List<String> _localeIds = const [];

  /// C3-A：最近一次 Android RecognitionService 枚举判定（供设置页/UI 展示与测试）。
  AndroidAsrCapability _androidCapability = AndroidAsrCapability.unknown;
  AndroidAsrCapability get androidCapability => _androidCapability;

  AsrCallbacks? _callbacks;
  Completer<AsrTranscript>? _asrCompleter;
  String _lastWords = '';

  Completer<void>? _speakCompleter;
  bool _speakStopped = false;
  int _speakStartedAt = 0;

  /// C2-B：系统 TTS start 事件相对本次 speak 调用的毫秒数（未回调则为 null）。
  int? _speakStartEventMs;

  void _handleSpeakStart() {
    if (_speakStartedAt > 0) {
      _speakStartEventMs = DateTime.now().millisecondsSinceEpoch - _speakStartedAt;
    }
  }

  @override
  VoiceEngineKind get kind => VoiceEngineKind.device;

  @override
  String get id => 'device';

  /// C3-A：ASR/TTS 引擎标识按真实平台区分，避免在荣耀 Android 真机上
  /// 把端侧引擎误记为苹果 AVSpeechSynthesizer。
  static String get asrEngineToken {
    if (Platform.isAndroid) return 'AndroidSpeechRecognizer';
    if (Platform.isIOS) return 'AppleSpeechRecognizer-iOS';
    if (Platform.isMacOS) return 'AppleSpeechRecognizer-macOS';
    return 'SystemSpeechRecognizer';
  }

  static String get ttsEngineToken {
    if (Platform.isAndroid) return 'AndroidTextToSpeech';
    if (Platform.isIOS) return 'AVSpeechSynthesizer-iOS';
    if (Platform.isMacOS) return 'AVSpeechSynthesizer-macOS';
    return 'SystemTTS';
  }

  /// 探测明细用的可读引擎名。
  static String get ttsEngineDisplayName {
    if (Platform.isAndroid) return 'Android TextToSpeech（HarmonyOS 兼容框架）';
    if (Platform.isIOS) return 'AVSpeechSynthesizer(iOS)';
    if (Platform.isMacOS) return 'AVSpeechSynthesizer(macOS)';
    return '系统语音合成';
  }

  /// 麦克风/语音识别权限被拒时的平台化设置路径提示。
  static String get permissionSettingsHint {
    if (Platform.isAndroid) {
      return '请在 系统设置 → 应用和服务 → 应用管理 → Voice Lab → 权限 → 麦克风 中允许'
          '（HarmonyOS 路径：设置 → 应用和服务 → 应用管理 → Voice Lab → 权限）';
    }
    return '请在 系统设置 → 隐私与安全性 → 麦克风/语音识别 中允许 Voice Lab';
  }

  /// 端侧 TTS 语速映射（C3-A 修正 Android 半速问题）：
  ///  - Darwin（macOS/iOS）：flutter_tts 把 rate 直接赋给
  ///    AVSpeechUtterance.rate，系统常速基准约 0.5，故用 0.5×rate；
  ///  - Android（含 HarmonyOS 兼容框架）：TextToSpeech 以 1.0 为常速，直接透传。
  @visibleForTesting
  static double mapPlatformSpeechRate(double rate, {bool? isAndroid}) {
    final android = isAndroid ?? Platform.isAndroid;
    if (android) return rate.clamp(0.1, 4.0).toDouble();
    return (0.5 * rate).clamp(0.1, 1.0).toDouble();
  }

  @override
  String get displayName => 'device:$asrEngineToken';

  @override
  bool get supportsPcmInput => false;

  @override
  int get uploadedBytes => 0;

  @override
  String get asrProbeDetail => _asrDetail;

  @override
  String get ttsProbeDetail => _ttsDetail;

  List<String> get localeIds => _localeIds;

  /// 把插件错误码映射为可操作中文；识别授权/麦克风拒绝单独标记。
  ///
  /// 注意：speech_to_text 7.5.0 的 Android 插件对所有错误都下发 permanent=true
  /// （SpeechToTextPlugin.sendError 写死），因此不能仅凭 e.permanent 告诉用户
  /// “永久不可恢复”；尤其 error_busy 多为上一会话未释放或系统仅有占位服务。
  static (String message, bool permissionDenied) describeError(SpeechRecognitionError e) {
    final code = e.errorMsg;
    final lower = code.toLowerCase();
    final denied = lower.contains('permission') ||
        lower.contains('authorization') ||
        lower.contains('denied') ||
        lower.contains('disabled') ||
        lower.contains('restricted');
    if (lower.contains('notauthorized') || lower.contains('authorization_denied')) {
      return ('系统语音识别授权被拒绝：$permissionSettingsHint（含语音识别/麦克风权限）。', true);
    }
    if (lower.contains('microphone') || lower.contains('audio input') || lower.contains('record')) {
      return ('麦克风不可用或权限被拒绝：$permissionSettingsHint。', true);
    }
    if (lower.contains('busy')) {
      return (
        '端侧语音识别器忙（$code）：通常是上一次识别会话未被系统服务释放，'
            '或本机只提供 FakeRecognitionService 之类的占位服务、没有可用的真实听写引擎。'
            '请停止后直接重试；若再次出现，请改用“服务器分组”，'
            '或在手机上安装/启用真实语音识别引擎后重启 App（无需重装本应用）。',
        false,
      );
    }
    if (lower.contains('recognizer_disabled') || lower.contains('unavailable')) {
      return ('系统语音识别当前不可用（可能未下载对应语言或被策略禁用），可切换到服务器端引擎。', false);
    }
    return ('端侧语音识别错误：$code${e.permanent ? '（插件标记 permanent，仍可重试；若反复出现请改用服务器分组）' : ''}', denied);
  }

  /// 判定 error 码是否属于“识别器忙/会话重叠”，用于触发硬恢复（重置可用缓存）。
  static bool isBusyErrorCode(String code) => code.toLowerCase().contains('busy');

  /// 根据原生枚举到的 RecognitionService 列表判定本机是否有可用于听写的真实 ASR。
  ///
  /// 规则刻意保守、可单测：
  ///  - 列表中存在任一非占位/非基础设施服务 => 认为可用，退回 initialize/locales 复核；
  ///  - 全部是 Fake/Stub/WiFi-QoE 等 => 明确判为不可用，避免 initialize 假阳性；
  ///  - 枚举为空时参考框架 [recognitionAvailable]：框架称可用则不拦截，否则判不可用。
  @visibleForTesting
  static AndroidAsrCapability assessAndroidRecognitionServices(
    List<AndroidRecognitionService> services, {
    bool? recognitionAvailable,
  }) {
    if (services.isEmpty) {
      if (recognitionAvailable == true) {
        return const AndroidAsrCapability(
          usable: true,
          reason: '框架报告语音识别可用（未枚举到 RecognitionService 声明，按可用处理）',
          services: <AndroidRecognitionService>[],
          frameworkRecognitionAvailable: true,
        );
      }
      return AndroidAsrCapability(
        usable: false,
        reason: '系统未注册可被 SpeechRecognizer 绑定的语音识别服务（RecognitionService 为空）。'
            '请安装/启用真实语音识别引擎，或改用“服务器分组”。',
        services: services,
        frameworkRecognitionAvailable: recognitionAvailable,
      );
    }
    final credible = services.where((s) => !s.isStubOrNonDictation).toList();
    if (credible.isNotEmpty) {
      final names = credible.map((s) => s.component).join('、');
      return AndroidAsrCapability(
        usable: true,
        reason: '发现可用的系统语音识别服务：$names',
        services: services,
        frameworkRecognitionAvailable: recognitionAvailable,
      );
    }
    final names = services.map((s) => s.component).join('、');
    return AndroidAsrCapability(
      usable: false,
      reason: '当前手机仅提供占位/非听写类识别服务（$names），'
          '没有可用于中文听写的真实 ASR 引擎（initialize/locales 成功不代表能真实转写）。'
          '请安装并启用真实语音识别引擎（如厂商语音引擎/讯飞语音输入法等）后重启 App，'
          '或直接改用“服务器分组”完成朗读实验；请勿把服务器结果当作端侧数据。',
      services: services,
      frameworkRecognitionAvailable: recognitionAvailable,
    );
  }

  @override
  Future<bool> probeAsr() async {
    // C3-A：Android 先做系统 RecognitionService 枚举硬判定，避免仅有
    // FakeRecognitionService 占位服务时 initialize/locales 假阳性。
    if (Platform.isAndroid) {
      final raw = await DeviceProfile.queryRecognitionServices();
      if (raw != null) {
        final svcs = ((raw['services'] as List?) ?? const [])
            .whereType<Map>()
            .map(AndroidRecognitionService.fromMap)
            .toList();
        final fw = raw['recognitionAvailable'] == true;
        final verdict = assessAndroidRecognitionServices(
          svcs,
          recognitionAvailable: fw,
        );
        _androidCapability = verdict;
        if (!verdict.usable) {
          // 明确判定无真实听写 Provider：不再调用 initialize 触发绑定，
          // 缓存不可用结论；UI 直接展示 verdict.reason。
          _asrAvailable = false;
          _asrDetail = verdict.reason;
          return false;
        }
      }
    }
    try {
      final ok = await _stt
          .initialize(
            debugLogging: false,
            onError: (SpeechRecognitionError e) {
              final (msg, denied) = describeError(e);
              _asrDetail = msg;
              // busy 多为会话重叠/系统占位服务：令缓存失效，下一次 start 重新探测，
              // 并先尝试取消残留插件会话，避免“失败后无法继续下一条”。
              if (isBusyErrorCode(e.errorMsg)) {
                _asrAvailable = false;
                unawaited(_recoverFromBusy());
              }
              _callbacks?.onError?.call(msg, permissionDenied: denied);
              _failAsr(StateError(msg));
            },
            onStatus: (String status) {
              // macOS/iOS 在识别结束时回调 done/notListening；若插件未给 final，用已有文本收尾。
              if ((status == 'done' || status == 'notListening') && _asrCompleter != null) {
                _completeAsrWithLast();
              }
            },
          )
          .timeout(const Duration(seconds: 10));
      _asrAvailable = ok;
      if (ok) {
        try {
          final locales = await _stt.locales();
          _localeIds = locales.map((l) => l.localeId).toList();
          final zh = _localeIds.any((id) => id.toLowerCase().replaceAll('-', '_').startsWith('zh'));
          final en = _localeIds.any((id) => id.toLowerCase().startsWith('en'));
          final providerNote = _androidCapability.services.isNotEmpty
              ? '；Provider=${_androidCapability.services.map((s) => s.component).join('、')}'
              : '';
          _asrDetail = '系统语音识别可用（${_localeIds.length} 个语言；中文=$zh 英文=$en）$providerNote';
        } catch (_) {
          _asrDetail = '系统语音识别可用（语言列表读取失败，不影响默认识别）';
        }
      } else {
        _asrDetail = '系统语音识别不可用或未获得授权（initialize=false）';
      }
    } on TimeoutException {
      _asrAvailable = false;
      _asrDetail = '系统语音识别探测超时（10s），可能被授权弹窗阻塞';
    } catch (e) {
      _asrAvailable = false;
      _asrDetail = '系统语音识别探测异常：$e';
    }
    return _asrAvailable;
  }

  /// busy/会话重叠后的尽力硬恢复：取消残留插件会话并令可用缓存失效。
  ///
  /// speech_to_text 7.5.0 在 Android API31+ 走 recognizerStops 分支，
  /// onError 后不会自动 destroy/recreate；Dart 侧也没有公开 destroy 入口，
  /// 因此这里用带超时的 cancel 释放 Dart 等待，并强制下次 start 重新走
  /// RecognitionService 枚举探测（荣耀机会在此被明确判为不可用并给出引导）。
  Future<void> _recoverFromBusy() async {
    try {
      await _stt.cancel().timeout(const Duration(seconds: 2));
    } catch (_) {}
    _asrCompleter = null;
    _asrAvailable = false;
  }

  @override
  Future<bool> probeTts() async {
    try {
      await _tts.awaitSpeakCompletion(true);
      _tts.setStartHandler(_handleSpeakStart);
      _tts.setCompletionHandler(() {
        final c = _speakCompleter;
        if (c != null && !c.isCompleted) c.complete();
      });
      _tts.setCancelHandler(() {
        final c = _speakCompleter;
        if (c != null && !c.isCompleted) c.complete();
      });
      _tts.setErrorHandler((dynamic msg) {
        final c = _speakCompleter;
        if (c != null && !c.isCompleted) c.completeError(StateError('TTS 错误：$msg'));
      });
      final zh = await _tts.isLanguageAvailable('zh-CN');
      final en = await _tts.isLanguageAvailable('en-US');
      bool isTrue(dynamic v) => v == true || '$v' == '1';
      final zhOk = isTrue(zh);
      final enOk = isTrue(en);
      _ttsAvailable = zhOk || enOk;
      _ttsDetail = '$ttsEngineDisplayName（zh-CN=$zhOk, en-US=$enOk）';
    } catch (e) {
      _ttsAvailable = false;
      _ttsDetail = '系统语音合成探测异常：$e';
    }
    return _ttsAvailable;
  }

  @override
  Future<void> startAsr({
    required AsrCallbacks callbacks,
    String localeId = 'zh_CN',
  }) async {
    _callbacks = callbacks;
    _lastWords = '';
    // 清理可能遗留的会话：上一次 error_busy/超时若未正常收口，旧 completer 与
    // 插件 listening 状态会导致“再次开始即 busy / 无法继续下一条”。
    final stale = _asrCompleter;
    if (stale != null && !stale.isCompleted) {
      stale.completeError(StateError('新的识别会话开始，旧会话被清理'));
    }
    _asrCompleter = Completer<AsrTranscript>();
    if (!_asrAvailable) {
      final ok = await probeAsr();
      if (!ok) {
        _asrCompleter = null;
        throw StateError(_asrDetail);
      }
    }
    // speech_to_text 的 locale 使用 zh_CN / en_US 形式。
    final locale = localeId.replaceAll('-', '_');
    try {
      await _stt
          .listen(
            onResult: (SpeechRecognitionResult result) {
              final words = result.recognizedWords;
              if (words.isEmpty) return;
              _lastWords = words;
              if (result.finalResult) {
                _callbacks?.onFinal?.call(words);
                _completeAsrWithLast();
              } else {
                _callbacks?.onPartial?.call(words);
              }
            },
            listenOptions: SpeechListenOptions(
              partialResults: true,
              cancelOnError: true,
              listenMode: ListenMode.dictation,
              localeId: locale,
            ),
          )
          .timeout(const Duration(seconds: 8));
    } on TimeoutException {
      _asrAvailable = false;
      await _safePluginCancel();
      // 不向内部 completer 投递 error：此刻只有 startAsr 的调用方在等待，
      // 直接通过抛出把超时送达 VoiceSession；遗留 completer 丢弃即可。
      _asrCompleter = null;
      throw StateError('端侧语音识别启动超时（8s 内未进入 listening），已取消残留会话；'
          '若反复出现请改用服务器分组。');
    } catch (e) {
      // 插件同步/通道层异常（含启动即 busy）：重置可用缓存并清理，保证状态可恢复。
      _asrAvailable = false;
      await _safePluginCancel();
      _asrCompleter = null;
      rethrow;
    }
    _callbacks?.onReady?.call();
  }

  /// 带超时与兜底的插件 cancel，任何情况下都不向上抛、不永久挂起。
  Future<void> _safePluginCancel() async {
    try {
      await _stt.cancel().timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  void _completeAsrWithLast() {
    final c = _asrCompleter;
    if (c != null && !c.isCompleted) {
      c.complete(AsrTranscript(text: _lastWords.trim(), engineDetail: displayName));
    }
  }

  void _failAsr(Object e) {
    final c = _asrCompleter;
    if (c != null && !c.isCompleted) c.completeError(e);
  }

  @override
  void feedPcm(Uint8List frame) {
    // 端侧识别自行采音，不接受外部 PCM（supportsPcmInput=false）。
    throw UnsupportedError('DeviceSpeechEngine 不支持外部 PCM 输入');
  }

  @override
  Future<AsrTranscript> stopAsr() async {
    final c = _asrCompleter;
    if (c == null) throw StateError('端侧 ASR 会话未启动');
    // 插件 stop() 在个别 ROM/异常会话上可能不完成，必须加超时，
    // 否则 VoiceSession.stop 的状态收口会被永久卡住（按钮停在“停止并识别”）。
    try {
      await _stt.stop().timeout(const Duration(seconds: 3));
    } catch (_) {}
    try {
      return await c.future.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      // 插件未回调 final 时，用最后一条 partial 作为结果。
      return AsrTranscript(text: _lastWords.trim(), engineDetail: displayName);
    } finally {
      _asrCompleter = null;
    }
  }

  @override
  Future<void> cancelAsr() async {
    _failAsr(StateError('已取消录音'));
    _asrCompleter = null;
    await _safePluginCancel();
  }

  @override
  Future<TtsResult> speak(
    String text, {
    String languageTag = 'zh-CN',
    double rate = 1.0,
  }) async {
    await stopSpeak(); // 防止重叠
    _speakStopped = false;
    await _tts.setLanguage(languageTag);
    // C3-A：语速基准按平台映射（Darwin≈0.5 常速；Android TextToSpeech 1.0 常速），
    // 否则同一语速偏好在 Android 真机上会变成半速朗读。
    final mappedRate = mapPlatformSpeechRate(rate);
    await _tts.setSpeechRate(mappedRate);
    _speakCompleter = Completer<void>();
    _speakStartEventMs = null;
    _speakStartedAt = DateTime.now().millisecondsSinceEpoch;
    final r = await _tts.speak(text);
    if (r != 1 && r != true) {
      _speakCompleter = null;
      throw StateError('系统 TTS 启动失败（返回 $r），可能缺少 $languageTag 音色');
    }
    await _speakCompleter!.future.timeout(const Duration(minutes: 2), onTimeout: () {});
    final playMs = DateTime.now().millisecondsSinceEpoch - _speakStartedAt;
    return TtsResult(
      kind: VoiceEngineKind.device,
      engineDetail: 'device:$ttsEngineToken',
      voice: languageTag,
      clientPlayMs: playMs,
      startEventMs: _speakStartEventMs,
      stopped: _speakStopped,
    );
  }

  @override
  Future<void> stopSpeak() async {
    _speakStopped = true;
    try {
      await _tts.stop();
    } catch (_) {}
    final c = _speakCompleter;
    if (c != null && !c.isCompleted) c.complete();
  }

  @override
  Future<void> dispose() async {
    await _safePluginCancel();
    try {
      await _tts.stop();
    } catch (_) {}
  }
}
