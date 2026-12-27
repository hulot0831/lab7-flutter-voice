/// C2-B BenchRunner 编排测试（全假件：假 ApiService + FakeVoiceEngine + 假录音器）。
///
/// 覆盖课程红线：
///  - 8 条 WAV 批量：预热 1 条识别但不提交；first_ms 恒为 null，不用 total 冒充；
///  - 重复运行/重复点击由 client_key 幂等去重，不重复计入；
///  - 部分失败登记，retryFailed 只重试失败项，已成功项不重发；
///  - requestStop 在单元边界停止，停止不计失败；
///  - WS 节奏模式 WAV 去头按 640B 推帧，独立 testMode；
///  - TTS 每句严格“先端侧 app 后服务器 server”，全局无重叠，计时/字节口径正确；
///  - 朗读按实际 result.kind 落 engine，服务器/端侧分组与 bytes 口径不冒充。
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:voice_lab/common/api_client.dart';
import 'package:voice_lab/common/api_exception.dart';
import 'package:voice_lab/model/bench_metric.dart';
import 'package:voice_lab/model/corpus.dart';
import 'package:voice_lab/service/api_service.dart';
import 'package:voice_lab/service/bench/bench_runner.dart';
import 'package:voice_lab/service/bench/wav_codec.dart';
import 'package:voice_lab/service/settings_service.dart';
import 'package:voice_lab/service/voice/engine_manager.dart';
import 'package:voice_lab/service/voice/sherpa_speech_engine.dart';
import 'package:voice_lab/service/voice/speech_engine.dart';
import 'package:voice_lab/service/voice/speech_models.dart';
import 'package:voice_lab/service/voice/voice_session.dart';

import 'voice_fakes.dart';

/// 可编排的假后端：记录请求体、按 item 注入首次提交失败、返回带 id/rtf/cer 的落库行。
class FakeBenchApi extends ApiService {
  FakeBenchApi() : super(ApiClient('http://127.0.0.1:8776'));

  int audioCalls = 0;
  int wavCalls = 0;
  int submitCalls = 0;
  final List<Map<String, dynamic>> submitted = <Map<String, dynamic>>[];
  final Map<String, Uint8List> audioById = <String, Uint8List>{};
  final Map<String, int> attempts = <String, int>{};

  /// 每次 POST /api/asr?format=wav 后触发（用于在正式单元中请求停止）。
  void Function()? postHook;

  /// 仅当开启时，zh_03 的首次提交抛 500（模拟可重试失败）。
  bool failZh03Once = false;

  /// 模拟真机 B3 服务端行为：/api/bench/submit 新建响应不回显 client_key
  /// （api.py 旧版仅回 batch_id/test_mode/notes/id）。客户端必须以草稿键为准保留身份。
  bool echoClientKey = true;

  @override
  Future<Uint8List> corpusAudio(String itemId) async {
    audioCalls += 1;
    return audioById[itemId] ?? Uint8List(1044);
  }

  @override
  Future<Map<String, dynamic>> postWavAsr(Uint8List wavBytes) async {
    wavCalls += 1;
    postHook?.call();
    return <String, dynamic>{
      'text': 'ASR_$wavCalls',
      'ms': 12.5,
      'bytes': wavBytes.length - 44,
      'rtf': 0.21,
    };
  }

  @override
  Future<BenchRecord> submitBench(BenchRecord record) async {
    submitCalls += 1;
    final n = (attempts[record.itemId] ?? 0) + 1;
    attempts[record.itemId] = n;
    if (failZh03Once && record.itemId == 'zh_03' && n == 1) {
      throw ApiException(500, 'mock submit failure zh_03');
    }
    final j = Map<String, dynamic>.from(record.toSubmitJson());
    j['id'] = 1000 + submitCalls;
    j['created_at'] = '2026-12-24T10:00:00.000';
    j['rtf'] = 0.21;
    j['cer'] = record.kind == 'asr' ? 0.12 : '';
    j['duplicate'] = false;
    if (!echoClientKey) {
      j.remove('client_key'); // 复刻真机服务端新建响应缺字段
    }
    final saved = BenchRecord.fromJson(j);
    submitted.add(record.toSubmitJson());
    return saved;
  }
}

List<CorpusItem> makeItems(int n) => List<CorpusItem>.generate(n, (i) {
      final id = 'zh_0${i + 1}';
      return CorpusItem(
        itemId: id,
        scene: '会议',
        refText: '参考文本 $id',
        wavUrl: '/api/bench/corpus/$id/audio',
        available: true,
        bytes: 1044,
        durationMs: 3000 + i * 100,
      );
    });

