/// VoiceSession：全局唯一 ASR 录音会话（由 AppState 持有）。
///
/// 负责：开始/停止/取消、服务器 PCM 切帧上行或端侧识别二选一（不重叠占用麦克风）、
/// 实时转写累积、首字/总耗时/音频时长/上行字节统计、隐私硬门禁与错误中文化。
/// 页面通过 [AppState.voice] 监听本对象并放置统一的 VoiceRecordPanel。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'engine_manager.dart';
import 'live_transcript.dart';
import 'speech_engine.dart';
import 'speech_models.dart';

enum VoiceStatus { idle, preparing, recording, stopping, error }

/// 隐私开关关闭却尝试服务器上传时抛出；UI 必须引导用户显式开启，不得绕过。
class VoicePrivacyException implements Exception {
  final String message;
  const VoicePrivacyException(this.message);
  @override
  String toString() => message;
}

class VoiceSession extends ChangeNotifier {
  final EngineManager engines;

  /// stop() 等待底层引擎收尾的总看门狗：即使底层 stop/cancel 的 Future 永久挂起，
  /// 状态也必须在该时长内收敛，避免 UI 按钮永久停在“停止并识别”、无法开始下一条。
  /// 测试可注入较短时长。
  final Duration stopWatchdog;

  /// 单次 cancel/cleanup 调用的上限，保证串行清理链不会被一个卡住的插件调用堵死。
  final Duration teardownCallTimeout;

  VoiceStatus status = VoiceStatus.idle;
  String? errorMessage;
  bool permissionDenied = false;

  final LiveTranscript transcript = LiveTranscript();
  AsrResult? lastResult;

  int elapsedMs = 0;
  Timer? _ticker;
  DateTime? _startedAt;
  String _localeId = 'zh_CN';

  bool _serverSession = false;
  bool _fellBackAtStart = false;
  String? _fallbackReasonAtStart;

  /// 串行化的清理链：stop 正常收尾、异步 onError、cancel 可能并发触发清理，
  /// 复用同一个 Future，避免对同一插件实例并发 cancel/stop。
  Future<void>? _teardownChain;

  VoiceSession(
    this.engines, {
    Duration? stopWatchdog,
    Duration? teardownCallTimeout,
  })  : stopWatchdog = stopWatchdog ?? const Duration(seconds: 20),
        teardownCallTimeout = teardownCallTimeout ?? const Duration(seconds: 3);

  bool get isBusy =>
      status == VoiceStatus.preparing ||
      status == VoiceStatus.recording ||
      status == VoiceStatus.stopping;

  bool get isRecording => status == VoiceStatus.recording;

  String get liveText => transcript.displayText;
  String get localeId => _localeId;

