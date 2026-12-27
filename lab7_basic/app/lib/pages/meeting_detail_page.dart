import 'package:material_ui/material_ui.dart';

import '../common/api_exception.dart';
import '../components/common.dart';
import '../components/voice_widgets.dart';
import '../model/meeting.dart';
import '../service/app_state.dart';
import 'meeting_page.dart' show meetingSpeechText;

/// 会议详情：完整展示原文、摘要、决议、待办、关键词，支持删除。
/// 删除成功后 pop(true)，列表页据此重新拉取。
class MeetingDetailPage extends StatelessWidget {
  final AppState state;
  final Meeting meeting;
  const MeetingDetailPage({super.key, required this.state, required this.meeting});

  Future<void> _delete(BuildContext context) async {
    final ok = await confirmDelete(context,
        title: '删除会议记录 #${meeting.id}', content: '删除后不可恢复，确认删除这条会议纪要吗？');
    if (!ok || !context.mounted) return;
    try {
      await state.api.deleteMeeting(meeting.id);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已删除会议 #${meeting.id}')));
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：${e.message}')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('会议 #${meeting.id}'),
        actions: [
          IconButton(
            tooltip: '删除',
            icon: const Icon(Icons.delete_outline, color: Color(0xFFB91C1C)),
            onPressed: () => _delete(context),
          ),
        ],
      ),
      body: pageScrollView(
        children: [
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (meeting.title.trim().isNotEmpty)
                  Text(meeting.title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                Text('创建于 ${meeting.createdAt}',
                    style: const TextStyle(fontSize: 12.5, color: Color(0xFF7B879C))),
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
                  const SizedBox(height: 12),
                  const StatusBanner(kind: BannerKind.warning, text: '该记录为服务端降级结果，摘要保留原文。'),
                ],
                const SizedBox(height: 14),
                _DetailSection('摘要', meeting.summary),
                if (meeting.decisions.isNotEmpty)
                  _DetailSection('决议', meeting.decisions.map((e) => '· $e').join('\n')),
                if (meeting.actions.isNotEmpty)
                  _DetailSection(
                    '待办',
                    meeting.actions
                        .map((a) => '· ${a.task}'
                            '${a.owner.isEmpty ? '' : '（负责人：${a.owner}）'}'
                            '${a.due.isEmpty ? '' : '［${a.due}］'}')
                        .join('\n'),
                  ),
                if (meeting.keywords.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('关键词', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                        const SizedBox(height: 8),
                        Wrap(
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
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          AppCard(
            color: const Color(0xFFFAFBFE),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('原始转写', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                const SizedBox(height: 8),
                SelectableText(meeting.transcript,
                    style: const TextStyle(height: 1.6, fontSize: 13.5, color: Color(0xFF475569))),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailSection extends StatelessWidget {
  final String label;
  final String text;
  const _DetailSection(this.label, this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
          const SizedBox(height: 6),
          SelectableText(text, style: const TextStyle(height: 1.6, fontSize: 14)),
        ],
      ),
    );
  }
}
