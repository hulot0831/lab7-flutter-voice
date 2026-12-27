/// C2-B 统一对比指标模型。
///
/// 字段与 protocol_app.md §3.9 的 14 个规范键对齐：
/// item_id / platform / device / engine / kind / model / ref_text / text /
/// first_ms / total_ms / audio_ms / bytes / rtf / cer；
/// 其中 rtf/cer 由服务端计算并在响应中返回，App 上报时不发送。
///
/// C2-B 扩展（独立列 + 报告 rows 回放，不进入 B8 基线 14 键 payload）：
/// batch_id（批次）、test_mode（测试模式）、client_key（客户端幂等键）、
/// id/created_at/notes（服务端落库信息）。
///
/// 未观测到的计时一律为 null（报告显示 “—”），绝不写 0 或模拟值；
/// 端侧不上传音频时 bytes=0 是真实流量口径，不是“缺失”。
library;

/// 测试模式标识，必须与服务端 api.py 的 C2B_TEST_MODES 完全一致。
class BenchMode {
  const BenchMode._();

  /// 仅服务端批量 WAV：POST /api/asr?format=wav（整文件识别，无首字观测）。
  static const String serverWavBatch = 'server_wav_batch';

  /// 服务端 WS 实时节奏回放：WAV 去头成 PCM，按 20ms/640B 推 /ws/asr。
  static const String serverWsPace = 'server_ws_pace';

  /// 非同音频现场朗读 · 端侧系统语音分组（supportsPcmInput=false，分次朗读）。
  static const String readAloudDevice = 'read_aloud_device_separate';

  /// 非同音频现场朗读 · 服务器识别分组（WS 实时麦克风）。
  static const String readAloudServer = 'read_aloud_server_separate';

  /// 同句 TTS 顺序对比：端侧系统 TTS（Android TextToSpeech / Apple AVSpeechSynthesizer）与服务器 /api/tts。
  static const String ttsCompare = 'tts_compare';

  /// D1 严格同音频 · 本机 Sherpa 离线流式（engine=app，bytes=0）。
  static const String d1SameAudioLocalSherpa = 'd1_same_audio_local_sherpa';

  /// D1 严格同音频 · 服务器 Sherpa WS 20ms 节奏（engine=server，记真实上行字节）。
  static const String d1SameAudioServerWs = 'd1_same_audio_server_ws';

  static const List<String> all = <String>[
    readAloudDevice,
    readAloudServer,
    ttsCompare,
    d1SameAudioLocalSherpa,
    d1SameAudioServerWs,
    serverWavBatch,
    serverWsPace,
  ];

  static String label(String mode) {
    switch (mode) {
      case serverWavBatch:
        return '服务端 · 批量WAV';
      case serverWsPace:
        return '服务端 · WS节奏回放';
      case readAloudDevice:
        return '朗读 · 端侧（非同音频）';
      case readAloudServer:
        return '朗读 · 服务器（非同音频）';
      case ttsCompare:
        return 'TTS · 双端对比';
      case d1SameAudioLocalSherpa:
        return 'D1同音频 · 本机Sherpa';
      case d1SameAudioServerWs:
        return 'D1同音频 · 服务器WS';
      default:
        return mode.isEmpty ? '未标记模式' : mode;
    }
  }

  /// 该模式下 first_ms 是否客观不可观测（批量 WAV 只有整段总耗时）。
  static bool firstUnavailable(String mode) => mode == serverWavBatch;
}

/// 一条对比测量记录（既用于组装 /api/bench/submit 请求，也用于解析报告 rows）。
class BenchRecord {
  final int? id;
  final String? createdAt;

  final String batchId;
  final String testMode;
  final String clientKey;

  final String itemId;
  final String platform;
  final String device;

  /// 'app'（端侧系统语音）或 'server'（lab7 服务端）；回退到服务器的结果必须是 server。
  final String engine;

