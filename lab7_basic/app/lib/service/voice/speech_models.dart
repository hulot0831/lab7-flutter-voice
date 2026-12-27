/// C2-A 语音层公共模型：引擎来源、ASR/TTS 结果与服务端事件解析。
/// 契约来源：protocol_app.md §2.3、§3.2–3.4。
library;

import 'dart:convert';
import 'dart:typed_data';

/// 引擎来源：服务器端（lab7 服务）或端侧系统语音（speech_to_text / flutter_tts）。
enum VoiceEngineKind { server, device }

extension VoiceEngineKindX on VoiceEngineKind {
  String get wire => this == VoiceEngineKind.server ? 'server' : 'device';
  String get label => this == VoiceEngineKind.server ? '服务器端' : '端侧';

  static VoiceEngineKind fromWire(String? v) =>
      v == 'device' ? VoiceEngineKind.device : VoiceEngineKind.server;
}

/// 一次 ASR 会话的最终结果与计时/字节证据。
/// 端侧引擎没有 PCM 概念时，[pcmBytes]/[uploadedBytes]/[audioMs] 为 null。
class AsrResult {
  final String text;

  /// 实际生效引擎的展示标识（如 server:sherpa / device:Apple Speech）。
  final String engineDetail;
  final VoiceEngineKind kind;

  /// 首条非空结果相对会话开始的毫秒数（无结果时为 null）。
  final int? firstNonEmptyMs;

  /// 会话开始到收到 final 的总耗时（毫秒）。
  final int totalMs;

  /// 音频时长（毫秒）：服务器引擎按完整 PCM 字节 / 32 估算（16k*16bit*mono = 32B/ms）。
  final int? audioMs;

  /// 完整录音 PCM 字节数（保留整段录音，供后续同音频对比）。
  final int? pcmBytes;

  /// 实际上行的 PCM 字节数（含 stop 前 flush 的余帧）。
  final int? uploadedBytes;

  /// 是否发生了“端侧不可用 → 服务器”的自动回退。
  final bool fellBack;
  final String? fallbackReason;

  const AsrResult({
    required this.text,
    required this.engineDetail,
    required this.kind,
    required this.totalMs,
    this.firstNonEmptyMs,
    this.audioMs,
    this.pcmBytes,
    this.uploadedBytes,
    this.fellBack = false,
    this.fallbackReason,
  });

  /// 供日志/证据使用的紧凑键值行。
  String get metricsLine {
    final fb = fellBack ? ' FALLBACK($fallbackReason)' : '';
    return 'ASR[$kind/$engineDetail] first=${firstNonEmptyMs ?? '-'}ms '
        'total=${totalMs}ms audio=${audioMs ?? '-'}ms '
        'pcm=${pcmBytes ?? '-'}B uploaded=${uploadedBytes ?? '-'}B$fb';
  }
}

/// 一次 TTS 调用的结果：四个服务端计时响应头 + 客户端播放计时。
class TtsResult {
  /// 服务端合成的裸 PCM（16kHz/16bit/mono），端侧 TTS 时为空。
  final Uint8List? pcm;
  final VoiceEngineKind kind;

  /// 实际引擎/音色展示（如 macOS say Tingting / macOS say Samantha / Apple AVSpeech）。
  final String engineDetail;
  final String voice;

  // 四个 X-TTS-* 响应头（端侧引擎为 null）。
  final double? firstChunkMs;
  final double? synthMs;
  final double? audioMs;
  final double? rtf;

  /// 客户端实际播放耗时（毫秒）；被停止时为停止前播放时长。
  final int clientPlayMs;

  /// C2-B 客户端请求往返（调用 POST /api/tts 到响应体接收完成，毫秒）；
  /// 端侧 TTS 无 HTTP，为 null。注意与服务端 X-TTS-First-Chunk/Synth 口径不同。
  final double? requestMs;

  /// C2-B 系统 TTS start 事件相对 speak 调用的延迟（毫秒）；
  /// 服务器 PCM 播放路径无系统 start 事件，为 null。
  final int? startEventMs;

  final bool stopped;
  final bool fellBack;
  final String? fallbackReason;

  const TtsResult({
    required this.kind,
    required this.engineDetail,
    required this.voice,
    required this.clientPlayMs,
    this.pcm,
    this.firstChunkMs,
    this.synthMs,
    this.audioMs,
    this.rtf,
    this.requestMs,
    this.startEventMs,
    this.stopped = false,
    this.fellBack = false,
    this.fallbackReason,
  });

  String get metricsLine {
    final srv = kind == VoiceEngineKind.server
        ? ' first=${firstChunkMs?.toStringAsFixed(1)}ms synth=${synthMs?.toStringAsFixed(1)}ms'
            ' audio=${audioMs?.toStringAsFixed(0)}ms rtf=${rtf?.toStringAsFixed(3)}'
            ' rtt=${requestMs?.toStringAsFixed(0)}ms'
        : ' startEvent=${startEventMs ?? '-'}ms';
    final fb = fellBack ? ' FALLBACK($fallbackReason)' : '';
    return 'TTS[$kind/$engineDetail/$voice]$srv play=${clientPlayMs}ms '
        'stopped=$stopped$fb';
  }
}

/// 引擎可用性独立探测结果（ASR 与 TTS 分开）。
class EngineProbe {
  final bool asrAvailable;
  final bool ttsAvailable;
  final String asrDetail;
  final String ttsDetail;
  final DateTime checkedAt;

  const EngineProbe({
    required this.asrAvailable,
    required this.ttsAvailable,
    required this.asrDetail,
    required this.ttsDetail,
    required this.checkedAt,
  });

  factory EngineProbe.initial() => EngineProbe(
        asrAvailable: false,
        ttsAvailable: false,
        asrDetail: '尚未探测',
        ttsDetail: '尚未探测',
        checkedAt: DateTime.fromMillisecondsSinceEpoch(0),
      );
}

/// /ws/asr 文本消息的纯解析结果（便于单元测试覆盖事件契约）。
class ServerAsrEvent {
  final String type; // ready | partial | segment | final | error
  final String text;
  final String? engine;
  final int? serverMs;
  final int? serverBytes;

  /// D1：服务端在 final 帧回传的实际接收 PCM SHA256（严格同音频核对）。
  final String? serverSha256;

  const ServerAsrEvent({
    required this.type,
    this.text = '',
    this.engine,
    this.serverMs,
    this.serverBytes,
    this.serverSha256,
  });

  static const supportedTypes = {'ready', 'partial', 'segment', 'final', 'error'};

  /// 解析一条服务端 JSON 文本帧；未知类型返回 null（忽略，保持前向兼容）。
  static ServerAsrEvent? tryParse(String raw) {
    dynamic obj;
    try {
      obj = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (obj is! Map) return null;
    final type = obj['type']?.toString();
    if (type == null || !supportedTypes.contains(type)) return null;
    return ServerAsrEvent(
      type: type,
      text: obj['text']?.toString() ?? '',
      engine: obj['engine']?.toString() ?? obj['mode']?.toString(),
      serverMs: (obj['ms'] as num?)?.toInt(),
      serverBytes: (obj['bytes'] as num?)?.toInt(),
      serverSha256: obj['sha256']?.toString(),
    );
  }
}
