import 'package:material_ui/material_ui.dart';

import '../common/api_exception.dart';
import '../common/date_fmt.dart';
import '../components/common.dart';
import '../components/voice_widgets.dart';
import '../model/meeting.dart';
import '../service/app_state.dart';
import 'meeting_detail_page.dart';

/// 会议页：文本输入 → /api/meeting/summarize → 摘要/决议/待办/关键词，
/// 历史搜索、进入详情、删除。
class MeetingPage extends StatefulWidget {
  final AppState state;
  const MeetingPage({super.key, required this.state});

  @override
  State<MeetingPage> createState() => _MeetingPageState();
}

class _MeetingPageState extends State<MeetingPage> {
  final _transcriptCtrl = TextEditingController();
  final _titleCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();

  bool _generating = false;
  String? _generateError;
  Meeting? _created;

  List<Meeting> _items = const [];
  int _total = 0;
  bool _loading = true;
  String? _listError;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _transcriptCtrl.dispose();
    _titleCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _listError = null;
    });
    try {
      final page = await widget.state.api.listMeetings(q: _query);
      if (!mounted) return;
      setState(() {
        _items = page.items;
        _total = page.count;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _listError = e.message);
    } catch (e) {
      if (mounted) setState(() => _listError = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _generate() async {
    final text = _transcriptCtrl.text.trim();
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('请先输入会议转写文本')));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _generating = true;
      _generateError = null;
    });
    try {
      final m = await widget.state.api.createMeeting(transcript: text, title: _titleCtrl.text);
      if (!mounted) return;
      setState(() => _created = m);
      _titleCtrl.clear();
      _transcriptCtrl.clear();
      await _load();
    } on ApiException catch (e) {
      if (mounted) setState(() => _generateError = e.message);
    } catch (e) {
      if (mounted) setState(() => _generateError = '$e');
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  Future<void> _delete(Meeting m) async {
    final ok = await confirmDelete(context, title: '删除会议记录 #${m.id}', content: '删除后不可恢复，确认删除这条会议纪要吗？');
    if (!ok) return;
    try {
      await widget.state.api.deleteMeeting(m.id);
      if (_created?.id == m.id) setState(() => _created = null);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已删除会议 #${m.id}')));
      }
      await _load();
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：${e.message}')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return pageScrollView(
      onRefresh: _load,
      children: [
        const SectionTitle('新建会议纪要'),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _titleCtrl,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: '会议标题（可选）',
                  hintText: '例如：端侧语音实验周会',
                  prefixIcon: Icon(Icons.title),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _transcriptCtrl,
                maxLines: 6,
                minLines: 4,
                decoration: const InputDecoration(
                  labelText: '会议转写文本 *',
                  hintText: '粘贴、输入或用下方麦克风实时转写会议讨论内容，可继续编辑；点击生成后由本地 Qwen 模型输出结构化纪要',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 12),
              VoiceRecordPanel(
                state: widget.state,
                controller: _transcriptCtrl,
                localeId: 'zh_CN',
                title: '会议录音实时转写（中文）',
                hint: '正在聆听会议发言，转写会实时显示，停止后自动填入上方文本框',
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: _generating ? null : _generate,
                icon: _generating
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.auto_awesome),
                label: Text(_generating ? '模型生成中…' : '生成会议纪要'),
              ),
              if (_generateError != null) ...[
                const SizedBox(height: 12),
                StatusBanner(kind: BannerKind.error, text: '生成失败：$_generateError'),
              ],
            ],
          ),
        ),
        if (_created != null) ...[
          const SizedBox(height: 18),
          _MeetingResultCard(state: widget.state, meeting: _created!),
        ],
        const SizedBox(height: 22),
        SectionTitle('历史会议（$_total）'),
        AppCard(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) {
                    _query = _searchCtrl.text.trim();
                    _load();
                  },
                  decoration: const InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    filled: false,
                    hintText: '搜索标题 / 摘要 / 关键词',
                    prefixIcon: Icon(Icons.search, size: 20),
                  ),
                ),
              ),
              if (_query.isNotEmpty)
                IconButton(
                  tooltip: '清除搜索',
                  icon: const Icon(Icons.close, size: 19),
                  onPressed: () {
                    _searchCtrl.clear();
                    _query = '';
                    _load();
                  },
                ),
              FilledButton.tonal(
                onPressed: () {
                  _query = _searchCtrl.text.trim();
                  _load();
                },
                child: const Text('查询'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (_loading)
          const LoadingView(label: '加载会议历史…')
        else if (_listError != null)
          ErrorRetryView(message: _listError!, onRetry: _load)
        else if (_items.isEmpty)
          const EmptyView(
            icon: Icons.groups_outlined,
            title: '暂无会议记录',
            subtitle: '在上方输入会议文本并生成第一条纪要；\n下拉可刷新历史。',
          )
        else
          ..._items.map((m) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _MeetingHistoryCard(
                  meeting: m,
                  onTap: () async {
                    final deleted = await Navigator.of(context).push<bool>(
                      MaterialPageRoute(builder: (_) => MeetingDetailPage(state: widget.state, meeting: m)),
                    );
                    if (deleted == true) _load();
                  },
                  onDelete: () => _delete(m),
                ),
              )),
      ],
    );
  }
}

