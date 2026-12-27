/// C2-A 统一语音 UI 组件：
///  - [VoiceRecordPanel]：开始/停止/取消录音、实时转写（与会话同一数据源，不重复拼接）、
///    引擎/回退/隐私状态、计时与字节证据、权限拒绝指引；停止后把文本写回外部可编辑控制器。
///  - [SpeakButton]：按当前生效 TTS 引擎朗读，播放中可停止，防止多段重叠，展示计时指标。
///
/// 会议 / 翻译 / 生活三页共用，不另做UI风格。
library;

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../service/app_state.dart';
import '../service/voice/speech_models.dart';
import '../service/voice/voice_session.dart';
import 'common.dart';

/// 录音 + 实时转写面板。停止成功后把识别文本追加到 [controller]（用户可继续编辑）。
class VoiceRecordPanel extends StatefulWidget {
  final AppState state;
  final TextEditingController controller;

  /// zh_CN（会议/生活/中→英语音输入）或 en_US（英→中语音输入）。
  final String localeId;
  final String title;
  final String? hint;

  /// 已有文本与新识别结果之间是否插入换行（会议/生活=true，翻译=false 直接续写）。
  final bool appendNewline;

  const VoiceRecordPanel({
    super.key,
    required this.state,
    required this.controller,
    this.localeId = 'zh_CN',
    this.title = '语音输入',
    this.hint,
    this.appendNewline = true,
  });

  @override
  State<VoiceRecordPanel> createState() => _VoiceRecordPanelState();
}

class _VoiceRecordPanelState extends State<VoiceRecordPanel> {
  bool _starting = false;

  AppState get state => widget.state;

