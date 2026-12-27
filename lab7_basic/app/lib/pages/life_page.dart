import 'package:material_ui/material_ui.dart';

import '../common/api_exception.dart';
import '../common/date_fmt.dart';
import '../components/common.dart';
import '../components/voice_widgets.dart';
import '../model/lifelog.dart';
import '../service/app_state.dart';

const List<String> kCategories = ['工作', '学习', '健康', '家庭', '财务', '旅行', '其他'];

/// 生活页：一句话记录 → /api/lifelog/parse；时间线展示分类/标签/心情/行动项，
/// 支持搜索、七分类筛选、分类统计与删除。
class LifePage extends StatefulWidget {
  final AppState state;
  const LifePage({super.key, required this.state});

  @override
  State<LifePage> createState() => _LifePageState();
}

class _LifePageState extends State<LifePage> {
  final _inputCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();

  bool _busy = false;
  String? _error;
  Lifelog? _created;

  List<Lifelog> _items = const [];
  LifelogStats? _stats;
  bool _loading = true;
  String? _listError;

  String _query = '';
  String? _category; // null = 全部

  @override
  void initState() {
    super.initState();
    _refreshAll();
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshAll() async {
    await Future.wait([_load(), _loadStats()]);
  }

  Future<void> _loadStats() async {
    try {
      final s = await widget.state.api.lifelogStats();
      if (mounted) setState(() => _stats = s);
    } catch (_) {
      // 统计失败不阻塞列表，筛选 chips 退化为无计数。
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _listError = null;
    });
    try {
      final page = await widget.state.api.listLifelogs(q: _query, category: _category);
      if (!mounted) return;
      setState(() => _items = page.items);
    } on ApiException catch (e) {
      if (mounted) setState(() => _listError = e.message);
    } catch (e) {
      if (mounted) setState(() => _listError = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _parse() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('请先输入一句生活记录')));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final log = await widget.state.api.createLifelog(text: text);
      if (!mounted) return;
      setState(() => _created = log);
      _inputCtrl.clear();
      await _refreshAll();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(Lifelog log) async {
    final ok = await confirmDelete(context, title: '删除生活记录 #${log.id}', content: '确认删除这条生活时间线记录吗？');
    if (!ok) return;
    try {
      await widget.state.api.deleteLifelog(log.id);
      if (_created?.id == log.id) setState(() => _created = null);
      await _refreshAll();
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：${e.message}')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = _stats?.count ?? 0;
    return pageScrollView(
      onRefresh: _refreshAll,
      children: [
        const SectionTitle('记录一句生活'),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _inputCtrl,
                maxLines: 3,
                minLines: 2,
                decoration: const InputDecoration(
                  labelText: '今天发生了什么？',
                  hintText: '例如：今天跑步五公里，心情不错，晚上还要整理会议纪要；也可以点下方麦克风直接说',
                  alignLabelWithHint: true,
                  prefixIcon: Icon(Icons.edit_note),
                ),
              ),
              const SizedBox(height: 12),
              VoiceRecordPanel(
                state: widget.state,
                controller: _inputCtrl,
                localeId: 'zh_CN',
                title: '语音记录生活（中文）',
                hint: '正在聆听，说一句今天发生的事；停止后填入文本框，可编辑再整理',
                appendNewline: false,
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: _busy ? null : _parse,
                icon: _busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.auto_awesome),
                label: Text(_busy ? '解析中…' : '智能整理记录'),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                StatusBanner(kind: BannerKind.error, text: '解析失败：$_error'),
              ],
            ],
          ),
        ),
        if (_created != null) ...[
          const SizedBox(height: 18),
          _LifelogResultCard(log: _created!),
        ],
        const SizedBox(height: 22),
        SectionTitle('生活时间线（$total）'),
        if (_stats != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _FilterChip(
                  label: '全部',
                  count: _stats!.count,
                  selected: _category == null,
                  color: const Color(0xFF2563EB),
                  onTap: () {
                    setState(() => _category = null);
                    _load();
                  },
                ),
                ...kCategories.map((c) => _FilterChip(
                      label: c,
                      count: _stats!.countOf(c),
                      selected: _category == c,
                      color: categoryColor(c),
                      onTap: () {
                        setState(() => _category = c);
                        _load();
                      },
                    )),
              ],
            ),
          ),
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
                    hintText: '搜索内容 / 分类 / 标签 / 心情',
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
          const LoadingView(label: '加载生活记录…')
        else if (_listError != null)
          ErrorRetryView(message: _listError!, onRetry: _load)
        else if (_items.isEmpty)
          EmptyView(
            icon: Icons.auto_stories_outlined,
            title: _category == null ? '暂无生活记录' : '「$_category」分类下暂无记录',
            subtitle: '在上方输入一句话，模型会自动整理分类、标签与行动项。',
          )
        else
          ..._items.map((log) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _LifelogTimelineCard(log: log, onDelete: () => _delete(log)),
              )),
      ],
    );
  }
}