/// 构造合法 44 字节 PCM WAV 头 + [pcmBytes] 裸数据。
Uint8List buildWav(int pcmBytes, {int sampleRate = 16000}) {
  final h = ByteData(44);
  void ascii(int off, String s) {
    for (var i = 0; i < s.length; i++) {
      h.setUint8(off + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  h.setUint32(4, 36 + pcmBytes, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little); // PCM
  h.setUint16(22, 1, Endian.little); // mono
  h.setUint32(24, sampleRate, Endian.little);
  h.setUint32(28, sampleRate * 2, Endian.little); // byte rate 32000
  h.setUint16(32, 2, Endian.little); // block align
  h.setUint16(34, 16, Endian.little); // bits
  ascii(36, 'data');
  h.setUint32(40, pcmBytes, Endian.little);
  final out = BytesBuilder()
    ..add(h.buffer.asUint8List())
    ..add(Uint8List(pcmBytes));
  return out.toBytes();
}

/// WS 节奏假引擎：首帧 feed 时吐出一条 partial，驱动 firstMs 非空。
class PaceFake extends FakeVoiceEngine {
  PaceFake() : super(kind: VoiceEngineKind.server, finalText: '节奏识别文本');

  @override
  void feedPcm(Uint8List frame) {
    super.feedPcm(frame);
    callbacks?.onPartial?.call('节');
  }
}

/// D1 服务器假件：每条 startAsr 独立累计“本连接”收到的 PCM，stopAsr 回传
/// 本会话实际字节数与 SHA256，复刻 lab7_basic/voice.py 按 WS 连接统计的口径。
class D1EchoServerFake extends FakeVoiceEngine {
  D1EchoServerFake({this.badSha = false})
      : super(
          kind: VoiceEngineKind.server,
          id: 'fake-d1-server',
          displayName: 'fake:d1-server',
          finalEngineDetail: 'fake-d1-server-engine',
          finalServerMs: 37,
        );

  /// 注入与真实 PCM 不符的摘要，模拟传输/拼帧失真或端到端核对失败。
  final bool badSha;
  final BytesBuilder _session = BytesBuilder();

  @override
  int get uploadedBytes => _session.length;

  @override
  Future<void> startAsr(
      {required AsrCallbacks callbacks, String localeId = 'zh_CN'}) async {
    _session.clear();
    await super.startAsr(callbacks: callbacks, localeId: localeId);
  }

  @override
  void feedPcm(Uint8List frame) {
    super.feedPcm(frame);
    _session.add(frame);
    callbacks?.onPartial?.call('节'); // 首帧即吐非空 partial，驱动 firstMs
  }

  @override
  Future<AsrTranscript> stopAsr() async {
    stopCount += 1;
    final pcm = _session.toBytes();
    return AsrTranscript(
      text: finalText,
      engineDetail: finalEngineDetail,
      serverElapsedMs: finalServerMs,
      serverBytes: pcm.length,
      serverSha256: badSha ? '0' * 64 : sha256.convert(pcm).toString(),
    );
  }
}

/// D1 本机 Sherpa 假件：id 固定 fake-sherpa（区别于系统语音 device 假件），
/// 首帧吐 segment 驱动 firstMs；stopAsr 沿用基件（device 不回传 bytes/sha）。
class D1LocalSherpaFake extends FakeVoiceEngine {
  D1LocalSherpaFake()
      : super(
          kind: VoiceEngineKind.device,
          id: 'fake-sherpa',
          displayName: 'fake:local-sherpa',
          finalEngineDetail: 'fake-local-sherpa-engine',
          finalServerMs: null,
          finalText: '模拟本机 Sherpa 识别',
        );

  @override
  void feedPcm(Uint8List frame) {
    super.feedPcm(frame);
    callbacks?.onSegment?.call('本');
  }
}

/// 构造 D1 固定 8 条语料：每条 PCM 长度可不同（刻意含非 640 整数倍验证尾帧），
/// 清单 bytes 严格等于实际整 WAV 长度，并把对应 WAV 注入假 API。
List<CorpusItem> buildD1Corpus(FakeBenchApi api, List<int> pcmSizes) {
  expect(pcmSizes, hasLength(8));
  final items = <CorpusItem>[];
  for (var i = 0; i < 8; i++) {
    final id = 'zh_0${i + 1}';
    final wav = buildWav(pcmSizes[i]);
    api.audioById[id] = wav;
    items.add(CorpusItem(
      itemId: id,
      scene: '会议',
      refText: '参考文本 $id',
      wavUrl: '/api/bench/corpus/$id/audio',
      available: true,
      bytes: wav.length,
      durationMs: 3000 + i * 100,
    ));
  }
  return items;
}

/// 跨双端共享的播放并发/顺序探针。
class SpeakTrack {
  int active = 0;
  int maxActive = 0;
  final List<String> log = <String>[];
}

class OrderFake extends FakeVoiceEngine {
  final SpeakTrack track;
  final String role;
  OrderFake(VoiceEngineKind kind, this.track, this.role, TtsResult result)
      : super(kind: kind, id: role, displayName: role) {
    speakResult = result;
  }

  @override
  Future<TtsResult> speak(
    String text, {
    String languageTag = 'zh-CN',
    double rate = 1.0,
    String? voiceOverride,
  }) async {
    track.active += 1;
    track.maxActive = math.max(track.maxActive, track.active);
    track.log.add('start $role $text');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final r = await super.speak(text,
        languageTag: languageTag, rate: rate, voiceOverride: voiceOverride);
    track.active -= 1;
    track.log.add('end $role $text');
    return r;
  }
}

void main() {
  late SettingsService settings;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    settings = SettingsService(await SharedPreferences.getInstance());
  });

  BenchRunner runnerWith(
    FakeBenchApi api, {
    required EngineManager manager,
    required VoiceSession session,
    String batch = 'b_test',
  }) =>
      BenchRunner(
        api: api,
        engines: manager,
        session: session,
        batchId: batch,
        platform: 'test',
        device: 'test-device',
      );

  group('批量 WAV（server_wav_batch）', () {
    test('8 条全部成功：预热 1 条识别但不提交，first_ms 恒为 null，字段正确', () async {
      final api = FakeBenchApi();
      final m = buildFakeManager(settings);
      final session = VoiceSession(m);
      final runner = runnerWith(api, manager: m, session: session, batch: 'b_batch');
      final items = makeItems(8);
      runner.selectAll(items.map((CorpusItem e) => e.itemId));

      await runner.runWavBatch(items);

      expect(api.wavCalls, 9, reason: '1 次预热 + 8 条正式识别');
      expect(api.audioCalls, 8, reason: '预热的 zh_01 被缓存，8 条各下载一次');
      expect(api.submitCalls, 8, reason: '预热不提交，仅 8 条落库');
      expect(api.submitted, hasLength(8));
      expect(runner.records, hasLength(8));
      expect(runner.failures, isEmpty);
      expect(runner.running, isFalse);
      expect(runner.totalUnits, 8);
      expect(runner.doneUnits, 8);
      expect(runner.warmupDone, isTrue);
      expect(runner.warmupMessage, contains('zh_01'));

      for (var i = 0; i < 8; i++) {
        final id = 'zh_0${i + 1}';
        final p = api.submitted[i];
        expect(p['batch_id'], 'b_batch');
        expect(p['test_mode'], BenchMode.serverWavBatch);
        expect(p['engine'], 'server');
        expect(p['kind'], 'asr');
        expect(p['first_ms'], isNull, reason: '整文件批量接口无首字观测，禁止用总耗时冒充');
        expect(p['bytes'], 1044);
        expect(p['platform'], 'test');
        expect(p['device'], 'test-device');
        expect(p['item_id'], id);
        expect(p['client_key'], 'b_batch|server_wav_batch|$id|server|asr');
        expect((p['total_ms'] as num) > 0, isTrue);
        expect(p['audio_ms'], items[i].durationMs.toDouble());
        expect((p['notes'] as String), contains('first_ms 刻意留空'));
      }
    });

    test('服务端响应不回显 client_key 时 8 条内存记录不得互相覆盖（C2-B 真机回归）', () async {
      // 真机现象：DB 8 行、失败 0，但顶部徽标“本批次已落库 1”。
      // 根因：_submit 用响应解析出的（空）clientKey 做 indexWhere，空键互相匹配，
      // 后一条不断覆盖前一条的同一槽位。修复后内存身份以草稿 client_key 为准。
      final api = FakeBenchApi()..echoClientKey = false;
      final m = buildFakeManager(settings);
      final runner = runnerWith(api, manager: m, session: VoiceSession(m), batch: 'b_echo');
      final items = makeItems(8);
      runner.selectAll(items.map((CorpusItem e) => e.itemId));

      await runner.runWavBatch(items);

      expect(api.submitCalls, 8);
      expect(runner.failures, isEmpty);
      expect(runner.records, hasLength(8), reason: '缺回显也必须保留 8 条，不能塌缩成 1 条');
      expect(runner.records.map((BenchRecord r) => r.clientKey).toSet(), hasLength(8));
      for (var i = 0; i < 8; i++) {
        final id = 'zh_0${i + 1}';
        final rec = runner.records.firstWhere((BenchRecord r) => r.itemId == id);
        expect(rec.clientKey, 'b_echo|server_wav_batch|$id|server|asr');
        expect(rec.id, 1001 + i, reason: '服务端 id/rtf/cer 等富字段仍须合并保留');
        expect(rec.rtf, 0.21);
      }
    });

    test('同批次重复运行：client_key 幂等去重，submit 不重复计数', () async {
      final api = FakeBenchApi();
      final m = buildFakeManager(settings);
      final runner = runnerWith(api, manager: m, session: VoiceSession(m), batch: 'b_dup');
      final items = makeItems(8);
      runner.selectAll(items.map((CorpusItem e) => e.itemId));

      await runner.runWavBatch(items);
      expect(api.submitCalls, 8);

      // 模拟重复点击/再次整组运行：识别可重跑，但相同 client_key 不得再次落库。
      await runner.runWavBatch(items);
      expect(api.wavCalls, 18, reason: '第二次运行仍会预热并重新识别');
      expect(api.submitCalls, 8, reason: '已成功键被客户端幂等拦截');
      expect(runner.records, hasLength(8));
    });

    test('部分失败登记，retryFailed 只重试失败项且不重发已成功项', () async {
      final api = FakeBenchApi()..failZh03Once = true;
      final m = buildFakeManager(settings);
      final runner = runnerWith(api, manager: m, session: VoiceSession(m), batch: 'b_retry');
      final items = makeItems(3); // zh_01 zh_02 zh_03
      runner.selectAll(items.map((CorpusItem e) => e.itemId));

      await runner.runWavBatch(items);
      expect(runner.records.map((BenchRecord r) => r.itemId),
          containsAll(<String>['zh_01', 'zh_02']));
      expect(runner.records, hasLength(2));
      expect(runner.failures, hasLength(1));
      expect(runner.failures.single.itemId, 'zh_03');
      expect(runner.hasRetryableFailures, isTrue);
      expect(api.attempts['zh_01'], 1);
      expect(api.attempts['zh_02'], 1);
      expect(api.attempts['zh_03'], 1);

      await runner.retryFailed();

      expect(runner.failures, isEmpty);
      expect(runner.hasRetryableFailures, isFalse);
      expect(runner.records, hasLength(3));
      expect(api.submitCalls, 4, reason: '仅 zh_03 重试一次');
      expect(api.attempts['zh_03'], 2);
      expect(api.attempts['zh_01'], 1);
      expect(api.attempts['zh_02'], 1);
      expect(runner.records.firstWhere((BenchRecord r) => r.itemId == 'zh_03').id,
          isNotNull);
    });

    test('requestStop 后停在单元边界，后续语料不运行且不计失败', () async {
      final api = FakeBenchApi();
      final m = buildFakeManager(settings);
      final runner = runnerWith(api, manager: m, session: VoiceSession(m), batch: 'b_stop');
      // 第 1 次 POST 是预热；第 2 次是首个正式单元 zh_01，在其识别期间请求停止。
      api.postHook = () {
        if (api.wavCalls == 2) runner.requestStop();
      };
      final items = makeItems(3);
      runner.selectAll(items.map((CorpusItem e) => e.itemId));

      await runner.runWavBatch(items);

      expect(api.submitted, hasLength(1));
      expect(api.submitted.single['item_id'], 'zh_01');
      expect(runner.failures, isEmpty, reason: '主动停止不是失败');
      expect(runner.running, isFalse);
      expect(runner.totalUnits, 3);
      expect(runner.doneUnits, 1);
    });
  });

  group('WS 节奏回放（server_ws_pace）', () {
    test('WAV 去头按 640B/帧推送，独立模式与字节/时长口径落库', () async {
      final api = FakeBenchApi();
      api.audioById['zh_01'] = buildWav(640);
      final server = PaceFake();
      final m = buildFakeManager(settings, server: server);
      final runner = runnerWith(api, manager: m, session: VoiceSession(m), batch: 'b_ws');
      final item = makeItems(1).single;
      // 与批量 WAV 一致：runner 只运行勾选语料（页面按钮也以 selectedCount==0 禁用）。
      runner.selectAll(<String>[item.itemId]);

      await runner.runWsPaceBatch(<CorpusItem>[item]);

      expect(server.startCount, 1);
      expect(server.fedLengths, <int>[640]);
      expect(server.stopCount, 1);
      expect(api.wavCalls, 0, reason: 'WS 模式不走批量 WAV HTTP 接口');
      expect(api.audioCalls, 1);
      expect(runner.records, hasLength(1));
      final r = runner.records.single;
      expect(r.testMode, BenchMode.serverWsPace);
      expect(r.engine, 'server');
      expect(r.kind, 'asr');
      expect(r.bytes, 640);
      expect(r.audioMs, 20); // 640 / 32
      expect(r.firstMs, isNotNull, reason: 'PaceFake 首帧吐出 partial，应观测到首字');
      expect(r.firstMs! >= 0, isTrue);
      expect(r.clientKey, 'b_ws|server_ws_pace|zh_01|server|asr');
      expect(r.notes, contains('WS 20ms/640B'));
    });
  });

  group('TTS 顺序对比（tts_compare）', () {
    test('每句先 app 后 server、全局无重叠，计时与 bytes 口径正确', () async {
      final api = FakeBenchApi();
      final track = SpeakTrack();
      final devResult = const TtsResult(
        kind: VoiceEngineKind.device,
        engineDetail: 'Apple AVSpeech',
        voice: 'zh-CN',
        clientPlayMs: 320,
        startEventMs: 40,
      );
      final srvResult = TtsResult(
        kind: VoiceEngineKind.server,
        engineDetail: 'sherpa-tts',
        voice: 'Tingting',
        clientPlayMs: 900,
        firstChunkMs: 120.5,
        synthMs: 500.0,
        audioMs: 800.0,
        requestMs: 610.0,
        pcm: Uint8List(16000),
      );
      final dev = OrderFake(VoiceEngineKind.device, track, 'app', devResult);
      final srv = OrderFake(VoiceEngineKind.server, track, 'srv', srvResult);
      final m = buildFakeManager(settings, device: dev, server: srv);
      final runner = runnerWith(api, manager: m, session: VoiceSession(m), batch: 'b_tts');

      final cases = <TtsCase>[
        for (var i = 1; i <= 3; i++) TtsCase(itemId: 'c$i', text: '句子$i'),
      ];
      await runner.runTtsComparison(cases);

      expect(runner.records, hasLength(6));
      expect(runner.totalUnits, 6);
      expect(runner.doneUnits, 6);
      expect(dev.speakCount, 3);
      expect(srv.speakCount, 3);
      expect(track.maxActive, 1, reason: '端侧与服务器 TTS 必须顺序播放，禁止重叠');
      expect(track.log.first, 'start app 句子1');

      for (var i = 0; i < 3; i++) {
        final n = i + 1;
        final app = runner.records[2 * i];
        final s = runner.records[2 * i + 1];

        expect(app.engine, 'app');
        expect(app.kind, 'tts');
        expect(app.itemId, 'tts_c$n');
        expect(app.testMode, BenchMode.ttsCompare);
        expect(app.firstMs, 40.0, reason: '端侧 first 取系统 start 事件延迟');
        expect(app.totalMs, 320.0, reason: '端侧 total 取播放完成耗时');
        expect(app.audioMs, isNull);
        expect(app.bytes, 0, reason: '端侧合成不经实验服务器，bytes=0 是真实流量口径');
        expect(app.clientKey, 'b_tts|tts_compare|tts_c$n|app|tts');
        expect(app.notes, contains('start_event_ms=40'));

        expect(s.engine, 'server');
        expect(s.kind, 'tts');
        expect(s.itemId, 'tts_c$n');
        expect(s.firstMs, 120.5, reason: '服务器 first 取首块 PCM 头');
        expect(s.totalMs, 500.0, reason: '服务器 total 取服务端合成耗时 synthMs');
        expect(s.audioMs, 800.0);
        expect(s.bytes, 16000);
        expect(s.clientKey, 'b_tts|tts_compare|tts_c$n|server|tts');
        expect(s.notes, contains('client_request_rtt_ms=610'));
        expect(s.notes, contains('server_first_chunk_ms=120.5'));
      }
    });
  });

  group('朗读对比实际引擎落库', () {
    test('服务器朗读：隐私开门禁，结果标记 server / read_aloud_server_separate', () async {
      await settings.setUploadAudio(true);
      final api = FakeBenchApi();
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server, finalText: '今天散会');
      final recorder = FakeAudioRecorder()
        ..framesOnStart = <Uint8List>[Uint8List(640), Uint8List(640)]
        ..framesOnStop = <Uint8List>[Uint8List(80)]
        ..pcmOnStop = Uint8List(1360);
      final m = buildFakeManager(settings, server: server, recorder: recorder);
      final session = VoiceSession(m);
      final runner = runnerWith(api, manager: m, session: session, batch: 'b_read_s');
      final item = makeItems(1).single;

      final started =
          await runner.startReadAloud(item: item, engine: VoiceEngineKind.server);
      expect(started, isTrue);
      server.emitPartial('今天');

      final saved = await runner.stopReadAloud();
      expect(saved, isNotNull);
      expect(saved!.engine, 'server');
      expect(saved.testMode, BenchMode.readAloudServer);
      expect(saved.clientKey,
          'b_read_s|read_aloud_server_separate|zh_01|server|asr|r1');
      expect(saved.bytes, 1360);
      expect(saved.text, '今天散会');
      expect(api.submitted.single['engine'], 'server');
      expect(api.submitted.single['test_mode'], BenchMode.readAloudServer);
    });

    test('端侧朗读：kind=device 映射 app / read_aloud_device_separate，bytes=0', () async {
      final api = FakeBenchApi();
      final device = FakeVoiceEngine(
        kind: VoiceEngineKind.device,
        supportsPcmInput: false,
        asrAvailable: true,
        finalText: 'hello meeting',
        finalEngineDetail: 'Apple Speech (en-US)',
      );
      final m = buildFakeManager(settings, device: device);
      final session = VoiceSession(m);
      final runner = runnerWith(api, manager: m, session: session, batch: 'b_read_d');
      final item = makeItems(1).single;

      final started = await runner.startReadAloud(
          item: item, engine: VoiceEngineKind.device, localeId: 'en_US');
      expect(started, isTrue);
      expect(device.startCount, 1);
      expect(device.lastLocale, 'en_US');
      device.emitPartial('hello');

      final saved = await runner.stopReadAloud();
      expect(saved, isNotNull);
      expect(saved!.engine, 'app', reason: '端侧结果必须记为 app，不能冒充 server');
      expect(saved.testMode, BenchMode.readAloudDevice);
      expect(saved.clientKey,
          'b_read_d|read_aloud_device_separate|zh_01|app|asr|r1');
      expect(saved.bytes, 0);
      expect(saved.model, 'Apple Speech (en-US)');
      expect(api.submitted.single['bytes'], 0);
      expect(api.submitted.single['test_mode'], BenchMode.readAloudDevice);
    });

    test('端侧空识别：零提交、零失败重试、有提示，且同一 runner 可立即继续下一条', () async {
      final api = FakeBenchApi();
      final device = FakeVoiceEngine(
        kind: VoiceEngineKind.device,
        supportsPcmInput: false,
        asrAvailable: true,
        finalText: '', // 模拟荣耀30 error_busy/空 final 后的空文本
      );
      final m = buildFakeManager(settings, device: device);
      final session = VoiceSession(m);
      final runner = runnerWith(api, manager: m, session: session, batch: 'b_read_empty');
      final item = makeItems(1).single;

      expect(
          await runner.startReadAloud(item: item, engine: VoiceEngineKind.device),
          isTrue);
      final first = await runner.stopReadAloud();
      expect(first, isNull, reason: '空结果不产生记录');
      expect(api.submitCalls, 0, reason: '空文本不得 POST /api/bench/submit（避免 400 invalid text）');
      expect(api.submitted, isEmpty);
      expect(runner.failures, isEmpty);
      expect(runner.hasRetryableFailures, isFalse, reason: '空文本不得登记可重试 action');
      expect(runner.readNotice, isNotNull);
      expect(runner.readNotice, contains('空'));
      expect(runner.readBusy, isFalse, reason: '失败后按钮状态必须恢复，可继续下一条');

      // 不重建 runner/session：同一会话继续“下一条”并成功落库。
      device.finalText = '下一条正常识别';
      final nextItem = makeItems(2).last; // zh_02
      expect(
          await runner.startReadAloud(
              item: nextItem, engine: VoiceEngineKind.device),
          isTrue);
      final second = await runner.stopReadAloud();
      expect(second, isNotNull);
      expect(second!.text, '下一条正常识别');
      expect(second.itemId, 'zh_02');
      expect(api.submitCalls, 1);
      expect(runner.readNotice, isNull, reason: '成功后清空提示');
    });

    test('引擎一致性守卫：端侧请求得到 server 结果时拒绝落库（服务器数据不得冒充端侧）', () {
      expect(
        BenchRunner.validateReadAloudEngine(
          requested: VoiceEngineKind.device,
          actual: VoiceEngineKind.device,
        ),
        isNull,
      );
      final blocked = BenchRunner.validateReadAloudEngine(
        requested: VoiceEngineKind.device,
        actual: VoiceEngineKind.server,
      );
      expect(blocked, isNotNull);
      expect(blocked, contains('拒绝'));
      expect(blocked, contains('冒充'));
      // 反向不一致（显式服务器分组却拿到端侧结果）同样拒绝，避免口径混乱。
      expect(
        BenchRunner.validateReadAloudEngine(
          requested: VoiceEngineKind.server,
          actual: VoiceEngineKind.device,
        ),
        isNotNull,
      );
    });
  });

  group('D1 严格同音频（d1_same_audio_*）', () {
    // 刻意混入非 640 整数倍长度，验证尾帧保留与 chunkCount/tailFrameBytes。
    const List<int> pcmSizes = <int>[640, 700, 1280, 100, 642, 1920, 320, 1278];

    test('8×2 全成功：恰好 16 行、独立 d1 批次/mode，同 PCM 的字节与 SHA256 核对一致',
        () async {
      final api = FakeBenchApi();
      final items = buildD1Corpus(api, pcmSizes);
      final local = D1LocalSherpaFake();
      final server = D1EchoServerFake();
      final m = buildFakeManager(settings, sherpa: local, server: server);
      await m.setUploadAudio(true);
      final runner =
          runnerWith(api, manager: m, session: VoiceSession(m), batch: 'b_d1');

      await runner.runSameAudioPairBatch(items);

      final b = runner.batchId;
      expect(b.startsWith('d1_'), isTrue, reason: 'D1 必须使用独立 d1_ 前缀批次，与 c2b_ 隔离');
      expect(runner.running, isFalse);
      expect(runner.totalUnits, 16);
      expect(runner.doneUnits, 16);
      expect(runner.failures, isEmpty);
      expect(api.submitCalls, 16, reason: '8 条 × 本机/服务器 = 恰好 16 行');
      expect(api.audioCalls, 8, reason: '每条 WAV 全程只下载一次，预热与正式共享缓存');
      expect(runner.d1Pairs, hasLength(8));
      expect(runner.d1Pairs.every((D1PairState p) => p.bothDone), isTrue);
      expect(runner.d1WarmupMessage, contains('zh_01'));
      expect(local.probeAsrCount, 1, reason: '正式运行前探测一次本机 Sherpa');

      final localRows = api.submitted
          .where((Map<String, dynamic> j) =>
              j['test_mode'] == BenchMode.d1SameAudioLocalSherpa)
          .toList();
      final serverRows = api.submitted
          .where((Map<String, dynamic> j) =>
              j['test_mode'] == BenchMode.d1SameAudioServerWs)
          .toList();
      expect(localRows, hasLength(8));
      expect(serverRows, hasLength(8));

      for (var i = 0; i < 8; i++) {
        final id = 'zh_0${i + 1}';
        final pcmLen = pcmSizes[i];
        final pcmSha = sha256.convert(Uint8List(pcmLen)).toString();
        final pair = runner.d1Pairs[i];
        expect(pair.itemId, id);
        expect(pair.manifestBytes, buildWav(pcmLen).length);
        expect(pair.pcmBytes, pcmLen);
        expect(pair.pcmSha256, pcmSha);
        expect(pair.frameCount, pcmLen ~/ 2);
        expect(pair.chunkCount, (pcmLen + 639) ~/ 640);
        expect(pair.tailFrameBytes, pcmLen % 640);
        expect(pair.echoBytes, pcmLen);
        expect(pair.echoSha256, pcmSha);
        expect(pair.bytesMatch, isTrue);
        expect(pair.shaMatch, isTrue);

        final lj = localRows[i];
        expect(lj['batch_id'], b);
        expect(lj['item_id'], id);
        expect(lj['engine'], 'app');
        expect(lj['kind'], 'asr');
        expect(lj['bytes'], 0, reason: '本机离线侧无网络上行，bytes=0 是真实口径');
        expect(lj['model'], 'fake-local-sherpa-engine');
        expect(lj['client_key'],
            '$b|${BenchMode.d1SameAudioLocalSherpa}|$id|app|asr');
        expect(lj['notes'], contains('pcm_bytes=$pcmLen'));
        expect(lj['notes'], contains('pcm_sha256=$pcmSha'));
        expect(lj['notes'], contains('uploaded_bytes=0'));
        expect(lj['notes'], contains('640B/20ms'));

        final sj = serverRows[i];
        expect(sj['batch_id'], b);
        expect(sj['item_id'], id);
        expect(sj['engine'], 'server');
        expect(sj['kind'], 'asr');
        expect(sj['bytes'], pcmLen, reason: '服务器行记本会话实际上行 PCM 字节');
        expect(sj['client_key'],
            '$b|${BenchMode.d1SameAudioServerWs}|$id|server|asr');
        expect(sj['notes'], contains('bytes_match=true'));
        expect(sj['notes'], contains('sha256_match=true'));
        expect(sj['notes'], contains('server_echo_sha256=$pcmSha'));
        expect((sj['first_ms'] as num?) != null, isTrue,
            reason: '服务器假件首帧吐 partial，应观测到非空首字计时');

        expect(pair.local.record?.clientKey, lj['client_key']);
        expect(pair.server.record?.clientKey, sj['client_key']);
      }
    });

    test('上传授权关闭：硬中止，不探测/不下载/不造记录，仅给门禁提示', () async {
      final api = FakeBenchApi();
      final items = buildD1Corpus(api, pcmSizes);
      final local = D1LocalSherpaFake();
      final m = buildFakeManager(settings, sherpa: local);
      await m.setUploadAudio(false);
      final runner = runnerWith(api, manager: m, session: VoiceSession(m));

      await runner.runSameAudioPairBatch(items);

      expect(api.submitCalls, 0);
      expect(api.audioCalls, 0);
      expect(local.probeAsrCount, 0);
      expect(runner.d1Pairs, isEmpty);
      expect(runner.d1Notice, contains('上传授权门禁关闭'));
      expect(runner.running, isFalse);
    });

    test('服务器回传 SHA 不一致：该侧拒绝落库并登记失败，本机 8 侧照常成功', () async {
      final api = FakeBenchApi();
      final items = buildD1Corpus(api, pcmSizes);
      final local = D1LocalSherpaFake();
      final server = D1EchoServerFake(badSha: true);
      final m = buildFakeManager(settings, sherpa: local, server: server);
      await m.setUploadAudio(true);
      final runner = runnerWith(api, manager: m, session: VoiceSession(m));

      await runner.runSameAudioPairBatch(items);

      final b = runner.batchId;
      expect(b.startsWith('d1_'), isTrue);
      expect(api.submitCalls, 8, reason: '仅 8 条本机侧落库；8 个服务器侧因摘要核对失败被拒');
      expect(
        api.submitted
            .every((Map<String, dynamic> j) =>
                j['test_mode'] == BenchMode.d1SameAudioLocalSherpa &&
                j['engine'] == 'app'),
        isTrue,
      );
      expect(runner.failures, hasLength(8));
      expect(runner.d1Pairs, hasLength(8));
      for (final p in runner.d1Pairs) {
        expect(p.local.done, isTrue);
        expect(p.server.done, isFalse);
        expect(p.bytesMatch, isTrue, reason: '字节数一致，仅注入的摘要错误');
        expect(p.shaMatch, isFalse);
        expect(p.server.error, isNotNull);
        expect(p.server.error, contains('核对不一致'));
      }
      expect(
          runner.failures.map((BenchFailure f) => f.itemId),
          containsAll(<String>['zh_01', 'zh_08']));
    });

    test('本机空文本：本机侧不提交并标缺，服务器侧 8 条照常，不补造', () async {
      final api = FakeBenchApi();
      final items = buildD1Corpus(api, pcmSizes);
      final local = D1LocalSherpaFake()..finalText = '';
      final m = buildFakeManager(
        settings,
        sherpa: local,
        server: D1EchoServerFake(),
      );
      await m.setUploadAudio(true);
      final runner = runnerWith(api, manager: m, session: VoiceSession(m));

      await runner.runSameAudioPairBatch(items);

      expect(api.submitCalls, 8, reason: '仅 8 个服务器侧落库，空文本本机侧零提交');
      expect(
        api.submitted.every((Map<String, dynamic> j) => j['engine'] == 'server'),
        isTrue,
      );
      expect(runner.failures, hasLength(8));
      for (final p in runner.d1Pairs) {
        expect(p.local.done, isFalse);
        expect(p.local.error, contains('空文本'));
        expect(p.server.done, isTrue);
      }
    });

    test('非法 WAV（无 RIFF）：预热异常不逃逸，16 个单元逐侧标缺且零提交', () async {
      final api = FakeBenchApi();
      final items = <CorpusItem>[];
      for (var i = 0; i < 8; i++) {
        final id = 'zh_0${i + 1}';
        final bogus = Uint8List(1044); // 全 0：长度够但无 RIFF/WAVE
        api.audioById[id] = bogus;
        items.add(CorpusItem(
          itemId: id,
          scene: '会议',
          refText: 'r',
          wavUrl: '/x',
          available: true,
          bytes: bogus.length,
          durationMs: 1,
        ));
      }
      final m = buildFakeManager(
        settings,
        sherpa: D1LocalSherpaFake(),
        server: D1EchoServerFake(),
      );
      await m.setUploadAudio(true);
      final runner = runnerWith(api, manager: m, session: VoiceSession(m));

      await runner.runSameAudioPairBatch(items); // 预热失败被捕获，不得向外抛

      expect(api.submitCalls, 0);
      expect(runner.d1Pairs, hasLength(8));
      expect(
          runner.d1Pairs
              .every((D1PairState p) => !p.local.done && !p.server.done),
          isTrue);
      expect(runner.failures, hasLength(16), reason: '每条语料两侧各登记一个失败单元');
      expect(runner.d1WarmupMessage, contains('预热未完成'));
      expect(runner.running, isFalse);
    });

    test('validateD1Wav：RIFF/采样率/清单字节/最小长度逐项严格拦截', () {
      CorpusItem itemWithBytes(int bytes) => CorpusItem(
            itemId: 'zh_01',
            scene: '',
            refText: '',
            wavUrl: '',
            available: true,
            bytes: bytes,
            durationMs: 0,
          );

      final ok = buildWav(640);
      expect(
        BenchRunner.validateD1Wav(itemWithBytes(ok.length), ok, WavCodec.parse(ok)),
        isNull,
      );

      final badRate = buildWav(640, sampleRate: 8000);
      expect(
        BenchRunner.validateD1Wav(
            itemWithBytes(badRate.length), badRate, WavCodec.parse(badRate)),
        contains('采样率'),
      );

      final mismatch = buildWav(640);
      expect(
        BenchRunner.validateD1Wav(itemWithBytes(mismatch.length + 1), mismatch,
            WavCodec.parse(mismatch)),
        contains('清单 bytes'),
      );

      final tooShort = Uint8List(20);
      expect(
        BenchRunner.validateD1Wav(
            itemWithBytes(20), tooShort, WavCodec.parse(tooShort)),
        contains('44'),
      );

      final noRiff = Uint8List(1044);
      expect(
        BenchRunner.validateD1Wav(
            itemWithBytes(1044), noRiff, WavCodec.parse(noRiff)),
        contains('RIFF/WAVE'),
      );
    });

    test('sherpaPcm16LeToFloat32：小端 s16le 归一化，奇数尾字节忽略', () {
      final bytes = Uint8List.fromList(<int>[
        0x00, 0x00, // 0
        0xFF, 0x7F, // 32767
        0x00, 0x80, // -32768
        0x2A, // 奇数尾字节：必须忽略，不产生样本
      ]);
      final out = sherpaPcm16LeToFloat32(bytes);
      expect(out, hasLength(3));
      expect(out[0], closeTo(0.0, 1e-9));
      expect(out[1], closeTo(32767 / 32768.0, 1e-9));
      expect(out[2], closeTo(-1.0, 1e-9));
    });
  });
}