  int _elapsedSinceStart() {
    final s = _startedAt;
    if (s == null) return 0;
    return DateTime.now().difference(s).inMilliseconds;
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 200), (_) {
      elapsedMs = _elapsedSinceStart();
      notifyListeners();
    });
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
    elapsedMs = _elapsedSinceStart();
  }

  /// [engineOverride] 供 C2-B 对比实验显式指定端侧/服务器分组：
  /// 指定后直接走对应引擎，不读取 ASR 偏好、不做静默回退；
  /// 若该引擎不可用会进入 error，调用方必须按实际 result.kind 上报，
  /// 不得把失败或服务器结果记成端侧数据。
  Future<bool> start({
    String localeId = 'zh_CN',
    VoiceEngineKind? engineOverride,
  }) async {
    if (isBusy) return false;
    errorMessage = null;
    permissionDenied = false;
    lastResult = null;
    transcript.reset();
    elapsedMs = 0;
    _localeId = localeId;
    _startedAt = DateTime.now();

    final kind = engineOverride ?? engines.effectiveAsr;
    _serverSession = kind == VoiceEngineKind.server;
    // 显式实验分组不继承偏好层的“已回退”标记；实际引擎以 stop() 返回的 kind 为准。
    _fellBackAtStart = engineOverride == null && engines.asrFallbackActive;
    _fallbackReasonAtStart =
        engineOverride == null ? engines.asrFallbackReason : null;

    status = VoiceStatus.preparing;
    notifyListeners();
    _startTicker();

    try {
      if (_serverSession) {
        // 隐私硬门禁：关闭音频上传时绝不建立 WS 上行。
        if (!engines.serverUploadAllowed) {
          throw const VoicePrivacyException(
            '隐私设置禁止上传录音：请先开启“允许上传录音到服务器识别”，或把 ASR 引擎切换为端侧。',
          );
        }
        // 先明确拿到麦克风授权结果；拒绝时不建立 WS，也不进入“假录音中”状态。
        final micAllowed = await engines.recorder.hasPermission();
        if (!micAllowed) {
          throw StateError('Microphone permission denied by system');
        }
        await engines.server.startAsr(callbacks: _buildCallbacks(), localeId: localeId);
        await engines.recorder.start(
          onFrame: (frame) => engines.server.feedPcm(frame),
          onError: (Object e) => _handleAsyncError(e),
        );
      } else {
        await engines.device.startAsr(callbacks: _buildCallbacks(), localeId: localeId);
      }
      status = VoiceStatus.recording;
      notifyListeners();
      return true;
    } catch (e) {
      _stopTicker();
      await _safeTeardown();
      status = VoiceStatus.error;
      errorMessage = friendlyVoiceError(e);
      permissionDenied = looksLikePermissionDenied(e);
      notifyListeners();
      return false;
    }
  }

  AsrCallbacks _buildCallbacks() {
    return AsrCallbacks(
      onPartial: (t) {
        transcript.onPartial(t, _elapsedSinceStart());
        notifyListeners();
      },
      onSegment: (t) {
        transcript.onSegment(t, _elapsedSinceStart());
        notifyListeners();
      },
      onFinal: (t) {
        if (t.trim().isNotEmpty) transcript.markFirst(_elapsedSinceStart());
      },
      onError: (String msg, {bool permissionDenied = false}) {
        _handleAsyncError(StateError(msg), denied: permissionDenied);
      },
    );
  }

  void _handleAsyncError(Object e, {bool denied = false}) {
    if (status == VoiceStatus.idle || status == VoiceStatus.error) return;
    _stopTicker();
    // 不阻塞错误状态分发；清理链本身串行且带超时。
    unawaited(_safeTeardown());
    status = VoiceStatus.error;
    errorMessage = friendlyVoiceError(e);
    permissionDenied = denied || looksLikePermissionDenied(e);
    notifyListeners();
  }

  /// 停止录音并等待 final；成功返回带计时证据的 [AsrResult]，失败/空文本返回 null
  /// （原因在 [errorMessage]，状态一定收敛，绝不把空文本包装成可提交结果）。
  Future<AsrResult?> stop() async {
    if (status != VoiceStatus.recording && status != VoiceStatus.preparing) return null;
    status = VoiceStatus.stopping;
    notifyListeners();
    _stopTicker();

    try {
      // 总看门狗：底层任何 Future 挂起都不能把状态永久留在 stopping。
      final o = await _collectStoppedOutcome().timeout(stopWatchdog);

      final totalMs = _elapsedSinceStart();
      final finalText = o.text.trim().isNotEmpty
          ? o.text.trim()
          : transcript.finalFallback().trim();

      // 空识别结果不得作为有效指标返回/提交：收口资源并进入可恢复错误态，
      // BenchRunner 与 UI 据此提示，而不是向服务端提交 text=''（会触发 400 invalid text）。
      if (finalText.isEmpty) {
        await _safeTeardown();
        status = VoiceStatus.error;
        errorMessage = '未识别到有效文本（空结果）：本次不提交任何指标。'
            '请确认麦克风音量/距离后重试；若“端侧分组”反复出现，'
            '通常是系统缺少可用的真实语音识别引擎（如仅 FakeRecognitionService），'
            '请改用“服务器分组”，或安装启用真实语音引擎后重启 App。';
        permissionDenied = false;
        notifyListeners();
        return null;
      }

      final result = AsrResult(
        text: finalText,
        engineDetail: o.engineDetail,
        kind: _serverSession ? VoiceEngineKind.server : VoiceEngineKind.device,
        firstNonEmptyMs: transcript.firstNonEmptyMs,
        totalMs: totalMs,
        audioMs: o.audioMs,
        pcmBytes: o.pcmBytes,
        uploadedBytes: o.uploadedBytes,
        fellBack: _fellBackAtStart,
        fallbackReason: _fallbackReasonAtStart,
      );
      lastResult = result;
      status = VoiceStatus.idle;
      transcript.reset();
      elapsedMs = 0;
      notifyListeners();
      debugPrint('[VoiceSession] ${result.metricsLine} serverMs=${o.serverMs}');
      return result;
    } on TimeoutException {
      await _safeTeardown();
      status = VoiceStatus.error;
      errorMessage = '停止识别超时：底层引擎在 ${stopWatchdog.inSeconds}s 内未完成收尾，'
          '已强制释放识别会话；现在可以直接开始下一条，或切换到服务器分组。';
      permissionDenied = false;
      notifyListeners();
      return null;
    } catch (e) {
      await _safeTeardown();
      status = VoiceStatus.error;
      errorMessage = friendlyVoiceError(e);
      permissionDenied = looksLikePermissionDenied(e);
      notifyListeners();
      return null;
    }
  }

  /// 调用对应引擎停止并收集原始文本/字节/计时；不含空文本判定与状态流转。
  Future<_StoppedOutcome> _collectStoppedOutcome() async {
    if (_serverSession) {
      // recorder.stop 会把余帧通过 onFrame flush 进 WS，再发送 stop。
      final pcm = await engines.recorder.stop();
      final pcmBytes = pcm.length;
      final uploadedBytes = engines.server.uploadedBytes;
      final t = await engines.server.stopAsr();
      return _StoppedOutcome(
        text: t.text,
        engineDetail: t.engineDetail,
        serverMs: t.serverElapsedMs,
        pcmBytes: pcmBytes,
        uploadedBytes: uploadedBytes,
        audioMs: pcmBytes ~/ 32, // 32 字节/毫秒
      );
    }
    final t = await engines.device.stopAsr();
    return _StoppedOutcome(text: t.text, engineDetail: t.engineDetail);
  }

  /// 放弃本次录音（不产出结果）。
  Future<void> cancel() async {
    _stopTicker();
    await _safeTeardown();
    status = VoiceStatus.idle;
    errorMessage = null;
    permissionDenied = false;
    transcript.reset();
    elapsedMs = 0;
    notifyListeners();
  }

  /// 串行化且带单调用超时的清理：并发调用共享同一个清理 Future。
  Future<void> _safeTeardown() {
    final existing = _teardownChain;
    if (existing != null) return existing;
    final chain = _runTeardown();
    _teardownChain = chain;
    unawaited(chain.whenComplete(() {
      if (identical(_teardownChain, chain)) _teardownChain = null;
    }));
    return chain;
  }

  Future<void> _runTeardown() async {
    Future<void> bounded(Future<void> Function() action) async {
      try {
        await action().timeout(teardownCallTimeout);
      } catch (_) {
        // 清理路径上的异常/超时不影响状态收敛。
      }
    }

    if (_serverSession) {
      await bounded(() => engines.recorder.cancel());
      await bounded(() => engines.server.cancelAsr());
    } else {
      await bounded(() => engines.device.cancelAsr());
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  /// 把底层异常转成可操作的中文提示。
  static String friendlyVoiceError(Object e) {
    final s = e.toString();
    if (e is VoicePrivacyException) return e.message;
    final lower = s.toLowerCase();
    if (lower.contains('permission') ||
        lower.contains('notauthorized') ||
        lower.contains('authorization') ||
        lower.contains('denied') ||
        lower.contains('麦克风')) {
      return '麦克风或语音识别权限被拒绝。请打开 系统设置 → 隐私与安全性 → 麦克风 / 语音识别，允许 Voice Lab 后重试。原始信息：$s';
    }
    if (lower.contains('socket') ||
        lower.contains('websocket') ||
        lower.contains('connection') ||
        lower.contains('refused') ||
        lower.contains('timeout') ||
        lower.contains('网络') ||
        lower.contains('超时')) {
      return '语音服务连接失败或超时：请确认 lab7 服务已启动且服务器地址正确。原始信息：$s';
    }
    return s;
  }

  static bool looksLikePermissionDenied(Object e) {
    final lower = e.toString().toLowerCase();
    return lower.contains('permission') ||
        lower.contains('notauthorized') ||
        lower.contains('authorization_denied') ||
        lower.contains('denied') ||
        lower.contains('麦克风');
  }
}

/// stop() 从具体引擎收集到的原始结果（文本、引擎明细与计时/字节证据）。
class _StoppedOutcome {
  final String text;
  final String engineDetail;
  final int? serverMs;
  final int? pcmBytes;
  final int? uploadedBytes;
  final int? audioMs;

  const _StoppedOutcome({
    required this.text,
    required this.engineDetail,
    this.serverMs,
    this.pcmBytes,
    this.uploadedBytes,
    this.audioMs,
  });
}
