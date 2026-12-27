import 'package:flutter_test/flutter_test.dart';
import 'package:voice_lab/model/bench_report.dart';
import 'package:voice_lab/model/corpus.dart';
import 'package:voice_lab/model/lifelog.dart';
import 'package:voice_lab/model/meeting.dart';
import 'package:voice_lab/model/translation.dart';
import 'package:voice_lab/model/health_info.dart';

void main() {
  test('Meeting 兼容 POST 即时响应与列表结构，缺 keywords 不崩', () {
    final m = Meeting.fromJson({
      'id': 3,
      'created_at': '2026-12-23 16:53:56',
      'summary': '会议确认端口与协议',
      'decisions': ['8776/8775'],
      'actions': [
        {'task': '归档证据', 'owner': '服务端负责人', 'due': '今日'},
        '字符串形式待办',
      ],
      'degraded': false,
      'ms': 1234.5,
    });
    expect(m.id, 3);
    expect(m.keywords, isEmpty);
    expect(m.actions.length, 2);
    expect(m.actions[0].owner, '服务端负责人');
    expect(m.actions[1].task, '字符串形式待办');
    expect(m.decisions.single, '8776/8775');
  });

  test('Translation 解析 same_language / degraded 与双套字段名', () {
    final same = Translation.fromJson({
      'id': 11,
      'source': 'zh',
      'target': 'zh',
      'text': '你好',
      'translation': '你好',
      'same_language': true,
      'degraded': false,
    });
    expect(same.sameLanguage, isTrue);
    expect(same.directionLabel, 'ZH → ZH');
    expect(same.sourceText, '你好');

    final degraded = Translation.fromJson({
      'id': 12,
      'source_lang': 'en',
      'target_lang': 'zh',
      'source_text': 'bad',
      'target_text': 'bad',
      'same_language': false,
      'degraded': true,
    });
    expect(degraded.degraded, isTrue);
    expect(degraded.targetText, 'bad');
  });

  test('Lifelog 与统计解析（actions 兼容字符串/对象）', () {
    final log = Lifelog.fromJson({
      'id': 7,
      'category': '健康',
      'title': '跑步',
      'raw_text': '今天跑步五公里',
      'tags': ['跑步', '运动'],
      'mood': '愉快',
      'actions': [
        {'task': '拉伸'},
        '早点休息',
      ],
    });
    expect(log.category, '健康');
    expect(log.tags, ['跑步', '运动']);
    expect(log.actions, ['拉伸', '早点休息']);

    final stats = LifelogStats.fromJson({
      'count': 2,
      'items': [
        {'category': '工作', 'count': 1},
        {'category': '健康', 'count': 1},
      ],
    });
    expect(stats.countOf('健康'), 1);
    expect(stats.countOf('财务'), 0);
  });

  test('Corpus 8 条语料与 BenchReport 分组解析', () {
    final corpus = CorpusInfo.fromJson({
      'source': 'B2 自建语料',
      'self_built': true,
      'teacher_corpus': false,
      'sample_rate': 16000,
      'count': 1,
      'items': [
        {'item_id': 'zh_01', 'scene': '会议', 'ref_text': '明天上午九点开会', 'available': true, 'bytes': 100, 'duration_ms': 6250},
      ],
    });
    expect(corpus.selfBuilt, isTrue);
    expect(corpus.items.single.durationLabel, '6.25 秒');

    final report = BenchReport.fromJson({
      'csv': 'compare_real.csv',
      'html': 'compare_real.html',
      'groups_csv': 'compare_real_groups.csv',
      'count': 12,
      'groups': [
        {'engine': 'app', 'kind': 'asr', 'n': 5, 'cer_mean': 0.18},
        {'engine': 'server', 'kind': 'tts', 'n': 2},
      ],
    });
    expect(report.groups.first.cerMean, closeTo(0.18, 1e-9));
    expect(report.groups[1].cerMean, isNull);
    expect(report.count, 12);
  });

  test('BenchReport 解析真机报告中的空串指标与混合类型（C2-B 报告页崩溃回归）', () {
    // 形状取自真机 GET /api/bench/report（38 行：WAV/WS/TTS 混合）：
    // group_stats 对缺失指标输出 ''，rows 中 TTS 行 cer/rtf 可为 ''/null。
    final report = BenchReport.fromJson({
      'csv': 'compare_flutter_c2b_real.csv',
      'html': 'compare_flutter_c2b_real.html',
      'groups_csv': 'compare_flutter_c2b_real_groups.csv',
      'count': 38,
      'groups': [
        {
          'engine': 'server', 'kind': 'asr', 'n': 32,
          'first_ms_mean': 651.25, 'first_ms_median': 650.0,
          'total_ms_mean': 3981.8, 'total_ms_median': 7877.5,
          'rtf_mean': 0.583, 'rtf_median': 1.13956,
          'cer_mean': 0.09917, 'cer_median': 0.03846,
          'bytes_mean': 218663.5, 'bytes_median': 221545.0,
        },
        {
          'engine': 'app', 'kind': 'tts', 'n': 3,
          'first_ms_mean': 22.0, 'first_ms_median': 2.0,
          'total_ms_mean': 6727.66667, 'total_ms_median': 6646.0,
          'audio_ms_mean': '', 'audio_ms_median': '',
          'rtf_mean': '', 'rtf_median': '',
          'cer_mean': '', 'cer_median': '',
          'bytes_mean': 0.0, 'bytes_median': 0.0,
        },
        {
          'engine': 'server', 'kind': 'tts', 'n': 3,
          'first_ms_mean': 1473.955, 'first_ms_median': 1457.074,
          'cer_mean': '', 'cer_median': '',
          'bytes_mean': 196132.0, 'bytes_median': 200006.0,
        },
      ],
      'rows': [
        {
          'id': 33, 'batch_id': 'c2b_1798048462247', 'test_mode': 'tts_compare',
          'client_key': 'c2b_1798048462247|tts_compare|tts_1|app|tts',
          'item_id': 'tts_1', 'engine': 'app', 'kind': 'tts',
          'first_ms': 63, 'total_ms': 7960.0, 'audio_ms': null,
          'bytes': 0, 'rtf': null, 'cer': '', 'notes': '口径=系统TTS start 事件延迟',
        },
        {
          'id': 34, 'batch_id': 'c2b_1798048462247', 'test_mode': 'tts_compare',
          'item_id': 'tts_1', 'engine': 'server', 'kind': 'tts',
          'first_ms': 1543.473, 'total_ms': 1543.552,
          'audio_ms': 6250.1875, 'bytes': 200006, 'rtf': 0.247, 'cer': '',
        },
      ],
      'filters': {},
    });
    expect(report.count, 38);
    expect(report.groups.length, 3);
    expect(report.groups[0].firstMean, closeTo(651.25, 1e-9));
    expect(report.groups[0].cerMean, closeTo(0.09917, 1e-9));
    // 空串指标必须解析为 null（缺失），而不是抛类型异常或变成 0
    expect(report.groups[1].audioMean, isNull);
    expect(report.groups[1].rtfMean, isNull);
    expect(report.groups[1].cerMean, isNull);
    expect(report.groups[1].bytesMean, 0.0);
    expect(report.groups[2].cerMean, isNull);
    expect(report.groups[2].firstMedian, closeTo(1457.074, 1e-9));
    expect(report.rows.length, 2);
    expect(report.rows[0].cer, isNull);
    expect(report.rows[0].rtf, isNull);
    expect(report.rows[0].audioMs, isNull);
    expect(report.rows[0].bytes, 0);
    expect(report.rows[0].clientKey,
        'c2b_1798048462247|tts_compare|tts_1|app|tts');
    expect(report.rows[1].rtf, closeTo(0.247, 1e-9));
    expect(report.rows[1].bytes, 200006);
  });

  test('HealthInfo 兼容缺省字段', () {
    final h = HealthInfo.fromJson({
      'mode': 'mock',
      'engines': {'asr': 'MockASR', 'tts': 'MockTTS', 'llm': 'MockLLM'},
      'protocol_version': '1.1',
    });
    expect(h.asrEngine, 'MockASR');
    expect(h.appPort, 8776);
    expect(h.deviceCount, 0);
    expect(h.deviceEnabled, isFalse);
  });
}
