/// 服务端时间为 `YYYY-MM-DD HH:MM:SS`（records.now_text），
/// 列表卡片统一压缩成 `MM-DD HH:mm`，详情页保留完整字符串。
class DateFmt {
  static String fromDateTime(DateTime dt) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  static String short(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    final s = raw.trim();
    // 2026-12-23 16:53:56 -> 12-23 16:53
    final m = RegExp(r'^\d{4}-(\d{2}-\d{2})[ T](\d{2}:\d{2})').firstMatch(s);
    if (m != null) return '${m.group(1)} ${m.group(2)}';
    return s;
  }
}
