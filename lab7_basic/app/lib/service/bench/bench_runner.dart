/// C2-B 对比实验编排器（ChangeNotifier）。
///
/// 职责：
///  - 维护批次号 batchId、测试模式 testMode、客户端幂等键 client_key；
///  - 四种实验流程：非同音频朗读（端侧/服务器分组）、TTS 顺序对比、
///    仅服务端批量 WAV（/api/asr?format=wav）、服务端 WS 20ms 节奏回放；
///  - 运行锁防重复点击、协作式停止、失败登记与重试（已成功项不重复提交）；
///  - 所有结果经 [ApiService.submitBench] 落库，本地仅保存本批次回执用于即时展示。
///
/// 口径红线：
///  - 批量 WAV 无法观测首字，firstMs 刻意为 null，绝不用 totalMs 冒充；
///  - 端侧系统引擎不支持外部 PCM，朗读分组明确标注“非同音频朗读”；
///  - 实际回退/实际引擎以结果 kind 为准，服务器结果禁止记为 app；
///  - 不同 testMode 的计时口径分开，报告分组按 (testMode, engine, kind) 聚合。
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../common/api_exception.dart';
import '../../model/bench_metric.dart';
import '../../model/corpus.dart';
import '../api_service.dart';
import '../voice/engine_manager.dart';
import '../voice/speech_engine.dart';
import '../voice/speech_models.dart';
import '../voice/voice_session.dart';
import 'wav_codec.dart';

/// 用户主动停止当前单元（区别于错误：不计失败、不登记重试）。
class BenchStopped implements Exception {
  const BenchStopped();
  @override
  String toString() => '已停止';
}

/// 一条待重试/展示的失败。
class BenchFailure {
  final String key;
  final String testMode;
  final String itemId;
  final String message;
  final DateTime at;

  const BenchFailure({
    required this.key,
    required this.testMode,
    required this.itemId,
    required this.message,
    required this.at,
  });
}

/// TTS 对比的一个句子单元（同一句依次走端侧、服务器）。
class TtsCase {
  final String itemId;
  final String text;
  final String languageTag;

  const TtsCase({
    required this.itemId,
    required this.text,
    this.languageTag = 'zh-CN',
  });
}

/// D1 单侧（本机 Sherpa 或服务器 WS）状态：成功记录或失败原因，二选一。
class D1SideState {
  BenchRecord? record;
  String? error;
  bool get done => record != null;
}

/// D1 每条语料的双端配对状态与 SHA256/字节核对结果（驱动对比页 8×2 网格）。
class D1PairState {
  final String itemId;
  final String refText;

  int manifestBytes = 0; // 下载到的完整 WAV 字节（含头）
  int pcmBytes = 0; // 去头裸 PCM 字节
  int frameCount = 0; // s16le 样本数
  int chunkCount = 0; // 640B 分帧总数（含尾帧）
  int tailFrameBytes = 0; // 末帧字节（保留尾帧，可能 <640）
  double audioMs = 0;
  String pcmSha256 = '';

  int? echoBytes; // 服务器 final 回传的接收字节
  String? echoSha256; // 服务器 final 回传的接收 SHA256
  bool? bytesMatch;
  bool? shaMatch;

  final D1SideState local = D1SideState();
  final D1SideState server = D1SideState();

  D1PairState({required this.itemId, required this.refText});

  bool get bothDone => local.done && server.done;
}

/// 一条语料去头、校验、摘要后的共享音频（本机/服务器两侧必须复用同一实例）。
class _D1Audio {
  final int wavLength;
  final WavInfo info;
  final Uint8List pcm;
  final String sha256;
  final int chunkCount;
  final int tailFrameBytes;
  const _D1Audio({
    required this.wavLength,
    required this.info,
    required this.pcm,
    required this.sha256,
    required this.chunkCount,
    required this.tailFrameBytes,
  });
}

/// 一次定速 PCM 回放的统一测量结果（两侧同口径）。
class _PaceOutcome {
  final String text;
  final int? firstMs;
  final double totalMs;
  final AsrTranscript transcript;
  const _PaceOutcome({
    required this.text,
    required this.firstMs,
    required this.totalMs,
    required this.transcript,
  });
}

class BenchRunner extends ChangeNotifier {
  final ApiService api;
  final EngineManager engines;
  final VoiceSession session;

  /// 上报的 platform（Android 为 android、桌面为 macos）与 device 展示串。
  /// [device] 仅为构造时初值；落库时统一取 [effectiveDevice]，以便原生机型
  /// 识别异步完成或用户在设置页更正后，后续记录立即使用最新标识。
  final String platform;
  String device;

  /// 可选的实时设备标识提供者（返回设置页确认/更正后的最终串）。
  final String Function()? deviceLabelBuilder;

  String get effectiveDevice => deviceLabelBuilder?.call() ?? device;

  String batchId;

  // ---------- 运行状态 ----------
  bool running = false;
  bool stopRequested = false;
  String currentLabel = '';
  String? lastError;

  /// 本次 run/retry 调用的单元总数与已完成数（驱动进度条）。
  int totalUnits = 0;
  int doneUnits = 0;

  /// 本批次已成功落库的记录（含服务端返回的 id/cer/rtf），按落库顺序。
  final List<BenchRecord> records = <BenchRecord>[];

  /// 当前未解决的失败（重试成功后移除）。
  final List<BenchFailure> failures = <BenchFailure>[];

  // ---------- 语料选择 ----------
  final Set<String> selectedIds = <String>{};

  /// 预热状态（正式批量前预热 1 条，不计入统计）。
  bool warmupDone = false;
  String? warmupMessage;

  // ---------- D1 严格同音频（固定 8 条 × 本机/服务器 2 侧 = 16 行） ----------
  /// NEXT_D1.md 指定的固定语料，不依赖页面勾选状态。
  static const List<String> d1ItemIds = <String>[
    'zh_01', 'zh_02', 'zh_03', 'zh_04',
    'zh_05', 'zh_06', 'zh_07', 'zh_08',
  ];

  /// 8 条配对的实时状态（顺序固定 zh_01–zh_08），供对比页渲染网格。
  final List<D1PairState> d1Pairs = <D1PairState>[];

  /// D1 批次级非阻断提示（门禁关闭 / Sherpa 不可用 / 完成度 / 停止）。
  String? d1Notice;