  /// 'asr' 或 'tts'。
  final String kind;

  final String model;
  final String refText;
  final String text;

  /// 首字/首包/start 事件毫秒；批量 WAV 等客观无观测时为 null。
  final double? firstMs;
  final double? totalMs;
  final double? audioMs;

  /// 本实验实际上传/下载的音频字节：端侧 ASR/TTS 不经过实验服务器时为 0（真实流量口径）。
  final int bytes;

  /// 服务端计算（App 不自行计算 CER/RTF）；TTS 的 cer 为 null（服务端为空串）。
  final double? rtf;
  final double? cer;

  final String notes;

  /// 服务端幂等命中时为 true（同一 client_key 已落库，未重复计入）。
  final bool duplicate;

  const BenchRecord({
    this.id,
    this.createdAt,
    this.batchId = '',
    this.testMode = '',
    this.clientKey = '',
    required this.itemId,
    this.platform = '',
    this.device = '',
    required this.engine,
    required this.kind,
    this.model = '',
    this.refText = '',
    this.text = '',
    this.firstMs,
    this.totalMs,
    this.audioMs,
    this.bytes = 0,
    this.rtf,
    this.cer,
    this.notes = '',
    this.duplicate = false,
  });

  bool get isAsr => kind == 'asr';
  bool get isTts => kind == 'tts';
  bool get isApp => engine == 'app';
  bool get isServer => engine == 'server';

  String get engineLabel => isApp ? '端侧 app' : '服务器 server';

  static double? _num(Object? v) => v is num ? v.toDouble() : null;

  /// 解析 /api/bench/submit 响应或 /api/bench/report 的 rows 元素。
  /// 服务端 tts 行 cer 为空串，非 num 一律按缺失(null)处理，不转成 0。
  factory BenchRecord.fromJson(Map<String, dynamic> j) {
    return BenchRecord(
      id: (j['id'] as num?)?.toInt(),
      createdAt: j['created_at']?.toString(),
      batchId: (j['batch_id'] ?? '').toString(),
      testMode: (j['test_mode'] ?? '').toString(),
      clientKey: (j['client_key'] ?? '').toString(),
      itemId: (j['item_id'] ?? '').toString(),
      platform: (j['platform'] ?? '').toString(),
      device: (j['device'] ?? '').toString(),
      engine: (j['engine'] ?? '').toString(),
      kind: (j['kind'] ?? '').toString(),
      model: (j['model'] ?? '').toString(),
      refText: (j['ref_text'] ?? '').toString(),
      text: (j['text'] ?? '').toString(),
      firstMs: _num(j['first_ms']),
      totalMs: _num(j['total_ms']),
      audioMs: _num(j['audio_ms']),
      bytes: (j['bytes'] as num?)?.toInt() ?? 0,
      rtf: _num(j['rtf']),
      cer: _num(j['cer']),
      notes: (j['notes'] ?? '').toString(),
      duplicate: j['duplicate'] == true,
    );
  }

  /// 组装提交 JSON：规范 14 键 + C2-B 批次/模式/幂等键/notes。
  /// rtf/cer 由服务端计算，不在请求中发送；null 计时显式序列化为 null。
  Map<String, dynamic> toSubmitJson() => <String, dynamic>{
        'item_id': itemId,
        'platform': platform,
        'device': device,
        'engine': engine,
        'kind': kind,
        'model': model,
        'ref_text': refText,
        'text': text,
        'first_ms': firstMs,
        'total_ms': totalMs,
        'audio_ms': audioMs,
        'bytes': bytes,
        'notes': notes,
        'batch_id': batchId,
        'test_mode': testMode,
        'client_key': clientKey,
      };