class _FilterChip extends StatelessWidget {
  final String label;
  final int count;
  final bool selected;
  final Color color;
  final VoidCallback onTap;
  const _FilterChip({
    required this.label,
    required this.count,
    required this.selected,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? color : Colors.white,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: selected ? color : const Color(0xFFD8DFEC)),
          ),
          child: Text(
            '$label $count',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: selected ? Colors.white : const Color(0xFF475569),
            ),
          ),
        ),
      ),
    );
  }
}

class _LifelogResultCard extends StatelessWidget {
  final Lifelog log;
  const _LifelogResultCard({required this.log});

  @override
  Widget build(BuildContext context) {
    final color = categoryColor(log.category);
    return AppCard(
      color: const Color(0xFFF8FAFF),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(10)),
                child: Text(log.category,
                    style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w800)),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(log.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
              Text('#${log.id}', style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8))),
            ],
          ),
          if (log.degraded) ...[
            const SizedBox(height: 10),
            const StatusBanner(kind: BannerKind.warning, text: '模型输出未通过校验，本条为降级留存结果。'),
          ],
          const SizedBox(height: 10),
          Text(log.rawText, style: const TextStyle(fontSize: 13.5, color: Color(0xFF52607A), height: 1.5)),
          if (log.mood.isNotEmpty || log.tags.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (log.mood.isNotEmpty)
                  _InfoPill(icon: Icons.mood_outlined, text: '心情：${log.mood}', color: const Color(0xFFB45309)),
                ...log.tags.map((t) => _InfoPill(icon: Icons.sell_outlined, text: t, color: const Color(0xFF1D4ED8))),
              ],
            ),
          ],
          if (log.actions.isNotEmpty) ...[
            const SizedBox(height: 10),
            ...log.actions.map((a) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Padding(padding: EdgeInsets.only(top: 2), child: Icon(Icons.check_box_outlined, size: 16, color: Color(0xFF059669))),
                    const SizedBox(width: 8),
                    Expanded(child: Text(a, style: const TextStyle(height: 1.45))),
                  ]),
                )),
          ],
        ],
      ),
    );
  }
}

class _LifelogTimelineCard extends StatelessWidget {
  final Lifelog log;
  final VoidCallback onDelete;
  const _LifelogTimelineCard({required this.log, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final color = categoryColor(log.category);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Column(
          children: [
            Container(width: 12, height: 12, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            Container(width: 2, height: 92, color: const Color(0xFFDDE4F0)),
          ],
        ),
        const SizedBox(width: 12),
        Expanded(
          child: AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                      child: Text(log.category,
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: color)),
                    ),
                    const SizedBox(width: 8),
                    Text(DateFmt.short(log.createdAt), style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8))),
                    const Spacer(),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: '删除',
                      onPressed: onDelete,
                      icon: const Icon(Icons.delete_outline, size: 19, color: Color(0xFFB91C1C)),
                    ),
                  ],
                ),
                Text(log.title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(log.rawText, maxLines: 3, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, color: Color(0xFF52607A), height: 1.5)),
                if (log.mood.isNotEmpty || log.tags.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (log.mood.isNotEmpty)
                        _InfoPill(icon: Icons.mood_outlined, text: log.mood, color: const Color(0xFFB45309)),
                      ...log.tags.map((t) => _InfoPill(icon: Icons.sell_outlined, text: t, color: const Color(0xFF1D4ED8))),
                    ],
                  ),
                ],
                if (log.actions.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ...log.actions.take(3).map((a) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Padding(padding: EdgeInsets.only(top: 2), child: Icon(Icons.check, size: 14, color: Color(0xFF059669))),
                          const SizedBox(width: 6),
                          Expanded(child: Text(a, style: const TextStyle(fontSize: 12.5, height: 1.4))),
                        ]),
                      )),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _InfoPill extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;
  const _InfoPill({required this.icon, required this.text, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(8)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 4),
        Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
      ]),
    );
  }
}
