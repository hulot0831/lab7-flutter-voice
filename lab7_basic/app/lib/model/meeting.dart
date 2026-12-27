/// 会议纪要：同时兼容 POST /api/meeting/summarize 的即时响应
/// （含 input/ms/degraded）与 GET 列表/详情的落库结构。
class MeetingAction {
  final String task;
  final String owner;
  final String due;

  const MeetingAction({required this.task, this.owner = '', this.due = ''});

  factory MeetingAction.fromJson(dynamic raw) {
    if (raw is Map) {
      final m = raw.cast<String, dynamic>();
      return MeetingAction(
        task: (m['task'] ?? '').toString(),
        owner: (m['owner'] ?? '').toString(),
        due: (m['due'] ?? '').toString(),
      );
    }
    return MeetingAction(task: raw?.toString() ?? '');
  }
}

class Meeting {
  final int id;
  final String title;
  final String createdAt;
  final String transcript;
  final String summary;
  final List<String> decisions;
  final List<MeetingAction> actions;
  final List<String> keywords;
  final bool degraded;
  final double ms;

  const Meeting({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.transcript,
    required this.summary,
    required this.decisions,
    required this.actions,
    required this.keywords,
    required this.degraded,
    required this.ms,
  });

  static List<String> _strings(dynamic v) =>
      (v as List?)?.map((e) => e.toString()).where((s) => s.trim().isNotEmpty).toList() ??
      const [];

  factory Meeting.fromJson(Map<String, dynamic> j) {
    return Meeting(
      id: (j['id'] as num?)?.toInt() ?? 0,
      title: (j['title'] ?? '').toString(),
      createdAt: (j['created_at'] ?? '').toString(),
      transcript: (j['transcript'] ?? j['input'] ?? '').toString(),
      summary: (j['summary'] ?? '').toString(),
      decisions: _strings(j['decisions']),
      actions: (j['actions'] as List?)?.map(MeetingAction.fromJson).toList() ?? const [],
      keywords: _strings(j['keywords']),
      degraded: j['degraded'] == true,
      ms: (j['ms'] as num?)?.toDouble() ?? 0,
    );
  }
}