  /// D1 双侧预热说明（预热识别不提交、不计入 16 行）。
  String? d1WarmupMessage;

  /// 本机 Sherpa 探测/模型释放详情（UI 展示，便于现场判断首次释放耗时）。
  String d1LocalProbeDetail = '';

  /// D1 专用的“去头+校验+摘要”音频缓存，保证同一条两侧复用同一 PCM 实例。
  final Map<String, _D1Audio> _d1AudioCache = <String, _D1Audio>{};

  final Set<String> _submittedKeys = <String>{};
  final Map<String, Future<void> Function()> _retryActions =
      <String, Future<void> Function()>{};
  final Map<String, Uint8List> _wavCache = <String, Uint8List>{};

  // 朗读对比的当前上下文（交互式，不走批量 run 锁）。
  CorpusItem? _readItem;
  VoiceEngineKind? _readEngine;
  int _readAttempt = 0;
  BenchRecord? lastReadRecord;

  /// 最近一次朗读操作的非阻断提示（空结果 / 引擎不一致 / 启动失败 / 未完成）。
  /// 与 [lastError] 区分：朗读页直接监听并以横幅/SnackBar 展示；
  /// 开始新朗读或新建批次时清空。
  String? readNotice;

  BenchRunner({
    required this.api,
    required this.engines,
    required this.session,
    String? batchId,
    String? platform,
    String? device,
    this.deviceLabelBuilder,
  })  : batchId = batchId ?? generateBatchId(),
        platform = platform ?? _defaultPlatform(),
        device = device ?? _defaultDevice();

  static String generateBatchId() =>
      'c2b_${DateTime.now().millisecondsSinceEpoch}';

  static String _defaultPlatform() {
    try {
      return Platform.operatingSystem;
    } catch (_) {
      return 'unknown';
    }
  }

  /// 无原生通道/未注入提供者时的保守默认：操作系统 + 系统版本。
  /// C3-A 起不再以主机名充当 device（主机名可能携带用户/组织标识）；
  /// Android 真机的机型与 HarmonyOS/API 版本由 DeviceProfile 通道提供。
  static String _defaultDevice() {
    try {
      final ver = Platform.operatingSystemVersion.trim();
      return ver.isEmpty
          ? '${Platform.operatingSystem} · voice_lab C3-A'
          : '${Platform.operatingSystem} · $ver';
    } catch (_) {
      return 'voice_lab C3-A';
    }
  }

  // ---------- 选择 ----------
  bool isSelected(String itemId) => selectedIds.contains(itemId);
  int get selectedCount => selectedIds.length;

  void toggleSelection(String itemId) {
    if (!selectedIds.remove(itemId)) selectedIds.add(itemId);
    notifyListeners();
  }

  void selectAll(Iterable<String> ids) {
    selectedIds
      ..clear()
      ..addAll(ids);
    notifyListeners();
  }

  void clearSelection() {
    selectedIds.clear();
    notifyListeners();
  }

  // ---------- 批次 ----------
  void startNewBatch({String? newBatchId}) {
    if (running) return;
    batchId = newBatchId ?? generateBatchId();
    records.clear();
    failures.clear();
    _submittedKeys.clear();
    _retryActions.clear();
    lastReadRecord = null;
    lastError = null;
    readNotice = null;
    warmupDone = false;
    warmupMessage = null;
    d1Pairs.clear();
    d1Notice = null;
    d1WarmupMessage = null;
    d1LocalProbeDetail = '';
    _d1AudioCache.clear();
    totalUnits = 0;
    doneUnits = 0;
    currentLabel = '';
    notifyListeners();
  }

  double get progress =>
      totalUnits <= 0 ? 0 : (doneUnits / totalUnits).clamp(0.0, 1.0);

  bool get readBusy => session.isBusy;

  /// 协作式停止：阻止后续单元，并中断当前 TTS 播放；WS/批量单元在帧间隙检查。
  void requestStop() {
    if (!running && !session.isBusy) return;
    stopRequested = true;
    try {
      engines.stopSpeaking();
    } catch (_) {}
    currentLabel = '正在停止…';
    notifyListeners();
  }

  // ---------- 批量 WAV（模式三：仅服务端跑语料） ----------
  Future<void> runWavBatch(List<CorpusItem> corpus) async {
    if (running) return;
    final items = corpus
        .where((c) => c.available && selectedIds.contains(c.itemId))
        .toList();
    if (items.isEmpty) {
      lastError = '请先勾选至少一条可用语料';
      notifyListeners();
      return;
    }
    _beginRun(total: items.length, label: '批量 WAV 识别');
    try {
      await _warmupOne(corpus);
      for (final item in items) {
        if (stopRequested) break;
        final key = _unitKey(BenchMode.serverWavBatch, item.itemId, 'server', 'asr');
        await _runUnit(
          key: key,
          label: '批量WAV · ${item.itemId}',
          action: () => _wavAsrUnit(item, BenchMode.serverWavBatch),
        );
      }
    } finally {
      _endRun();
    }
  }

  /// WS 20ms 实时节奏回放（保留的第二种服务端语料测试能力，单独 testMode）。
  Future<void> runWsPaceBatch(List<CorpusItem> corpus) async {
    if (running) return;
    final items = corpus
        .where((c) => c.available && selectedIds.contains(c.itemId))
        .toList();
    if (items.isEmpty) {
      lastError = '请先勾选至少一条可用语料';
      notifyListeners();
      return;
    }
    _beginRun(total: items.length, label: 'WS 节奏回放');
    try {
      for (final item in items) {
        if (stopRequested) break;
        final key = _unitKey(BenchMode.serverWsPace, item.itemId, 'server', 'asr');
        await _runUnit(
          key: key,
          label: 'WS节奏 · ${item.itemId}',
          action: () => _wsPaceUnit(item),
        );
      }
    } finally {
      _endRun();
    }
  }

  Future<void> _warmupOne(List<CorpusItem> corpus) async {
    try {
      final warm = corpus.firstWhere((c) => c.available);
      final wav = await _loadWav(warm);
      await api.postWavAsr(wav); // 预热结果直接丢弃：不提交、不计入统计。
      warmupDone = true;
      warmupMessage = '已用 ${warm.itemId} 预热 1 条（不计入统计）';
    } catch (e) {
      warmupDone = false;
      warmupMessage = '预热失败，继续正式测试：${_errMsg(e)}';
    }
    notifyListeners();
  }