  BenchRecord copyWith({
    int? id,
    double? rtf,
    double? cer,
    bool? duplicate,
    String? batchId,
    String? testMode,
    String? clientKey,
  }) {
    return BenchRecord(
      id: id ?? this.id,
      createdAt: createdAt,
      batchId: batchId ?? this.batchId,
      testMode: testMode ?? this.testMode,
      clientKey: clientKey ?? this.clientKey,
      itemId: itemId,
      platform: platform,
      device: device,
      engine: engine,
      kind: kind,
      model: model,
      refText: refText,
      text: text,
      firstMs: firstMs,
      totalMs: totalMs,
      audioMs: audioMs,
      bytes: bytes,
      rtf: rtf ?? this.rtf,
      cer: cer ?? this.cer,
      notes: notes,
      duplicate: duplicate ?? this.duplicate,
    );
  }
}

/// 客户端分组汇总：按 (testMode, engine, kind) 分组，避免不同计时口径混均。
class BenchGroupSummary {
  final String testMode;
  final String engine;
  final String kind;
  final int n;
  final double? firstMean;
  final double? firstMedian;
  final double? totalMean;
  final double? totalMedian;
  final double? audioMean;
  final double? audioMedian;
  final double? rtfMean;
  final double? rtfMedian;
  final double? cerMean;
  final double? cerMedian;
  final double? bytesMean;
  final double? bytesMedian;

  const BenchGroupSummary({
    required this.testMode,
    required this.engine,
    required this.kind,
    required this.n,
    this.firstMean,
    this.firstMedian,
    this.totalMean,
    this.totalMedian,
    this.audioMean,
    this.audioMedian,
    this.rtfMean,
    this.rtfMedian,
    this.cerMean,
    this.cerMedian,
    this.bytesMean,
    this.bytesMedian,
  });

  String get title => '${BenchMode.label(testMode)} · $engine/$kind · n=$n';

  /// 由一组真实记录计算均值/中位数；全为缺失时保持 null（不补 0）。
  static BenchGroupSummary of(List<BenchRecord> rows) {
    final first = rows.map((r) => r.firstMs).whereType<double>().toList();
    final total = rows.map((r) => r.totalMs).whereType<double>().toList();
    final audio = rows.map((r) => r.audioMs).whereType<double>().toList();
    final rtf = rows.map((r) => r.rtf).whereType<double>().toList();
    final cer = rows.map((r) => r.cer).whereType<double>().toList();
    final bytes = rows.map((r) => r.bytes.toDouble()).toList();
    final first0 = rows.first;
    return BenchGroupSummary(
      testMode: first0.testMode,
      engine: first0.engine,
      kind: first0.kind,
      n: rows.length,
      firstMean: _mean(first),
      firstMedian: _median(first),
      totalMean: _mean(total),
      totalMedian: _median(total),
      audioMean: _mean(audio),
      audioMedian: _median(audio),
      rtfMean: _mean(rtf),
      rtfMedian: _median(rtf),
      cerMean: _mean(cer),
      cerMedian: _median(cer),
      bytesMean: _mean(bytes),
      bytesMedian: _median(bytes),
    );
  }

  static double? _mean(List<double> v) =>
      v.isEmpty ? null : v.reduce((a, b) => a + b) / v.length;

  static double? _median(List<double> v) {
    if (v.isEmpty) return null;
    final sorted = List<double>.of(v)..sort();
    final mid = sorted.length ~/ 2;
    if (sorted.length.isOdd) return sorted[mid];
    return (sorted[mid - 1] + sorted[mid]) / 2;
  }

  /// 按 测试模式 → engine → kind 稳定分组。
  static List<BenchGroupSummary> groupAll(List<BenchRecord> rows) {
    final buckets = <String, List<BenchRecord>>{};
    for (final r in rows) {
      final key = '${r.testMode}|${r.engine}|${r.kind}';
      buckets.putIfAbsent(key, () => <BenchRecord>[]).add(r);
    }
    final keys = buckets.keys.toList()..sort();
    return keys.map((k) => BenchGroupSummary.of(buckets[k]!)).toList();
  }
}