/// 把纪要的摘要/决议/待办拼成可朗读的中文纯文本。
String meetingSpeechText(Meeting m) {
  final b = StringBuffer('会议纪要。${m.summary}');
  if (m.decisions.isNotEmpty) {
    b.write('。决议：');
    b.write(m.decisions.map((e) => e).join('；'));
  }
  if (m.actions.isNotEmpty) {
    b.write('。待办：');
    b.write(m.actions.map((a) => '${a.task}${a.owner.isEmpty ? '' : '，负责人${a.owner}'}${a.due.isEmpty ? '' : '，截止${a.due}'}').join('；'));
  }
  return b.toString();
}

class _MeetingResultCard extends StatelessWidget {
  final AppState state;
  final Meeting meeting;
  const _MeetingResultCard({required this.state, required this.meeting});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      color: const Color(0xFFF8FAFF),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.assignment_turned_in_outlined, color: Color(0xFF1D4ED8), size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text('最新纪要 #${meeting.id}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: Color(0xFF1D4ED8))),
              ),
              const SizedBox(width: 8),
              Text(DateFmt.short(meeting.createdAt), style: const TextStyle(fontSize: 12, color: Color(0xFF7B879C))),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: SpeakButton(
              state: state,
              text: meetingSpeechText(meeting),
              languageTag: 'zh-CN',
              label: '朗读纪要',
              dense: true,
            ),
          ),
          if (meeting.degraded) ...[
            const SizedBox(height: 10),
            const StatusBanner(
              kind: BannerKind.warning,
              text: '模型输出未通过结构化校验，本条为服务端降级结果（摘要保留原文），不能视为完整纪要。',
            ),
          ],
          const SizedBox(height: 12),
          _Block(label: '摘要', child: Text(meeting.summary, style: const TextStyle(height: 1.55, fontSize: 14.5))),
          if (meeting.decisions.isNotEmpty)
            _Block(
              label: '决议（${meeting.decisions.length}）',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: meeting.decisions
                    .map((d) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            const Padding(padding: EdgeInsets.only(top: 2), child: Icon(Icons.check_circle, size: 16, color: Color(0xFF16A34A))),
                            const SizedBox(width: 8),
                            Expanded(child: Text(d, style: const TextStyle(height: 1.45))),
                          ]),
                        ))
                    .toList(),
              ),
            ),
          if (meeting.actions.isNotEmpty)
            _Block(
              label: '待办（${meeting.actions.length}）',
              child: Column(
                children: meeting.actions
                    .map((a) => Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFFE2E8F4)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(a.task, style: const TextStyle(fontWeight: FontWeight.w700, height: 1.4)),
                              const SizedBox(height: 6),
                              Wrap(spacing: 8, runSpacing: 6, children: [
                                _MetaTag(icon: Icons.person_outline, text: a.owner.isEmpty ? '负责人未指定' : a.owner),
                                _MetaTag(icon: Icons.event_outlined, text: a.due.isEmpty ? '截止未指定' : a.due),
                              ]),
                            ],
                          ),
                        ))
                    .toList(),
              ),
            ),
          if (meeting.keywords.isNotEmpty)
            _Block(
              label: '关键词',
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: meeting.keywords
                    .map((k) => Chip(
                          label: Text(k),
                          visualDensity: VisualDensity.compact,
                          backgroundColor: const Color(0xFFE7EEFE),
                          side: BorderSide.none,
                        ))
                    .toList(),
              ),
            ),
        ],
      ),
    );
  }
}

class _MeetingHistoryCard extends StatelessWidget {
  final Meeting meeting;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  const _MeetingHistoryCard({required this.meeting, required this.onTap, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final title = meeting.title.trim().isNotEmpty ? meeting.title.trim() : meeting.summary;
    return AppCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('#${meeting.id}  $title',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
              IconButton(
                tooltip: '删除',
                icon: const Icon(Icons.delete_outline, size: 20, color: Color(0xFFB91C1C)),
                onPressed: onDelete,
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(meeting.summary, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13.5, color: Color(0xFF52607A), height: 1.5)),
          const SizedBox(height: 8),
          Row(
            children: [
              const Icon(Icons.schedule, size: 13, color: Color(0xFF94A3B8)),
              const SizedBox(width: 4),
              Text(DateFmt.short(meeting.createdAt), style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8))),
              const SizedBox(width: 12),
              if (meeting.keywords.isNotEmpty)
                Expanded(
                  child: Text(meeting.keywords.take(4).join(' · '),
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: Color(0xFF2563EB))),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Block extends StatelessWidget {
  final String label;
  final Widget child;
  const _Block({required this.label, required this.child});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFF334155))),
          const SizedBox(height: 6),
          child,
        ],
      ),
    );
  }
}

class _MetaTag extends StatelessWidget {
  final IconData icon;
  final String text;
  const _MetaTag({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: const Color(0xFFF1F5F9), borderRadius: BorderRadius.circular(8)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 13, color: const Color(0xFF64748B)),
        const SizedBox(width: 4),
        Text(text, style: const TextStyle(fontSize: 12, color: Color(0xFF475569))),
      ]),
    );
  }
}