  Future<Uint8List> _loadWav(CorpusItem item) async {
    final cached = _wavCache[item.itemId];
    if (cached != null) return cached;
    final bytes = await api.corpusAudio(item.itemId);
    _wavCache[item.itemId] = bytes;
    return bytes;
  }

  Future<void> _wavAsrUnit(CorpusItem item, String mode) async {
    final wav = await _loadWav(item);
    final watch = Stopwatch()..start();
    final resp = await api.postWavAsr(wav);
    watch.stop();

    final text = (resp['text'] ?? '').toString();
    final serverMs = (resp['ms'] as num?)?.toDouble();
    final serverPcmBytes = (resp['bytes'] as num?)?.toInt();
    final serverAudioMs = (resp['audio_ms'] as num?)?.toDouble();
    final audioMs = serverAudioMs ?? item.durationMs.toDouble();

    final draft = BenchRecord(
      batchId: batchId,
      testMode: mode,
      clientKey: _unitKey(mode, item.itemId, 'server', 'asr'),
      itemId: item.itemId,
      platform: platform,
      device: effectiveDevice,
      engine: 'server',
      kind: 'asr',
      model: 'server:/api/asr?format=wav',
      refText: item.refText,
      text: text,
      // 批量整文件接口不产生流式首字事件：保持 null，禁止用 totalMs 冒充。
      firstMs: null,
      totalMs: watch.elapsedMicroseconds / 1000.0,
      audioMs: audioMs,
      bytes: wav.length, // 实际上传的 WAV 请求体字节（含 44B 头）
      notes: '口径=整文件 WAV 批量识别，无首字/流式事件，first_ms 刻意留空；'
          'request_wav_bytes=${wav.length}; wav_header=44; '
          'server_pcm_bytes=${serverPcmBytes ?? wav.length - 44}; '
          'server_recognize_ms=${serverMs?.toStringAsFixed(1) ?? "-"}; '
          'server_rtf=${resp['rtf'] ?? "-"}; 正式统计前已预热 1 条且未计入',
    );
    await _submit(draft);
  }

  Future<void> _wsPaceUnit(CorpusItem item) async {
    final wav = await _loadWav(item);
    final info = WavCodec.parse(wav);
    final pcm = info.pcm;
    final engine = engines.server;

    final watch = Stopwatch();
    int? firstMs;
    Object? wsError;
    void markFirst() {
      firstMs ??= watch.elapsedMilliseconds;
    }

    // startAsr 在真实引擎上等待 WS 连接建立；不额外等待 ready 文本帧，
    // 与 VoiceSession 的既有编排保持一致（假件测试也无需驱动 ready）。
    await engine.startAsr(
      localeId: 'zh_CN',
      callbacks: AsrCallbacks(
        onPartial: (_) => markFirst(),
        onSegment: (_) => markFirst(),
        onFinal: (_) => markFirst(),
        onError: (String m, {bool permissionDenied = false}) {
          wsError = StateError(m);
        },
      ),
    );

    watch.start();
    try {
      for (var off = 0; off < pcm.length; off += WavCodec.paceFrameBytes) {
        if (stopRequested) {
          await engine.cancelAsr();
          throw const BenchStopped();
        }
        final end = (off + WavCodec.paceFrameBytes).clamp(0, pcm.length);
        engine.feedPcm(Uint8List.sublistView(pcm, off, end));
        await Future<void>.delayed(WavCodec.paceInterval);
      }
      final transcript = await engine.stopAsr();
      watch.stop();
      final err = wsError;
      if (err != null) throw err;

      final mode = BenchMode.serverWsPace;
      final draft = BenchRecord(
        batchId: batchId,
        testMode: mode,
        clientKey: _unitKey(mode, item.itemId, 'server', 'asr'),
        itemId: item.itemId,
        platform: platform,
        device: effectiveDevice,
        engine: 'server',
        kind: 'asr',
        model: transcript.engineDetail,
        refText: item.refText,
        text: transcript.text,
        firstMs: firstMs?.toDouble(),
        totalMs: watch.elapsedMilliseconds.toDouble(),
        audioMs: info.durationMs,
        bytes: engine.uploadedBytes,
        notes: '口径=WS 20ms/640B 实时节奏回放（WAV 去头 PCM）；'
            'first_ms=开始推流到客户端首条非空结果；total_ms=开始推流到 final；'
            'server_final_ms=${transcript.serverElapsedMs ?? "-"}; '
            'pcm_bytes=${pcm.length}; uploaded_bytes=${engine.uploadedBytes}；'
            '与批量 WAV 总耗时口径不同，禁止混合均值',
      );
      await _submit(draft);
    } catch (e) {
      // 异常路径确保 WS 收敛（stopAsr/cancel 幂等安全）。
      if (e is BenchStopped) rethrow;
      try {
        await engine.cancelAsr();
      } catch (_) {}
      rethrow;
    }
  }

  // ================= D1：严格同音频 8 条 × 本机/服务器 =================

