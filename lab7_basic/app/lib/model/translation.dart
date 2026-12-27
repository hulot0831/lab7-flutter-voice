/// 翻译记录。兼容 POST 即时响应（source/target/translation/same_language）
/// 与 GET 落库结构（source_lang/target_lang/source_text/target_text）。
class Translation {
  final int id;
  final String createdAt;
  final String sourceLang;
  final String targetLang;
  final String sourceText;
  final String targetText;
  final bool sameLanguage;
  final bool degraded;
  final double ms;

  const Translation({
    required this.id,
    required this.createdAt,
    required this.sourceLang,
    required this.targetLang,
    required this.sourceText,
    required this.targetText,
    required this.sameLanguage,
    required this.degraded,
    required this.ms,
  });

  factory Translation.fromJson(Map<String, dynamic> j) {
    return Translation(
      id: (j['id'] as num?)?.toInt() ?? 0,
      createdAt: (j['created_at'] ?? '').toString(),
      sourceLang: (j['source_lang'] ?? j['source'] ?? '').toString(),
      targetLang: (j['target_lang'] ?? j['target'] ?? '').toString(),
      sourceText: (j['source_text'] ?? j['input'] ?? j['text'] ?? '').toString(),
      targetText: (j['target_text'] ?? j['translation'] ?? '').toString(),
      sameLanguage: j['same_language'] == true,
      degraded: j['degraded'] == true,
      ms: (j['ms'] as num?)?.toDouble() ?? 0,
    );
  }

  String get directionLabel {
    final s = sourceLang.isEmpty ? '?' : sourceLang.toUpperCase();
    final t = targetLang.isEmpty ? '?' : targetLang.toUpperCase();
    return '$s → $t';
  }
}
