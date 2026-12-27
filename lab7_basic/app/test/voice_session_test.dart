/// C2-A 引擎管理 + VoiceSession 行为测试（全假件，无麦克风/网络/插件）：
///  - 端侧不可用 → effective* 回退服务器，且回退结果显式标记 fellBack；
///  - 隐私开关关闭时服务器会话被硬门禁拦截（WS/录音器零调用，不允许绕过）；
///  - 服务器会话事件回调 → 实时转写；stop 汇总 PCM/上行/时长/首字指标；
///  - 端侧会话不启动录音器、不上行 PCM；
///  - TTS 按生效引擎分发，回退时结果带 FALLBACK 标记；语速 clamp 与持久化。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voice_lab/service/settings_service.dart';
import 'package:voice_lab/service/voice/speech_engine.dart';
import 'package:voice_lab/service/voice/speech_models.dart';
import 'package:voice_lab/service/voice/voice_session.dart';

import 'voice_fakes.dart';

/// stopAsr 永不完成的端侧假引擎，用于验证 VoiceSession 看门狗能强制收口。
class HangStopDeviceEngine extends FakeVoiceEngine {
  HangStopDeviceEngine()
      : super(
          kind: VoiceEngineKind.device,
          supportsPcmInput: false,
          asrAvailable: true,
        );

  final Completer<AsrTranscript> hang = Completer<AsrTranscript>();

  @override
  Future<AsrTranscript> stopAsr() => hang.future;
}

