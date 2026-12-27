/// 裸 PCM（16kHz/16bit/mono, s16le）与 WAV 容器互转。
/// 服务端 /api/tts 返回裸 PCM，APP 封装 44 字节 WAV 头后交给播放器。
library;

import 'dart:convert';
import 'dart:typed_data';

class WavInfo {
  final int sampleRate;
  final int channels;
  final int bitsPerSample;
  final int dataBytes;
  final Uint8List pcm;
  const WavInfo({
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.dataBytes,
    required this.pcm,
  });

  int get durationMs => sampleRate == 0 ? 0 : dataBytes * 1000 ~/ (sampleRate * channels * (bitsPerSample ~/ 8));
}

class WavCodec {
  static Uint8List wrapPcm16Mono(Uint8List pcm, {int sampleRate = 16000}) {
    const channels = 1;
    const bits = 16;
    final blockAlign = channels * bits ~/ 8; // 2
    final byteRate = sampleRate * blockAlign; // 32000
    final dataSize = pcm.length;
    final riffSize = 36 + dataSize;

    final b = BytesBuilder();
    void writeAscii(String s) => b.add(ascii.encode(s));
    void u16(int v) => b.add(<int>[v & 0xFF, (v >> 8) & 0xFF]);
    void u32(int v) => b.add(<int>[v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]);

    writeAscii('RIFF');
    u32(riffSize);
    writeAscii('WAVE');
    writeAscii('fmt ');
    u32(16); // PCM fmt chunk size
    u16(1); // PCM format
    u16(channels);
    u32(sampleRate);
    u32(byteRate);
    u16(blockAlign);
    u16(bits);
    writeAscii('data');
    u32(dataSize);
    b.add(pcm);
    return b.toBytes();
  }

  /// 解析 WAV（测试与校验用）：定位 fmt / data 块，不依赖固定 44 字节偏移。
  static WavInfo parse(Uint8List wav) {
    final data = ByteData.sublistView(wav);
    if (wav.length < 12 || ascii.decode(wav.sublist(0, 4)) != 'RIFF' ||
        ascii.decode(wav.sublist(8, 12)) != 'WAVE') {
      throw const FormatException('not a RIFF/WAVE file');
    }
    int sampleRate = 0, channels = 0, bits = 0;
    Uint8List pcm = Uint8List(0);
    var offset = 12;
    while (offset + 8 <= wav.length) {
      final id = ascii.decode(wav.sublist(offset, offset + 4));
      final size = data.getUint32(offset + 4, Endian.little);
      final body = offset + 8;
      if (id == 'fmt ') {
        channels = data.getUint16(body + 2, Endian.little);
        sampleRate = data.getUint32(body + 4, Endian.little);
        bits = data.getUint16(body + 14, Endian.little);
      } else if (id == 'data') {
        pcm = Uint8List.sublistView(wav, body, body + size);
      }
      offset = body + size + (size.isOdd ? 1 : 0); // 块按偶数字节填充
    }
    return WavInfo(
      sampleRate: sampleRate,
      channels: channels,
      bitsPerSample: bits,
      dataBytes: pcm.length,
      pcm: pcm,
    );
  }
}