  Future<void> _onMainButton() async {
    final session = state.asr;
    if (session.isBusy) {
      await _stop();
      return;
    }
    if (_starting) return;
    setState(() => _starting = true);
    try {
      // 隐私硬门禁的 UI 前置引导：关闭上传时绝不直接启动服务器会话。
      if (state.voice.effectiveAsr == VoiceEngineKind.server && !state.voice.uploadAudio) {
        final choice = await _askPrivacyChoice();
        if (choice == null) return;
        if (choice == 'upload') {
          await state.voice.setUploadAudio(true);
        } else {
          await state.voice.setAsrPref(VoiceEngineKind.device);
          // 选择端侧但探测不可用：不能借“回退”绕过隐私开关发送服务器录音。
          if (state.voice.effectiveAsr != VoiceEngineKind.device) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content: Text('端侧语音识别当前不可用：${state.voice.probe.asrDetail}\n'
                    '可在设置中重新探测，或显式开启“允许上传录音”后使用服务器识别。'),
                duration: const Duration(seconds: 4),
              ));
            }
            return;
          }
        }
      }
      await state.asr.start(localeId: widget.localeId);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<String?> _askPrivacyChoice() {
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.shield_outlined, color: Color(0xFFB45309)),
        title: const Text('录音上传当前被禁止'),
        content: const Text('隐私设置默认禁止把录音发送到服务器识别。\n\n'
            '你可以选择：\n'
            '1. 显式开启“允许上传录音”后使用服务器端实时识别（录音仅发往你配置的 lab7 服务）；\n'
            '2. 改用系统端侧语音识别（不经过服务器，但需要麦克风/语音识别授权，且本机可能不可用）。\n\n'
            '该选择可随时在“设置 → 语音引擎与隐私”中修改。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, 'device'),
            child: const Text('改用端侧识别'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'upload'),
            child: const Text('开启上传并开始'),
          ),
        ],
      ),
    );
  }

  Future<void> _stop() async {
    final result = await state.asr.stop();
    if (result == null || !mounted) return;
    final current = widget.controller.text;
    final addition = result.text.trim();
    if (addition.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未识别到有效文本，可重试或改用键盘输入')),
      );
      return;
    }
    if (current.trim().isEmpty) {
      widget.controller.text = addition;
    } else {
      final sep = widget.appendNewline ? '\n' : '';
      final needSep = widget.appendNewline && !current.endsWith('\n');
      widget.controller.text = '$current${needSep ? sep : ''}$addition';
    }
    widget.controller.selection = TextSelection.collapsed(offset: widget.controller.text.length);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('转写已填入输入框，可继续编辑（${result.kind.label} · ${result.totalMs}ms）'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _openMicrophoneSettings() async {
    final uri = Uri.parse(
      'x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone',
    );
    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri);
      } else {
        await launchUrl(uri);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法自动打开系统设置，请手动进入 系统设置 → 隐私与安全性 → 麦克风')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([state.asr, state.voice]),
      builder: (context, _) {
        final session = state.asr;
        final engines = state.voice;
        final busy = session.isBusy;
        final effAsr = engines.effectiveAsr;
        final fallback = engines.asrFallbackActive;
        final privacyBlocked = effAsr == VoiceEngineKind.server && !engines.uploadAudio;

        final Color mainColor;
        final IconData mainIcon;
        final String mainLabel;
        final VoidCallback? mainAction;
        if (session.status == VoiceStatus.recording) {
          mainColor = const Color(0xFFDC2626);
          mainIcon = Icons.stop_rounded;
          mainLabel = '停止并识别';
          mainAction = _onMainButton;
        } else if (session.status == VoiceStatus.preparing || _starting) {
          mainColor = const Color(0xFF2563EB);
          mainIcon = Icons.mic;
          mainLabel = '准备中…';
          mainAction = null;
        } else if (session.status == VoiceStatus.stopping) {
          mainColor = const Color(0xFF2563EB);
          mainIcon = Icons.graphic_eq;
          mainLabel = '识别收尾中…';
          mainAction = null;
        } else {
          mainColor = const Color(0xFF1D4ED8);
          mainIcon = Icons.mic_none_rounded;
          mainLabel = busy ? '处理中…' : '开始语音输入';
          mainAction = _onMainButton;
        }

        final showLive = busy || session.liveText.isNotEmpty;

        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFFF6F9FF),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFD5E0F5)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(widget.localeId.toLowerCase().startsWith('en')
                      ? Icons.record_voice_over_outlined
                      : Icons.mic_external_on_outlined, size: 18, color: const Color(0xFF1D4ED8)),
                  const SizedBox(width: 6),
                  Text(widget.title,
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: Color(0xFF1E3A8A))),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      effAsr == VoiceEngineKind.server
                          ? '实际生效：服务器端 · /ws/asr 16kHz PCM'
                          : '实际生效：端侧 · ${engines.probe.asrDetail}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                    ),
                  ),
                  if (busy)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE2EBFD),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text('${(session.elapsedMs / 1000).toStringAsFixed(1)}s',
                          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: Color(0xFF1D4ED8))),
                    ),
                ],
              ),
              if (fallback) ...[
                const SizedBox(height: 8),
                StatusBanner(
                  kind: BannerKind.warning,
                  text: '偏好端侧 ASR，但本机端侧能力不可用，已自动回退到服务器端；本次结果按服务器引擎计，'
                      '不计为端侧数据。原因：${engines.asrFallbackReason ?? engines.probe.asrDetail}',
                ),
              ],
              if (privacyBlocked && !busy) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFDF3E2),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.shield_outlined, size: 16, color: Color(0xFFB45309)),
                      const SizedBox(width: 6),
                      const Expanded(
                        child: Text('录音上传开关为关闭状态：服务器识别不会发送任何录音。',
                            style: TextStyle(fontSize: 12, color: Color(0xFF92600A), height: 1.4)),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 36),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => state.voice.setUploadAudio(true),
                        child: const Text('显式开启', style: TextStyle(fontWeight: FontWeight.w800)),
                      ),
                    ],
                  ),
                ),
              ],
              if (showLive) ...[
                const SizedBox(height: 10),
                Container(
                  constraints: const BoxConstraints(minHeight: 46, maxHeight: 130),
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFD8DFEC)),
                  ),
                  child: session.liveText.isEmpty
                      ? Row(
                          children: [
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                session.status == VoiceStatus.stopping ? '正在等待最终结果…' : (widget.hint ?? '正在聆听，请开始说话…'),
                                style: const TextStyle(fontSize: 13.5, color: Color(0xFF94A3B8)),
                              ),
                            ),
                          ],
                        )
                      : SingleChildScrollView(
                          child: Text(session.liveText,
                              style: const TextStyle(fontSize: 14.5, height: 1.55, color: Color(0xFF1E293B))),
                        ),
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: mainColor),
                      onPressed: mainAction,
                      icon: session.status == VoiceStatus.preparing || session.status == VoiceStatus.stopping || _starting
                          ? const SizedBox(
                              width: 17,
                              height: 17,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : Icon(mainIcon, size: 19),
                      label: Text(mainLabel),
                    ),
                  ),
                  if (busy) ...[
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                      onPressed: () => state.asr.cancel(),
                      icon: const Icon(Icons.close, size: 18),
                      label: const Text('取消'),
                    ),
                  ],
                ],
              ),
              if (session.status == VoiceStatus.error && session.errorMessage != null) ...[
                const SizedBox(height: 10),
                StatusBanner(kind: BannerKind.error, text: session.errorMessage!),
                if (session.permissionDenied) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: _openMicrophoneSettings,
                      icon: const Icon(Icons.lock_open, size: 17),
                      label: const Text('打开系统麦克风/语音识别设置'),
                    ),
                  ),
                ],
              ],
              if (session.status == VoiceStatus.idle && session.lastResult != null) ...[
                const SizedBox(height: 8),
                SelectableText(
                  session.lastResult!.metricsLine,
                  style: const TextStyle(fontSize: 11, color: Color(0xFF64748B), height: 1.4),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// 朗读按钮：自动走 EngineManager 当前生效 TTS；本按钮发起的播放显示“停止播放”。
class SpeakButton extends StatefulWidget {
  final AppState state;
  final String? text;
  final String languageTag;
  final String label;
  final bool dense;

  const SpeakButton({
    super.key,
    required this.state,
    required this.text,
    this.languageTag = 'zh-CN',
    this.label = '朗读',
    this.dense = false,
  });

  @override
  State<SpeakButton> createState() => _SpeakButtonState();
}

class _SpeakButtonState extends State<SpeakButton> {
  bool _mine = false;
  String? _metrics;

  Future<void> _press() async {
    final text = widget.text?.trim() ?? '';
    if (_mine) {
      await widget.state.voice.stopSpeaking();
      return;
    }
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('没有可朗读的内容')),
      );
      return;
    }
    setState(() {
      _mine = true;
      _metrics = null;
    });
    try {
      final r = await widget.state.voice.speak(text, languageTag: widget.languageTag);
      if (mounted) setState(() => _metrics = r.metricsLine);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('朗读失败：$e'), duration: const Duration(seconds: 4)),
        );
      }
    } finally {
      if (mounted) setState(() => _mine = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.state.voice,
      builder: (context, _) {
        final active = _mine;
        final btn = widget.dense
            ? TextButton.icon(
                onPressed: _press,
                icon: Icon(active ? Icons.stop_circle_outlined : Icons.volume_up_outlined, size: 18),
                label: Text(active ? '停止播放' : widget.label),
              )
            : OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                onPressed: _press,
                icon: active
                    ? const SizedBox(
                        width: 17,
                        height: 17,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.volume_up_outlined, size: 19),
                label: Text(active ? '停止播放' : widget.label),
              );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            btn,
            if (_metrics != null)
              Padding(
                padding: const EdgeInsets.only(top: 4, left: 2),
                child: SelectableText(
                  _metrics!,
                  style: const TextStyle(fontSize: 11, color: Color(0xFF64748B), height: 1.4),
                ),
              ),
          ],
        );
      },
    );
  }
}
