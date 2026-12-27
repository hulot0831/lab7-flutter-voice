/// C2-B：最小 WAV 解析工具（16kHz/16bit/mono PCM s16le）。
///
/// 仅用于把服务端语料 WAV 去头成裸 PCM，以便按 20ms/640B 节奏走 /ws/asr
/// 做“实时回放”测量；批量 /api/asr?format=wav 仍直接上传完整 WAV 字节。
library;

import 'dart:typed_data';

class WavInfo {
  /// data chunk 中的裸 PCM 字节（不含 RIFF/WAVE/fmt/data 头）。
  final Uint8List pcm;

  /// data chunk 在原缓冲中的起始偏移（通常 44）。
  final int dataOffset;

  /// 声明的采样率（语料应为 16000）。
  final int sampleRate;

  /// 声道数（语料应为 1）。
  final int channels;

  /// 位深（语料应为 16）。
  final int bitsPerSample;

  const WavInfo({
    required this.pcm,
    required this.dataOffset,
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
  });

  /// 裸 PCM 时长（毫秒）：16k*16bit*mono = 32 字节/毫秒。
  double get durationMs => pcm.length / 32.0;
}

class WavCodec {
  const WavCodec._();

  static bool _ascii(Uint8List b, int off, String s) {
    if (off + s.length > b.length) return false;
    for (var i = 0; i < s.length; i++) {
      if (b[off + i] != s.codeUnitAt(i)) return false;
    }
    return true;
  }

  static int _u32Le(Uint8List b, int off) =>
      b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24);

  static int _u16Le(Uint8List b, int off) => b[off] | (b[off + 1] << 8);

  /// 解析 RIFF/WAVE；找不到 data chunk 时回退到跳过标准 44 字节头。
  static WavInfo parse(Uint8List wav) {
    if (wav.length < 12 || !_ascii(wav, 0, 'RIFF') || !_ascii(wav, 8, 'WAVE')) {
      // 容错：不是合法 RIFF 也按裸 WAV（44 头）处理，交给服务端校验。
      final pcm = wav.length > 44 ? Uint8List.sublistView(wav, 44) : Uint8List(0);
      return WavInfo(
          pcm: pcm, dataOffset: 44, sampleRate: 16000, channels: 1, bitsPerSample: 16);
    }

    var sampleRate = 16000;
    var channels = 1;
    var bits = 16;
    var offset = 12;
    while (offset + 8 <= wav.length) {
      final id = String.fromCharCodes(wav, offset, offset + 4);
      final size = _u32Le(wav, offset + 4);
      final body = offset + 8;
      if (id == 'fmt ' && size >= 16 && body + 16 <= wav.length) {
        channels = _u16Le(wav, body + 2);
        sampleRate = _u32Le(wav, body + 4);
        bits = _u16Le(wav, body + 14);
      } else if (id == 'data') {
        final end = (body + size).clamp(0, wav.length);
        final pcm = Uint8List.sublistView(wav, body, end);
        return WavInfo(
          pcm: pcm,
          dataOffset: body,
          sampleRate: sampleRate,
          channels: channels,
          bitsPerSample: bits,
        );
      }
      // chunk 按字（2 字节）对齐，奇数 size 后有一个填充字节。
      offset = body + size + (size.isOdd ? 1 : 0);
    }
    final pcm = wav.length > 44 ? Uint8List.sublistView(wav, 44) : Uint8List(0);
    return WavInfo(
        pcm: pcm, dataOffset: 44, sampleRate: sampleRate, channels: channels, bitsPerSample: bits);
  }

  /// 实时节奏帧：20ms @ 16k/16bit/mono = 640 字节。
  static const int paceFrameBytes = 640;
  static const Duration paceInterval = Duration(milliseconds: 20);
}