  /// D1 总入口：固定 zh_01–zh_08，每条同一去头 PCM、同一 640B/20ms 节奏，
  /// 顺序回放本机 Sherpa（app/bytes=0）与服务器 Sherpa WS（server/真实字节）。
  /// 恰好产生 16 行；单侧失败标缺（登记失败），不补造、不静默改用另一侧。
  Future<void> runSameAudioPairBatch(List<CorpusItem> corpus) async {
    if (running) return;
    final byId = <String, CorpusItem>{for (final c in corpus) c.itemId: c};
    final missing = <String>[
      for (final id in d1ItemIds)
        if (byId[id] == null || !byId[id]!.available) id,
    ];
    if (missing.isNotEmpty) {
      d1Notice = 'D1 需要固定 8 条可用语料（zh_01–zh_08），当前缺失/不可用：${missing.join('、')}。';
      lastError = d1Notice;
      notifyListeners();
      return;
    }
    // 上传授权门禁：服务器侧必须上行同一 PCM；关闭时硬中止，不绕过、不降级为仅本地。
    if (!engines.serverUploadAllowed) {
      d1Notice = '上传授权门禁关闭：D1 服务器侧必须把同一 PCM 上行到实验服务器。'
          '请先在本页打开“允许上传音频到服务器识别”，本次未运行、未产生任何记录。';
      lastError = d1Notice;
      notifyListeners();
      return;
    }
    // D1 使用独立 d1_ 前缀批次，与 C3 真人批次 c2b_ 严格隔离（同批次重跑保持幂等）。
    if (!batchId.startsWith('d1_')) {
      startNewBatch(newBatchId: 'd1_${DateTime.now().millisecondsSinceEpoch}');
    }
    d1Notice = null;
    d1Pairs
      ..clear()
      ..addAll(d1ItemIds.map((id) =>
          D1PairState(itemId: id, refText: byId[id]!.refText)));

    _beginRun(total: d1ItemIds.length * 2, label: 'D1 严格同音频 8×2');
    try {
      // 预热 1：本机 Sherpa 模型释放到应用私有目录 + 识别器构造 + 零样本解码。
      currentLabel = 'D1 预热本机 Sherpa（首次释放模型，可能需要数十秒）…';
      notifyListeners();
      final sherpaOk = await engines.sherpa.probeAsr();
      d1LocalProbeDetail = engines.sherpa.asrProbeDetail;
      if (!sherpaOk) {
        d1Notice = '本机 Sherpa 不可用，已中止 D1（不会静默改用服务器结果冒充本机）：'
            '${engines.sherpa.asrProbeDetail}';
        lastError = d1Notice;
        notifyListeners();
        return;
      }
      // 预热 2：用 zh_01 对双侧各做一次完整定速回放，结果丢弃不提交（连接/线程池/状态机预热）。
      try {
        await _d1WarmupReplay(byId[d1ItemIds.first]!);
      } on BenchStopped {
        return;
      } catch (e) {
        // 预热本身不计单元；若 zh_01 音频严格校验或回放异常，不能让整个批次 Future 逃逸：
        // 留下预热提示后进入正式循环，由 zh_01 两侧正式单元各自“失败标缺”并登记重试。
        d1WarmupMessage = '双侧预热未完成，正式运行将逐侧标缺：${_errMsg(e)}';
        notifyListeners();
      }
      if (stopRequested) return;

      for (final id in d1ItemIds) {
        if (stopRequested) break;
        final item = byId[id]!;
        final state = d1Pairs.firstWhere((p) => p.itemId == id);
        await _runUnit(
          key: _d1Key(id, 'app'),
          label: 'D1 本机 Sherpa · $id',
          action: () async {
            try {
              await _d1LocalUnit(item, state);
            } catch (e) {
              if (e is! BenchStopped) state.local.error = _errMsg(e);
              rethrow;
            }
          },
        );
        if (stopRequested) break;
        await _runUnit(
          key: _d1Key(id, 'server'),
          label: 'D1 服务器 WS · $id',
          action: () async {
            try {
              await _d1ServerUnit(item, state);
            } catch (e) {
              if (e is! BenchStopped) state.server.error = _errMsg(e);
              rethrow;
            }
          },
        );
      }
      final donePairs = d1Pairs.where((p) => p.bothDone).length;
      d1Notice = stopRequested
          ? '已停止：完成 $donePairs/8 对；已提交行按 client_key 幂等保留，可再次点击补齐。'
          : 'D1 运行结束：$donePairs/8 对双侧成功落库（预期 16 行）；'
              '失败侧已标缺并登记，可在下方重试，不补造数据。';
      notifyListeners();
    } finally {
      _endRun();
    }
  }

  String _d1Key(String itemId, String engineWire) =>
      _unitKey(_d1ModeFor(engineWire), itemId, engineWire, 'asr');

  static String _d1ModeFor(String engineWire) => engineWire == 'app'
      ? BenchMode.d1SameAudioLocalSherpa
      : BenchMode.d1SameAudioServerWs;

  /// 严格校验 + 去头 + SHA256；同一 item 在本批次内只处理一次并缓存共享。
  Future<_D1Audio> _prepareD1Audio(CorpusItem item) async {
    final cached = _d1AudioCache[item.itemId];
    if (cached != null) return cached;
    final wav = await _loadWav(item); // 复用 _wavCache：每条 WAV 全程只下载一次
    final info = WavCodec.parse(wav);
    final problem = validateD1Wav(item, wav, info);
    if (problem != null) {
      throw StateError('${item.itemId} 严格同音频校验失败：$problem');
    }
    final pcm = info.pcm;
    final chunkCount = (pcm.length + WavCodec.paceFrameBytes - 1) ~/
        WavCodec.paceFrameBytes;
    final audio = _D1Audio(
      wavLength: wav.length,
      info: info,
      pcm: pcm,
      sha256: sha256.convert(pcm).toString(),
      chunkCount: chunkCount,
      tailFrameBytes: pcm.length % WavCodec.paceFrameBytes,
    );
    _d1AudioCache[item.itemId] = audio;
    return audio;
  }

  /// D1 红线校验：必须是 RIFF/WAVE、16kHz、单声道、PCM16、非空偶数长度，
  /// 且下载字节数与 /api/bench/corpus 清单 bytes（整 WAV 大小）一致。
  static String? validateD1Wav(CorpusItem item, Uint8List wav, WavInfo info) {
    bool magic(int off, String s) {
      if (off + s.length > wav.length) return false;
      for (var i = 0; i < s.length; i++) {
        if (wav[off + i] != s.codeUnitAt(i)) return false;
      }
      return true;
    }

    if (wav.length < 44) return 'WAV 长度 ${wav.length}B < 44B 最小头';
    if (!magic(0, 'RIFF') || !magic(8, 'WAVE')) {
      return '缺少 RIFF/WAVE 标识，不是合法 WAV（禁止回退伪造 PCM）';
    }
    if (info.sampleRate != 16000) return '采样率 ${info.sampleRate}≠16000';
    if (info.channels != 1) return '声道数 ${info.channels}≠1（要求单声道）';
    if (info.bitsPerSample != 16) return '位深 ${info.bitsPerSample}≠16（要求 PCM16）';
    if (info.pcm.isEmpty) return 'data chunk 裸 PCM 为空';
    if (info.pcm.length % 2 != 0) return 'PCM ${info.pcm.length}B 为奇数，不符合 s16le';
    if (item.bytes > 0 && wav.length != item.bytes) {
      return '下载 WAV ${wav.length}B 与语料清单 bytes=${item.bytes} 不一致';
    }
    return null;
  }

