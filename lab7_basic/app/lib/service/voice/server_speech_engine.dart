/// ServerSpeechEngine：lab7 服务端语音实现。
///  - ASR：WebSocket /ws/asr，start → ready → 二进制 PCM(640B/20ms) →
///    partial/segment → stop → final（protocol_app.md §2.3/§3.2）。
///  - TTS：POST /api/tts 读取四个 X-TTS-* 计时头，裸 PCM 封 WAV 后由 PcmPlayer 播放。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../common/api_client.dart';
import '../../common/api_exception.dart';
import 'pcm_player.dart';
import 'speech_engine.dart';
import 'speech_models.dart';

class ServerSpeechEngine implements SpeechEngine {
  /// 中文默认音色与服务端 MacSayTTS 一致；英文译文改用本机可用的 en-US 音色。
  static const String defaultChineseVoice = 'Tingting';
  static const String defaultEnglishVoice = 'Samantha';

  final ApiClient api;
  final http.Client _http;
  final PcmPlayer _player;

  WebSocketChannel? _channel;
  StreamSubscription<Object?>? _wsSub;
  Completer<AsrTranscript>? _finalCompleter;
  AsrCallbacks? _callbacks;
  int _uploadedBytes = 0;
  bool _stopSent = false;
  String _engineDetail = 'server';

  ServerSpeechEngine(this.api, {http.Client? httpClient, PcmPlayer? player})
      : _http = httpClient ?? http.Client(),
        _player = player ?? PcmPlayer();

  @override
  VoiceEngineKind get kind => VoiceEngineKind.server;

  @override
  String get id => 'server';

  @override
  String get displayName => _engineDetail;

  @override
  bool get supportsPcmInput => true;

  /// 本次会话实际上行的 PCM 字节数（测试/取证用）。
  @override
  int get uploadedBytes => _uploadedBytes;

  @override
  String get asrProbeDetail => _engineDetail;

  @override
  String get ttsProbeDetail => _engineDetail;

  Uri _wsUri() {
    final base = Uri.parse(api.baseUrl);
    final isSecure = base.scheme == 'https' || base.scheme == 'wss';
    return base.replace(
      scheme: isSecure ? 'wss' : 'ws',
      path: '/ws/asr',
      query: null,
      fragment: null,
    );
  }

