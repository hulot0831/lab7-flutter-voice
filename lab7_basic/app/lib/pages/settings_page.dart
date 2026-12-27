import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';

import '../common/date_fmt.dart';
import '../components/common.dart';
import '../service/app_state.dart';
import '../service/settings_service.dart';
import '../service/voice/speech_models.dart';

/// 设置页：服务器地址修改（shared_preferences 持久化）、连接检测、
/// /api/health 真实引擎与错误展示。尚未实现的引擎切换/语音功能只做
/// “待接入”只读标识，不放置点击无反应的假按钮。
class SettingsPage extends StatefulWidget {
  final AppState state;
  const SettingsPage({super.key, required this.state});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _urlCtrl = TextEditingController(text: widget.state.baseUrl);
  String? _urlError;
  bool _saving = false;

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final error = SettingsService.validateBaseUrl(_urlCtrl.text);
    if (error != null) {
      setState(() => _urlError = error);
      return;
    }
    setState(() {
      _urlError = null;
      _saving = true;
    });
    try {
      await widget.state.updateBaseUrl(_urlCtrl.text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已保存服务器地址：${widget.state.baseUrl}'), duration: const Duration(seconds: 2)),
      );
    } catch (e) {
      if (mounted) setState(() => _urlError = '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.state,
      builder: (context, _) {
        final h = widget.state.health;
        return pageScrollView(
          children: [
            const SectionTitle('服务器'),
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _urlCtrl,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: '服务器地址（APP 端口 8776）',
                      hintText: SettingsService.defaultBaseUrl,
                      errorText: _urlError,
                      prefixIcon: const Icon(Icons.dns_outlined),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text('默认本机 ${SettingsService.defaultBaseUrl}；真机局域网联调时改为电脑 LAN IP，'
                      '例如 http://192.168.1.10:8776（服务端需以 --lan 启动）。地址通过 shared_preferences 持久化，重启自动恢复。',
                      style: TextStyle(fontSize: 12, color: Colors.blueGrey.shade600, height: 1.5)),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _saving ? null : _save,
                          icon: _saving
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Icon(Icons.save_outlined),
                          label: const Text('保存并检测'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                          onPressed: widget.state.checking ? null : widget.state.checkHealth,
                          icon: const Icon(Icons.wifi_find),
                          label: const Text('仅检测连接'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            const SectionTitle('连接状态与真实引擎（/api/health）'),
            AppCard(
              child: widget.state.checking && h == null
                  ? const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: LoadingView(label: '正在连接服务端…'))
                  : h == null
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            StatusBanner(
                              kind: BannerKind.error,
                              text: '连接失败：${widget.state.healthError ?? '未知错误'}\n'
                                  '请确认 B3 服务已启动（lab6/.venv/bin/python lab7_basic/main.py --mock），'
                                  '地址、端口与局域网明文 HTTP 配置正确。',
                            ),
                            const SizedBox(height: 12),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: OutlinedButton.icon(
                                onPressed: widget.state.checkHealth,
                                icon: const Icon(Icons.refresh),
                                label: const Text('重新检测'),
                              ),
                            ),
                          ],
                        )
                      : Column(
                          children: [
                            _StatusRow(
                              icon: Icons.cloud_done_outlined,
                              label: '连接状态',
                              value: '正常 · ${h.mode} 模式 · 协议 v${h.protocolVersion}',
                              color: const Color(0xFF059669),
                            ),
                            _StatusRow(icon: Icons.mic_none_rounded, label: 'ASR 引擎', value: h.asrEngine),
                            _StatusRow(icon: Icons.volume_up_outlined, label: 'TTS 引擎', value: h.ttsEngine),
                            _StatusRow(icon: Icons.psychology_outlined, label: 'LLM 引擎', value: h.llmEngine),
                            if (h.llmUrl.isNotEmpty)
                              _StatusRow(icon: Icons.link, label: 'LLM 地址', value: '${h.llmUrl}${h.llmReused ? '（复用外部服务）' : '（服务自起）'}'),
                            _StatusRow(
                              icon: Icons.devices_other_outlined,
                              label: '设备网关',
                              value: '端口 ${h.devicePort} · ${h.deviceEnabled ? '已启用' : '未启用'} · 在线设备 ${h.deviceCount}',
                            ),
                            _StatusRow(icon: Icons.timer_outlined, label: '服务运行时长', value: '${h.uptime.toStringAsFixed(1)} 秒'),
                            if (widget.state.lastChecked != null)
                              _StatusRow(
                                icon: Icons.schedule,
                                label: '最近检测',
                                value: DateFmt.fromDateTime(widget.state.lastChecked!),
                              ),
                          ],
                        ),
            ),
            const SizedBox(height: 18),
            const SectionTitle('实验设备标识（C3-A / C3-B 真机部署）'),
            _DeviceProfileCard(state: widget.state),
            const SizedBox(height: 18),
            SectionTitle('语音引擎与隐私（C2-A）'),
            _VoiceSettingsCard(state: widget.state),
            const SizedBox(height: 18),
            const SectionTitle('后续轮次'),
            AppCard(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                children: const [
                  _PendingTile(icon: Icons.downloading_outlined, title: 'Sherpa 离线语音引擎', note: '已预留 supportsPcmInput / feedPcm 扩展点，本轮不下载大型模型、不提前实现'),
                  _Divider(),
                  _PendingTile(icon: Icons.bar_chart, title: '完整语音对比页与指标采集', note: '对比页已就绪语料与报告入口；同音频 CER/RTF 对比在下一轮'),
                ],
              ),
            ),
            const SizedBox(height: 16),
            const Center(
              child: Text('Voice Lab C2-A · 语音录音 / 识别 / 朗读 · 文本功能沿用 C1 · 数据来自 lab7_basic B3 服务',
                  style: TextStyle(fontSize: 11.5, color: Color(0xFF94A3B8))),
            ),
          ],
        );
      },
    );
  }
}

