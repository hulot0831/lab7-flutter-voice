import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:voice_lab/common/api_client.dart';
import 'package:voice_lab/common/api_exception.dart';
import 'package:voice_lab/main.dart';
import 'package:voice_lab/model/bench_report.dart';
import 'package:voice_lab/model/corpus.dart';
import 'package:voice_lab/model/lifelog.dart';
import 'package:voice_lab/model/meeting.dart';
import 'package:voice_lab/model/translation.dart';
import 'package:voice_lab/service/api_service.dart';
import 'package:voice_lab/service/app_state.dart';
import 'package:voice_lab/service/device_profile.dart';
import 'package:voice_lab/service/settings_service.dart';

import 'voice_fakes.dart';

/// 不依赖真实服务的假 API：五个页面 initState 的拉取全部立即返回空数据，
/// 对比报告按契约抛 400，验证“无数据空状态”。
class FakeApi extends ApiService {
  FakeApi() : super(ApiClient('http://127.0.0.1:8776'));

  @override
  Future<PageResult<Meeting>> listMeetings({String? q, int limit = 50, int offset = 0}) async =>
      const PageResult<Meeting>(items: [], count: 0);

  @override
  Future<PageResult<Translation>> listTranslations({String? q, int limit = 50, int offset = 0}) async =>
      const PageResult<Translation>(items: [], count: 0);

  @override
  Future<PageResult<Lifelog>> listLifelogs(
          {String? q, String? category, int limit = 100, int offset = 0}) async =>
      const PageResult<Lifelog>(items: [], count: 0);

  @override
  Future<LifelogStats> lifelogStats() async => const LifelogStats(items: [], count: 0);

  @override
  Future<CorpusInfo> corpus() async => CorpusInfo(
        source: '测试夹具语料',
        selfBuilt: true,
        teacherCorpus: false,
        sampleRate: 16000,
        count: 1,
        items: [
          CorpusItem(
            itemId: 'zh_01',
            scene: '会议',
            refText: '明天上午九点项目组开会',
            wavUrl: '/api/corpus/audio/zh_01.wav',
            available: true,
            bytes: 100,
            durationMs: 6250,
          ),
        ],
      );

  @override
  Future<BenchReport> benchReport({Map<String, String>? filters}) async =>
      throw ApiException(400, 'no measurements');
}

