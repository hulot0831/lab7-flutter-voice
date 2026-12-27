/// PcmRecorder：基于 record 包采集 16kHz / PCM16 / 单声道麦克风流，
/// 用 [PcmFramer] 切成 640B/20ms 帧供服务器 WS 上行，同时保留完整 PCM。
///
/// 端侧 speech_to_text 引擎自己占有麦克风，届时不会启动本录音器，
/// 因此全局任意时刻最多只有一个麦克风录音实例。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:record/record.dart';

import 'pcm_framer.dart';

/// 录音器抽象，便于测试注入假实现（不触碰真实麦克风/MethodChannel）。
abstract class AudioInputRecorder {
  bool get isRecording;
  Future<bool> hasPermission();
  Future<void> start({required void Function(Uint8List frame) onFrame, void Function(Object error)? onError});
  Future<Uint8List> stop();
  Future<void> cancel();
  Future<void> dispose();
}

class PcmRecorder implements AudioInputRecorder {
  final AudioRecorder _recorder = AudioRecorder();
  PcmFramer? _framer;
  StreamSubscription<Uint8List>? _sub;
  void Function(Uint8List frame)? _frameSink;

  final BytesBuilder _all = BytesBuilder(copy: false);
  int _totalBytes = 0;
  bool _recording = false;
  bool _manualStop = false;

  @override
  bool get isRecording => _recording;

  /// 本次录音累计的完整 PCM 字节数。
  int get totalBytes => _totalBytes;

  @override
  Future<bool> hasPermission() => _recorder.hasPermission();

  @override
  Future<void> start({
    required void Function(Uint8List frame) onFrame,
    void Function(Object error)? onError,
  }) async {
    if (_recording) {
      throw StateError('录音器已在录音中，禁止重复启动（避免占用两个麦克风实例）');
    }
    const config = RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: kSampleRate,
      numChannels: kChannels,
      autoGain: true,
      echoCancel: true,
      noiseSuppress: true,
    );

    // macOS 拒绝麦克风后，AVAudioEngine 启动流也可能不抛异常而只是没有数据；
    // 必须先用 record 插件的权限查询/请求拿到明确结果，避免 UI 永远停在录音中。
    final permitted = await _recorder.hasPermission();
    if (!permitted) {
      _recording = false;
      throw StateError('Microphone permission denied: record.hasPermission=false');
    }

    final stream = await _recorder.startStream(config);
    _all.clear();
    _totalBytes = 0;
    _framer = PcmFramer();
    _frameSink = onFrame;
    _manualStop = false;
    _recording = true;
    _sub = stream.listen(
      (chunk) {
        _all.add(chunk);
        _totalBytes += chunk.length;
        final framer = _framer;
        if (framer == null) return;
        for (final frame in framer.add(chunk)) {
          _frameSink?.call(frame);
        }
      },
      onError: (Object e) {
        _recording = false;
        onError?.call(e);
      },
      onDone: () {
        _recording = false;
        // 正常 stop/cancel 会先置位 _manualStop；非预期关闭要上抛，由会话收敛错误态。
        if (!_manualStop) {
          onError?.call(StateError(
            '麦克风流意外结束：可能是权限被拒绝、音频输入设备不可用或被其他应用中断。',
          ));
        }
      },
      cancelOnError: true,
    );
  }

  @override
  Future<Uint8List> stop() async {
    _manualStop = true;
    if (!_recording) return Uint8List(0);
    await _sub?.cancel();
    _sub = null;
    // 先把不足 640B 的余帧作为最后一帧上行，再结束，保证尾音不丢。
    final rest = _framer?.flush() ?? Uint8List(0);
    if (rest.isNotEmpty) _frameSink?.call(rest);
    await _recorder.stop();
    _recording = false;
    final pcm = _all.takeBytes();
    _totalBytes = pcm.length;
    return pcm;
  }

  @override
  Future<void> cancel() async {
    _manualStop = true;
    await _sub?.cancel();
    _sub = null;
    _framer?.reset();
    if (_recording) {
      try {
        await _recorder.stop();
      } catch (_) {}
    }
    _recording = false;
    _all.takeBytes();
    _totalBytes = 0;
  }

  @override
  Future<void> dispose() async {
    await cancel();
    await _recorder.dispose();
  }
}
