/// 生活记录（七分类：工作/学习/健康/家庭/财务/旅行/其他）。
class Lifelog {
  final int id;
  final String createdAt;
  final String rawText;
  final String title;
  final String category;
  final List<String> tags;
  final String mood;
  final List<String> actions;
  final bool degraded;

  const Lifelog({
    required this.id,
    required this.createdAt,
    required this.rawText,
    required this.title,
    required this.category,
    required this.tags,
    required this.mood,
    required this.actions,
    required this.degraded,
  });

  static List<String> _strings(dynamic v) =>
      (v as List?)?.map((e) {
        if (e is Map) return (e['task'] ?? e['text'] ?? e['action'] ?? '').toString();
        return e.toString();
      }).where((s) => s.trim().isNotEmpty).toList() ??
      const [];

  factory Lifelog.fromJson(Map<String, dynamic> j) {
    return Lifelog(
      id: (j['id'] as num?)?.toInt() ?? 0,
      createdAt: (j['created_at'] ?? '').toString(),
      rawText: (j['raw_text'] ?? j['input'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      category: (j['category'] ?? '其他').toString(),
      tags: _strings(j['tags']),
      mood: (j['mood'] ?? '').toString(),
      actions: _strings(j['actions']),
      degraded: j['degraded'] == true,
    );
  }
}

/// GET /api/lifelogs/stats：七项计数（含 0）。
class LifelogStats {
  final List<MapEntry<String, int>> items;
  final int count;

  const LifelogStats({required this.items, required this.count});

  factory LifelogStats.fromJson(Map<String, dynamic> j) {
    final items = (j['items'] as List?)
            ?.whereType<Map>()
            .map((e) => MapEntry(e['category'].toString(), (e['count'] as num?)?.toInt() ?? 0))
            .toList() ??
        const [];
    return LifelogStats(items: items, count: (j['count'] as num?)?.toInt() ?? 0);
  }

  int countOf(String category) =>
      items.firstWhere((e) => e.key == category, orElse: () => const MapEntry('', 0)).value;
}
