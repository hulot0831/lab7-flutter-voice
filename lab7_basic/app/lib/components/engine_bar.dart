import 'package:material_ui/material_ui.dart';

import '../service/app_state.dart';
import '../service/voice/speech_models.dart';

/// 顶部独立的 ASR / TTS 引擎状态栏。
/// 第一行：服务端连接与 /api/health 信息（点击整栏进入设置）。
/// 第二行：ASR/TTS 偏好可直接在 服务器端 / 端侧 间切换，并如实显示
/// “偏好 vs 实际生效”：端侧探测不可用时显示回退告警，结果按服务器计。
class EngineBar extends StatelessWidget implements PreferredSizeWidget {
  final AppState state;
  final VoidCallback onOpenSettings;

  const EngineBar({super.key, required this.state, required this.onOpenSettings});

  @override
  Size get preferredSize => const Size.fromHeight(62);

  @override
  Widget build(BuildContext context) {
    final h = state.health;
    final connected = h != null;
    final Color dotColor;
    final String statusText;
    if (state.checking && h == null) {
      dotColor = const Color(0xFFD97706);
      statusText = '连接检测中…';
    } else if (connected) {
      dotColor = const Color(0xFF16A34A);
      statusText = '已连接 · ${h.mode.toUpperCase()} · :${h.appPort}';
    } else {
      dotColor = const Color(0xFFDC2626);
      statusText = '未连接';
    }

    return InkWell(
      onTap: onOpenSettings,
      child: Container(
        height: preferredSize.height,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: const BoxDecoration(
          color: Color(0xFFF0F4FC),
          border: Border(bottom: BorderSide(color: Color(0xFFDDE4F0))),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(width: 8, height: 8, decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle)),
                const SizedBox(width: 6),
                Text(statusText,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: dotColor)),
                if (connected && h.deviceEnabled) ...[
                  const SizedBox(width: 8),
                  Text('设备 ${h.deviceCount}',
                      style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
                ],
                const Spacer(),
                InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: state.checking ? null : () => state.checkHealth(),
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(Icons.refresh, size: 17, color: Color(0xFF475569)),
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(Icons.settings_outlined, size: 16, color: Color(0xFF7B879C)),
              ],
            ),
            const SizedBox(height: 5),
            Row(
              children: [
                Expanded(
                  child: _EngineSwitchChip(
                    state: state,
                    icon: Icons.mic_none_rounded,
                    label: 'ASR',
                    pref: state.voice.asrPref,
                    effective: state.voice.effectiveAsr,
                    probing: state.voice.probing,
                    detail: state.voice.probe.asrDetail,
                    serverEngine: connected ? h.asrEngine : null,
                    onSelected: (k) => state.voice.setAsrPref(k),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _EngineSwitchChip(
                    state: state,
                    icon: Icons.volume_up_outlined,
                    label: 'TTS',
                    pref: state.voice.ttsPref,
                    effective: state.voice.effectiveTts,
                    probing: state.voice.probing,
                    detail: state.voice.probe.ttsDetail,
                    serverEngine: connected ? h.ttsEngine : null,
                    onSelected: (k) => state.voice.setTtsPref(k),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _EngineSwitchChip extends StatelessWidget {
  final AppState state;
  final IconData icon;
  final String label;
  final VoiceEngineKind pref;
  final VoiceEngineKind effective;
  final bool probing;
  final String detail;
  final String? serverEngine;
  final ValueChanged<VoiceEngineKind> onSelected;

  const _EngineSwitchChip({
    required this.state,
    required this.icon,
    required this.label,
    required this.pref,
    required this.effective,
    required this.probing,
    required this.detail,
    required this.serverEngine,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final fallback = pref == VoiceEngineKind.device && effective == VoiceEngineKind.server;
    final Color valueColor = fallback ? const Color(0xFFB45309) : const Color(0xFF334155);
    final tooltip = StringBuffer()
      ..write('$label 偏好：${pref.label}；实际生效：${effective.label}')
      ..write('\n端侧探测：$detail');
    if (serverEngine != null) tooltip.write('\n服务端引擎：$serverEngine');
    if (fallback) tooltip.write('\n端侧不可用，已自动回退服务器端（结果按服务器计）');

    return Tooltip(
      message: tooltip.toString(),
      waitDuration: const Duration(milliseconds: 500),
      child: PopupMenuButton<VoiceEngineKind>(
        initialValue: pref,
        tooltip: '切换 $label 引擎',
        onSelected: onSelected,
        itemBuilder: (ctx) => [
          CheckedPopupMenuItem<VoiceEngineKind>(
            value: VoiceEngineKind.server,
            checked: pref == VoiceEngineKind.server,
            child: const Text('服务器端（lab7 / 16k PCM）'),
          ),
          CheckedPopupMenuItem<VoiceEngineKind>(
            value: VoiceEngineKind.device,
            checked: pref == VoiceEngineKind.device,
            child: Row(
              children: [
                const Text('端侧系统语音'),
                if (probing) ...[
                  const SizedBox(width: 8),
                  const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2)),
                ],
              ],
            ),
          ),
          const PopupMenuDivider(),
          PopupMenuItem<VoiceEngineKind>(
            enabled: false,
            child: Text(
              fallback ? '回退中：$detail' : '端侧状态：$detail',
              style: TextStyle(fontSize: 11.5, color: fallback ? const Color(0xFFB45309) : const Color(0xFF94A3B8), height: 1.4),
            ),
          ),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            children: [
              Icon(icon, size: 14, color: const Color(0xFF2563EB)),
              const SizedBox(width: 4),
              Text('$label ',
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFF334155))),
              Flexible(
                child: Text(
                  effective.label + (fallback ? '·回退' : ''),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: valueColor),
                ),
              ),
              if (probing)
                const Padding(
                  padding: EdgeInsets.only(left: 4),
                  child: SizedBox(width: 11, height: 11, child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else if (fallback)
                const Padding(
                  padding: EdgeInsets.only(left: 3),
                  child: Icon(Icons.warning_amber_rounded, size: 13, color: Color(0xFFB45309)),
                )
              else
                const Icon(Icons.arrow_drop_down, size: 16, color: Color(0xFF7B879C)),
            ],
          ),
        ),
      ),
    );
  }
}
