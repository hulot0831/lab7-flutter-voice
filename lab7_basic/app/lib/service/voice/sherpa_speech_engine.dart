/// D1：本机离线 Sherpa-ONNX 流式识别引擎（独立于系统语音 DeviceSpeechEngine）。
///
/// 设计要点（见 lab7_basic/NEXT_D1.md 与 evidence/C3/android/分组勘误.md）：
///  - 模型随 APK 打包在 assets/sherpa/，首次探测/启动时释放到应用私有目录，
///    不重新下载任何模型；
///  - 推理在【常驻后台 Isolate】中执行（sherpa_onnx FFI 绑定每 Isolate 独立
///    initBindings），识别器跨 8 条语料复用，识别流每条新建/释放；
///  - 状态机与服务端 lab6/server/asr_sherpa.py 的 SherpaStreamASR 严格对齐：
///    20ms 帧 acceptWaveform → 循环 decode → endpoint 断句出 segment 并丢流，
///    stop 时补 0.5s 静音 flush 尾段，最终文本为各 segment 直接拼接；
///  - 支持外部喂入 16kHz/mono/PCM16（supportsPcmInput=true），全程无网络上行，
///    uploadedBytes 恒为 0；
///  - 本类不依赖任何系统 RecognitionService，因此不受荣耀30 仅有
///    FakeRecognitionService 的影响；运行失败必须显式报错，绝不静默改走服务器。
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'speech_engine.dart';
import 'speech_models.dart';

/// 随包模型的稳定标识（同时写入 BenchRecord.model / engineDetail，供报告区分）。
const String kLocalSherpaModelId =
    'sherpa-onnx-streaming-zipformer-zh-14M-2023-02-23';
const String kLocalSherpaEngineDetail =
    'local:sherpa_onnx-2.0.4/$kLocalSherpaModelId/greedy_search/int8';

/// assets/sherpa 内需要释放的四个运行时文件（键为 worker 配置槽位）。
const Map<String, String> kSherpaAssets = {
  'encoder': 'assets/sherpa/encoder-epoch-99-avg-1.int8.onnx',
  'decoder': 'assets/sherpa/decoder-epoch-99-avg-1.onnx',
  'joiner': 'assets/sherpa/joiner-epoch-99-avg-1.int8.onnx',
  'tokens': 'assets/sherpa/tokens.txt',
};

/// PCM16LE 单声道字节 → sherpa 需要的 Float32 样本（纯函数，便于单元测试）。
/// 奇数尾部字节忽略；归一化除以 32768.0，与服务端 numpy astype(float32)/32768 一致。
Float32List sherpaPcm16LeToFloat32(Uint8List bytes) {
  final usable = bytes.length - (bytes.length % 2);
  final view = ByteData.sublistView(bytes, 0, usable);
  final out = Float32List(usable ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = view.getInt16(i * 2, Endian.little) / 32768.0;
  }
  return out;
}

/// 传给后台 Isolate 的引导参数（仅含可发送的路径表与主 Isolate SendPort）。
class _SherpaBoot {
  final SendPort mainPort;
  final Map<String, String> files;
  const _SherpaBoot(this.mainPort, this.files);
}

class SherpaSpeechEngine implements SpeechEngine {
  SherpaSpeechEngine();

  @override
  VoiceEngineKind get kind => VoiceEngineKind.device;

  /// 独立稳定 id；EngineManager/Runner 据此与系统语音 device 引擎区分。
  @override
  String get id => 'sherpa';

  @override
  String get displayName => '本机 Sherpa-ONNX 流式中文（离线 · 随包模型）';

  @override
  bool get supportsPcmInput => true;

  @override
  int get uploadedBytes => 0;

  String _asrProbeDetail = '尚未探测（首次需从 APK 释放约 31MB 模型到应用私有目录）';
  final String _ttsProbeDetail = '本机 Sherpa 引擎仅负责离线 ASR，不提供 TTS';

  @override
  String get asrProbeDetail => _asrProbeDetail;
  @override
  String get ttsProbeDetail => _ttsProbeDetail;

