import 'dart:typed_data';

import '../common/api_client.dart';
import '../model/bench_metric.dart';
import '../model/bench_report.dart';
import '../model/corpus.dart';
import '../model/health_info.dart';
import '../model/lifelog.dart';
import '../model/meeting.dart';
import '../model/translation.dart';

/// 分页列表统一返回（protocol_app.md §2.2：{items,count}）。
class PageResult<T> {
  final List<T> items;
  final int count;
  const PageResult({required this.items, required this.count});
}

/// 面向五个页面的语义化接口封装；页面不直接拼 JSON 字段。
class ApiService {
  final ApiClient client;

  ApiService(this.client);

  // -------- B1 健康检查 --------
  Future<HealthInfo> health() async => HealthInfo.fromJson(await client.getJson('/api/health'));

  // -------- B5 会议 --------
  Future<Meeting> createMeeting({required String transcript, String title = ''}) async {
    final j = await client.postJson(
      '/api/meeting/summarize',
      {
        if (title.trim().isNotEmpty) 'title': title.trim(),
        'transcript': transcript,
        'asr_engine': 'app',
      },
      timeout: const Duration(seconds: 120),
    );
    return Meeting.fromJson(j);
  }

  Future<PageResult<Meeting>> listMeetings({String? q, int limit = 50, int offset = 0}) async {
    final j = await client.getJson('/api/meetings', query: {
      'limit': limit,
      'offset': offset,
      if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
    });
    return PageResult(
      items: (j['items'] as List?)?.whereType<Map>().map((e) {
            return Meeting.fromJson(e.cast<String, dynamic>());
          }).toList() ??
          const [],
      count: (j['count'] as num?)?.toInt() ?? 0,
    );
  }

  Future<void> deleteMeeting(int id) async {
    await client.deleteJson('/api/meetings/$id');
  }

  // -------- B6 翻译 --------
  Future<Translation> createTranslation({required String text, required String target}) async {
    final j = await client.postJson(
      '/api/translate',
      {
        'text': text,
        'target': target,
        'asr_engine': 'app',
      },
      timeout: const Duration(seconds: 120),
    );
    return Translation.fromJson(j);
  }

  Future<PageResult<Translation>> listTranslations(
      {String? q, int limit = 50, int offset = 0}) async {
    final j = await client.getJson('/api/translations', query: {
      'limit': limit,
      'offset': offset,
      if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
    });
    return PageResult(
      items: (j['items'] as List?)?.whereType<Map>().map((e) {
            return Translation.fromJson(e.cast<String, dynamic>());
          }).toList() ??
          const [],
      count: (j['count'] as num?)?.toInt() ?? 0,
    );
  }

  Future<void> deleteTranslation(int id) async {
    await client.deleteJson('/api/translations/$id');
  }

  // -------- B7 生活记录 --------
  Future<Lifelog> createLifelog({required String text}) async {
    final j = await client.postJson(
      '/api/lifelog/parse',
      {'text': text, 'asr_engine': 'app'},
      timeout: const Duration(seconds: 120),
    );
    return Lifelog.fromJson(j);
  }

  Future<PageResult<Lifelog>> listLifelogs(
      {String? q, String? category, int limit = 100, int offset = 0}) async {
    final j = await client.getJson('/api/lifelogs', query: {
      'limit': limit,
      'offset': offset,
      if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
      if (category != null && category.isNotEmpty) 'category': category,
    });
    return PageResult(
      items: (j['items'] as List?)?.whereType<Map>().map((e) {
            return Lifelog.fromJson(e.cast<String, dynamic>());
          }).toList() ??
          const [],
      count: (j['count'] as num?)?.toInt() ?? 0,
    );
  }

  Future<LifelogStats> lifelogStats() async =>
      LifelogStats.fromJson(await client.getJson('/api/lifelogs/stats'));

  Future<void> deleteLifelog(int id) async {
    await client.deleteJson('/api/lifelogs/$id');
  }

  // -------- 对比页：语料 + C2-B 指标采集/报告 --------
  Future<CorpusInfo> corpus() async =>
      CorpusInfo.fromJson(await client.getJson('/api/bench/corpus'));

  /// 下载单条语料的真实 WAV（16k/16bit/mono，含 44 字节 WAV 头）。
  Future<Uint8List> corpusAudio(String itemId) async =>
      client.getBytes('/api/bench/corpus/$itemId/audio');

  /// 批量 WAV 识别：POST /api/asr?format=wav，请求体为完整 WAV 字节。
  /// 整文件识别通常快于实时但可能超过统一 20s 超时，这里放宽到 120s。
  Future<Map<String, dynamic>> postWavAsr(Uint8List wavBytes) async {
    return client.postBytes(
      '/api/asr?format=wav',
      wavBytes,
      contentType: 'audio/wav',
      timeout: const Duration(seconds: 120),
    );
  }

  /// 上报一条对比指标（/api/bench/submit）。服务端返回完整落库行（含 id/cer/rtf）。
  Future<BenchRecord> submitBench(BenchRecord record) async {
    final j = await client.postJson(
      '/api/bench/submit',
      record.toSubmitJson(),
      timeout: const Duration(seconds: 30),
    );
    return BenchRecord.fromJson(j);
  }

  /// 拉取对比报告。[filters] 支持 batch_id/test_mode/platform/device/engine/kind；
  /// 无测量数据时服务端返回 400 `no measurements`，调用方据此展示空状态，
  /// 不构造任何虚构指标。
  Future<BenchReport> benchReport({Map<String, String>? filters}) async {
    final query = <String, dynamic>{};
    filters?.forEach((k, v) {
      if (v.trim().isNotEmpty) query[k] = v.trim();
    });
    final j = await client.getJson(
      '/api/bench/report',
      query: query.isEmpty ? null : query,
    );
    return BenchReport.fromJson(j);
  }

  /// 浏览器/导出用的报告 URL（format=html|csv，可带筛选）。
  String reportUrl({String format = 'html', Map<String, String>? filters}) {
    final base = Uri.parse(client.baseUrl);
    final q = <String, String>{'format': format};
    filters?.forEach((k, v) {
      if (v.trim().isNotEmpty) q[k] = v.trim();
    });
    return base.replace(path: '/api/bench/report', queryParameters: q).toString();
  }
}
