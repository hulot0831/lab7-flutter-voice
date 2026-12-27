import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../common/api_exception.dart';
import '../common/date_fmt.dart';
import '../components/common.dart';
import '../components/voice_widgets.dart';
import '../model/translation.dart';
import '../service/app_state.dart';

/// 翻译页：文本输入、中英双向翻译、译文复制、历史查询与删除。
/// same_language 与 degraded 都有独立警示，降级原文不显示为翻译成功。
class TranslatePage extends StatefulWidget {
  final AppState state;
  const TranslatePage({super.key, required this.state});

  @override
  State<TranslatePage> createState() => _TranslatePageState();
}

class _TranslatePageState extends State<TranslatePage> {
  final _inputCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();

  /// 目标语言：en = 中→英；zh = 英→中（源语言由服务端自动检测）。
  String _target = 'en';
  bool _busy = false;
  String? _error;
  Translation? _last;

  List<Translation> _items = const [];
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
    _inputCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _listError = null;
    });
    try {
      final page = await widget.state.api.listTranslations(q: _query);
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

  Future<void> _translate() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('请先输入要翻译的文本')));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final t = await widget.state.api.createTranslation(text: text, target: _target);
      if (!mounted) return;
      setState(() => _last = t);
      await _load();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已复制到剪贴板'), duration: Duration(seconds: 1)));
    }
  }

  Future<void> _delete(Translation t) async {
    final ok = await confirmDelete(context, title: '删除翻译记录 #${t.id}', content: '确认删除这条翻译历史吗？');
    if (!ok) return;
    try {
      await widget.state.api.deleteTranslation(t.id);
      if (_last?.id == t.id) setState(() => _last = null);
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
        const SectionTitle('文本翻译'),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'en', icon: Icon(Icons.arrow_forward), label: Text('中文 → English')),
                  ButtonSegment(value: 'zh', icon: Icon(Icons.arrow_back), label: Text('English → 中文')),
                ],
                selected: {_target},
                onSelectionChanged: (s) => setState(() => _target = s.first),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _inputCtrl,
                maxLines: 4,
                minLines: 2,
                decoration: InputDecoration(
                  labelText: _target == 'en' ? '输入中文' : 'Input English',
                  hintText: _target == 'en' ? '例如：图书馆几点开门？也可直接用下方中文语音输入' : 'e.g. When does the library open? You can also use English voice input below.',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 12),
              VoiceRecordPanel(
                state: widget.state,
                controller: _inputCtrl,
                localeId: _target == 'en' ? 'zh_CN' : 'en_US',
                title: _target == 'en' ? '中文语音输入（中→英）' : 'English voice input（英→中）',
                hint: _target == 'en'
                    ? '正在聆听中文语音，停止后原文填入输入框，可编辑再翻译'
                    : 'Listening to English speech; stop to fill the recognized text for editing',
                appendNewline: false,
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: _busy ? null : _translate,
                icon: _busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.translate),
                label: Text(_busy ? '翻译中…' : '立即翻译'),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                StatusBanner(kind: BannerKind.error, text: '翻译请求失败：$_error'),
              ],
            ],
          ),
        ),
        if (_last != null) ...[
          const SizedBox(height: 18),
          _TranslationResultCard(
            state: widget.state,
            t: _last!,
            targetLanguageTag: _target == 'en' ? 'en-US' : 'zh-CN',
            onCopy: () => _copy(_last!.targetText),
          ),
        ],
        const SizedBox(height: 22),
        SectionTitle('翻译历史（$_total）'),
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
                    hintText: '搜索原文 / 译文',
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
          const LoadingView(label: '加载翻译历史…')
        else if (_listError != null)
          ErrorRetryView(message: _listError!, onRetry: _load)
        else if (_items.isEmpty)
          const EmptyView(icon: Icons.translate_outlined, title: '暂无翻译记录', subtitle: '输入文本并选择方向后开始第一条翻译。')
        else
          ..._items.map((t) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _TranslationHistoryCard(t: t, onCopy: () => _copy(t.targetText), onDelete: () => _delete(t)),
              )),
      ],
    );
  }
}

class _TranslationResultCard extends StatelessWidget {
  final AppState state;
  final Translation t;
  final String targetLanguageTag;
  final VoidCallback onCopy;
  const _TranslationResultCard({
    required this.state,
    required this.t,
    required this.targetLanguageTag,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final bool warning = t.sameLanguage || t.degraded;
    return AppCard(
      color: warning ? const Color(0xFFFFF9EF) : const Color(0xFFF6FAF7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(warning ? Icons.warning_amber_rounded : Icons.check_circle_outline,
                  size: 20, color: warning ? const Color(0xFFB45309) : const Color(0xFF047857)),
              const SizedBox(width: 8),
              Text('翻译结果 #${t.id} · ${t.directionLabel}',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: warning ? const Color(0xFFB45309) : const Color(0xFF047857))),
              const Spacer(),
              IconButton(tooltip: '复制译文', onPressed: onCopy, icon: const Icon(Icons.copy_rounded, size: 19)),
            ],
          ),
          if (t.sameLanguage) ...[
            const SizedBox(height: 8),
            const StatusBanner(
              kind: BannerKind.warning,
              text: '检测到原文与目标语言相同（same_language=true），服务端未调用模型，以下为原文原样返回，不计为翻译成功。',
            ),
          ],
          if (t.degraded) ...[
            const SizedBox(height: 8),
            const StatusBanner(
              kind: BannerKind.error,
              text: '翻译服务降级（degraded=true）：模型未返回合法译文，以下为原文兜底内容，不能视为有效翻译。',
            ),
          ],
          const SizedBox(height: 10),
          Text(t.sourceText, style: const TextStyle(fontSize: 13.5, color: Color(0xFF64748B), height: 1.5)),
          const Divider(height: 22),
          SelectableText(
            t.targetText,
            style: TextStyle(
              fontSize: 17,
              height: 1.55,
              fontWeight: FontWeight.w700,
              color: warning ? const Color(0xFF92600A) : const Color(0xFF064E3B),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              SpeakButton(
                state: state,
                text: t.targetText,
                languageTag: targetLanguageTag,
                label: targetLanguageTag.startsWith('en') ? '朗读英文译文' : '朗读中文译文',
                dense: true,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TranslationHistoryCard extends StatelessWidget {
  final Translation t;
  final VoidCallback onCopy;
  final VoidCallback onDelete;
  const _TranslationHistoryCard({required this.t, required this.onCopy, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: const Color(0xFFE7EEFE), borderRadius: BorderRadius.circular(8)),
                child: Text(t.directionLabel,
                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: Color(0xFF1D4ED8))),
              ),
              const SizedBox(width: 8),
              Text(DateFmt.short(t.createdAt), style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8))),
              const Spacer(),
              IconButton(tooltip: '复制译文', onPressed: onCopy, icon: const Icon(Icons.copy_rounded, size: 18)),
              IconButton(
                tooltip: '删除',
                onPressed: onDelete,
                icon: const Icon(Icons.delete_outline, size: 20, color: Color(0xFFB91C1C)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(t.sourceText, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: Color(0xFF64748B), height: 1.45)),
          const SizedBox(height: 4),
          Text(t.targetText, maxLines: 3, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: Color(0xFF1E293B), height: 1.45)),
        ],
      ),
    );
  }
}