  // ---- 后台 Isolate / 连接状态 ----
  Isolate? _isolate;
  ReceivePort? _receivePort;
  StreamSubscription<dynamic>? _subscription;
  SendPort? _workerPort;
  Completer<bool>? _initCompleter;
  bool _initialized = false;
  bool _disposed = false;

  // ---- 当前识别会话 ----
  AsrCallbacks? _callbacks;
  Completer<AsrTranscript>? _finalCompleter;
  int _sessionSeq = 0;

  /// 释放随包资产到应用支持目录（幂等：长度一致则不重写），返回四个绝对路径。
  Future<Map<String, String>> _prepareModelFiles() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/sherpa_d1_model');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    final paths = <String, String>{};
    for (final entry in kSherpaAssets.entries) {
      final fileName = entry.value.split('/').last;
      final out = File('${dir.path}/$fileName');
      final data = await rootBundle.load(entry.value);
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      if (!out.existsSync() || out.lengthSync() != bytes.length) {
        await out.writeAsBytes(bytes, flush: true);
      }
      paths[entry.key] = out.path;
    }
    return paths;
  }

  /// 惰性启动常驻 Isolate 并完成识别器构造与一次零样本预热；并发调用共享同一 Future。
  Future<bool> _ensureWorker() {
    if (_initialized) return Future.value(true);
    final existing = _initCompleter;
    if (existing != null) return existing.future;
    final completer = Completer<bool>();
    _initCompleter = completer;
    _spawnAndInit(completer);
    return completer.future;
  }

  Future<void> _spawnAndInit(Completer<bool> completer) async {
    try {
      final files = await _prepareModelFiles();
      if (_disposed) {
        if (!completer.isCompleted) completer.complete(false);
        return;
      }
      final receivePort = ReceivePort();
      _receivePort = receivePort;
      final handshake = Completer<SendPort>();
      _subscription = receivePort.listen((message) {
        if (message is SendPort) {
          if (!handshake.isCompleted) handshake.complete(message);
          return;
        }
        _handleWorkerMessage(message);
      });
      final isolate = await Isolate.spawn<_SherpaBoot>(
        _sherpaWorkerMain,
        _SherpaBoot(receivePort.sendPort, files),
        debugName: 'lab7-sherpa-asr',
      );
      _isolate = isolate;
      final workerPort = await handshake.future.timeout(const Duration(seconds: 30));
      if (_disposed) {
        isolate.kill(priority: Isolate.immediate);
        if (!completer.isCompleted) completer.complete(false);
        return;
      }
      _workerPort = workerPort;
      // 识别器在 Isolate 入口内构造，构造结果通过 init-done/init-error 回传。
    } catch (e) {
      _asrProbeDetail = '本机 Sherpa 启动失败：$e';
      if (!completer.isCompleted) completer.complete(false);
    }
  }

  void _handleWorkerMessage(dynamic message) {
    if (message is! Map) return;
    final type = message['type']?.toString();
    switch (type) {
      case 'init-done':
        _initialized = true;
        _asrProbeDetail = '可用：$kLocalSherpaEngineDetail（模型已释放并预热，CPU/2 线程）';
        final c = _initCompleter;
        if (c != null && !c.isCompleted) c.complete(true);
        break;
      case 'init-error':
        _initialized = false;
        _asrProbeDetail = '本机 Sherpa 模型加载失败：${message['message']}';
        final c = _initCompleter;
        if (c != null && !c.isCompleted) c.complete(false);
        break;
      case 'partial':
        _callbacks?.onPartial?.call(message['text']?.toString() ?? '');
        break;
      case 'segment':
        final text = message['text']?.toString() ?? '';
        if (text.isNotEmpty) _callbacks?.onSegment?.call(text);
        break;
      case 'final':
        final text = message['text']?.toString() ?? '';
        _callbacks?.onFinal?.call(text);
        final c = _finalCompleter;
        if (c != null && !c.isCompleted) {
          c.complete(AsrTranscript(
            text: text,
            engineDetail: kLocalSherpaEngineDetail,
            serverElapsedMs: null,
            serverBytes: 0,
            serverSha256: null,
          ));
        }
        break;
      case 'error':
        final msg = '本机 Sherpa 识别错误：${message['message']}';
        _callbacks?.onError?.call(msg, permissionDenied: false);
        final c = _finalCompleter;
        if (c != null && !c.isCompleted) c.completeError(StateError(msg));
        break;
    }
  }

  @override
  Future<bool> probeAsr() async {
    try {
      return await _ensureWorker().timeout(const Duration(seconds: 90));
    } catch (e) {
      _asrProbeDetail = '本机 Sherpa 探测异常：$e';
      return false;
    }
  }

  @override
  Future<bool> probeTts() async => false;

  @override
  Future<void> startAsr({
    required AsrCallbacks callbacks,
    String localeId = 'zh_CN',
  }) async {
    final ok = await _ensureWorker();
    if (!ok) {
      throw StateError(_asrProbeDetail);
    }
    _sessionSeq += 1;
    _callbacks = callbacks;
    // 若上一会话异常遗留，先收尾，避免 Completer 悬挂。
    final old = _finalCompleter;
    if (old != null && !old.isCompleted) {
      old.complete(const AsrTranscript(text: '', engineDetail: kLocalSherpaEngineDetail));
    }
    _finalCompleter = Completer<AsrTranscript>();
    _workerPort?.send(<String, dynamic>{'cmd': 'start', 'seq': _sessionSeq});
    callbacks.onReady?.call();
  }

  @override
  void feedPcm(Uint8List frame) {
    final port = _workerPort;
    if (port == null || frame.isEmpty) return;
    // 拷贝发送，避免主线程复用底层 buffer 导致 Isolate 收到被改写的数据。
    port.send(<String, dynamic>{
      'cmd': 'feed',
      'seq': _sessionSeq,
      'bytes': Uint8List.fromList(frame),
    });
  }

  @override
  Future<AsrTranscript> stopAsr() async {
    final c = _finalCompleter;
    if (c == null) {
      return const AsrTranscript(text: '', engineDetail: kLocalSherpaEngineDetail);
    }
    _workerPort?.send(<String, dynamic>{'cmd': 'stop', 'seq': _sessionSeq});
    try {
      return await c.future.timeout(const Duration(seconds: 60));
    } on TimeoutException {
      throw StateError('本机 Sherpa 停止后 60s 未返回 final（seq=$_sessionSeq）');
    }
  }

  @override
  Future<void> cancelAsr() async {
    _workerPort?.send(<String, dynamic>{'cmd': 'cancel', 'seq': _sessionSeq});
    final c = _finalCompleter;
    if (c != null && !c.isCompleted) {
      c.complete(const AsrTranscript(text: '', engineDetail: kLocalSherpaEngineDetail));
    }
    _finalCompleter = null;
    _callbacks = null;
  }

  @override
  Future<TtsResult> speak(
    String text, {
    String languageTag = 'zh-CN',
    double rate = 1.0,
  }) async {
    throw UnsupportedError('SherpaSpeechEngine 仅负责离线 ASR，TTS 请使用系统/服务器引擎');
  }

  @override
  Future<void> stopSpeak() async {}

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      _workerPort?.send(<String, dynamic>{'cmd': 'dispose'});
    } catch (_) {}
    final iso = _isolate;
    _isolate = null;
    _workerPort = null;
    await _subscription?.cancel();
    _subscription = null;
    _receivePort?.close();
    _receivePort = null;
    // 给 worker 一点时间释放原生识别器，再强制结束 Isolate。
    if (iso != null) {
      Future.delayed(const Duration(milliseconds: 500), () {
        iso.kill(priority: Isolate.beforeNextEvent);
      });
    }
    _initialized = false;
  }
}