  @override
  Future<bool> probeAsr() async {
    try {
      await api.getJson('/api/health');
      _engineDetail = 'server:${api.baseUrl}';
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> probeTts() => probeAsr();

  @override
  Future<void> startAsr({
    required AsrCallbacks callbacks,
    String localeId = 'zh_CN',
  }) async {
    await _teardownWs();
    _callbacks = callbacks;
    _finalCompleter = Completer<AsrTranscript>();
    _uploadedBytes = 0;
    _stopSent = false;
    _engineDetail = 'server';

    final uri = _wsUri();
    final channel = WebSocketChannel.connect(uri);
    _channel = channel;
    try {
      await channel.ready;
    } catch (e) {
      _callbacks = null;
      throw ApiException.network('无法连接语音识别通道 $uri：$e');
    }

    _wsSub = channel.stream.listen(
      _onRawMessage,
      onError: (Object e) {
        final msg = '语音通道错误：$e';
        _callbacks?.onError?.call(msg, permissionDenied: false);
        _failPending(ApiException.network(msg));
      },
      onDone: () {
        // 正常情况下 final 后服务端关闭；若 final 缺失则以连接关闭收尾。
        final c = _finalCompleter;
        if (c != null && !c.isCompleted) {
          _failPending(ApiException.network('语音通道在返回 final 前关闭'));
        }
      },
      cancelOnError: true,
    );

    // 服务端要求首帧必须是 start（voice.py stream：receive_json 校验）。
    channel.sink.add(jsonEncode(<String, dynamic>{'type': 'start', 'sample_rate': 16000}));
  }

  void _onRawMessage(Object? raw) {
    if (raw is! String) return; // 服务端下行只有 JSON 文本帧
    final event = ServerAsrEvent.tryParse(raw);
    if (event == null) return;
    switch (event.type) {
      case 'ready':
        _engineDetail = event.engine != null ? 'server:${event.engine}' : 'server';
        _callbacks?.onReady?.call();
        break;
      case 'partial':
        _callbacks?.onPartial?.call(event.text);
        break;
      case 'segment':
        _callbacks?.onSegment?.call(event.text);
        break;
      case 'final':
        _engineDetail = event.engine != null ? 'server:${event.engine}' : _engineDetail;
        _callbacks?.onFinal?.call(event.text);
        final c = _finalCompleter;
        if (c != null && !c.isCompleted) {
          c.complete(AsrTranscript(
            text: event.text,
            engineDetail: _engineDetail,
            serverElapsedMs: event.serverMs,
            serverBytes: event.serverBytes,
            serverSha256: event.serverSha256,
          ));
        }
        break;
      case 'error':
        _callbacks?.onError?.call('服务端识别错误：${event.text}', permissionDenied: false);
        _failPending(ApiException(500, event.text.isEmpty ? 'server asr error' : event.text));
        break;
    }
  }

  void _failPending(Exception e) {
    final c = _finalCompleter;
    if (c != null && !c.isCompleted) c.completeError(e);
  }

  @override
  void feedPcm(Uint8List frame) {
    final ch = _channel;
    if (ch == null || _stopSent) return;
    _uploadedBytes += frame.length;
    ch.sink.add(frame); // 二进制帧
  }

  @override
  Future<AsrTranscript> stopAsr() async {
    final c = _finalCompleter;
    final ch = _channel;
    if (c == null || ch == null) {
      throw StateError('ASR 会话未启动');
    }
    if (!_stopSent) {
      _stopSent = true;
      ch.sink.add(jsonEncode(<String, dynamic>{'type': 'stop'}));
    }
    try {
      final result = await c.future.timeout(const Duration(seconds: 60));
      return result;
    } on TimeoutException {
      throw ApiException.network('等待服务端 final 超时（60s）');
    } finally {
      await _teardownWs();
    }
  }

  @override
  Future<void> cancelAsr() async {
    _stopSent = true;
    _failPending(ApiException.network('已取消录音'));
    await _teardownWs();
  }

  Future<void> _teardownWs() async {
    await _wsSub?.cancel();
    _wsSub = null;
    try {
      await _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }

  @override
  Future<TtsResult> speak(
    String text, {
    String languageTag = 'zh-CN',
    double rate = 1.0,
    String? voiceOverride,
  }) async {
    final uri = Uri.parse(api.baseUrl).replace(path: '/api/tts');
    final body = <String, dynamic>{'text': text};
    final voice = voiceOverride ??
        (languageTag.toLowerCase().startsWith('en') ? defaultEnglishVoice : defaultChineseVoice);
    // 仅在非默认音色/语速时携带扩展字段；旧服务端会忽略未知字段，不破坏契约。
    if (voice != defaultChineseVoice) body['voice'] = voice;
    if ((rate - 1.0).abs() > 0.001) body['speed'] = rate;

    final http.Response res;
    // C2-B：客户端请求往返（发出 POST 到完整响应体接收），与服务端合成头口径分开保留。
    final requestWatch = Stopwatch()..start();
    try {
      res = await _http
          .post(uri, headers: const {'Content-Type': 'application/json; charset=utf-8'}, body: jsonEncode(body))
          .timeout(const Duration(seconds: 60));
    } on TimeoutException {
      throw ApiException.network('TTS 请求超时（60s）');
    } on http.ClientException catch (e) {
      throw ApiException.network('无法连接 TTS 服务：${e.message}');
    } finally {
      requestWatch.stop();
    }
    final requestMs = requestWatch.elapsedMicroseconds / 1000.0;

    if (res.statusCode < 200 || res.statusCode >= 300) {
      String message = 'TTS HTTP ${res.statusCode}';
      try {
        final obj = jsonDecode(utf8.decode(res.bodyBytes));
        if (obj is Map && obj['error'] != null) message = obj['error'].toString();
      } catch (_) {}
      throw ApiException(res.statusCode, message);
    }

    double? headerMs(String key) => double.tryParse(res.headers[key] ?? '');
    final first = headerMs('x-tts-first-ms');
    final synth = headerMs('x-tts-ms');
    final audio = headerMs('x-audio-ms');
    final rtf = double.tryParse(res.headers['x-rtf'] ?? '');
    final engineHeader = res.headers['x-tts-engine'];
    final pcm = res.bodyBytes;
    if (pcm.isEmpty) throw ApiException(500, 'TTS 返回空音频');

    final playMs = await _player.playPcm16Mono16k(pcm);
    return TtsResult(
      kind: VoiceEngineKind.server,
      engineDetail: engineHeader ?? 'server:MacSayTTS',
      voice: voice,
      pcm: pcm,
      firstChunkMs: first,
      synthMs: synth,
      audioMs: audio,
      rtf: rtf,
      requestMs: requestMs,
      clientPlayMs: playMs,
      stopped: _player.lastWasStopped,
    );
  }

  @override
  Future<void> stopSpeak() => _player.stop();

  @override
  Future<void> dispose() async {
    await _teardownWs();
    await _player.dispose();
    _http.close();
  }
}
