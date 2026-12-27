/// 实时转写累积器：服务端协议是“已定稿 segment 追加 + 未确认 partial 替换”，
/// UI 必须用同一套规则渲染，避免把 partial 重复拼接进文本。
///
/// 纯 Dart，便于单元测试覆盖事件顺序。
library;

class LiveTranscript {
  final List<String> segments = <String>[];
  String partial = '';
  int? firstNonEmptyMs;

  /// 收到一条 partial（当前未定稿文本，整体替换）。返回是否为首条非空结果。
  bool onPartial(String text, int elapsedMs) {
    final t = text.trim();
    if (t.isEmpty) return false;
    final first = _markFirst(elapsedMs);
    partial = text; // 保留原始大小写/空格，但渲染时 trim
    return first;
  }

  /// 收到一条 segment（已定稿，追加，随后清空当前 partial）。
  bool onSegment(String text, int elapsedMs) {
    final t = text.trim();
    if (t.isEmpty) return false;
    final first = _markFirst(elapsedMs);
    segments.add(text.trim());
    partial = '';
    return first;
  }

  /// 会话最终权威文本（优先使用 final 帧文本；无 final 时回退本地累积）。
  String finalFallback() {
    final parts = <String>[...segments, if (partial.trim().isNotEmpty) partial.trim()];
    return parts.join();
  }

  String get displayText {
    final parts = <String>[
      ...segments.map((e) => e.trim()).where((e) => e.isNotEmpty),
      if (partial.trim().isNotEmpty) partial.trim(),
    ];
    return parts.join();
  }

  /// 仅标记“首条非空结果”时间（例如收到 final 但文本由 future 处理时）。
  void markFirst(int elapsedMs) => _markFirst(elapsedMs);

  bool _markFirst(int ms) {
    if (firstNonEmptyMs == null) {
      firstNonEmptyMs = ms;
      return true;
    }
    return false;
  }

  void reset() {
    segments.clear();
    partial = '';
    firstNonEmptyMs = null;
  }
}
