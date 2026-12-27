/// C2-B 统一指标模型测试：
///  - 未观测的 first_ms/audio_ms 与 TTS 空串 cer 必须解析为 null（绝不转 0）；
///  - 提交 JSON 显式保留 null，并带 batch_id/test_mode/client_key；
///  - 分组均值/中位数/空样本缺失处理，以及报告 rows/filters 解析。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:voice_lab/model/bench_metric.dart';
import 'package:voice_lab/model/bench_report.dart';

void main() {
  group('BenchRecord 解析与序列化', () {
    test('null 计时与 TTS 空串 cer 保持缺失，不变成 0', () {
      final r = BenchRecord.fromJson(<String, dynamic>{
        'item_id': 'zh_01',
        'engine': 'server',
        'kind': 'asr',
        'first_ms': null,
        'total_ms': 123.4,
        'audio_ms': null,
        'bytes': 1044,
        'rtf': null,
        'cer': '',
        'batch_id': 'b1',
        'test_mode': 'server_wav_batch',
        'client_key': 'k1',
      });
      expect(r.firstMs, isNull);
      expect(r.audioMs, isNull);
      expect(r.rtf, isNull);
      expect(r.cer, isNull, reason: '服务端 TTS 的 cer="" 必须按缺失处理');
      expect(r.totalMs, 123.4);
      expect(r.bytes, 1044);
      expect(r.batchId, 'b1');
      expect(r.testMode, 'server_wav_batch');
      expect(r.clientKey, 'k1');
      expect(r.duplicate, isFalse);
    });

    test('数值字段、duplicate 与扩展列正确解析', () {
      final r = BenchRecord.fromJson(<String, dynamic>{
        'id': 7,
        'created_at': '2026-12-24T10:00:00.000',
        'item_id': 'tts_c1',
        'platform': 'macos',
        'device': 'mbp',
        'engine': 'app',
        'kind': 'tts',
        'model': 'AVSpeech',
        'ref_text': '句子1',
        'text': '句子1',
        'first_ms': 40,
        'total_ms': 320,
        'audio_ms': null,
        'bytes': 0,
        'rtf': '',
        'cer': '',
        'notes': 'n',
        'batch_id': 'b',
        'test_mode': 'tts_compare',
        'client_key': 'ck',
        'duplicate': true,
      });
      expect(r.id, 7);
      expect(r.createdAt, '2026-12-24T10:00:00.000');
      expect(r.firstMs, 40.0);
      expect(r.totalMs, 320.0);
      expect(r.bytes, 0);
      expect(r.rtf, isNull);
      expect(r.cer, isNull);
      expect(r.duplicate, isTrue);
      expect(r.isTts, isTrue);
      expect(r.isApp, isTrue);
    });

    test('toSubmitJson 保留显式 null 与 C2-B 标识，且不发送服务端计算的 rtf/cer', () {
      const r = BenchRecord(
        batchId: 'b9',
        testMode: BenchMode.serverWavBatch,
        clientKey: 'b9|server_wav_batch|zh_01|server|asr',
        itemId: 'zh_01',
        platform: 'macos',
        device: 'd',
        engine: 'server',
        kind: 'asr',
        firstMs: null,
        totalMs: 88.2,
        audioMs: 6250,
        bytes: 200100,
        notes: '口径说明',
      );
      final j = r.toSubmitJson();
      expect(j['item_id'], 'zh_01');
      expect(j['first_ms'], isNull, reason: '缺失首字必须显式序列化为 null');
      expect(j['audio_ms'], 6250);
      expect(j['total_ms'], 88.2);
      expect(j['bytes'], 200100);
      expect(j['batch_id'], 'b9');
      expect(j['test_mode'], 'server_wav_batch');
      expect(j['client_key'], 'b9|server_wav_batch|zh_01|server|asr');
      expect(j['notes'], '口径说明');
      expect(j.containsKey('rtf'), isFalse, reason: 'CER/RTF 统一由服务端计算');
      expect(j.containsKey('cer'), isFalse);
    });
  });

  group('BenchMode', () {
    test('仅批量 WAV 模式客观无首字观测', () {
      expect(BenchMode.firstUnavailable(BenchMode.serverWavBatch), isTrue);
      expect(BenchMode.firstUnavailable(BenchMode.serverWsPace), isFalse);
      expect(BenchMode.firstUnavailable(BenchMode.ttsCompare), isFalse);
      expect(BenchMode.all, containsAll(<String>[
        'server_wav_batch',
        'server_ws_pace',
        'read_aloud_device_separate',
        'read_aloud_server_separate',
        'tts_compare',
      ]));
      expect(BenchMode.label(BenchMode.ttsCompare), contains('TTS'));
    });
  });

  group('BenchGroupSummary 统计', () {
    BenchRecord rec(String mode, String engine, String kind,
        {double? first, double? total, double? audio, double? cer, int bytes = 10}) {
      return BenchRecord(
        batchId: 'b',
        testMode: mode,
        itemId: 'i',
        engine: engine,
        kind: kind,
        firstMs: first,
        totalMs: total,
        audioMs: audio,
        cer: cer,
        bytes: bytes,
      );
    }

    test('均值/中位数正确，全缺失指标保持 null', () {
      final g = BenchGroupSummary.of(<BenchRecord>[
        rec(BenchMode.serverWavBatch, 'server', 'asr',
            first: null, total: 100, audio: 1000, cer: 0.1, bytes: 100),
        rec(BenchMode.serverWavBatch, 'server', 'asr',
            first: null, total: 300, audio: 3000, cer: 0.3, bytes: 300),
      ]);
      expect(g.n, 2);
      expect(g.firstMean, isNull);
      expect(g.firstMedian, isNull);
      expect(g.totalMean, 200);
      expect(g.totalMedian, 200);
      expect(g.audioMean, 2000);
      expect(g.cerMean, closeTo(0.2, 1e-9));
      expect(g.cerMedian, closeTo(0.2, 1e-9));
      expect(g.bytesMean, 200);
      expect(g.bytesMedian, 200);
      expect(g.title, contains('n=2'));
    });

    test('奇数样本中位数取中间值', () {
      final g = BenchGroupSummary.of(<BenchRecord>[
        rec(BenchMode.ttsCompare, 'app', 'tts', total: 30),
        rec(BenchMode.ttsCompare, 'app', 'tts', total: 10),
        rec(BenchMode.ttsCompare, 'app', 'tts', total: 20),
      ]);
      expect(g.totalMedian, 20);
      expect(g.totalMean, 20);
    });

    test('groupAll 按 (testMode,engine,kind) 分组且不混口径', () {
      final groups = BenchGroupSummary.groupAll(<BenchRecord>[
        rec(BenchMode.serverWavBatch, 'server', 'asr', total: 100),
        rec(BenchMode.serverWavBatch, 'server', 'asr', total: 200),
        rec(BenchMode.ttsCompare, 'app', 'tts', total: 50),
      ]);
      expect(groups.length, 2);
      final wav = groups.firstWhere((g) => g.testMode == BenchMode.serverWavBatch);
      final tts = groups.firstWhere((g) => g.testMode == BenchMode.ttsCompare);
      expect(wav.n, 2);
      expect(wav.engine, 'server');
      expect(tts.n, 1);
      expect(tts.engine, 'app');
      expect(tts.kind, 'tts');
    });
  });

  group('BenchReport rows/filters', () {
    test('解析逐条 rows、筛选条件与分组中位数', () {
      final report = BenchReport.fromJson(<String, dynamic>{
        'count': 1,
        'csv': 'csv-text',
        'html': 'html-text',
        'groups_csv': 'groups-csv',
        'filters': <String, dynamic>{'test_mode': 'tts_compare', 'engine': 'app'},
        'groups': <Map<String, dynamic>>[
          <String, dynamic>{
            'engine': 'app',
            'kind': 'tts',
            'n': 1,
            'first_ms_mean': 40.0,
            'total_ms_median': 320.0,
          },
        ],
        'rows': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 1,
            'item_id': 'tts_c1',
            'engine': 'app',
            'kind': 'tts',
            'test_mode': 'tts_compare',
            'first_ms': 40,
            'total_ms': 320,
            'bytes': 0,
          },
        ],
      });
      expect(report.count, 1);
      expect(report.csv, 'csv-text');
      expect(report.filters['test_mode'], 'tts_compare');
      expect(report.filters['engine'], 'app');
      expect(report.groups.single.firstMean, 40.0);
      expect(report.groups.single.totalMedian, 320.0);
      expect(report.rows, hasLength(1));
      expect(report.rows.single.itemId, 'tts_c1');
      expect(report.rows.single.isApp, isTrue);
    });

    test('旧服务端不返回 rows/filters 时安全降级为空', () {
      final report = BenchReport.fromJson(<String, dynamic>{
        'count': 0,
        'csv': '',
        'html': '',
        'groups_csv': '',
        'groups': <dynamic>[],
      });
      expect(report.rows, isEmpty);
      expect(report.filters, isEmpty);
      expect(report.groups, isEmpty);
    });
  });
}
