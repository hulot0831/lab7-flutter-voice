/// PcmPlayer：把服务端返回的裸 PCM 封成 WAV 后用 audioplayers 实际播放。
/// 单一 AudioPlayer 实例 + 播放代次控制，stop 先于新播放执行，防止多段重叠。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';

import 'wav_codec.dart';

class PcmPlayer {
  final AudioPlayer _player = AudioPlayer();
  Completer<void>? _done;
  int _generation = 0;
  bool _stopped = false;

  PcmPlayer() {
    _player.onPlayerComplete.listen((_) {
      final d = _done;
      if (d != null && !d.isCompleted) d.complete();
    });
  }

  bool get isPlaying => _done != null && !_done!.isCompleted;
  bool get lastWasStopped => _stopped;

  /// 封装并播放裸 PCM，等待播放结束；[stop] 可提前结束。返回实际播放毫秒数。
  Future<int> playPcm16Mono16k(Uint8List pcm) async {
    final wav = WavCodec.wrapPcm16Mono(pcm);
    return playWav(wav);
  }

  Future<int> playWav(Uint8List wav) async {
    final gen = ++_generation;
    // 防止多次重叠播放：任何新播放先停掉旧播放并释放旧等待者。
    await _haltCurrent();
    if (gen != _generation) return 0; // 播放期间又被更新的调用取代
    _stopped = false;
    final done = Completer<void>();
    _done = done;
    final startedAt = DateTime.now().millisecondsSinceEpoch;

    // macOS 沙盒中 audioplayers 的 BytesSource 会经 path_provider 写
    // Caches/<bundle>/<hash>，该子目录可能尚不存在并导致 PathNotFoundException。
    // 直接写到系统临时目录下的独立 WAV 文件，再用 DeviceFileSource 播放更稳。
    final tempDir = await Directory.systemTemp.createTemp('voice_lab_tts_');
    final wavFile = File('${tempDir.path}/segment.wav');
    await wavFile.writeAsBytes(wav, flush: true);
    try {
      await _player.play(DeviceFileSource(wavFile.path, mimeType: 'audio/wav'));
      // 兜底超时，避免播放器事件丢失导致调用方永久等待（语音片段通常 < 60s）。
      await done.future.timeout(const Duration(minutes: 2), onTimeout: () {});
      final elapsed = DateTime.now().millisecondsSinceEpoch - startedAt;
      return elapsed;
    } finally {
      // 延迟清理，避免 stop 流程仍在释放原生播放器时删除文件。
      unawaited(Future<void>.delayed(const Duration(seconds: 2), () async {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }));
    }
  }

  Future<void> _haltCurrent() async {
    final d = _done;
    if (d != null && !d.isCompleted) d.complete();
    _done = null;
    try {
      await _player.stop();
    } catch (_) {}
  }

  /// 用户主动停止；会让正在 await 的 play 返回 stopped=true。
  Future<void> stop() async {
    _stopped = true;
    _generation++;
    await _haltCurrent();
  }

  Future<void> dispose() async {
    await _haltCurrent();
    await _player.dispose();
  }
}