class _VoiceSettingsCard extends StatelessWidget {
  final AppState state;
  const _VoiceSettingsCard({required this.state});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state.voice,
      builder: (context, _) {
        final v = state.voice;
        final probe = v.probe;
        final probed = probe.checkedAt.millisecondsSinceEpoch > 0;
        return AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _EnginePrefBlock(
                icon: Icons.mic_none_rounded,
                title: '语音识别（ASR）',
                pref: v.asrPref,
                effective: v.effectiveAsr,
                probing: v.probing,
                detail: probe.asrDetail,
                checkedAt: probed ? probe.checkedAt : null,
                onChanged: (k) => v.setAsrPref(k),
                onReprobe: v.refreshDeviceProbe,
              ),
              if (v.asrFallbackActive) ...[
                const SizedBox(height: 8),
                StatusBanner(
                  kind: BannerKind.warning,
                  text: '端侧 ASR 不可用，当前自动回退到服务器端。回退期间产生的识别结果一律按服务器引擎记录，不计为端侧数据。',
                ),
              ],
              const Divider(height: 26),
              _EnginePrefBlock(
                icon: Icons.volume_up_outlined,
                title: '语音合成 / 朗读（TTS）',
                pref: v.ttsPref,
                effective: v.effectiveTts,
                probing: v.probing,
                detail: probe.ttsDetail,
                checkedAt: probed ? probe.checkedAt : null,
                onChanged: (k) => v.setTtsPref(k),
                onReprobe: v.refreshDeviceProbe,
              ),
              if (v.ttsFallbackActive) ...[
                const SizedBox(height: 8),
                StatusBanner(
                  kind: BannerKind.warning,
                  text: '端侧 TTS 不可用，当前自动回退到服务器端朗读；回退结果会在计时指标中标记 FALLBACK。',
                ),
              ],
              const Divider(height: 26),
              Row(
                children: [
                  const Icon(Icons.speed, size: 19, color: Color(0xFF2563EB)),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text('朗读语速', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                  ),
                  Text('${v.speechRate.toStringAsFixed(2)}×',
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFF1D4ED8))),
                  TextButton(
                    onPressed: () => v.setSpeechRate(SettingsService.defaultSpeechRate),
                    child: const Text('恢复 1.0'),
                  ),
                ],
              ),
              Slider(
                value: v.speechRate,
                min: SettingsService.minSpeechRate,
                max: SettingsService.maxSpeechRate,
                divisions: 20,
                label: v.speechRate.toStringAsFixed(2),
                onChanged: (x) => v.setSpeechRate(x),
              ),
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Text('同时作用于服务器端 TTS（speed 参数）与端侧系统 TTS 语速映射'
                    '（Apple 平台按 AVSpeechUtterance≈0.5 常速换算，Android/鸿蒙按 TextToSpeech 1.0 常速透传）；偏好持久化保存。',
                    style: TextStyle(fontSize: 12, color: Color(0xFF7B879C), height: 1.45)),
              ),
              const Divider(height: 26),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: v.uploadAudio,
                onChanged: (x) => v.setUploadAudio(x),
                secondary: Icon(v.uploadAudio ? Icons.cloud_upload_outlined : Icons.shield_outlined,
                    color: v.uploadAudio ? const Color(0xFF2563EB) : const Color(0xFFB45309)),
                title: const Text('允许上传录音到服务器识别', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                subtitle: const Text(
                  '默认关闭。关闭时服务器端 ASR 不会建立连接、不发送任何录音（隐私硬门禁，无法绕过）；'
                  '此时可改用端侧识别，若端侧也不可用会明确提示。开启后录音仅发往你配置的 lab7 服务器。',
                  style: TextStyle(fontSize: 12, height: 1.5),
                ),
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F5FB),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '当前实际生效：ASR=${v.effectiveAsr.label}（偏好 ${v.asrPref.label}） · '
                  'TTS=${v.effectiveTts.label}（偏好 ${v.ttsPref.label}） · '
                  '录音上传=${v.uploadAudio ? '允许' : '禁止'} · 语速=${v.speechRate.toStringAsFixed(2)}×',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF334155), height: 1.5),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _EnginePrefBlock extends StatelessWidget {
  final IconData icon;
  final String title;
  final VoiceEngineKind pref;
  final VoiceEngineKind effective;
  final bool probing;
  final String detail;
  final DateTime? checkedAt;
  final ValueChanged<VoiceEngineKind> onChanged;
  final VoidCallback onReprobe;

  const _EnginePrefBlock({
    required this.icon,
    required this.title,
    required this.pref,
    required this.effective,
    required this.probing,
    required this.detail,
    required this.checkedAt,
    required this.onChanged,
    required this.onReprobe,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(icon, size: 19, color: const Color(0xFF2563EB)),
            const SizedBox(width: 10),
            Expanded(child: Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700))),
            if (probing)
              const Padding(
                padding: EdgeInsets.only(right: 8),
                child: SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2)),
              ),
            TextButton.icon(
              onPressed: probing ? null : onReprobe,
              icon: const Icon(Icons.wifi_find, size: 17),
              label: Text(probing ? '探测中' : '重新探测'),
            ),
          ],
        ),
        SegmentedButton<VoiceEngineKind>(
          segments: const [
            ButtonSegment(value: VoiceEngineKind.server, icon: Icon(Icons.cloud_outlined), label: Text('服务器端')),
            ButtonSegment(value: VoiceEngineKind.device, icon: Icon(Icons.computer_outlined), label: Text('端侧系统语音')),
          ],
          selected: {pref},
          onSelectionChanged: (s) => onChanged(s.first),
        ),
        const SizedBox(height: 8),
        Text(
          '端侧探测：$detail'
          '${checkedAt == null ? '' : '（${DateFmt.fromDateTime(checkedAt!)}）'}',
          style: TextStyle(
            fontSize: 12,
            height: 1.45,
            color: effective == VoiceEngineKind.server && pref == VoiceEngineKind.device
                ? const Color(0xFFB45309)
                : const Color(0xFF7B879C),
          ),
        ),
      ],
    );
  }
}

