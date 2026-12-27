/// GET /api/bench/corpus：B2 自建 8 条中文语料（非教师语料）。
class CorpusItem {
  final String itemId;
  final String scene;
  final String refText;
  final String wavUrl;
  final bool available;
  final int bytes;
  final int durationMs;

  const CorpusItem({
    required this.itemId,
    required this.scene,
    required this.refText,
    required this.wavUrl,
    required this.available,
    required this.bytes,
    required this.durationMs,
  });

  factory CorpusItem.fromJson(Map<String, dynamic> j) {
    return CorpusItem(
      itemId: (j['item_id'] ?? '').toString(),
      scene: (j['scene'] ?? '').toString(),
      refText: (j['ref_text'] ?? '').toString(),
      wavUrl: (j['wav_url'] ?? '').toString(),
      available: j['available'] == true,
      bytes: (j['bytes'] as num?)?.toInt() ?? 0,
      durationMs: (j['duration_ms'] as num?)?.toInt() ?? 0,
    );
  }

  String get durationLabel {
    if (durationMs <= 0) return '-';
    final s = durationMs / 1000.0;
    return '${s.toStringAsFixed(2)} 秒';
  }
}

class CorpusInfo {
  final String source;
  final bool selfBuilt;
  final bool teacherCorpus;
  final int sampleRate;
  final int count;
  final List<CorpusItem> items;

  const CorpusInfo({
    required this.source,
    required this.selfBuilt,
    required this.teacherCorpus,
    required this.sampleRate,
    required this.count,
    required this.items,
  });

  factory CorpusInfo.fromJson(Map<String, dynamic> j) {
    return CorpusInfo(
      source: (j['source'] ?? '').toString(),
      selfBuilt: j['self_built'] == true,
      teacherCorpus: j['teacher_corpus'] == true,
      sampleRate: (j['sample_rate'] as num?)?.toInt() ?? 16000,
      count: (j['count'] as num?)?.toInt() ?? 0,
      items: (j['items'] as List?)?.whereType<Map>().map((e) {
            return CorpusItem.fromJson(e.cast<String, dynamic>());
          }).toList() ??
          const [],
    );
  }
}
