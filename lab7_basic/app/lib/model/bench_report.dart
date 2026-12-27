/// GET /api/bench/report 的结构（无测量数据时服务端返回 400，
/// 客户端按“无数据空状态”处理，不构造假报告）。
///
/// C2-B：groups 解析服务端全部 mean/median 字段；rows 为逐条明细
/// （含 id/created_at/batch_id/test_mode/notes 与规范指标）。
library;

import 'bench_metric.dart';

class BenchGroup {
  final String engine;
  final String kind;
  final int n;
  final double? cerMean;
  final double? cerMedian;
  final double? firstMean;
  final double? firstMedian;
  final double? totalMean;
  final double? totalMedian;
  final double? audioMean;
  final double? audioMedian;
  final double? rtfMean;
  final double? rtfMedian;
  final double? bytesMean;
  final double? bytesMedian;

  const BenchGroup({
    required this.engine,
    required this.kind,
    required this.n,
    this.cerMean,
    this.cerMedian,
    this.firstMean,
    this.firstMedian,
    this.totalMean,
    this.totalMedian,
    this.audioMean,
    this.audioMedian,
    this.rtfMean,
    this.rtfMedian,
    this.bytesMean,
    this.bytesMedian,
  });

  /// 服务端 group_stats 对无真实样本的指标输出空串 ''（如 TTS 组的 CER、
  /// 端侧 TTS 的 RTF/audio_ms）。空串/非数字一律按缺失(null)处理，禁止强转
  /// num?（真机 /api/bench/report 曾因此让整个报告页进入错误态），也不转 0。
  static double? _d(Map<String, dynamic> j, String key) {
    final Object? v = j[key];
    if (v is num) return v.toDouble();
    if (v is String && v.trim().isNotEmpty) return double.tryParse(v);
    return null;
  }

  factory BenchGroup.fromJson(Map<String, dynamic> j) {
    return BenchGroup(
      engine: (j['engine'] ?? '').toString(),
      kind: (j['kind'] ?? '').toString(),
      n: ((j['n'] ?? j['count']) as num?)?.toInt() ?? 0,
      cerMean: _d(j, 'cer_mean'),
      cerMedian: _d(j, 'cer_median'),
      firstMean: _d(j, 'first_ms_mean'),
      firstMedian: _d(j, 'first_ms_median'),
      totalMean: _d(j, 'total_ms_mean'),
      totalMedian: _d(j, 'total_ms_median'),
      audioMean: _d(j, 'audio_ms_mean'),
      audioMedian: _d(j, 'audio_ms_median'),
      rtfMean: _d(j, 'rtf_mean'),
      rtfMedian: _d(j, 'rtf_median'),
      bytesMean: _d(j, 'bytes_mean'),
      bytesMedian: _d(j, 'bytes_median'),
    );
  }
}

class BenchReport {
  final String csv;
  final String html;
  final String groupsCsv;
  final int count;
  final List<BenchGroup> groups;

  /// C2-B 逐条明细（服务端按 id 升序）；旧服务端不返回 rows 时为空列表。
  final List<BenchRecord> rows;

  /// 本次响应对应的服务端筛选条件（无筛选为空 map）。
  final Map<String, String> filters;

  const BenchReport({
    required this.csv,
    required this.html,
    required this.groupsCsv,
    required this.count,
    required this.groups,
    this.rows = const [],
    this.filters = const {},
  });

  factory BenchReport.fromJson(Map<String, dynamic> j) {
    final filters = <String, String>{};
    final rawFilters = j['filters'];
    if (rawFilters is Map) {
      rawFilters.forEach((k, v) {
        if (v != null && '$v'.isNotEmpty) filters['$k'] = '$v';
      });
    }
    return BenchReport(
      csv: (j['csv'] ?? '').toString(),
      html: (j['html'] ?? '').toString(),
      groupsCsv: (j['groups_csv'] ?? '').toString(),
      count: (j['count'] as num?)?.toInt() ?? 0,
      groups: (j['groups'] as List?)
              ?.whereType<Map>()
              .map((e) => BenchGroup.fromJson(e.cast<String, dynamic>()))
              .toList() ??
          const [],
      rows: (j['rows'] as List?)
              ?.whereType<Map>()
              .map((e) => BenchRecord.fromJson(e.cast<String, dynamic>()))
              .toList() ??
          const [],
      filters: filters,
    );
  }
}
