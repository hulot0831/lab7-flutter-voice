/// C2-A 语音 Widget 测试（假引擎 + 假 API，无真实麦克风/网络）：
///  1. 会议页 VoiceRecordPanel：隐私拦截对话框 → 显式开启上传 → 开始 →
///     partial/segment 实时渲染 → 停止 → 转写回填到可编辑文本框 + 指标行；
///  2. 设置页：ASR/TTS 分段切换、端侧不可用回退提示、隐私开关与持久化；
///  3. SpeakButton：点击调用 TTS 并展示计时指标。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:voice_lab/components/voice_widgets.dart';
import 'package:voice_lab/main.dart';
import 'package:voice_lab/service/app_state.dart';
import 'package:voice_lab/service/settings_service.dart';
import 'package:voice_lab/service/voice/speech_models.dart';

import 'voice_fakes.dart';
import 'widget_test.dart' show FakeApi;

Future<void> _pumpFrames(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('会议录音面板：隐私引导→开始→实时转写→停止回填文本与指标', (tester) async {
    tester.view
      ..physicalSize = const Size(1400, 4200)
      ..devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    final server = FakeVoiceEngine(kind: VoiceEngineKind.server, finalText: '明天九点项目组开会');
    final recorder = FakeAudioRecorder();
    final manager = buildFakeManager(settings, server: server, recorder: recorder);
    final state = AppState(settings,
        autoCheck: false, apiService: FakeApi(), engineManager: manager);

    await tester.pumpWidget(VoiceLabApp(settings: settings, appState: state));
    await _pumpFrames(tester);

    // 会议页存在录音面板与开始按钮。
    expect(find.text('会议录音实时转写（中文）'), findsOneWidget);
    expect(find.text('开始语音输入'), findsOneWidget);

    // 默认禁止上传 + 服务器生效：点击开始必须先出现隐私引导，且尚未启动会话。
    await tester.tap(find.text('开始语音输入'));
    await _pumpFrames(tester, 3);
    expect(find.text('录音上传当前被禁止'), findsOneWidget);
    expect(server.startCount, 0);

    // 显式选择“开启上传并开始”——不提供任何绕过路径。
    await tester.tap(find.text('开启上传并开始'));
    await _pumpFrames(tester);
    expect(settings.uploadAudio, isTrue);
    expect(server.startCount, 1);
    expect(recorder.startCount, 1);
    expect(find.text('停止并识别'), findsOneWidget);

    // 服务端事件驱动实时转写（与面板同源，不重复拼接）。
    server.emitPartial('明天九点');
    await tester.pump();
    expect(find.text('明天九点'), findsOneWidget);
    server.emitSegment('明天九点项目组开会');
    await tester.pump();
    expect(find.text('明天九点项目组开会'), findsOneWidget);

    // 停止：假录音器返回空完整 PCM，假服务器返回 final 文本。
    await tester.tap(find.text('停止并识别'));
    await _pumpFrames(tester);

    final fields = tester.widgetList<TextField>(find.byType(TextField));
    final transcriptField = fields.firstWhere(
      (f) => (f.decoration?.labelText ?? '').contains('会议转写'),
    );
    expect(transcriptField.controller?.text, '明天九点项目组开会');
    expect(find.textContaining('转写已填入输入框'), findsOneWidget);
    expect(find.textContaining('ASR[VoiceEngineKind.server'), findsOneWidget);
    expect(find.textContaining('pcm=0B'), findsOneWidget);

    // 放完 SnackBar 定时器，避免测试结束时仍有 pending timer。
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('设置页：引擎分段切换、回退提示、隐私开关持久化', (tester) async {
    tester.view
      ..physicalSize = const Size(1400, 4200)
      ..devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    // 默认 fake device：ASR/TTS 均探测不可用 → 选择端侧即应显示回退。
    final manager = buildFakeManager(settings);
    final state = AppState(settings,
        autoCheck: false, apiService: FakeApi(), engineManager: manager);

    await tester.pumpWidget(VoiceLabApp(settings: settings, appState: state));
    await _pumpFrames(tester);

    await tester.tap(find.text('设置').first);
    await _pumpFrames(tester);

    expect(find.text('语音引擎与隐私（C2-A）'), findsOneWidget);
    expect(find.text('允许上传录音到服务器识别'), findsOneWidget);

    // ASR 切到端侧（两个“端侧系统语音”分段中的第一个属于 ASR 卡片）。
    await tester.tap(find.text('端侧系统语音').first);
    await _pumpFrames(tester);
    expect(settings.asrEngine, VoiceEngineKind.device);
    expect(manager.asrPref, VoiceEngineKind.device);
    expect(manager.effectiveAsr, VoiceEngineKind.server, reason: '假端侧不可用，应回退服务器');
    expect(find.textContaining('当前自动回退到服务器端'), findsOneWidget);

    // 打开隐私上传开关。
    await tester.tap(find.byType(SwitchListTile));
    await _pumpFrames(tester);
    expect(settings.uploadAudio, isTrue);
    expect(find.textContaining('录音上传=允许'), findsOneWidget); // 底部生效汇总行

    // TTS 切到端侧（第二个分段）。
    await tester.tap(find.text('端侧系统语音').last);
    await _pumpFrames(tester);
    expect(settings.ttsEngine, VoiceEngineKind.device);
    expect(manager.effectiveTts, VoiceEngineKind.server);

    // 实际生效汇总行如实展示“生效服务器 / 偏好端侧”。
    expect(find.textContaining('ASR=服务器端（偏好 端侧）'), findsOneWidget);
    expect(find.textContaining('TTS=服务器端（偏好 端侧）'), findsOneWidget);

    // 模拟重启：用同一 mock 存储新建 SettingsService，偏好保持。
    final reopened = SettingsService(await SharedPreferences.getInstance());
    expect(reopened.asrEngine, VoiceEngineKind.device);
    expect(reopened.ttsEngine, VoiceEngineKind.device);
    expect(reopened.uploadAudio, isTrue);
  });

  testWidgets('SpeakButton：点击调用服务器 TTS 并显示指标行', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    final server = FakeVoiceEngine(kind: VoiceEngineKind.server);
    final manager = buildFakeManager(settings, server: server);
    final state = AppState(settings,
        autoCheck: false, apiService: FakeApi(), engineManager: manager);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SpeakButton(state: state, text: '你好，这是朗读测试', languageTag: 'zh-CN'),
      ),
    ));

    expect(find.text('朗读'), findsOneWidget);
    await tester.tap(find.text('朗读'));
    await _pumpFrames(tester, 4);

    expect(server.speakCount, 1);
    expect(server.speakTexts.single, '你好，这是朗读测试');
    expect(server.speakLangs.single, 'zh-CN');
    expect(find.textContaining('TTS[VoiceEngineKind.server'), findsOneWidget);
    expect(find.textContaining('play=12ms'), findsOneWidget);
  });
}
