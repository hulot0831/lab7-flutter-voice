/// 16kHz / 16bit / 单声道 PCM 分帧：20ms = 16000 * 2 * 0.02 = 640 字节。
///
/// 录音插件回调块大小不固定，这里负责切出固定 640B 帧，
/// 不足一帧的尾部保留到下一块；停止时用 [flush] 取出余帧并作为最后一帧上行，
/// 保证“正确处理剩余缓冲”且不丢音频。
library;

import 'dart:typed_data';

const int kSampleRate = 16000;
const int kBytesPerSample = 2; // PCM16
const int kChannels = 1;
const int kBytesPerMs = kSampleRate * kBytesPerSample * kChannels ~/ 1000; // 32
const int kFrameMs = 20;
const int kFrameBytes = kBytesPerMs * kFrameMs; // 640

class PcmFramer {
  final int frameBytes;
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  int _buffered = 0;

  PcmFramer({this.frameBytes = kFrameBytes});

  int get pendingBytes => _buffered;

  /// 推入任意长度的 PCM 块，返回本次新凑齐的完整帧（每帧恰好 [frameBytes] 字节）。
  List<Uint8List> add(Uint8List chunk) {
    if (chunk.isEmpty) return const [];
    _buffer.add(chunk);
    _buffered += chunk.length;
    if (_buffered < frameBytes) return const [];

    final all = _buffer.takeBytes();
    final frames = <Uint8List>[];
    var offset = 0;
    while (all.length - offset >= frameBytes) {
      frames.add(Uint8List.sublistView(all, offset, offset + frameBytes));
      offset += frameBytes;
    }
    if (offset < all.length) {
      final rest = Uint8List.sublistView(all, offset);
      _buffer.add(rest);
      _buffered = rest.length;
    } else {
      _buffered = 0;
    }
    return frames;
  }

  /// 取出不足一帧的剩余缓冲；s16le 按偶数字节对齐（丢弃末尾单个奇字节）。
  /// 调用后缓冲清空。
  Uint8List flush() {
    if (_buffered == 0) return Uint8List(0);
    var rest = _buffer.takeBytes();
    if (rest.length.isOdd) {
      rest = Uint8List.sublistView(rest, 0, rest.length - 1);
    }
    _buffered = 0;
    return rest;
  }

  void reset() {
    if (_buffered > 0) _buffer.takeBytes();
    _buffered = 0;
  }
}