void main() {
  late SettingsService settings;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    settings = SettingsService(await SharedPreferences.getInstance());
  });

  group('EngineManager 引擎选择与回退', () {
    test('默认偏好服务器端，即使端侧不可用也不回退', () async {
      final m = buildFakeManager(settings);
      await m.refreshDeviceProbe();
      expect(m.asrPref, VoiceEngineKind.server);
      expect(m.ttsPref, VoiceEngineKind.server);
      expect(m.effectiveAsr, VoiceEngineKind.server);
      expect(m.effectiveTts, VoiceEngineKind.server);
      expect(m.asrFallbackActive, isFalse);
      m.dispose();
    });

    test('偏好端侧但探测不可用：effective 回退服务器并给出原因', () async {
      final device = FakeVoiceEngine(
        kind: VoiceEngineKind.device,
        supportsPcmInput: false,
        asrAvailable: false,
        ttsAvailable: false,
        asrDetailText: 'speech_to_text: not available on this host',
        ttsDetailText: 'flutter_tts: no zh-CN voice',
      );
      final m = buildFakeManager(settings, device: device);
      await m.setAsrPref(VoiceEngineKind.device);
      await m.setTtsPref(VoiceEngineKind.device);

      expect(m.asrFallbackActive, isTrue);
      expect(m.ttsFallbackActive, isTrue);
      expect(m.effectiveAsr, VoiceEngineKind.server);
      expect(m.effectiveTts, VoiceEngineKind.server);
      expect(m.asrFallbackReason, 'speech_to_text: not available on this host');
      expect(m.ttsFallbackReason, 'flutter_tts: no zh-CN voice');
      m.dispose();
    });

    test('端侧探测可用时生效引擎为端侧，不回退', () async {
      final device = FakeVoiceEngine(
        kind: VoiceEngineKind.device,
        supportsPcmInput: false,
        asrAvailable: true,
        ttsAvailable: true,
      );
      final m = buildFakeManager(settings, device: device);
      await m.refreshDeviceProbe();
      await m.setAsrPref(VoiceEngineKind.device);
      await m.setTtsPref(VoiceEngineKind.device);
      expect(m.effectiveAsr, VoiceEngineKind.device);
      expect(m.effectiveTts, VoiceEngineKind.device);
      expect(m.asrFallbackActive, isFalse);
      expect(device.probeAsrCount, greaterThanOrEqualTo(1));
      m.dispose();
    });

    test('语速 clamp 到 0.5–1.5 并持久化', () async {
      final m = buildFakeManager(settings);
      await m.setSpeechRate(2.0);
      expect(m.speechRate, SettingsService.maxSpeechRate);
      expect(settings.speechRate, SettingsService.maxSpeechRate);
      await m.setSpeechRate(0.1);
      expect(m.speechRate, SettingsService.minSpeechRate);
      m.dispose();
    });
  });

  group('VoiceSession 隐私硬门禁', () {
    test('禁止上传 + 服务器生效：start 被拦截，引擎与录音器零调用', () async {
      expect(settings.uploadAudio, isFalse); // 默认禁止
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server);
      final recorder = FakeAudioRecorder();
      final m = buildFakeManager(settings, server: server, recorder: recorder);
      final session = VoiceSession(m);

      final ok = await session.start();
      expect(ok, isFalse);
      expect(session.status, VoiceStatus.error);
      expect(session.errorMessage, contains('隐私'));
      expect(server.startCount, 0);
      expect(recorder.startCount, 0);
      expect(server.uploaded, 0);
      session.dispose();
      m.dispose();
    });

    test('禁止上传 + 端侧回退到服务器：同样不得借回退绕过隐私', () async {
      final device = FakeVoiceEngine(
        kind: VoiceEngineKind.device,
        supportsPcmInput: false,
        asrAvailable: false,
        ttsAvailable: false,
      );
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server);
      final recorder = FakeAudioRecorder();
      final m = buildFakeManager(settings, server: server, device: device, recorder: recorder);
      await m.setAsrPref(VoiceEngineKind.device); // 自动探测→不可用→回退服务器
      expect(m.effectiveAsr, VoiceEngineKind.server);
      expect(m.asrFallbackActive, isTrue);

      final session = VoiceSession(m);
      final ok = await session.start();
      expect(ok, isFalse);
      expect(session.errorMessage, contains('隐私'));
      expect(server.startCount, 0, reason: '回退后的服务器会话同样受隐私开关约束');
      expect(recorder.startCount, 0);
      session.dispose();
      m.dispose();
    });

    test('服务器模式麦克风权限拒绝：不建立 WS/不启动录音器，并进入权限错误态', () async {
      await settings.setUploadAudio(true); // 已允许上传，但系统麦克风仍可拒绝
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server);
      final recorder = FakeAudioRecorder()..permissionGranted = false;
      final m = buildFakeManager(settings, server: server, recorder: recorder);
      final session = VoiceSession(m);

      final ok = await session.start();
      expect(ok, isFalse);
      expect(session.status, VoiceStatus.error);
      expect(session.permissionDenied, isTrue);
      expect(session.errorMessage, contains('麦克风'));
      expect(recorder.permissionCheckCount, 1);
      expect(server.startCount, 0, reason: '权限拒绝时不应建立 /ws/asr');
      expect(recorder.startCount, 0);
      session.dispose();
      m.dispose();
    });
  });

  group('VoiceSession 服务器流式会话', () {
    test('事件驱动实时转写；stop 汇总文本/字节/时长，且不走端侧', () async {
      await settings.setUploadAudio(true); // 显式授权
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server, finalText: '今天散会');
      final recorder = FakeAudioRecorder()
        ..framesOnStart = <Uint8List>[Uint8List(640), Uint8List(640)]
        ..framesOnStop = <Uint8List>[Uint8List(80)]
        ..pcmOnStop = Uint8List(1360);
      final device = FakeVoiceEngine(kind: VoiceEngineKind.device, supportsPcmInput: false);
      final m = buildFakeManager(settings, server: server, device: device, recorder: recorder);
      final session = VoiceSession(m);

      final started = await session.start(localeId: 'zh_CN');
      expect(started, isTrue);
      expect(session.status, VoiceStatus.recording);
      expect(server.startCount, 1);
      expect(server.lastLocale, 'zh_CN');
      expect(recorder.startCount, 1);
      expect(device.startCount, 0);

      // 模拟服务端事件顺序：ready 后 partial 被 segment 定稿。
      server.emitReady();
      server.emitPartial('今天');
      expect(session.liveText, '今天');
      server.emitSegment('今天散会');
      expect(session.liveText, '今天散会');
      expect(session.transcript.segments, ['今天散会']);
      expect(session.transcript.partial, '');

      final result = await session.stop();
      expect(result, isNotNull);
      expect(result!.text, '今天散会');
      expect(result.kind, VoiceEngineKind.server);
      expect(result.engineDetail, 'fake-server-engine');
      expect(result.fellBack, isFalse);
      expect(result.pcmBytes, 1360);
      expect(result.uploadedBytes, 1360); // 2*640 + 80 余帧 flush
      expect(result.audioMs, 1360 ~/ 32); // 42
      expect(result.firstNonEmptyMs, isNotNull);
      expect(result.totalMs, greaterThanOrEqualTo(0));
      expect(recorder.stopCount, 1);
      expect(server.stopCount, 1);
      expect(device.stopCount, 0);
      expect(session.status, VoiceStatus.idle);
      expect(session.lastResult, same(result));
      session.dispose();
      m.dispose();
    });

    test('端侧不可用回退服务器时，结果显式标记 fellBack 与原因', () async {
      await settings.setUploadAudio(true);
      final device = FakeVoiceEngine(
        kind: VoiceEngineKind.device,
        supportsPcmInput: false,
        asrAvailable: false,
        asrDetailText: 'device unavailable for test',
      );
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server, finalText: '回退识别');
      final recorder = FakeAudioRecorder()..pcmOnStop = Uint8List(640);
      final m = buildFakeManager(settings, server: server, device: device, recorder: recorder);
      await m.setAsrPref(VoiceEngineKind.device);
      expect(m.asrFallbackActive, isTrue);

      final session = VoiceSession(m);
      expect(await session.start(), isTrue);
      final result = await session.stop();
      expect(result, isNotNull);
      expect(result!.kind, VoiceEngineKind.server, reason: '实际会话走服务器');
      expect(result.fellBack, isTrue);
      expect(result.fallbackReason, 'device unavailable for test');
      expect(result.metricsLine, contains('FALLBACK(device unavailable for test)'));
      session.dispose();
      m.dispose();
    });
  });

  group('VoiceSession 端侧会话', () {
    test('端侧可用时不启动录音器、不上行 PCM，结果 kind=device', () async {
      // 注意：隐私开关保持关闭，端侧路径不应被隐私门禁拦截。
      final device = FakeVoiceEngine(
        kind: VoiceEngineKind.device,
        supportsPcmInput: false,
        asrAvailable: true,
        finalText: 'hello meeting',
        finalEngineDetail: 'Apple Speech (en-US)',
      );
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server);
      final recorder = FakeAudioRecorder();
      final m = buildFakeManager(settings, server: server, device: device, recorder: recorder);
      await m.refreshDeviceProbe();
      await m.setAsrPref(VoiceEngineKind.device);
      expect(m.effectiveAsr, VoiceEngineKind.device);

      final session = VoiceSession(m);
      expect(await session.start(localeId: 'en_US'), isTrue);
      expect(device.startCount, 1);
      expect(device.lastLocale, 'en_US');
      expect(recorder.startCount, 0, reason: '端侧识别独占麦克风，不再开 PCM 录音器');
      expect(server.startCount, 0);
      expect(server.fedLengths, isEmpty);

      device.emitPartial('hello');
      final result = await session.stop();
      expect(result!.text, 'hello meeting');
      expect(result.kind, VoiceEngineKind.device);
      expect(result.engineDetail, 'Apple Speech (en-US)');
      expect(result.pcmBytes, isNull);
      expect(result.uploadedBytes, isNull);
      expect(result.audioMs, isNull);
      expect(result.fellBack, isFalse);
      expect(recorder.stopCount, 0);
      session.dispose();
      m.dispose();
    });

    test('cancel 会清理会话且不产出结果', () async {
      await settings.setUploadAudio(true);
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server);
      final recorder = FakeAudioRecorder();
      final m = buildFakeManager(settings, server: server, recorder: recorder);
      final session = VoiceSession(m);
      expect(await session.start(), isTrue);
      await session.cancel();
      expect(session.status, VoiceStatus.idle);
      expect(session.lastResult, isNull);
      expect(recorder.cancelCount, 1);
      expect(server.cancelCount, 1);
      session.dispose();
      m.dispose();
    });

    test('端侧空 final：stop 返回 null 并进入可恢复错误态，随后可直接开始下一条', () async {
      final device = FakeVoiceEngine(
        kind: VoiceEngineKind.device,
        supportsPcmInput: false,
        asrAvailable: true,
        finalText: '', // 模拟荣耀30 Fake 服务/无声：插件无 final 文本
      );
      final m = buildFakeManager(settings, device: device);
      final session = VoiceSession(m);

      expect(await session.start(engineOverride: VoiceEngineKind.device), isTrue);
      final r1 = await session.stop();
      expect(r1, isNull, reason: '空文本不得包装成可提交的 AsrResult');
      expect(session.status, VoiceStatus.error);
      expect(session.isBusy, isFalse);
      expect(session.errorMessage, contains('空'));
      expect(device.cancelCount, greaterThanOrEqualTo(1), reason: '空结果也要清理识别会话');

      // 状态已收口：同一 session 无需重建即可继续下一条（修复“失败后无法继续”）。
      device.finalText = '第二条有效朗读';
      expect(await session.start(engineOverride: VoiceEngineKind.device), isTrue);
      final r2 = await session.stop();
      expect(r2, isNotNull);
      expect(r2!.text, '第二条有效朗读');
      expect(r2.kind, VoiceEngineKind.device);
      expect(session.status, VoiceStatus.idle);
      session.dispose();
      m.dispose();
    });

    test('底层 stopAsr 永久挂起：看门狗超时后状态收敛到 error 且可再次开始', () async {
      final device = HangStopDeviceEngine();
      final m = buildFakeManager(settings, device: device);
      final session = VoiceSession(
        m,
        stopWatchdog: const Duration(milliseconds: 300),
        teardownCallTimeout: const Duration(milliseconds: 200),
      );

      expect(await session.start(engineOverride: VoiceEngineKind.device), isTrue);
      final sw = Stopwatch()..start();
      final r = await session.stop();
      sw.stop();

      expect(r, isNull);
      expect(session.status, VoiceStatus.error);
      expect(session.isBusy, isFalse, reason: '看门狗必须解除 stopping，按钮不再卡死');
      expect(session.errorMessage, contains('超时'));
      expect(sw.elapsed, lessThan(const Duration(seconds: 3)),
          reason: '不得无限等待挂起的插件 Future');
      expect(device.cancelCount, greaterThanOrEqualTo(1), reason: '超时后仍尽力 cancel 释放');

      // 挂起的旧调用被遗弃后，新会话仍可启动（假引擎 startAsr 正常）。
      expect(await session.start(engineOverride: VoiceEngineKind.device), isTrue);
      session.dispose();
      m.dispose();
    });
  });

  group('EngineManager.speak 分发与 TTS 回退', () {
    test('默认走服务器，语言标签与语速透传', () async {
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server);
      final m = buildFakeManager(settings, server: server);
      final r = await m.speak('你好', languageTag: 'zh-CN');
      expect(server.speakCount, 1);
      expect(server.speakTexts.single, '你好');
      expect(server.speakLangs.single, 'zh-CN');
      expect(r.kind, VoiceEngineKind.server);
      expect(r.fellBack, isFalse);
      m.dispose();
    });

    test('端侧偏好但 TTS 不可用：服务器朗读且结果标记 FALLBACK', () async {
      final device = FakeVoiceEngine(
        kind: VoiceEngineKind.device,
        ttsAvailable: false,
        ttsDetailText: 'flutter_tts unavailable',
      );
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server);
      final m = buildFakeManager(settings, server: server, device: device);
      await m.setTtsPref(VoiceEngineKind.device);
      expect(m.ttsFallbackActive, isTrue);

      final r = await m.speak('Good morning', languageTag: 'en-US');
      expect(server.speakCount, 1);
      expect(server.speakLangs.single, 'en-US');
      expect(r.kind, VoiceEngineKind.server);
      expect(r.fellBack, isTrue);
      expect(r.fallbackReason, 'flutter_tts unavailable');
      expect(r.metricsLine, contains('FALLBACK'));
      m.dispose();
    });

    test('端侧可用时走端侧，服务器零调用', () async {
      final device = FakeVoiceEngine(kind: VoiceEngineKind.device, ttsAvailable: true);
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server);
      final m = buildFakeManager(settings, server: server, device: device);
      await m.refreshDeviceProbe();
      await m.setTtsPref(VoiceEngineKind.device);

      final r = await m.speak('朗读测试', languageTag: 'zh-CN');
      expect(device.speakCount, 1);
      expect(server.speakCount, 0);
      expect(r.kind, VoiceEngineKind.device);
      expect(r.fellBack, isFalse);
      m.dispose();
    });

    test('空文本抛 ArgumentError，不调用引擎', () async {
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server);
      final m = buildFakeManager(settings, server: server);
      expect(() => m.speak('   ', languageTag: 'zh-CN'), throwsArgumentError);
      expect(server.speakCount, 0);
      m.dispose();
    });

    test('stopSpeaking 同时通知两个引擎停止（防止重叠播放）', () async {
      final server = FakeVoiceEngine(kind: VoiceEngineKind.server);
      final device = FakeVoiceEngine(kind: VoiceEngineKind.device);
      final m = buildFakeManager(settings, server: server, device: device);
      await m.stopSpeaking();
      expect(server.stopSpeakCount, 1);
      expect(device.stopSpeakCount, 1);
      expect(m.speaking, isFalse);
      m.dispose();
    });
  });
}
