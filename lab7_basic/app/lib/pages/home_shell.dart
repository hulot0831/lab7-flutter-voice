import 'package:material_ui/material_ui.dart';

import '../components/engine_bar.dart';
import '../service/app_state.dart';
import 'compare_page.dart';
import 'life_page.dart';
import 'meeting_page.dart';
import 'settings_page.dart';
import 'translate_page.dart';

/// 底部五个导航入口：会议、翻译、生活、对比、设置。
/// IndexedStack 保留各页输入与滚动状态；顶部 EngineBar 跨页常驻。
class HomeShell extends StatefulWidget {
  final AppState state;
  final int initialTab;

  const HomeShell({super.key, required this.state, this.initialTab = 0});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  late int _index = widget.initialTab.clamp(0, 4);

  @override
  void initState() {
    super.initState();
    // 启动后异步探测端侧 ASR/TTS 能力（永不抛出；失败会驱动“回退服务器”UI）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.state.voice.init();
    });
  }

  late final List<Widget> _pages = [
    MeetingPage(state: widget.state),
    TranslatePage(state: widget.state),
    LifePage(state: widget.state),
    ComparePage(state: widget.state),
    SettingsPage(state: widget.state),
  ];

  static const _destinations = [
    NavigationDestination(icon: Icon(Icons.groups_outlined), selectedIcon: Icon(Icons.groups), label: '会议'),
    NavigationDestination(icon: Icon(Icons.translate_outlined), selectedIcon: Icon(Icons.translate), label: '翻译'),
    NavigationDestination(icon: Icon(Icons.auto_stories_outlined), selectedIcon: Icon(Icons.auto_stories), label: '生活'),
    NavigationDestination(icon: Icon(Icons.bar_chart_outlined), selectedIcon: Icon(Icons.bar_chart), label: '对比'),
    NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: '设置'),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Voice Lab · 端侧语音实验'),
        bottom: EngineBar(
          state: widget.state,
          onOpenSettings: () => setState(() => _index = 4),
        ),
      ),
      body: IndexedStack(index: _index, children: _pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: _destinations,
        height: 68,
      ),
    );
  }
}