class _StatusRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color? color;
  const _StatusRow({required this.icon, required this.label, required this.value, this.color});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color ?? const Color(0xFF2563EB)),
          const SizedBox(width: 10),
          SizedBox(width: 84, child: Text(label, style: const TextStyle(fontSize: 13, color: Color(0xFF64748B), height: 1.4))),
          Expanded(
            child: SelectableText(
              value,
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, height: 1.4, color: color ?? const Color(0xFF1E293B)),
            ),
          ),
        ],
      ),
    );
  }
}

class _PendingTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String note;
  const _PendingTile({required this.icon, required this.title, required this.note});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon, color: const Color(0xFF94A3B8)),
      title: Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Color(0xFF334155))),
      subtitle: Text(note, style: const TextStyle(fontSize: 12, height: 1.4)),
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: const Color(0xFFF1F5F9), borderRadius: BorderRadius.circular(10)),
        child: const Text('待接入', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: Color(0xFF64748B))),
      ),
    );
  }
}

class _Divider extends StatelessWidget {
  const _Divider();

  @override
  Widget build(BuildContext context) => const Divider(height: 1, indent: 16, endIndent: 16);
}

/// C3-A：bench_records.device 的自动识别结果与手动确认/更正。
/// 仅展示和保存厂商/机型/系统版本，不采集序列号等持久设备标识。
class _DeviceProfileCard extends StatefulWidget {
  final AppState state;
  const _DeviceProfileCard({required this.state});

  @override
  State<_DeviceProfileCard> createState() => _DeviceProfileCardState();
}

