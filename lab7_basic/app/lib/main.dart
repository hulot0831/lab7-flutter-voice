import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pages/home_shell.dart';
import 'service/app_state.dart';
import 'service/settings_service.dart';
import 'service/voice/speech_models.dart';

/// C2-A Voice Lab：会议 / 翻译 / 生活 / 对比 / 设置 五个正式页面 + 语音能力。
/// 支持命令行参数（自动化截图/测试用）：
///   --initial-tab=0..4   启动时选中指定页
///   --server-url=http://127.0.0.1:8776   覆盖并持久化服务器地址
///   --asr-engine=server|device           覆盖并持久化 ASR 引擎偏好
///   --tts-engine=server|device           覆盖并持久化 TTS 引擎偏好
///   --upload-audio=1|0                   覆盖并持久化录音上传隐私开关
///   --speech-rate=0.5..1.5               覆盖并持久化语速
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  var initialTab = 0;
  String? serverUrl;
  String? asrEngine;
  String? ttsEngine;
  bool? uploadAudio;
  double? speechRate;
  for (final a in args) {
    if (a.startsWith('--initial-tab=')) {
      initialTab = int.tryParse(a.substring('--initial-tab='.length)) ?? 0;
    } else if (a.startsWith('--server-url=')) {
      serverUrl = a.substring('--server-url='.length);
    } else if (a.startsWith('--asr-engine=')) {
      asrEngine = a.substring('--asr-engine='.length);
    } else if (a.startsWith('--tts-engine=')) {
      ttsEngine = a.substring('--tts-engine='.length);
    } else if (a.startsWith('--upload-audio=')) {
      uploadAudio = a.substring('--upload-audio='.length) == '1' ||
          a.substring('--upload-audio='.length).toLowerCase() == 'true';
    } else if (a.startsWith('--speech-rate=')) {
      speechRate = double.tryParse(a.substring('--speech-rate='.length));
    }
  }

  final prefs = await SharedPreferences.getInstance();
  final settings = SettingsService(prefs);
  if (serverUrl != null && serverUrl.trim().isNotEmpty) {
    await settings.setBaseUrl(serverUrl);
  }
  if (asrEngine == 'server' || asrEngine == 'device') {
    await settings.setAsrEngine(VoiceEngineKindX.fromWire(asrEngine));
  }
  if (ttsEngine == 'server' || ttsEngine == 'device') {
    await settings.setTtsEngine(VoiceEngineKindX.fromWire(ttsEngine));
  }
  if (uploadAudio != null) {
    await settings.setUploadAudio(uploadAudio);
  }
  if (speechRate != null) {
    await settings.setSpeechRate(speechRate);
  }

  runApp(VoiceLabApp(settings: settings, initialTab: initialTab));
}

class VoiceLabApp extends StatefulWidget {
  final SettingsService settings;
  final int initialTab;

  /// 测试可注入预置 AppState（避免真实网络与 SharedPreferences 通道）。
  final AppState? appState;

  const VoiceLabApp({
    super.key,
    required this.settings,
    this.initialTab = 0,
    this.appState,
  });

  @override
  State<VoiceLabApp> createState() => _VoiceLabAppState();
}

class _VoiceLabAppState extends State<VoiceLabApp> {
  late final AppState state = widget.appState ?? AppState(widget.settings);

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF2563EB),
      primary: const Color(0xFF2563EB),
    );
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        return MaterialApp(
          title: 'Voice Lab',
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: scheme,
            scaffoldBackgroundColor: const Color(0xFFF4F6FB),
            appBarTheme: const AppBarTheme(
              backgroundColor: Colors.white,
              surfaceTintColor: Colors.white,
              elevation: 0,
              scrolledUnderElevation: 0.5,
              titleTextStyle: TextStyle(
                color: Color(0xFF1E293B),
                fontSize: 19,
                fontWeight: FontWeight.w800,
              ),
              iconTheme: IconThemeData(color: Color(0xFF1E293B)),
            ),
            cardTheme: CardThemeData(
              color: Colors.white,
              elevation: 0,
              margin: EdgeInsets.zero,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: Color(0xFFE6EAF2)),
              ),
            ),
            inputDecorationTheme: InputDecorationTheme(
              filled: true,
              fillColor: const Color(0xFFF2F5FB),
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: Color(0xFFD8DFEC)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: Color(0xFFD8DFEC)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: scheme.primary, width: 1.6),
              ),
            ),
            filledButtonTheme: FilledButtonThemeData(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 48),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
            ),
            navigationBarTheme: NavigationBarThemeData(
              backgroundColor: Colors.white,
              indicatorColor: const Color(0xFFE2EBFD),
              labelTextStyle: WidgetStateProperty.resolveWith((states) {
                final selected = states.contains(WidgetState.selected);
                return TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                  color: selected ? const Color(0xFF1D4ED8) : const Color(0xFF64748B),
                );
              }),
              iconTheme: WidgetStateProperty.resolveWith((states) {
                final selected = states.contains(WidgetState.selected);
                return IconThemeData(
                  color: selected ? const Color(0xFF1D4ED8) : const Color(0xFF64748B),
                );
              }),
            ),
          ),
          home: HomeShell(state: state, initialTab: widget.initialTab),
        );
      },
    );
  }
}