// ---------------------------------------------------------------------------
// 后台 Isolate 入口与同步 FFI 状态机（每 Isolate 独立 initBindings）。
// ---------------------------------------------------------------------------

void _sherpaWorkerMain(_SherpaBoot boot) {
  final workerReceive = ReceivePort();
  boot.mainPort.send(workerReceive.sendPort);

  sherpa.OnlineRecognizer recognizer;
  try {
    sherpa.initBindings();
    final files = boot.files;
    recognizer = sherpa.OnlineRecognizer(sherpa.OnlineRecognizerConfig(
      feat: const sherpa.FeatureConfig(sampleRate: 16000, featureDim: 80),
      model: sherpa.OnlineModelConfig(
        transducer: sherpa.OnlineTransducerModelConfig(
          encoder: files['encoder']!,
          decoder: files['decoder']!,
          joiner: files['joiner']!,
        ),
        tokens: files['tokens']!,
        numThreads: 2,
        provider: 'cpu',
        debug: false,
        modelType: '',
      ),
      decodingMethod: 'greedy_search',
      enableEndpoint: true,
      // 与 lab6/server/asr_sherpa.py 完全一致的 endpoint 参数。
      rule1MinTrailingSilence: 2.4,
      rule2MinTrailingSilence: 0.8,
      rule3MinUtteranceLength: 15.0,
    ));
    // 零样本预热：触发会话/解码路径与 onnxruntime 线程池初始化，不计入正式计时。
    final warm = recognizer.createStream();
    warm.acceptWaveform(samples: Float32List(1600), sampleRate: 16000);
    while (recognizer.isReady(warm)) {
      recognizer.decode(warm);
    }
    warm.free();
    boot.mainPort.send(<String, dynamic>{'type': 'init-done'});
  } catch (e) {
    boot.mainPort.send(<String, dynamic>{'type': 'init-error', 'message': '$e'});
    workerReceive.close();
    return;
  }

  sherpa.OnlineStream? stream;
  final segments = <String>[];
  String lastPartial = '';

  sherpa.OnlineStream ensureStream() {
    final existing = stream;
    if (existing != null) return existing;
    final s = recognizer.createStream();
    stream = s;
    return s;
  }

  void decodeReady(sherpa.OnlineStream s) {
    while (recognizer.isReady(s)) {
      recognizer.decode(s);
    }
  }

  workerReceive.listen((message) {
    if (message is! Map) return;
    final cmd = message['cmd']?.toString();
    try {
      switch (cmd) {
        case 'start':
          stream?.free();
          stream = recognizer.createStream();
          segments.clear();
          lastPartial = '';
          break;
        case 'feed':
          final bytes = message['bytes'] as Uint8List;
          final s = ensureStream();
          s.acceptWaveform(samples: sherpaPcm16LeToFloat32(bytes), sampleRate: 16000);
          decodeReady(s);
          if (recognizer.isEndpoint(s)) {
            // 对齐服务端：端点断句 → 产出 segment → 丢弃当前流，下一帧重建。
            final text = recognizer.getResult(s).text.trim();
            if (text.isNotEmpty) {
              segments.add(text);
              boot.mainPort
                  .send(<String, dynamic>{'type': 'segment', 'text': text});
            }
            s.free();
            stream = null;
            lastPartial = '';
          } else {
            final text = recognizer.getResult(s).text.trim();
            if (text.isNotEmpty && text != lastPartial) {
              lastPartial = text;
              boot.mainPort
                  .send(<String, dynamic>{'type': 'partial', 'text': text});
            }
          }
          break;
        case 'stop':
          final s = stream;
          if (s != null) {
            // 对齐 SherpaStreamASR.flush：补 0.5s 静音（8000 样本）促发尾段。
            s.acceptWaveform(samples: Float32List(8000), sampleRate: 16000);
            decodeReady(s);
            final tail = recognizer.getResult(s).text.trim();
            if (tail.isNotEmpty) {
              segments.add(tail);
              boot.mainPort
                  .send(<String, dynamic>{'type': 'segment', 'text': tail});
            }
            s.free();
            stream = null;
          }
          final text = segments.join();
          segments.clear();
          boot.mainPort.send(<String, dynamic>{
            'type': 'final',
            'seq': message['seq'],
            'text': text,
          });
          break;
        case 'cancel':
          stream?.free();
          stream = null;
          segments.clear();
          lastPartial = '';
          break;
        case 'dispose':
          stream?.free();
          stream = null;
          recognizer.free();
          workerReceive.close();
          Isolate.current.kill(priority: Isolate.immediate);
          break;
      }
    } catch (e) {
      boot.mainPort.send(<String, dynamic>{'type': 'error', 'message': '$e'});
    }
  });
}