class _DeviceProfileCardState extends State<_DeviceProfileCard> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.state.deviceProfile.effectiveLabel);
  bool _dirty = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    widget.state.deviceProfile.addListener(_onProfileChanged);
  }

  @override
  void dispose() {
    widget.state.deviceProfile.removeListener(_onProfileChanged);
    _ctrl.dispose();
    super.dispose();
  }

  void _onProfileChanged() {
    if (!mounted) return;
    final p = widget.state.deviceProfile;
    // 用户未手动编辑时，自动识别完成后回填最新值；编辑中不打断输入。
    if (!_dirty) {
      final text = p.effectiveLabel;
      if (_ctrl.text != text) {
        _ctrl.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      }
    }
    setState(() {});
  }

  Future<void> _save() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('设备标识不能为空；如需恢复自动识别请点“恢复自动”')),
      );
      return;
    }
    setState(() => _saving = true);
    await widget.state.deviceProfile.saveOverride(text);
    if (!mounted) return;
    setState(() {
      _saving = false;
      _dirty = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已确认设备标识，之后提交的记录使用：$text'), duration: const Duration(seconds: 3)),
    );
  }

  Future<void> _resetAuto() async {
    await widget.state.deviceProfile.saveOverride(null);
    if (!mounted) return;
    final text = widget.state.deviceProfile.effectiveLabel;
    _ctrl.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    setState(() => _dirty = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.state.deviceProfile;
    final info = p.info;
    final String? detail;
    if (info == null) {
      detail = null;
    } else if (Platform.isIOS) {
      detail = '自动识别明细：${info['systemName'] ?? 'iOS'} ${info['systemVersion'] ?? '-'} · '
          '${info['model'] ?? 'iPhone'} · 硬件标识 ${info['machine'] ?? '-'}（不采集设备名/UDID）';
    } else {
      detail = '自动识别明细：${info['manufacturer'] ?? '-'} / ${info['brand'] ?? '-'} / ${info['model'] ?? '-'} · '
          'Android ${info['androidRelease'] ?? '-'}（API ${info['sdkInt'] ?? '-'}）'
          ' · HarmonyOS ${(info['harmonyVersion'] ?? '').toString().isEmpty ? '未读出' : info['harmonyVersion']}';
    }
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _ctrl,
            minLines: 1,
            maxLines: 2,
            onChanged: (_) {
              if (!_dirty) setState(() => _dirty = true);
            },
            decoration: InputDecoration(
              labelText: '实验记录设备标识（写入 device 字段）',
              prefixIcon: const Icon(Icons.smartphone_outlined),
              suffixIcon: p.detecting
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  : (p.hasOverride ? const Icon(Icons.edit_note, color: Color(0xFFB45309)) : const Icon(Icons.verified_outlined, color: Color(0xFF059669))),
            ),
          ),
          const SizedBox(height: 8),
          if (detail != null)
            Text(detail, style: const TextStyle(fontSize: 12, color: Color(0xFF64748B), height: 1.5)),
          const SizedBox(height: 6),
          Text(
            Platform.isIOS
                ? 'platform 在 iOS 真机固定记录为 ios；标识由机型硬件号（如 iPhone15,4 对应 iPhone 15）'
                    '与系统版本组合，未收录机型保留原始硬件号，不符可直接在上方更正并保存。'
                    '仅记录机型/系统版本，不采集设备名、UDID 或序列号；更正只影响之后提交的记录，历史数据不变。'
                : 'platform 在 Android 真机固定记录为 android；荣耀 30 请核对标识中包含 '
                    'HarmonyOS 4.2.0.121 与实际兼容 API 等级，不符可直接在上方更正并保存。'
                    '仅记录厂商/机型/系统版本，不采集序列号、ANDROID_ID；更正只影响之后提交的记录，历史数据不变。',
            style: const TextStyle(fontSize: 12, color: Color(0xFF7B879C), height: 1.5),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.check_circle_outline),
                  label: const Text('确认并保存'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                  onPressed: (p.hasOverride || _dirty) ? _resetAuto : null,
                  icon: const Icon(Icons.restart_alt),
                  label: const Text('恢复自动识别'),
                ),
              ),
            ],
          ),
          if (p.hasOverride) ...[
            const SizedBox(height: 8),
            const Text('当前使用手动更正值；“恢复自动识别”后改回机型通道值。',
                style: TextStyle(fontSize: 12, color: Color(0xFFB45309), fontWeight: FontWeight.w700)),
          ],
        ],
      ),
    );
  }
}