  /// 与 [_wsPaceUnit] 同口径的定速回放，但首字只认真实非空文本回调。
  /// total_ms 含全部 20ms pacing 等待（约等于音频时长），不是纯推理速度。
  Future<_PaceOutcome> _paceSameAudio(
      SpeechEngine engine, Uint8List pcm) async {
    final watch = Stopwatch();
    int? firstMs;
    Object? asrError;
    void markFirst(String text) {
      if (text.trim().isNotEmpty) firstMs ??= watch.elapsedMilliseconds;
    }

    await engine.startAsr(
      localeId: 'zh_CN',
      callbacks: AsrCallbacks(
        onPartial: markFirst,
        onSegment: markFirst,
        onFinal: markFirst,
        onError: (String m, {bool permissionDenied = false}) {
          asrError = StateError(m);
        },
      ),
    );

    watch.start();
    try {
      for (var off = 0; off < pcm.length; off += WavCodec.paceFrameBytes) {
        if (stopRequested) {
          await engine.cancelAsr();
          throw const BenchStopped();
        }
        final end = (off + WavCodec.paceFrameBytes).clamp(0, pcm.length);
        engine.feedPcm(Uint8List.sublistView(pcm, off, end));
        await Future<void>.delayed(WavCodec.paceInterval);
      }
      final transcript = await engine.stopAsr();
      watch.stop();
      final err = asrError;
      if (err != null) throw err;
      return _PaceOutcome(
        text: transcript.text.trim(),
        firstMs: firstMs,
        totalMs: watch.elapsedMilliseconds.toDouble(),
        transcript: transcript,
      );
    } catch (e) {
      if (e is BenchStopped) rethrow;
      try {
        await engine.cancelAsr();
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> _d1WarmupReplay(CorpusItem item) async {
    final audio = await _prepareD1Audio(item);
    currentLabel = 'D1 预热本机回放（不计）· ${item.itemId}';
    notifyListeners();
    await _paceSameAudio(engines.sherpa, audio.pcm);
    if (stopRequested) throw const BenchStopped();
    currentLabel = 'D1 预热服务器回放（不计）· ${item.itemId}';
    notifyListeners();
    await _paceSameAudio(engines.server, audio.pcm);
    d1WarmupMessage = '已用 ${item.itemId} 对本机 Sherpa 与服务器 WS 各完整预热 1 次'
        '（模型加载/WS 连接/解码线程池），预热结果不提交、不计入 16 行。';
    notifyListeners();
  }

  /// 链路与口径附注：如实记录回环/adb reverse 部署、回放节奏与“非纯推理耗时”。
  String _d1LinkNote(_D1Audio audio) {
    String link;
    try {
      final host = Uri.tryParse(api.client.baseUrl)?.host ?? '';
      final loopback = host == '127.0.0.1' || host == 'localhost' || host == '::1';
      if (loopback) {
        link = 'server_base_url=${api.client.baseUrl}; ws_path=/ws/asr; '
            'link=loopback（D1 真机经 adb reverse over USB：tcp:8777→主机 8777，音频不走 WiFi/移动网络）';
      } else if (Platform.isIOS) {
        link = 'server_base_url=${api.client.baseUrl}; ws_path=/ws/asr; '
            'link=non-loopback（iOS 真机经同一局域网 Wi-Fi 直连该 host，未经 USB/adb reverse；'
            '同网段可达性已由 Safari 健康检查与 App 连接状态实测，开放网络风险评估见 C3-B 证据文档）';
      } else {
        link = 'server_base_url=${api.client.baseUrl}; ws_path=/ws/asr; '
            'link=non-loopback（实际链路需在证据文档另行说明）';
      }
    } catch (_) {
      link = 'server_base_url=unavailable';
    }
    return '$link; device_at_run=$effectiveDevice; platform=$platform; '
        'pace=640B/20ms 定速回放并保留尾帧（尾帧=${audio.tailFrameBytes}B，'
        '共 ${audio.chunkCount} 帧）；total_ms=首帧推流到 final 的墙钟，'
        '包含全部 20ms pacing 等待（约等于音频时长）与处理耗时，禁止解释为纯推理速度';
  }

  void _fillPairAudioMeta(D1PairState state, _D1Audio audio) {
    state
      ..manifestBytes = audio.wavLength
      ..pcmBytes = audio.pcm.length
      ..frameCount = audio.pcm.length ~/ 2
      ..chunkCount = audio.chunkCount
      ..tailFrameBytes = audio.tailFrameBytes
      ..audioMs = audio.info.durationMs
      ..pcmSha256 = audio.sha256;
  }

  Future<void> _d1LocalUnit(CorpusItem item, D1PairState state) async {
    final audio = await _prepareD1Audio(item);
    _fillPairAudioMeta(state, audio);
    final mode = BenchMode.d1SameAudioLocalSherpa;

    // 结构隔离：D1 本机侧固定走 engines.sherpa（独立 SherpaSpeechEngine），
    // 绝不引用 engines.device（系统语音）或 engines.server，杜绝静默回退。
    final outcome = await _paceSameAudio(engines.sherpa, audio.pcm);
    if (outcome.text.isEmpty) {
      final msg = '本机 Sherpa 对 ${item.itemId} 返回空文本：按“失败标缺、不补造”'
          '不提交空指标（可检查模型/音频后重试本侧）。';
      state.local.error = msg;
      notifyListeners();
      throw StateError(msg);
    }

    final draft = BenchRecord(
      batchId: batchId,
      testMode: mode,
      clientKey: _unitKey(mode, item.itemId, 'app', 'asr'),
      itemId: item.itemId,
      platform: platform,
      device: effectiveDevice,
      engine: 'app',
      kind: 'asr',
      model: outcome.transcript.engineDetail,
      refText: item.refText,
      text: outcome.text,
      firstMs: outcome.firstMs?.toDouble(),
      totalMs: outcome.totalMs,
      audioMs: audio.info.durationMs,
      bytes: 0, // 本机离线推理，无网络上行；0 是真实流量口径而非缺失占位
      notes: 'D1 严格同音频·本机 Sherpa 离线侧；与同 item 服务器行共用同一 PCM 实例、'
          '同一 640B/20ms 节奏。engine_id=${engines.sherpa.id}; '
          'engine_detail=${outcome.transcript.engineDetail}; '
          'pcm_bytes=${audio.pcm.length}; pcm_sha256=${audio.sha256}; '
          'wav_bytes=${audio.wavLength}; frames=${audio.pcm.length ~/ 2}; '
          'chunks=${audio.chunkCount}; tail_frame_bytes=${audio.tailFrameBytes}; '
          'uploaded_bytes=0（端侧离线，无上行）；${_d1LinkNote(audio)}',
    );
    final saved = await _submit(draft);
    state.local.record = saved;
    notifyListeners();
  }

  Future<void> _d1ServerUnit(CorpusItem item, D1PairState state) async {
    final audio = await _prepareD1Audio(item);
    _fillPairAudioMeta(state, audio);
    final mode = BenchMode.d1SameAudioServerWs;

    // 服务器侧固定走 engines.server（ServerSpeechEngine → /ws/asr）。
    final outcome = await _paceSameAudio(engines.server, audio.pcm);
    if (outcome.text.isEmpty) {
      final msg = '服务器 Sherpa 对 ${item.itemId} 返回空文本：按“失败标缺、不补造”'
          '不提交空指标。';
      state.server.error = msg;
      notifyListeners();
      throw StateError(msg);
    }

    final t = outcome.transcript;
    final echoBytes = t.serverBytes;
    final echoSha = t.serverSha256;
    final bytesMatch =
        echoBytes == null ? null : echoBytes == audio.pcm.length;
    final shaMatch = (echoSha == null || echoSha.isEmpty)
        ? null
        : echoSha == audio.sha256;
    state
      ..echoBytes = echoBytes
      ..echoSha256 = echoSha
      ..bytesMatch = bytesMatch
      ..shaMatch = shaMatch;

    final uploaded = engines.server.uploadedBytes;
    final verify = 'source_pcm_bytes=${audio.pcm.length}; '
        'client_uploaded_bytes=$uploaded; '
        'server_echo_bytes=${echoBytes ?? "-"}; '
        'bytes_match=${bytesMatch == null ? "unavailable" : bytesMatch.toString()}; '
        'source_sha256=${audio.sha256}; '
        'server_echo_sha256=${echoSha ?? "-"}; '
        'sha256_match=${shaMatch == null ? "unavailable" : shaMatch.toString()}';

    // 硬核对：服务端回传了字节/摘要但与发送端不一致，说明分帧/传输/拼帧失真，
    // 该侧判为完整性失败，拒绝落库（失败标缺），避免污染严格同音频对比。
    if (bytesMatch == false || shaMatch == false) {
      final msg = '${item.itemId} 服务器接收 PCM 核对不一致（$verify）：'
          '拒绝落库，请检查分帧、设备到服务器链路（USB reverse 或局域网 Wi-Fi）与代理后重跑该侧。';
      state.server.error = msg;
      notifyListeners();
      throw StateError(msg);
    }

    final draft = BenchRecord(
      batchId: batchId,
      testMode: mode,
      clientKey: _unitKey(mode, item.itemId, 'server', 'asr'),
      itemId: item.itemId,
      platform: platform,
      device: effectiveDevice,
      engine: 'server',
      kind: 'asr',
      model: t.engineDetail,
      refText: item.refText,
      text: outcome.text,
      firstMs: outcome.firstMs?.toDouble(),
      totalMs: outcome.totalMs,
      audioMs: audio.info.durationMs,
      bytes: uploaded > 0 ? uploaded : (echoBytes ?? audio.pcm.length),
      notes: 'D1 严格同音频·服务器 Sherpa WS 侧；与同 item 本机行共用同一 PCM 实例、'
          '同一 640B/20ms 节奏。$verify; server_final_ms=${t.serverElapsedMs ?? "-"}; '
          'server_engine_detail=${t.engineDetail}; '
          '${shaMatch == null ? "警告：服务端未回传 sha256/bytes，本次端到端摘要核对 unavailable；" : "端到端字节与 SHA256 核对一致；"}'
          '${_d1LinkNote(audio)}',
    );
    final saved = await _submit(draft);
    state.server.record = saved;
    notifyListeners();
  }

  // ---------- TTS 双端对比（模式二） ----------
  Future<void> runTtsComparison(List<TtsCase> cases) async {
    if (running) return;
    if (cases.isEmpty) {
      lastError = '没有可运行的 TTS 句子';
      notifyListeners();
      return;
    }
    _beginRun(total: cases.length * 2, label: 'TTS 双端对比');
    try {
      for (final c in cases) {
        if (stopRequested) break;
        await _runUnit(
          key: _ttsKey(c, 'app'),
          label: 'TTS端侧 · ${c.itemId}',
          action: () => _ttsUnit(c, VoiceEngineKind.device),
        );
        if (stopRequested) break;
        await _runUnit(
          key: _ttsKey(c, 'server'),
          label: 'TTS服务器 · ${c.itemId}',
          action: () => _ttsUnit(c, VoiceEngineKind.server),
        );
      }
    } finally {
      _endRun();
    }
  }

  String _ttsKey(TtsCase c, String engineWire) =>
      // 第三段必须与落库 itemId（'tts_${c.itemId}'）一致，遵守
      // batch|mode|itemId|engine|kind 约定，保证同批同项幂等与失败定位正确。
      '$batchId|${BenchMode.ttsCompare}|tts_${c.itemId}|$engineWire|tts';

  Future<void> _ttsUnit(TtsCase c, VoiceEngineKind requested) async {
    final isDevice = requested == VoiceEngineKind.device;
    final engine = isDevice ? engines.device : engines.server;
    // 严格顺序：await 到播放结束才返回，端侧/服务器绝不重叠播放。
    final r = await engine.speak(c.text, languageTag: c.languageTag, rate: 1.0);
    if (stopRequested || r.stopped) throw const BenchStopped();

    final engineWire = r.kind == VoiceEngineKind.server ? 'server' : 'app';
    final firstMs = isDevice ? r.startEventMs?.toDouble() : r.firstChunkMs;
    // total_ms 口径：
    //  - 端侧：speak 调用 → 系统 TTS 播放完成（clientPlayMs）；
    //  - 服务器：服务端合成总耗时 X-TTS-Ms（synthMs），与 firstChunkMs 同为服务端口径；
    //    客户端 HTTP 往返与播放完成耗时保留在 notes，不与合成口径混为一列。
    final totalMs = isDevice
        ? r.clientPlayMs.toDouble()
        : (r.synthMs ?? r.requestMs ?? r.clientPlayMs.toDouble());

    final draft = BenchRecord(
      batchId: batchId,
      testMode: BenchMode.ttsCompare,
      clientKey: _ttsKey(c, engineWire),
      itemId: 'tts_${c.itemId}',
      platform: platform,
      device: effectiveDevice,
      engine: engineWire,
      kind: 'tts',
      model: r.engineDetail,
      refText: c.text,
      text: c.text,
      firstMs: firstMs,
      totalMs: totalMs,
      audioMs: r.audioMs,
      bytes: isDevice ? 0 : (r.pcm?.length ?? 0),
      notes: isDevice
          ? '口径=系统TTS start 事件延迟（非音频首包）；start_event_ms=${r.startEventMs ?? "-"}；'
              'play_completion_ms=${r.clientPlayMs}；voice=${r.voice}；'
              '端侧合成不经实验服务器，bytes=0 为真实流量口径，不代表系统语音完全离线；'
              '同句顺序播放，无重叠'
          : '口径=first_ms/total_ms 为服务端合成 X-TTS-First-Chunk/X-TTS-Ms；'
              'server_first_chunk_ms=${r.firstChunkMs?.toStringAsFixed(1) ?? "-"}；'
              'server_synth_ms=${r.synthMs?.toStringAsFixed(1) ?? "-"}；'
              'client_request_rtt_ms=${r.requestMs?.toStringAsFixed(1) ?? "-"}；'
              'play_completion_ms=${r.clientPlayMs}；audio_ms=服务端 PCM 时长；'
              'voice=${r.voice}；pcm_bytes=${r.pcm?.length ?? 0}；同句顺序播放，无重叠',
    );
    await _submit(draft);
  }

  // ---------- 朗读对比（模式一，交互式现场朗读） ----------
  Future<bool> startReadAloud({
    required CorpusItem item,
    required VoiceEngineKind engine,
    String localeId = 'zh_CN',
  }) async {
    if (session.isBusy || running) return false;
    _readItem = item;
    _readEngine = engine;
    _readAttempt += 1;
    readNotice = null;
    final ok = await session.start(localeId: localeId, engineOverride: engine);
    if (!ok) {
      // 启动即失败（如端侧无真实 Provider / 隐私门禁 / 权限拒绝）：
      // 给出可操作提示，且不产生任何草稿或重试动作。
      readNotice = session.errorMessage ??
          '朗读启动失败，请检查语音引擎、隐私上传开关与麦克风权限后重试。';
    }
    notifyListeners();
    return ok;
  }

  /// 显式朗读分组与实际结果引擎一致性守卫。
  ///
  /// 实验红线：选择“端侧分组”时，若底层因任何异常路径返回了 server 结果，
  /// 绝不能按 engine='app' / read_aloud_device_separate 落库（服务器数据冒充端侧）。
  /// 返回非空字符串表示拒绝落库的中文原因；一致时返回 null。
  static String? validateReadAloudEngine({
    required VoiceEngineKind requested,
    required VoiceEngineKind actual,
  }) {
    if (requested == actual) return null;
    if (requested == VoiceEngineKind.device &&
        actual == VoiceEngineKind.server) {
      return '端侧分组却返回了服务器识别结果：已拒绝按端侧（engine=app / '
          'read_aloud_device_separate）落库，防止服务器数据冒充端侧数据。'
          '请确认端侧语音引擎可用后重试，或显式切换到“服务器分组”。';
    }
    return '朗读分组引擎不一致（请求=${requested.wire}，实际=${actual.wire}）：'
        '为避免混淆实验口径，本次结果不落库，请重新选择分组后再试。';
  }

  /// 停止麦克风并提交本次朗读。
  ///
  /// 以下情况返回 null 且【不提交、不登记失败重试】：
  ///  - VoiceSession 返回 null（识别错误/超时/空文本，原因在 session.errorMessage）；
  ///  - 结果文本 trim 后为空（纵深防御，避免服务端 400 invalid text 与无效重试）；
  ///  - 请求分组与实际引擎不一致（防服务器数据冒充端侧）。
  /// 只有网络/服务端提交失败才登记 [failures] 与重试 action。
  Future<BenchRecord?> stopReadAloud() async {
    final item = _readItem;
    final requested = _readEngine;
    if (item == null || requested == null) return null;
    final result = await session.stop();
    if (result == null) {
      readNotice = session.errorMessage ?? '本次朗读未完成，未提交指标；可直接开始下一条。';
      notifyListeners();
      return null;
    }

    // 守卫 1：空文本不得提交（正常情况下 VoiceSession 已拦截，这里做纵深防御）。
    if (result.text.trim().isEmpty) {
      readNotice = '识别结果为空，未提交无效指标，也不会加入失败重试；'
          '请重新朗读，或改用服务器分组。';
      notifyListeners();
      return null;
    }

    // 守卫 2：显式分组与实际引擎必须一致，杜绝服务器结果记成端侧。
    final mismatch = validateReadAloudEngine(
      requested: requested,
      actual: result.kind,
    );
    if (mismatch != null) {
      readNotice = mismatch;
      notifyListeners();
      return null;
    }

    final actualWire = result.kind == VoiceEngineKind.server ? 'server' : 'app';
    final mode = actualWire == 'server'
        ? BenchMode.readAloudServer
        : BenchMode.readAloudDevice;
    final key =
        '$batchId|$mode|${item.itemId}|$actualWire|asr|r$_readAttempt';

    final draft = BenchRecord(
      batchId: batchId,
      testMode: mode,
      clientKey: key,
      itemId: item.itemId,
      platform: platform,
      device: effectiveDevice,
      engine: actualWire,
      kind: 'asr',
      model: result.engineDetail,
      refText: item.refText,
      text: result.text,
      firstMs: result.firstNonEmptyMs?.toDouble(),
      totalMs: result.totalMs.toDouble(),
      audioMs: result.audioMs?.toDouble(),
      bytes: result.uploadedBytes ?? 0,
      notes: '非同音频朗读：当前端侧系统引擎 supportsPcmInput=false，无法复用同一 PCM '
          '做严格双端识别；本次为分次现场朗读，仅作同参考文本分组对比，不得冒充严格同音频实验；'
          'requested_engine=${requested.wire}; actual_engine=${result.kind.wire}; '
          'engine_detail=${result.engineDetail}; pcm_bytes=${result.pcmBytes ?? "-"}; '
          'uploaded_bytes=${result.uploadedBytes ?? "-"}; fell_back=${result.fellBack}'
          '${result.fallbackReason == null ? "" : "; fallback_reason=${result.fallbackReason}"}；'
          '严格同音频双端识别预留后续 Sherpa 外部 PCM 接入',
    );

    final saved = await _submitInteractive(key, draft);
    if (saved != null) {
      lastReadRecord = saved;
      readNotice = null;
    } else {
      // 提交失败（如网络/5xx）才允许走失败重试；提示里带服务端原因。
      readNotice = lastError ?? '朗读结果提交失败，可在失败列表中重试。';
    }
    notifyListeners();
    return saved;
  }

  Future<BenchRecord?> _submitInteractive(String key, BenchRecord draft) async {
    try {
      final saved = await _submit(draft);
      failures.removeWhere((f) => f.key == key);
      _retryActions.remove(key);
      return saved;
    } catch (e) {
      lastError = _errMsg(e);
      if (!failures.any((f) => f.key == key)) {
        failures.add(BenchFailure(
          key: key,
          testMode: draft.testMode,
          itemId: draft.itemId,
          message: _errMsg(e),
          at: DateTime.now(),
        ));
      }
      // 重试只重发已生成的同一条指标（client_key 不变，服务端幂等去重）。
      _retryActions[key] = () async {
        await _submit(draft);
        failures.removeWhere((f) => f.key == key);
        _retryActions.remove(key);
      };
      return null;
    }
  }

  // ---------- 失败重试 ----------
  Future<void> retryFailed() async {
    if (running || _retryActions.isEmpty) return;
    final actions = Map<String, Future<void> Function()>.from(_retryActions);
    _retryActions.clear();
    failures.clear();
    _beginRun(total: actions.length, label: '失败重试');
    try {
      for (final entry in actions.entries) {
        if (stopRequested) break;
        await _runUnit(key: entry.key, label: '重试 · ${entry.key}', action: entry.value);
      }
    } finally {
      _endRun();
    }
  }

  bool get hasRetryableFailures => _retryActions.isNotEmpty;

  /// 按模式范围重试（各 Tab 只重试本模式失败，避免在语料页触发 TTS 播放）。
  Future<void> retryFailuresWhere(
      bool Function(BenchFailure f) test) async {
    if (running) return;
    final selected = failures.where(test).toList(growable: false);
    final actions = <String, Future<void> Function()>{};
    for (final f in selected) {
      final action = _retryActions[f.key];
      if (action != null) actions[f.key] = action;
    }
    if (actions.isEmpty) return;
    failures.removeWhere((f) => actions.containsKey(f.key));
    for (final k in actions.keys) {
      _retryActions.remove(k);
    }
    _beginRun(total: actions.length, label: '失败重试');
    try {
      for (final entry in actions.entries) {
        if (stopRequested) break;
        await _runUnit(
            key: entry.key, label: '重试 · ${entry.key}', action: entry.value);
      }
    } finally {
      _endRun();
    }
  }

  // ---------- 内部工具 ----------
  String _unitKey(String mode, String itemId, String engineWire, String kind) =>
      '$batchId|$mode|$itemId|$engineWire|$kind';

  void _beginRun({required int total, required String label}) {
    running = true;
    stopRequested = false;
    totalUnits = total;
    doneUnits = 0;
    currentLabel = label;
    lastError = null;
    notifyListeners();
  }

  void _endRun() {
    running = false;
    currentLabel = '';
    notifyListeners();
  }

  Future<void> _runUnit({
    required String key,
    required String label,
    required Future<void> Function() action,
  }) async {
    if (stopRequested) return;
    currentLabel = label;
    notifyListeners();
    try {
      await action();
    } on BenchStopped {
      // 主动停止：不计失败、不登记重试。
    } catch (e) {
      if (e is BenchStopped) return;
      final mode = _modeFromKey(key);
      final itemId = _itemFromKey(key);
      failures.add(BenchFailure(
        key: key,
        testMode: mode,
        itemId: itemId,
        message: _errMsg(e),
        at: DateTime.now(),
      ));
      // 重试重新执行整个单元（含识别+提交）；若首次其实已落库，
      // 相同 client_key 会被服务端幂等命中，不会重复计入。
      _retryActions[key] = action;
    } finally {
      doneUnits += 1;
      notifyListeners();
    }
  }

  Future<BenchRecord> _submit(BenchRecord draft) async {
    if (_submittedKeys.contains(draft.clientKey)) {
      final existing =
          records.indexWhere((r) => r.clientKey == draft.clientKey);
      if (existing >= 0) return records[existing];
    }
    final saved = await api.submitBench(draft);
    // 内存记录身份一律以草稿的客户端幂等键/批次/模式为准：服务端新建响应可能
    // 不回显 client_key（旧版 /api/bench/submit），若用响应里的空键做匹配，
    // 多条记录会因 '' == '' 反复命中同一槽位而互相覆盖，UI 最终只剩 1 条。
    final needsIdentityBackfill = saved.clientKey.isEmpty ||
        saved.batchId.isEmpty ||
        saved.testMode.isEmpty;
    final effective = needsIdentityBackfill
        ? saved.copyWith(
            clientKey:
                saved.clientKey.isEmpty ? draft.clientKey : saved.clientKey,
            batchId: saved.batchId.isEmpty ? draft.batchId : saved.batchId,
            testMode:
                saved.testMode.isEmpty ? draft.testMode : saved.testMode,
          )
        : saved;
    _submittedKeys.add(draft.clientKey);
    final idx = records.indexWhere((r) =>
        r.clientKey == draft.clientKey ||
        (effective.id != null && r.id == effective.id));
    if (idx >= 0) {
      records[idx] = effective;
    } else {
      records.add(effective);
    }
    return effective;
  }

  static String _errMsg(Object e) =>
      e is ApiException ? e.message : e.toString();

  static String _modeFromKey(String key) {
    final parts = key.split('|');
    return parts.length >= 2 ? parts[1] : '';
  }

  static String _itemFromKey(String key) {
    final parts = key.split('|');
    return parts.length >= 3 ? parts[2] : '';
  }
}