/// fake-async 测试环境下，页面 initState 触发的 Future 链需要若干帧才能
/// 完成 setState；固定推进 6 帧（每帧 50ms），避免偶发的时序断言失败。
Future<void> pumpFrames(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  test('SettingsService 地址校验与 shared_preferences 持久化', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    expect(settings.baseUrl, SettingsService.defaultBaseUrl);
    expect(SettingsService.validateBaseUrl('ftp://x'), isNotNull);
    expect(SettingsService.validateBaseUrl('http://127.0.0.1:8776/'), isNotNull);
    expect(SettingsService.validateBaseUrl('http://192.168.1.10:8776'), isNull);

    await settings.setBaseUrl('http://192.168.1.10:8776');
    final reopened = SettingsService(await SharedPreferences.getInstance());
    expect(reopened.baseUrl, 'http://192.168.1.10:8776');
  });

  testWidgets('五个底部导航均可切换并渲染对应页面骨架/空状态', (tester) async {
    // 默认 800x600 测试画布会把长页面折叠下方的懒加载子节点标记为 offstage；
    // 调大画布模拟桌面窗口，使五个页面的空状态/夹具内容都在可视区内。
    tester.view
      ..physicalSize = const Size(1400, 4200)
      ..devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    // 注入全假语音引擎，避免 widget 测试触发真实麦克风/插件通道。
    final state = AppState(settings,
        autoCheck: false, apiService: FakeApi(), engineManager: buildFakeManager(settings));

    await tester.pumpWidget(VoiceLabApp(settings: settings, appState: state));
    await pumpFrames(tester);

    // 会议页（默认）
    expect(find.text('新建会议纪要'), findsOneWidget);
    expect(find.text('生成会议纪要'), findsOneWidget);
    expect(find.text('暂无会议记录'), findsOneWidget);
    expect(find.text('会议'), findsWidgets); // 底部导航 + 可能的语义标签

    // 翻译页
    await tester.tap(find.text('翻译').first);
    await pumpFrames(tester);
    expect(find.text('文本翻译'), findsOneWidget);
    expect(find.text('立即翻译'), findsOneWidget);
    expect(find.text('中文 → English'), findsOneWidget);
    expect(find.text('暂无翻译记录'), findsOneWidget);

    // 生活页
    await tester.tap(find.text('生活').first);
    await pumpFrames(tester);
    expect(find.text('记录一句生活'), findsOneWidget);
    expect(find.text('智能整理记录'), findsOneWidget);
    expect(find.text('暂无生活记录'), findsOneWidget);

    // 对比页：默认进入“朗读对比”Tab（C2-B 四模式）。
    await tester.tap(find.text('对比').first);
    await pumpFrames(tester);
    expect(find.text('朗读对比 · 现场分次朗读'), findsOneWidget);
    expect(find.textContaining('非同音频朗读'), findsWidgets);

    // 切到“服务端跑语料”：语料夹具渲染（标题含条数与采样率）。
    // TabBarView 滑动动画为 300ms，固定推进 10 帧（500ms）确保页面稳定、
    // 按钮命中区域不再处于滑动中间态。
    await tester.tap(find.text('服务端跑语料'));
    await pumpFrames(tester, 10);
    expect(find.text('仅服务器端跑语料（1 条，16 kHz）'), findsOneWidget);
    expect(find.text('明天上午九点项目组开会'), findsWidgets);

    // 切到“报告导出”：报告 400 空状态 + 可交互报告入口。
    await tester.tap(find.text('报告导出'));
    await pumpFrames(tester, 10);
    expect(find.text('暂无对比测量数据'), findsOneWidget);
    // 空状态下仍必须提供可交互的报告入口（点击弹出真实契约说明，而非假按钮）。
    expect(find.text('报告入口 · 暂无测量数据'), findsOneWidget);
    await tester.tap(find.text('报告入口 · 暂无测量数据'));
    await pumpFrames(tester, 5);
    expect(find.text('对比报告尚未生成'), findsOneWidget);
    expect(find.textContaining('no measurements'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await pumpFrames(tester, 8);
    expect(find.text('对比报告尚未生成'), findsNothing);

    // 设置页：默认地址回填 + 待接入标注
    await tester.tap(find.text('设置').first);
    await pumpFrames(tester);
    expect(find.text('保存并检测'), findsOneWidget);
    // URL 同时出现在编辑框（EditableText）与可能的状态行中，直接校验控制器。
    final urlField = tester.widget<TextField>(find.byType(TextField).first);
    expect(urlField.controller?.text, SettingsService.defaultBaseUrl);
    expect(find.text('待接入'), findsWidgets);
  });

  testWidgets('导航栏恰好包含五个入口且顺序正确', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    final state = AppState(settings,
        autoCheck: false, apiService: FakeApi(), engineManager: buildFakeManager(settings));
    await tester.pumpWidget(VoiceLabApp(settings: settings, appState: state));
    await tester.pump();

    final nav = tester.widget<NavigationBar>(find.byType(NavigationBar));
    final labels = nav.destinations
        .map((d) => (d as NavigationDestination).label)
        .toList(growable: false);
    expect(labels, ['会议', '翻译', '生活', '对比', '设置']);
  });

  group('C3-A DeviceProfile 设备标识', () {
    test('荣耀30 HarmonyOS 4.2.0.121 形状：机型 + 鸿蒙版本 + 兼容 API', () {
      final label = DeviceProfile.composeAndroidLabel(const {
        'manufacturer': 'HUAWEI',
        'brand': 'HONOR',
        'model': 'BMH-AN10',
        'device': 'BMH-AN10',
        'androidRelease': '12',
        'sdkInt': 31,
        'incremental': '4.2.0.121(C00E112R6P4)',
        'display': 'BMH-AN10 4.2.0.121(C00E112R6P4)',
        'harmonyVersion': '4.2.0',
        'osBrand': 'harmony',
      });
      expect(label, 'HONOR BMH-AN10 · HarmonyOS 4.2.0.121（兼容 Android 12 / API 31）');
      expect(label, isNot(contains('serial')));
    });

    test('版本字段缺失时保守降级，不编造 HarmonyOS/API', () {
      expect(
        DeviceProfile.composeAndroidLabel(null),
        'Android · 设备信息待人工确认',
      );
      expect(
        DeviceProfile.composeAndroidLabel(const {'brand': 'HONOR', 'model': 'BMH-AN10'}),
        'HONOR BMH-AN10 · 系统版本待人工确认',
      );
      // 只有 Android 兼容版本时不冒充鸿蒙。
      final androidOnly = DeviceProfile.composeAndroidLabel(const {
        'manufacturer': 'HONOR',
        'brand': 'HONOR',
        'model': 'BMH-AN10',
        'androidRelease': '10',
        'sdkInt': 29,
      });
      expect(androidOnly, 'HONOR BMH-AN10 · Android 10 / API 29');
    });

    test('extractFullVersion 识别四段构建号', () {
      expect(DeviceProfile.extractFullVersion('BMH-AN10 4.2.0.121(C00E112)'), '4.2.0.121');
      expect(DeviceProfile.extractFullVersion('4.2.0'), isNull);
      expect(DeviceProfile.extractFullVersion(null), isNull);
    });

    test('手动更正持久化，清空后回到自动识别', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = SettingsService(prefs);
      final profile = DeviceProfile(settings);
      expect(profile.hasOverride, isFalse);
      expect(profile.effectiveLabel, contains('voice_lab C3-A'));

      await profile.saveOverride('荣耀30 BMH-AN10 · HarmonyOS 4.2.0.121（兼容 API 31）');
      expect(profile.hasOverride, isTrue);
      expect(profile.effectiveLabel, contains('HarmonyOS 4.2.0.121'));
      // 重新从同一 prefs 读取，模拟重启。
      final reopened = DeviceProfile(SettingsService(prefs));
      expect(reopened.effectiveLabel, contains('荣耀30'));

      await reopened.saveOverride('  ');
      expect(reopened.hasOverride, isFalse);
    });
  });

  group('C3-B DeviceProfile iOS 标识', () {
    test('iPhone 15（iPhone15,4）营销名 + 系统版本形状', () {
      final label = DeviceProfile.composeIosLabel(const {
        'platform': 'ios',
        'machine': 'iPhone15,4',
        'model': 'iPhone',
        'systemName': 'iOS',
        'systemVersion': '18.2',
      });
      expect(label, 'iPhone 15（iPhone15,4） · iOS 18.2');
    });

    test('iPhone 15 Pro Max（iPhone16,2）映射', () {
      final label = DeviceProfile.composeIosLabel(const {
        'machine': 'iPhone16,2',
        'model': 'iPhone',
        'systemName': 'iOS',
        'systemVersion': '26.1',
      });
      expect(label, contains('iPhone 15 Pro Max（iPhone16,2）'));
      expect(label, contains('iOS 26.1'));
    });

    test('未收录机型原样显示 machine，不编造营销名', () {
      final label = DeviceProfile.composeIosLabel(const {
        'machine': 'iPhone17,9',
        'model': 'iPhone',
        'systemName': 'iOS',
        'systemVersion': '27.0',
      });
      expect(label, 'iPhone17,9 · iOS 27.0');
      expect(label, isNot(contains('iPhone 15')));
    });

    test('null 与字段缺失时保守降级', () {
      expect(DeviceProfile.composeIosLabel(null), 'iOS · 设备信息待人工确认');
      final noMachine = DeviceProfile.composeIosLabel(const {
        'model': 'iPhone',
        'systemName': 'iOS',
      });
      expect(noMachine, contains('iPhone'));
      expect(noMachine, contains('系统版本待人工确认'));
      final empty = DeviceProfile.composeIosLabel(const {});
      expect(empty, 'iOS 设备 · 系统版本待人工确认');
    });

    test('即使通道误传设备名/UDID，标签也绝不包含', () {
      final label = DeviceProfile.composeIosLabel(const {
        'machine': 'iPhone15,4',
        'model': 'iPhone',
        'systemName': 'iOS',
        'systemVersion': '18.2',
        'name': '张三的 iPhone',
        'identifierForVendor': 'E1A2-SECRET-UUID',
        'udid': '00008120-001C',
      });
      expect(label, isNot(contains('张三')));
      expect(label, isNot(contains('E1A2-SECRET')));
      expect(label, isNot(contains('00008120')));
      expect(label, 'iPhone 15（iPhone15,4） · iOS 18.2');
    });
  });

  group('C3-B D1 严格同音频卡片 iOS 平台文案', () {
    testWidgets('iOS 下不显示荣耀/adb reverse 文案，门禁开启后展示实际 baseUrl 与 Wi-Fi 链路',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      tester.view
        ..physicalSize = const Size(390, 844)
        ..devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 预设上传门禁已由用户手动开启（与设置页同一个持久化键）。
      SharedPreferences.setMockInitialValues({'voice_lab_upload_audio': true});
      final prefs = await SharedPreferences.getInstance();
      final settings = SettingsService(prefs);
      final state = AppState(settings,
          autoCheck: false, apiService: FakeApi(), engineManager: buildFakeManager(settings));

      await tester.pumpWidget(VoiceLabApp(settings: settings, appState: state));
      await pumpFrames(tester, 8);

      await tester.tap(find.text('对比').first);
      await pumpFrames(tester, 6);
      await tester.tap(find.text('服务端跑语料').first);
      await pumpFrames(tester, 10);

      final iosChip =
          find.textContaining('iOS 系统 speech_to_text 不支持外部 PCM 喂入');
      for (var i = 0; i < 10 && iosChip.evaluate().isEmpty; i++) {
        await tester.dragFrom(const Offset(195, 520), const Offset(0, -180));
        await pumpFrames(tester, 3);
      }
      expect(iosChip, findsOneWidget);
      expect(find.textContaining('荣耀30 仅 FakeRecognitionService'), findsNothing);

      final iosGrant = find.textContaining('iOS 真机不使用 adb reverse');
      expect(iosGrant, findsOneWidget);
      expect(find.textContaining('http://127.0.0.1:8776'), findsWidgets);
      expect(find.textContaining('127.0.0.1:8777'), findsNothing);
      expect(find.textContaining('经 adb reverse'), findsNothing);

      final gateSwitch = find.byType(Switch);
      expect(gateSwitch, findsOneWidget);
      expect(tester.widget<Switch>(gateSwitch).value, isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  for (final width in [360.0, 390.0]) {
    testWidgets('C3-A 小屏 ${width.toInt()}dp：五页与对比四个子页滚动无溢出，设备标识可更正保存',
        (tester) async {
      tester.view
        ..physicalSize = Size(width, 800)
        ..devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = SettingsService(prefs);
      final state = AppState(settings,
          autoCheck: false, apiService: FakeApi(), engineManager: buildFakeManager(settings));

      await tester.pumpWidget(VoiceLabApp(settings: settings, appState: state));
      await pumpFrames(tester);
      expect(tester.takeException(), isNull);

      // 在屏幕中下部做两次上滑 + 一次回拉，覆盖各页 Scrollable 内容，
      // 垂直拖动不会触发按钮点击或 Switch/Slider 的水平手势。
      Future<void> scrollAround() async {
        await tester.dragFrom(Offset(width / 2, 430), const Offset(0, -240));
        await pumpFrames(tester, 3);
        await tester.dragFrom(Offset(width / 2, 430), const Offset(0, -240));
        await pumpFrames(tester, 3);
        await tester.dragFrom(Offset(width / 2, 430), const Offset(0, 260));
        await pumpFrames(tester, 3);
      }

      // 会议页（默认）
      await scrollAround();
      expect(tester.takeException(), isNull);

      for (final tab in ['翻译', '生活', '对比', '设置']) {
        await tester.tap(find.text(tab).first);
        await pumpFrames(tester, 6);
        await scrollAround();
        expect(tester.takeException(), isNull, reason: '$tab 页在 ${width.toInt()}dp 宽出现布局异常');
      }

      // 对比页四个子页签都要在窄屏完成渲染与滚动。
      await tester.tap(find.text('对比').first);
      await pumpFrames(tester, 6);
      for (final sub in ['朗读对比', 'TTS 对比', '服务端跑语料', '报告导出']) {
        await tester.tap(find.text(sub).first);
        await pumpFrames(tester, 10);
        await scrollAround();
        expect(tester.takeException(), isNull,
            reason: '对比子页「$sub」在 ${width.toInt()}dp 宽出现布局异常');
      }

      // 设置页：滚动到设备标识卡片，模拟用户确认/更正并保存（C3-A 手动路径）。
      await tester.tap(find.text('设置').first);
      await pumpFrames(tester, 6);
      final deviceField = find.byWidgetPredicate(
        (w) => w is TextField && (w.decoration?.labelText ?? '').contains('设备标识'),
      );
      await tester.ensureVisible(deviceField);
      await pumpFrames(tester, 4);
      expect(deviceField, findsOneWidget);
      await tester.enterText(
          deviceField, '荣耀30 BMH-AN10 · HarmonyOS 4.2.0.121（兼容 Android 12 / API 31）');
      await pumpFrames(tester, 2);
      final saveBtn = find.text('确认并保存');
      await tester.ensureVisible(saveBtn);
      await pumpFrames(tester, 2);
      await tester.tap(saveBtn);
      await pumpFrames(tester, 4);
      expect(settings.deviceLabelOverride, contains('HarmonyOS 4.2.0.121'));
      expect(tester.takeException(), isNull);

      // 保存后整页再滚动一遍，确认 SnackBar/键盘收起后无溢出。
      await scrollAround();
      expect(tester.takeException(), isNull);
    });
  }
}
