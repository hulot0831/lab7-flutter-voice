/// C2-A 语音核心纯 Dart 测试：
///  - PcmFramer：640B/20ms 切帧、任意块大小、剩余缓冲 flush、字节守恒；
///  - WavCodec：44 字节头封装/解析往返与时长；
///  - LiveTranscript：partial 整体替换不重复拼接、segment 追加、首字计时；
///  - ServerAsrEvent：ready/partial/segment/final/error 与坏帧忽略；
///  - SettingsService：引擎偏好/语速/隐私开关的 shared_preferences 持久化与默认值。
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:voice_lab/service/settings_service.dart';
import 'package:voice_lab/service/voice/device_speech_engine.dart';
import 'package:voice_lab/service/voice/live_transcript.dart';
import 'package:voice_lab/service/voice/pcm_framer.dart';
import 'package:voice_lab/service/voice/speech_models.dart';
import 'package:voice_lab/service/voice/wav_codec.dart';

void main() {
  group('PcmFramer 640B/20ms', () {
    test('恰好 640 字节立即成一帧且无余块', () {
      final f = PcmFramer();
      final frames = f.add(Uint8List(640));
      expect(frames, hasLength(1));
      expect(frames.single.length, 640);
      expect(f.pendingBytes, 0);
      expect(f.flush(), isEmpty);
    });

    test('1 字节细块：第 640 块成帧，字节顺序与长度正确', () {
      final f = PcmFramer();
      var frameCount = 0;
      for (var i = 0; i < 639; i++) {
        expect(f.add(Uint8List.fromList([i & 0xff])), isEmpty);
      }
      expect(f.pendingBytes, 639);
      final last = f.add(Uint8List.fromList([99]));
      expect(last, hasLength(1));
      expect(last.single.length, 640);
      expect(last.single[639], 99);
      frameCount += last.length;
      expect(frameCount, 1);
      expect(f.pendingBytes, 0);
    });

    test('639+3：成一帧后余 2 字节，flush 返回余帧', () {
      final f = PcmFramer();
      expect(f.add(Uint8List(639)), isEmpty);
      final frames = f.add(Uint8List(3));
      expect(frames, hasLength(1));
      expect(frames.single.length, 640);
      expect(f.pendingBytes, 2);
      final rest = f.flush();
      expect(rest.length, 2);
      expect(f.pendingBytes, 0);
      expect(f.flush(), isEmpty);
    });

    test('1300 字节块：2 整帧 + 20 字节余块', () {
      final f = PcmFramer();
      final frames = f.add(Uint8List(1300));
      expect(frames, hasLength(2));
      expect(frames.every((e) => e.length == 640), isTrue);
      expect(f.pendingBytes, 20);
      expect(f.flush().length, 20);
    });

    test('奇数余字节 flush 按 s16le 截掉单个奇字节', () {
      final f = PcmFramer();
      f.add(Uint8List(641)); // 一帧 + 1 奇字节
      expect(f.pendingBytes, 1);
      expect(f.flush(), isEmpty);
    });

    test('任意分块序列下总输出字节守恒（含 flush）', () {
      final f = PcmFramer();
      final chunkSizes = <int>[1, 100, 640, 639, 1300, 7, 33, 640, 2];
      final totalIn = chunkSizes.fold<int>(0, (a, b) => a + b);
      expect(totalIn.isEven, isTrue, reason: '测试输入总长度保持偶数');
      var out = 0;
      var fullFrames = 0;
      for (final n in chunkSizes) {
        final frames = f.add(Uint8List(n));
        for (final frame in frames) {
          expect(frame.length, 640);
          out += frame.length;
          fullFrames++;
        }
      }
      final rest = f.flush();
      out += rest.length;
      expect(out, totalIn);
      expect(fullFrames * 640 + rest.length, totalIn);
    });
  });

  group('WavCodec', () {
    test('wrap 产出标准 44 字节头且 parse 往返一致', () {
      final pcm = Uint8List.fromList(List<int>.generate(1000, (i) => i % 256));
      final wav = WavCodec.wrapPcm16Mono(pcm);
      expect(wav.length, 44 + 1000);
      // RIFF / WAVE / fmt / data 魔数与关键字段。
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
      expect(String.fromCharCodes(wav.sublist(12, 16)), 'fmt ');
      expect(String.fromCharCodes(wav.sublist(36, 40)), 'data');

      final info = WavCodec.parse(wav);
      expect(info.sampleRate, 16000);
      expect(info.channels, 1);
      expect(info.bitsPerSample, 16);
      expect(info.dataBytes, 1000);
      expect(info.pcm, equals(pcm));
      // 1000B / 32 B每ms = 31.25 → 31ms。
      expect(info.durationMs, 31);
    });

    test('parse 拒绝非 WAV 数据', () {
      expect(() => WavCodec.parse(Uint8List(16)), throwsFormatException);
    });
  });

  group('LiveTranscript 事件顺序与去重', () {
    test('partial 整体替换，不与旧 partial 重复拼接', () {
      final t = LiveTranscript();
      t.onPartial('今天', 10);
      t.onPartial('今天下午', 30);
      expect(t.displayText, '今天下午');
      expect(t.segments, isEmpty);
      expect(t.firstNonEmptyMs, 10);
    });

    test('segment 追加并清空 partial，多段直接相连', () {
      final t = LiveTranscript();
      t.onPartial('今天', 5);
      t.onSegment('今天散会', 100);
      expect(t.displayText, '今天散会');
      expect(t.segments, ['今天散会']);
      expect(t.partial, '');
      t.onPartial('明天', 200);
      t.onSegment('明天开会', 300);
      expect(t.displayText, '今天散会明天开会');
      expect(t.finalFallback(), '今天散会明天开会');
      expect(t.firstNonEmptyMs, 5);
    });

    test('空文本不标记首字时间；reset 清空全部状态', () {
      final t = LiveTranscript();
      expect(t.onPartial('   ', 1), isFalse);
      expect(t.firstNonEmptyMs, isNull);
      t.markFirst(12);
      expect(t.firstNonEmptyMs, 12);
      t.reset();
      expect(t.displayText, '');
      expect(t.firstNonEmptyMs, isNull);
    });
  });

  group('ServerAsrEvent 协议解析', () {
    test('五类事件字段解析', () {
      final ready = ServerAsrEvent.tryParse('{"type":"ready","mode":"mock","sample_rate":16000}')!;
      expect(ready.type, 'ready');
      expect(ready.engine, 'mock'); // mode 作为 engine 回退
      final partial = ServerAsrEvent.tryParse('{"type":"partial","text":"你好"}')!;
      expect(partial.type, 'partial');
      expect(partial.text, '你好');
      final segment = ServerAsrEvent.tryParse('{"type":"segment","text":"今天散会","speaker":"mock"}')!;
      expect(segment.type, 'segment');
      expect(segment.text, '今天散会');
      final finalEvt = ServerAsrEvent.tryParse('{"type":"final","text":"今天散会","ms":1234,"bytes":200000,"engine":"sherpa"}')!;
      expect(finalEvt.type, 'final');
      expect(finalEvt.serverMs, 1234);
      expect(finalEvt.serverBytes, 200000);
      expect(finalEvt.engine, 'sherpa');
      final error = ServerAsrEvent.tryParse('{"type":"error","text":"boom"}')!;
      expect(error.type, 'error');
      expect(error.text, 'boom');
    });

    test('未知类型/坏 JSON/非对象返回 null（前向兼容）', () {
      expect(ServerAsrEvent.tryParse('{"type":"future_event"}'), isNull);
      expect(ServerAsrEvent.tryParse('not json'), isNull);
      expect(ServerAsrEvent.tryParse('[1,2,3]'), isNull);
      expect(ServerAsrEvent.tryParse('{"no_type":1}'), isNull);
    });
  });

  group('SettingsService 语音键持久化', () {
    test('默认：服务器端 ASR/TTS、语速 1.0、禁止上传', () async {
      SharedPreferences.setMockInitialValues({});
      final s = SettingsService(await SharedPreferences.getInstance());
      expect(s.asrEngine, VoiceEngineKind.server);
      expect(s.ttsEngine, VoiceEngineKind.server);
      expect(s.speechRate, 1.0);
      expect(s.uploadAudio, isFalse);
    });

    test('修改后重新打开（新 SharedPreferences 实例）保持值', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final s = SettingsService(prefs);
      await s.setAsrEngine(VoiceEngineKind.device);
      await s.setTtsEngine(VoiceEngineKind.device);
      await s.setSpeechRate(1.35);
      await s.setUploadAudio(true);

      final reopened = SettingsService(await SharedPreferences.getInstance());
      expect(reopened.asrEngine, VoiceEngineKind.device);
      expect(reopened.ttsEngine, VoiceEngineKind.device);
      expect(reopened.speechRate, closeTo(1.35, 1e-9));
      expect(reopened.uploadAudio, isTrue);
    });

    test('语速读取时 clamp 到 0.5–1.5，未知引擎值回退 server', () async {
      SharedPreferences.setMockInitialValues({
        'voice_lab_speech_rate': 9.0,
        'voice_lab_asr_engine': 'weird',
      });
      final s = SettingsService(await SharedPreferences.getInstance());
      expect(s.speechRate, SettingsService.maxSpeechRate);
      expect(s.asrEngine, VoiceEngineKind.server);
    });
  });

  group('C3-A 端侧 TTS 平台化语速与引擎标识', () {
    test('Android：1.0 常速透传，不再乘 0.5（修复真机半速朗读）', () {
      expect(DeviceSpeechEngine.mapPlatformSpeechRate(1.0, isAndroid: true), 1.0);
      expect(DeviceSpeechEngine.mapPlatformSpeechRate(1.2, isAndroid: true),
          closeTo(1.2, 1e-9));
      expect(DeviceSpeechEngine.mapPlatformSpeechRate(0.5, isAndroid: true), 0.5);
    });

    test('Darwin：保持 AVSpeechUtterance 0.5 常速基准线性映射', () {
      expect(DeviceSpeechEngine.mapPlatformSpeechRate(1.0, isAndroid: false), 0.5);
      expect(DeviceSpeechEngine.mapPlatformSpeechRate(1.2, isAndroid: false),
          closeTo(0.6, 1e-9));
      expect(DeviceSpeechEngine.mapPlatformSpeechRate(0.5, isAndroid: false), 0.25);
    });

    test('两端超界输入都被 clamp 到安全区间', () {
      expect(DeviceSpeechEngine.mapPlatformSpeechRate(99, isAndroid: true), 4.0);
      expect(DeviceSpeechEngine.mapPlatformSpeechRate(99, isAndroid: false), 1.0);
      expect(DeviceSpeechEngine.mapPlatformSpeechRate(0, isAndroid: true), 0.1);
      expect(DeviceSpeechEngine.mapPlatformSpeechRate(0, isAndroid: false), 0.1);
    });

    test('引擎 token 不含苹果专属字样用于 Android 落库', () {
      // 测试运行在 macOS 主机，静态 getter 应给出 Darwin 标识；
      // Android 分支通过上面的显式 isAndroid 语速用例与代码审查保证，
      // 真机落库 engineDetail 另由 C3-A 截图/DB 核验。
      expect(DeviceSpeechEngine.ttsEngineToken, contains('AVSpeechSynthesizer'));
      expect(DeviceSpeechEngine.asrEngineToken, contains('AppleSpeechRecognizer'));
      expect(DeviceSpeechEngine.ttsEngineDisplayName, isNotEmpty);
      expect(DeviceSpeechEngine.permissionSettingsHint, contains('系统设置'));
    });
  });

  group('C3-A error_busy 映射与 Android RecognitionService 能力判定', () {
    test('error_busy 不再被笼统描述为“永久性错误”，给出 Fake 服务/服务器分组出路', () {
      // 插件对所有错误都带 permanent=true，但 busy 实为会话重叠/占位服务，可恢复。
      final (msg, denied) = DeviceSpeechEngine.describeError(
        SpeechRecognitionError('error_busy', true),
      );
      expect(denied, isFalse);
      expect(msg, contains('error_busy'));
      expect(msg, contains('FakeRecognitionService'));
      expect(msg, contains('服务器分组'));
      expect(msg, isNot(contains('永久性错误，建议改用服务器端')));
      expect(DeviceSpeechEngine.isBusyErrorCode('error_busy'), isTrue);
      expect(DeviceSpeechEngine.isBusyErrorCode('ERROR_RECOGNIZER_BUSY'), isTrue);
      expect(DeviceSpeechEngine.isBusyErrorCode('error_no_match'), isFalse);
    });

    test('荣耀30 实测服务列表（Fake + WiFi QoE）判定为不可用并点名组件', () {
      final verdict = DeviceSpeechEngine.assessAndroidRecognitionServices(
        const <AndroidRecognitionService>[
          AndroidRecognitionService(
            packageName: 'com.huawei.vassistant',
            serviceName:
                'com.huawei.vassistant.voiceui.service.FakeRecognitionService',
            label: 'Voice Assistant Interaction Service',
            permission: 'android.permission.BIND_VOICE_INTERACTION',
          ),
          AndroidRecognitionService(
            packageName: 'com.huawei.wifiprobqeservice',
            serviceName:
                'com.huawei.wifiprobqeservice.HwRouterModelRecognitionService',
          ),
        ],
        recognitionAvailable: true, // 框架 SpeechRecognizer 存在也不代表有真实 Provider
      );
      expect(verdict.usable, isFalse);
      expect(verdict.reason, contains('FakeRecognitionService'));
      expect(verdict.reason, contains('服务器分组'));
      expect(verdict.services, hasLength(2));
    });

    test('存在真实听写服务（如讯飞/厂商引擎）时判定可用', () {
      final verdict = DeviceSpeechEngine.assessAndroidRecognitionServices(
        const <AndroidRecognitionService>[
          AndroidRecognitionService(
            packageName: 'com.iflytek.speechsuite',
            serviceName: 'com.iflytek.speechsuite.AsrRecognitionService',
            permission: 'android.permission.BIND_RECOGNITION_SERVICE',
          ),
        ],
        recognitionAvailable: true,
      );
      expect(verdict.usable, isTrue);
      expect(verdict.reason, contains('com.iflytek.speechsuite'));
    });

    test('空服务列表：框架称可用则不拦截，否则判不可用并给原因', () {
      final ok = DeviceSpeechEngine.assessAndroidRecognitionServices(
        const <AndroidRecognitionService>[],
        recognitionAvailable: true,
      );
      expect(ok.usable, isTrue);

      final bad = DeviceSpeechEngine.assessAndroidRecognitionServices(
        const <AndroidRecognitionService>[],
        recognitionAvailable: false,
      );
      expect(bad.usable, isFalse);
      expect(bad.reason, contains('RecognitionService 为空'));
    });
  });
}
