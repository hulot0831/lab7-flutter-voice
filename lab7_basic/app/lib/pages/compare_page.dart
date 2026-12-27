/// C2-B 对比实验页（课件 P79 四种模式）：
///  1. 朗读对比（默认）：端侧 / 服务器“非同音频朗读”分组，严格同音频双端识别预留 Sherpa；
///  2. TTS 对比：同句顺序调用端侧与服务器 TTS，禁止重叠播放，保留多口径计时；
///  3. 仅服务器端跑语料：8 条 WAV 批量 /api/asr?format=wav + WS 20ms 节奏复测；
///  4. 导出报告：分组汇总/均值/中位数/有效样本量/逐条明细 + HTML/CSV 导出与筛选。
///
/// 所有指标经 BenchRunner → /api/bench/submit 落库；未观测值保持 null（显示 “—”），
/// 不使用 0 或模拟数据；mock/真实数据由独立数据库与服务端批次隔离。
library;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../common/api_exception.dart';
import '../components/common.dart';
import '../model/bench_metric.dart';
import '../model/bench_report.dart';
import '../model/corpus.dart';
import '../service/app_state.dart';
import '../service/bench/bench_runner.dart';
import '../service/voice/speech_models.dart';
import '../service/voice/voice_session.dart';

class ComparePage extends StatefulWidget {
  final AppState state;
  const ComparePage({super.key, required this.state});

  @override
  State<ComparePage> createState() => _ComparePageState();
}

class _ComparePageState extends State<ComparePage>
    with SingleTickerProviderStateMixin {
  late final BenchRunner runner;
  late final TabController _tabs;

  CorpusInfo? _corpus;
  BenchReport? _report;
  bool _loadingCorpus = true;
  bool _loadingReport = true;
  bool _reportEmpty = false;
  String? _corpusError;
  String? _reportError;

  // 朗读对比交互状态
  CorpusItem? _readItem;
  VoiceEngineKind _readEngine = VoiceEngineKind.device;
  String _readLocale = 'zh_CN';

  // TTS 对比句子（默认 3 句，语料加载后自动替换为前 3 条参考文本，可编辑）
  static const List<String> _ttsIds = <String>['1', '2', '3'];
  late final List<TextEditingController> _ttsCtrls = <TextEditingController>[
    TextEditingController(text: '今天天气很好，我们一起去公园散步吧。'),
    TextEditingController(text: '语音对比实验正在记录端侧与服务器的合成耗时。'),
    TextEditingController(text: 'The quick brown fox jumps over the lazy dog.'),
  ];
  String _ttsLang = 'zh-CN';
  bool _ttsAutoFilled = false;

  // 报告筛选（null = 全部）
  String? _fMode;
  String? _fEngine;
  String? _fKind;
  String? _fBatch;
  String? _fPlatform;
  String? _fDevice;

  @override
  void initState() {
    super.initState();
    runner = BenchRunner(
      api: widget.state.api,
      engines: widget.state.voice,
      session: widget.state.asr,
      // C3-A：机型/系统版本（含荣耀 HarmonyOS 与兼容 API），设置页可更正；
      // 用闭包保证识别完成或手动修改后，下一条落库立即取到最新值。
      device: widget.state.deviceProfile.effectiveLabel,
      deviceLabelBuilder: () => widget.state.deviceProfile.effectiveLabel,
    );
    _tabs = TabController(length: 4, vsync: this);
    _loadCorpus();
    _loadReport();
  }

  @override
  void dispose() {
    _tabs.dispose();
    for (final c in _ttsCtrls) {
      c.dispose();
    }
    runner.dispose();
    super.dispose();
  }

  // ---------- 数据加载 ----------
  Future<void> _loadCorpus() async {
    setState(() {
      _loadingCorpus = true;
      _corpusError = null;
    });
    try {
      final c = await widget.state.api.corpus();
      if (!mounted) return;
      setState(() {
        _corpus = c;
        if (c.items.isNotEmpty) {
          _readItem = c.items.first;
          runner.selectAll(
              c.items.where((e) => e.available).map((e) => e.itemId));
          if (!_ttsAutoFilled) {
            for (var i = 0; i < _ttsCtrls.length && i < c.items.length; i++) {
              _ttsCtrls[i].text = c.items[i].refText;
            }
            _ttsAutoFilled = true;
          }
        }
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _corpusError = e.message);
    } catch (e) {
      if (mounted) setState(() => _corpusError = '$e');
    } finally {
      if (mounted) setState(() => _loadingCorpus = false);
    }
  }

  Future<void> _loadReport() async {
    setState(() {
      _loadingReport = true;
      _reportError = null;
      _reportEmpty = false;
    });
    try {
      final r = await widget.state.api.benchReport();
      if (mounted) setState(() => _report = r);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _report = null;
          _reportEmpty = e.statusCode == 400;
          _reportError = e.statusCode == 400 ? null : e.message;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _reportError = '$e');
    } finally {
      if (mounted) setState(() => _loadingReport = false);
    }
  }

  // ---------- 报告筛选 ----------
  List<BenchRecord> get _allRows => _report?.rows ?? const <BenchRecord>[];

  List<BenchRecord> get _filteredRows {
    return _allRows.where((r) {
      if (_fMode != null && r.testMode != _fMode) return false;
      if (_fEngine != null && r.engine != _fEngine) return false;
      if (_fKind != null && r.kind != _fKind) return false;
      if (_fBatch != null && r.batchId != _fBatch) return false;
      if (_fPlatform != null && r.platform != _fPlatform) return false;
      if (_fDevice != null && r.device != _fDevice) return false;
      return true;
    }).toList();
  }

  Map<String, String> get _serverFilters {
    final m = <String, String>{};
    if (_fBatch != null) m['batch_id'] = _fBatch!;
    if (_fMode != null) m['test_mode'] = _fMode!;
    if (_fPlatform != null) m['platform'] = _fPlatform!;
    if (_fDevice != null) m['device'] = _fDevice!;
    if (_fEngine != null) m['engine'] = _fEngine!;
    if (_fKind != null) m['kind'] = _fKind!;
    return m;
  }

  List<String> _distinct(String Function(BenchRecord) pick) {
    final s = _allRows.map(pick).where((v) => v.isNotEmpty).toSet().toList()
      ..sort();
    return s;
  }

  void _resetFilters() => setState(() {
        _fMode = _fEngine = _fKind = _fBatch = _fPlatform = _fDevice = null;
      });

  Future<void> _openReport(String format) async {
    if (_reportEmpty || _report == null) {
      await _showReportInfo();
      return;
    }
    final uri = Uri.parse(widget.state.api
        .reportUrl(format: format, filters: _serverFilters));
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('无法打开 $uri')));
    }
  }

  Future<void> _showReportInfo() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.assessment_outlined),
        title: const Text('对比报告尚未生成'),
        content: const Text(
          '服务端通过 /api/bench/submit 接收真实对比指标，由 /api/bench/report 汇总，'
          '并生成 CSV 与带柱状图的 HTML 报告。\n\n'
          '当前数据库还没有任何 bench 测量记录（接口按契约返回 400 no measurements）。'
          '请在“朗读对比 / TTS 对比 / 服务端跑语料”中完成至少一次真实测量；'
          '未观测到的首字延迟等指标会保持缺失（显示 “—”），不会以 0 或模拟数据代替。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  // ---------- 朗读交互 ----------
  Future<void> _onReadButton() async {
    if (runner.readBusy) {
      // 停止后无论成功落库、空结果还是引擎不一致，都给明确反馈；
      // 失败/空结果不会产生无效指标，且会话状态已收敛，可直接开始下一条。
      final saved = await runner.stopReadAloud();
      if (saved == null && mounted) {
        _snack(runner.readNotice ??
            widget.state.asr.errorMessage ??
            '本次朗读未完成，未提交指标；可直接开始下一条。');
      }
      return;
    }
    final item = _readItem;
    if (item == null) {
      _snack('请先选择一条语料');
      return;
    }
    if (_readEngine == VoiceEngineKind.server &&
        !widget.state.voice.serverUploadAllowed) {
      _snack('请先开启下方“允许上传录音到服务器识别”隐私开关');
      return;
    }
    final ok = await runner.startReadAloud(
      item: item,
      engine: _readEngine,
      localeId: _readLocale,
    );
    if (!ok && mounted) {
      _snack(runner.readNotice ??
          widget.state.asr.errorMessage ??
          '朗读启动失败，请检查语音引擎、隐私开关与麦克风权限。');
    }
  }

  // ============ 构建 ============
  @override
  Widget build(BuildContext context) {
    final listenable = Listenable.merge(
        <Listenable>[runner, widget.state.asr, widget.state.voice]);
    return AnimatedBuilder(
      animation: listenable,
      builder: (context, _) {
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: _buildBatchCard(),
            ),
            TabBar(
              controller: _tabs,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: const [
                Tab(icon: Icon(Icons.mic_none), text: '朗读对比'),
                Tab(icon: Icon(Icons.record_voice_over_outlined), text: 'TTS 对比'),
                Tab(icon: Icon(Icons.cloud_upload_outlined), text: '服务端跑语料'),
                Tab(icon: Icon(Icons.assessment_outlined), text: '报告导出'),
              ],
            ),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  _buildReadAloudTab(),
                  _buildTtsTab(),
                  _buildCorpusTab(),
                  _buildReportTab(),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  // ---------- 顶部批次/进度卡 ----------
  Widget _buildBatchCard() {
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.science_outlined,
                  size: 18, color: Color(0xFF1D4ED8)),
              const SizedBox(width: 8),
              Expanded(
                child: Text('批次 ${runner.batchId}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13.5, fontWeight: FontWeight.w800)),
              ),
              TextButton.icon(
                onPressed: runner.running
                    ? null
                    : () {
                        runner.startNewBatch();
                        _snack('已开始新批次（本地列表已清空，服务端历史保留）');
                      },
                icon: const Icon(Icons.add, size: 16),
                label: const Text('新批次'),
              ),
            ],
          ),
          // C3-A：机型识别为异步通道，监听 DeviceProfile 使识别完成/手动更正后
          // 本行立即刷新；落库时 BenchRunner 也通过同一提供者取最新值。
          ListenableBuilder(
            listenable: widget.state.deviceProfile,
            builder: (context, _) => Text(
              '平台 ${runner.platform} · 设备 ${runner.effectiveDevice}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B), height: 1.35),
            ),
          ),
          if (runner.running) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: LinearProgressIndicator(
                    value: runner.progress == 0 ? null : runner.progress,
                    minHeight: 8,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(width: 10),
                Text('${runner.doneUnits}/${runner.totalUnits}',
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w700)),
                const SizedBox(width: 8),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFDC2626)),
                  onPressed: runner.requestStop,
                  icon: const Icon(Icons.stop, size: 16),
                  label: const Text('停止测试'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(runner.currentLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Color(0xFF475569))),
          ],
          const SizedBox(height: 6),
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _miniChip('本批次已落库 ${runner.records.length}',
                  const Color(0xFF047857), const Color(0xFFE7F7EF)),
              _miniChip('失败 ${runner.failures.length}',
                  runner.failures.isEmpty
                      ? const Color(0xFF64748B)
                      : const Color(0xFFB91C1C),
                  runner.failures.isEmpty
                      ? const Color(0xFFF1F5F9)
                      : const Color(0xFFFDECEC)),
              if (runner.warmupMessage != null)
                Text(runner.warmupMessage!,
                    style:
                        const TextStyle(fontSize: 11.5, color: Color(0xFFB45309))),
            ],
          ),
          if (runner.lastError != null) ...[
            const SizedBox(height: 8),
            StatusBanner(kind: BannerKind.error, text: runner.lastError!),
          ],
        ],
      ),
    );
  }

  Widget _miniChip(String text, Color fg, Color bg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration:
          BoxDecoration(color: bg, borderRadius: BorderRadius.circular(9)),
      child: Text(text,
          style: TextStyle(
              fontSize: 11.5, fontWeight: FontWeight.w700, color: fg)),
    );
  }

  // ============ Tab 1：朗读对比 ============
  Widget _buildReadAloudTab() {
    final session = widget.state.asr;
    final voice = widget.state.voice;
    final readRecords = runner.records
        .where((r) => r.testMode.startsWith('read_aloud'))
        .toList();
    final readFailures = runner.failures
        .where((f) => f.testMode.startsWith('read_aloud'))
        .toList();

    return pageScrollView(
      children: [
        const SectionTitle('朗读对比 · 现场分次朗读'),
        const StatusBanner(
          kind: BannerKind.warning,
          text: '当前端侧系统语音引擎 supportsPcmInput=false，无法把同一份 PCM 同时送入双端。'
              '以下端侧/服务器为“非同音频朗读”分组：需分别现场朗读同一句参考文本，'
              'CER 仅在各自分组内参考，不得冒充严格同音频实验。严格同音频双端识别预留后续 Sherpa 外部 PCM 接入。',
        ),
        const SizedBox(height: 12),
        _buildEngineCapabilityCard(),
        const SizedBox(height: 12),
        _buildCorpusPickerCard(),
        const SizedBox(height: 12),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SegmentedButton<VoiceEngineKind>(
                    segments: const [
                      ButtonSegment(
                          value: VoiceEngineKind.device,
                          icon: Icon(Icons.phone_iphone, size: 17),
                          label: Text('端侧分组')),
                      ButtonSegment(
                          value: VoiceEngineKind.server,
                          icon: Icon(Icons.cloud, size: 17),
                          label: Text('服务器分组')),
                    ],
                    selected: <VoiceEngineKind>{_readEngine},
                    onSelectionChanged: runner.readBusy
                        ? null
                        : (s) => setState(() => _readEngine = s.first),
                  ),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'zh_CN', label: Text('中文')),
                      ButtonSegment(value: 'en_US', label: Text('English')),
                    ],
                    selected: <String>{_readLocale},
                    onSelectionChanged: runner.readBusy
                        ? null
                        : (s) => setState(() => _readLocale = s.first),
                  ),
                ],
              ),
              // 选中端侧分组且启动探测已明确不可用时，在按钮上方常驻原因与出路，
              // 避免用户反复点击只得到 error_busy，也防止把服务器回退误当端侧。
              if (_readEngine == VoiceEngineKind.device &&
                  !voice.probe.asrAvailable &&
                  !voice.probing &&
                  voice.probe.checkedAt.millisecondsSinceEpoch > 0) ...[
                StatusBanner(
                    kind: BannerKind.error, text: voice.probe.asrDetail),
                const SizedBox(height: 12),
              ],
              const SizedBox(height: 14),
              Center(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: runner.readBusy
                        ? const Color(0xFFDC2626)
                        : const Color(0xFF1D4ED8),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 28, vertical: 16),
                  ),
                  onPressed: _onReadButton,
                  icon: Icon(runner.readBusy ? Icons.stop : Icons.mic,
                      size: 22),
                  label: Text(
                    runner.readBusy
                        ? '停止并识别（${_readEngine == VoiceEngineKind.server ? "服务器" : "端侧"}）'
                        : '开始现场朗读（${_readEngine == VoiceEngineKind.server ? "服务器" : "端侧"}）',
                    style: const TextStyle(fontSize: 15),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              if (session.isBusy || session.status == VoiceStatus.error) ...[
                Center(
                  child: Text(
                    session.isBusy
                        ? '${session.status == VoiceStatus.stopping ? "正在停止并等待 final" : "录音中"} · ${(session.elapsedMs / 1000).toStringAsFixed(1)} s'
                        : '本次朗读未完成',
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
                if (session.liveText.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFF),
                        borderRadius: BorderRadius.circular(10)),
                    child: Text(session.liveText,
                        style: const TextStyle(fontSize: 13.5, height: 1.5)),
                  ),
                ],
                if (session.errorMessage != null) ...[
                  const SizedBox(height: 8),
                  StatusBanner(
                      kind: BannerKind.error, text: session.errorMessage!),
                ],
              ],
              // 空结果/引擎不一致/提交失败等 runner 层提示；若 session 已展示
              // 同类错误横幅则不重复渲染。
              if (runner.readNotice != null &&
                  runner.readNotice!.trim().isNotEmpty &&
                  session.errorMessage == null) ...[
                const SizedBox(height: 8),
                StatusBanner(
                    kind: BannerKind.warning, text: runner.readNotice!),
              ],
              const SizedBox(height: 6),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: voice.serverUploadAllowed,
                onChanged: (v) => voice.setUploadAudio(v),
                title: const Text('允许上传录音到服务器识别（隐私硬门禁）',
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                subtitle: const Text(
                    '关闭时服务器分组与 WS 不会建立音频上行；端侧分组不受此开关影响。',
                    style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
        if (runner.lastReadRecord != null) ...[
          const SizedBox(height: 12),
          _RecordCard(record: runner.lastReadRecord!),
        ],
        if (readFailures.isNotEmpty) ...[
          const SizedBox(height: 12),
          _FailureList(
            failures: readFailures,
            onRetry: () => runner.retryFailuresWhere(
                (f) => f.testMode.startsWith('read_aloud')),
            busy: runner.running,
          ),
        ],
        const SizedBox(height: 16),
        SectionTitle('本批次朗读记录（${readRecords.length}）'),
        if (readRecords.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('尚未完成朗读。端侧与服务器请分别朗读同一条参考文本。',
                style: TextStyle(fontSize: 12.5, color: Color(0xFF94A3B8))),
          )
        else
          ...readRecords.reversed.map((r) => _RecordCard(record: r)),
        const SizedBox(height: 16),
        _buildSherpaReservedCard(),
      ],
    );
  }

  Widget _buildEngineCapabilityCard() {
    final probe = widget.state.voice.probe;
    return AppCard(
      color: const Color(0xFFF8FAFF),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(children: [
            Icon(Icons.memory, size: 18, color: Color(0xFF1D4ED8)),
            SizedBox(width: 8),
            Text('引擎能力与口径',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
          ]),
          const SizedBox(height: 8),
          _capabilityLine('端侧 ASR/TTS',
              'ASR ${probe.asrAvailable ? "可用" : "不可用"} · TTS ${probe.ttsAvailable ? "可用" : "不可用"}；端侧引擎 supportsPcmInput=false'),
          _capabilityLine('服务器',
              'WS /ws/asr 支持外部 PCM（20ms/640B）；批量 POST /api/asr?format=wav；TTS POST /api/tts'),
          _capabilityLine('计时口径',
              '朗读 first=首条非空结果；批量 WAV 无首字（null）；TTS 区分系统 start、服务端首块、HTTP 往返与播放结束'),
        ],
      ),
    );
  }

  Widget _capabilityLine(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(k,
                style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1D4ED8))),
          ),
          Expanded(
            child: Text(v,
                style: const TextStyle(
                    fontSize: 12.5, height: 1.45, color: Color(0xFF475569))),
          ),
        ],
      ),
    );
  }

  Widget _buildCorpusPickerCard() {
    if (_loadingCorpus) return const LoadingView(label: '加载语料清单…');
    if (_corpusError != null) {
      return ErrorRetryView(message: _corpusError!, onRetry: _loadCorpus);
    }
    final items = _corpus?.items ?? const <CorpusItem>[];
    if (items.isEmpty) {
      return const EmptyView(
          icon: Icons.library_books_outlined, title: '服务端暂无语料');
    }
    _readItem ??= items.first;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.format_quote, size: 18, color: Color(0xFF1D4ED8)),
              const SizedBox(width: 8),
              const Text('选择朗读参考语料',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
              const Spacer(),
              Text('共 ${items.length} 条',
                  style: const TextStyle(fontSize: 12, color: Color(0xFF64748B))),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: items.map((c) {
              final selected = _readItem?.itemId == c.itemId;
              return ChoiceChip(
                label: Text(c.itemId),
                selected: selected,
                onSelected: (_) => setState(() => _readItem = c),
              );
            }).toList(),
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: const Color(0xFFF8FAFF),
                borderRadius: BorderRadius.circular(12)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_readItem!.refText,
                    style: const TextStyle(fontSize: 15, height: 1.6)),
                const SizedBox(height: 6),
                Text(
                    '${_readItem!.scene.isEmpty ? "语料" : _readItem!.scene} · ${_readItem!.durationLabel} · ${_readItem!.bytes} B WAV',
                    style: const TextStyle(
                        fontSize: 11.5, color: Color(0xFF64748B))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSherpaReservedCard() {
    return Opacity(
      opacity: 0.92,
      child: AppCard(
        color: const Color(0xFFF8FAFC),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                  color: const Color(0xFFE2E8F0),
                  borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.developer_board, color: Color(0xFF64748B)),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('严格同音频双端识别 · Sherpa 预留位',
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13.5,
                          color: Color(0xFF475569))),
                  SizedBox(height: 4),
                  Text(
                    '后续接入 Sherpa 离线引擎并实现外部 PCM 喂入后，将在此处使用同一份录音并行识别，'
                    '得到严格可比的 CER/RTF。C2-B 不提前安装模型，也不以分次朗读冒充该实验。',
                    style: TextStyle(
                        fontSize: 12.5, height: 1.5, color: Color(0xFF64748B)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============ Tab 2：TTS 对比 ============
  Widget _buildTtsTab() {
    final ttsRecords = runner.records
        .where((r) => r.testMode == BenchMode.ttsCompare)
        .toList();
    final ttsFailures = runner.failures
        .where((f) => f.testMode == BenchMode.ttsCompare)
        .toList();

    return pageScrollView(
      children: [
        const SectionTitle('TTS 对比 · 同句顺序双端'),
        const StatusBanner(
          kind: BannerKind.info,
          text: '每句先调用端侧系统 TTS（Android/鸿蒙为系统 TextToSpeech，Apple 平台为 AVSpeechSynthesizer），'
              '播放结束后再调用服务器 /api/tts，严格顺序执行、禁止重叠播放。'
              'first 列在端侧为系统 start 事件延迟（非音频首包），'
              '在服务器为首个 PCM 块；HTTP 往返与播放完成耗时保留在明细 notes，口径不混算。',
        ),
        const SizedBox(height: 12),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // C3-A：窄屏（360/390dp）下语言分段按钮与“恢复默认句”会超出
              // 一行，用 Wrap 在宽度不足时自动换行，禁止横向溢出。
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('合成语言',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'zh-CN', label: Text('中文')),
                      ButtonSegment(value: 'en-US', label: Text('English')),
                    ],
                    selected: <String>{_ttsLang},
                    onSelectionChanged:
                        runner.running ? null : (s) => setState(() => _ttsLang = s.first),
                  ),
                  TextButton.icon(
                    onPressed: runner.running
                        ? null
                        : () {
                            const defaults = <String>[
                              '今天天气很好，我们一起去公园散步吧。',
                              '语音对比实验正在记录端侧与服务器的合成耗时。',
                              'The quick brown fox jumps over the lazy dog.',
                            ];
                            for (var i = 0; i < _ttsCtrls.length; i++) {
                              _ttsCtrls[i].text = defaults[i];
                            }
                            _ttsAutoFilled = false;
                          },
                    icon: const Icon(Icons.restart_alt, size: 17),
                    label: const Text('恢复默认句'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              for (var i = 0; i < _ttsCtrls.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: TextField(
                    controller: _ttsCtrls[i],
                    enabled: !runner.running,
                    maxLines: 2,
                    decoration: InputDecoration(
                      labelText: '对比句 ${i + 1}（item_id=tts_${_ttsIds[i]}）',
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              const SizedBox(height: 4),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14)),
                onPressed: runner.running ? null : _runTts,
                icon: const Icon(Icons.queue_music),
                label: Text(runner.running
                    ? '正在顺序执行…（可在顶部停止）'
                    : '依次对比 ${_ttsCtrls.length} 句（每句端侧 → 服务器）'),
              ),
            ],
          ),
        ),
        if (ttsFailures.isNotEmpty) ...[
          const SizedBox(height: 12),
          _FailureList(
            failures: ttsFailures,
            onRetry: () => runner
                .retryFailuresWhere((f) => f.testMode == BenchMode.ttsCompare),
            busy: runner.running,
          ),
        ],
        const SizedBox(height: 16),
        SectionTitle('逐句对比结果（${ttsRecords.length} 条）'),
        for (var i = 0; i < _ttsCtrls.length; i++)
          _buildTtsCaseSection(_ttsIds[i], i + 1),
      ],
    );
  }

  Future<void> _runTts() async {
    final cases = <TtsCase>[];
    for (var i = 0; i < _ttsCtrls.length; i++) {
      final text = _ttsCtrls[i].text.trim();
      if (text.isEmpty) continue;
      cases.add(TtsCase(
          itemId: _ttsIds[i], text: text, languageTag: _ttsLang));
    }
    if (cases.length < 3) {
      _snack('请至少填写 3 句中的有效句子（当前 ${cases.length} 句）');
      return;
    }
    await runner.runTtsComparison(cases);
  }

  Widget _buildTtsCaseSection(String caseId, int index) {
    final rows = runner.records
        .where((r) =>
            r.testMode == BenchMode.ttsCompare && r.itemId == 'tts_$caseId')
        .toList();
    BenchRecord? app;
    BenchRecord? server;
    for (final r in rows) {
      if (r.engine == 'app') app = r;
      if (r.engine == 'server') server = r;
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('句 $index · tts_$caseId',
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
            const SizedBox(height: 8),
            LayoutBuilder(builder: (context, constraints) {
              final wide = constraints.maxWidth > 640;
              final cards = [
                _TtsEngineColumn(record: app, engineWire: 'app'),
                _TtsEngineColumn(record: server, engineWire: 'server'),
              ];
              if (wide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: cards[0]),
                    const SizedBox(width: 10),
                    Expanded(child: cards[1]),
                  ],
                );
              }
              return Column(children: [cards[0], const SizedBox(height: 10), cards[1]]);
            }),
          ],
        ),
      ),
    );
  }

  // ============ Tab 3：仅服务端跑语料 ============
  Widget _buildCorpusTab() {
    final items = _corpus?.items ?? const <CorpusItem>[];
    final batchRecords = runner.records
        .where((r) =>
            r.testMode == BenchMode.serverWavBatch ||
            r.testMode == BenchMode.serverWsPace)
        .toList();
    final corpusFailures = runner.failures
        .where((f) =>
            f.testMode == BenchMode.serverWavBatch ||
            f.testMode == BenchMode.serverWsPace)
        .toList();

    return pageScrollView(
      children: [
        SectionTitle('仅服务器端跑语料（${_corpus?.count ?? items.length} 条，16 kHz）'),
        const StatusBanner(
          kind: BannerKind.info,
          text: '批量 WAV 走 POST /api/asr?format=wav（整文件识别，无法观测首字，first 保持缺失）；'
              'WS 节奏复测把 WAV 去头为 PCM，按 20ms/640B 实时推 /ws/asr。'
              '“批量识别 / 实时回放 / 真人朗读”是三种不同计时口径，分开标记，均值不混算。'
              '正式批量前自动预热 1 条，预热不提交、不计入统计。',
        ),
        const SizedBox(height: 12),
        // D1：严格同音频 8 条 × 本机 Sherpa / 服务器 WS 配对（独立 d1_ 批次与 test_mode）。
        _buildD1SameAudioCard(items),
        const SizedBox(height: 12),
        if (_loadingCorpus)
          const LoadingView(label: '加载语料清单…')
        else if (_corpusError != null)
          ErrorRetryView(message: _corpusError!, onRetry: _loadCorpus)
        else if (items.isEmpty)
          const EmptyView(icon: Icons.library_books_outlined, title: '服务端暂无语料')
        else ...[
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // C3-A：窄屏头部三个元素改用 Wrap，避免 360dp 横向溢出。
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('选择语料（已选 ${runner.selectedCount}/${items.length}）',
                        style: const TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 14)),
                    TextButton(
                      onPressed: runner.running
                          ? null
                          : () => runner.selectAll(items.map((e) => e.itemId)),
                      child: const Text('全部运行'),
                    ),
                    TextButton(
                      onPressed:
                          runner.running ? null : runner.clearSelection,
                      child: const Text('清空'),
                    ),
                  ],
                ),
                const Divider(height: 1),
                ...items.map((c) => _buildSelectableCorpusTile(c)),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 18, vertical: 14)),
                      onPressed: (runner.running || runner.selectedCount == 0)
                          ? null
                          : () => runner.runWavBatch(items),
                      icon: const Icon(Icons.upload_file),
                      label: const Text('批量 WAV 识别（/api/asr?format=wav）'),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 18, vertical: 14)),
                      onPressed: (runner.running || runner.selectedCount == 0)
                          ? null
                          : () => runner.runWsPaceBatch(items),
                      icon: const Icon(Icons.graphic_eq),
                      label: const Text('WS 20ms 节奏回放复测'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
        if (corpusFailures.isNotEmpty) ...[
          const SizedBox(height: 12),
          _FailureList(
            failures: corpusFailures,
            onRetry: () => runner.retryFailuresWhere((f) =>
                f.testMode == BenchMode.serverWavBatch ||
                f.testMode == BenchMode.serverWsPace),
            busy: runner.running,
          ),
        ],
        const SizedBox(height: 16),
        SectionTitle('本批次服务端识别结果（${batchRecords.length}）'),
        if (batchRecords.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('尚未运行。勾选语料后点击上方按钮；结果会逐条提交并显示 CER/RTF。',
                style: TextStyle(fontSize: 12.5, color: Color(0xFF94A3B8))),
          )
        else
          ...batchRecords.reversed.map((r) => _RecordCard(record: r)),
      ],
    );
  }

  // ================= D1：严格同音频 8×2 卡片 =================

  Widget _d1SourceChip(String title, String subtitle, Color color, IconData icon) {
    return Container(
      width: 250,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w800, color: color)),
                const SizedBox(height: 2),
                Text(subtitle,
                    style: const TextStyle(fontSize: 10.5, height: 1.35, color: Color(0xFF475569))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _d1Metric(String label, String value) {
    return Text.rich(
      TextSpan(children: [
        TextSpan(
            text: '$label ',
            style: const TextStyle(fontSize: 10, color: Color(0xFF94A3B8))),
        TextSpan(
            text: value,
            style: const TextStyle(
                fontSize: 10.5, fontWeight: FontWeight.w700, color: Color(0xFF334155))),
      ]),
    );
  }

  Widget _d1VerifyBadge(D1PairState p) {
    final String text;
    final Color color;
    final IconData icon;
    if (p.bytesMatch == false || p.shaMatch == false) {
      text = 'SHA/字节不一致';
      color = const Color(0xFFDC2626);
      icon = Icons.gpp_bad;
    } else if (p.bytesMatch == true && p.shaMatch == true) {
      text = 'SHA/字节一致';
      color = const Color(0xFF16A34A);
      icon = Icons.verified;
    } else if (p.server.record != null) {
      text = '摘要 unavailable';
      color = const Color(0xFFD97706);
      icon = Icons.help_outline;
    } else {
      text = '待核对';
      color = const Color(0xFF94A3B8);
      icon = Icons.hourglass_empty;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 4),
        Text(text,
            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: color)),
      ]),
    );
  }

  Widget _d1SideBox(D1PairState p, {required bool local}) {
    final side = local ? p.local : p.server;
    final Color accent =
        local ? const Color(0xFF0F766E) : const Color(0xFF1D4ED8);
    final title = local
        ? '本机 Sherpa · engine=app · bytes=0（离线）'
        : '服务器 Sherpa · engine=server · WS 上行';
    final rec = side.record;
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(local ? Icons.phone_android : Icons.cloud, size: 13, color: accent),
              const SizedBox(width: 4),
              Expanded(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: accent)),
              ),
              if (rec != null)
                const Icon(Icons.check_circle, size: 14, color: Color(0xFF16A34A))
              else if (side.error != null)
                const Icon(Icons.error, size: 14, color: Color(0xFFDC2626))
              else
                Text(runner.running ? '等待/运行中' : '待运行',
                    style: const TextStyle(fontSize: 10, color: Color(0xFF94A3B8))),
            ],
          ),
          const SizedBox(height: 4),
          if (rec != null) ...[
            Text(rec.text.isEmpty ? '（空文本，不应落库）' : rec.text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11.5, height: 1.35)),
            const SizedBox(height: 4),
            Wrap(spacing: 8, runSpacing: 2, children: [
              _d1Metric('first', rec.firstMs == null ? '—' : '${rec.firstMs!.toStringAsFixed(0)}ms'),
              _d1Metric('total', '${rec.totalMs?.toStringAsFixed(0) ?? "—"}ms'),
              _d1Metric('CER', rec.cer == null ? '—' : rec.cer!.toStringAsFixed(3)),
              _d1Metric('RTF', rec.rtf == null ? '—' : rec.rtf!.toStringAsFixed(3)),
              _d1Metric('bytes', '${rec.bytes}'),
            ]),
          ] else if (side.error != null)
            Text(side.error!,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10.5, height: 1.35, color: Color(0xFFDC2626)))
          else
            const Text('—', style: TextStyle(fontSize: 11, color: Color(0xFFCBD5E1))),
          if (!local && p.echoBytes != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '服务端回传 ${p.echoBytes}B · SHA256 ${p.shaMatch == true ? "一致" : p.shaMatch == false ? "不一致" : "未回传"}',
                style: TextStyle(
                    fontSize: 10,
                    color: p.shaMatch == false
                        ? const Color(0xFFDC2626)
                        : const Color(0xFF64748B)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildD1PairTile(D1PairState p) {
    final shaShort = p.pcmSha256.length >= 12
        ? p.pcmSha256.substring(0, 12)
        : p.pcmSha256;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 46,
                child: Text(p.itemId,
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
              ),
              Expanded(
                child: Text(p.refText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
              ),
              const SizedBox(width: 6),
              _d1VerifyBadge(p),
            ],
          ),
          if (p.pcmBytes > 0)
            Padding(
              padding: const EdgeInsets.only(top: 2, left: 46),
              child: Text(
                'PCM ${p.pcmBytes}B · ${p.audioMs.toStringAsFixed(0)}ms · ${p.chunkCount} 帧(640B,尾${p.tailFrameBytes}B) · SHA $shaShort…',
                style: const TextStyle(
                    fontSize: 10.5,
                    fontFamily: 'monospace',
                    color: Color(0xFF94A3B8)),
              ),
            ),
          const SizedBox(height: 6),
          LayoutBuilder(
            builder: (context, constraints) {
              final local = _d1SideBox(p, local: true);
              final server = _d1SideBox(p, local: false);
              if (constraints.maxWidth > 560) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: local),
                    const SizedBox(width: 8),
                    Expanded(child: server),
                  ],
                );
              }
              return Column(children: [local, const SizedBox(height: 8), server]);
            },
          ),
        ],
      ),
    );
  }

  Widget _buildD1SameAudioCard(List<CorpusItem> items) {
    final availableCount = items.where((e) => e.available).length;
    final hasEight = availableCount >= 8;
    final uploadOn = runner.engines.uploadAudio;
    final pairs = runner.d1Pairs;
    final donePairs = pairs.where((p) => p.bothDone).length;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.balance, size: 18, color: Color(0xFF0F766E)),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'D1 严格同音频 · 本机 Sherpa × 服务器 Sherpa（固定 zh_01–08，预期 16 行）',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            '同一条 WAV 只下载/去头一次并计算 SHA256，同一裸 PCM、同一 640B/20ms 节奏顺序回放两侧；'
            '本机 engine=app、bytes=0、离线推理；服务器 engine=server、记录真实上行字节并回传 bytes/SHA256 核对。'
            'total_ms 含全部 20ms 定速等待（约等于音频时长），不是纯推理速度。',
            style: TextStyle(fontSize: 12, height: 1.5, color: Color(0xFF475569)),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _d1SourceChip(
                  defaultTargetPlatform == TargetPlatform.iOS
                      ? '系统语音（不参与 D1）'
                      : '系统语音（不参与）',
                  defaultTargetPlatform == TargetPlatform.iOS
                      ? 'iOS 系统 speech_to_text 不支持外部 PCM 喂入（supportsPcmInput=false）；D1 双端固定 Sherpa，不寻找/安装第三方服务'
                      : '荣耀30 仅 FakeRecognitionService，C3 真机已验证不可用；D1 不寻找/安装第三方服务',
                  const Color(0xFFB91C1C), Icons.block),
              _d1SourceChip('本机 Sherpa',
                  '随包 streaming-zipformer-zh-14M · engine=app · 离线 · bytes=0',
                  const Color(0xFF0F766E), Icons.phone_android),
              _d1SourceChip('服务器 Sherpa',
                  '/ws/asr 20ms 上行同一 PCM · engine=server · 回传 bytes/SHA256',
                  const Color(0xFF1D4ED8), Icons.cloud),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: uploadOn
                  ? const Color(0xFF16A34A).withValues(alpha: 0.06)
                  : const Color(0xFFD97706).withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color: uploadOn
                      ? const Color(0xFF16A34A).withValues(alpha: 0.3)
                      : const Color(0xFFD97706).withValues(alpha: 0.35)),
            ),
            child: Row(
              children: [
                Icon(uploadOn ? Icons.lock_open : Icons.lock_outline,
                    size: 16,
                    color: uploadOn ? const Color(0xFF16A34A) : const Color(0xFFD97706)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    uploadOn
                        ? (defaultTargetPlatform == TargetPlatform.iOS
                            ? '上传授权已开启：允许把同一 PCM 经同一局域网 Wi-Fi 上行到设置页配置的实验服务器'
                                '（${runner.api.client.baseUrl}，WS /ws/asr；iOS 真机不使用 adb reverse）。'
                            : '上传授权已开启：允许把同一 PCM 上行到 D1 实验服务器（127.0.0.1:8777，经 adb reverse）。')
                        : '上传授权关闭：D1 服务器侧必须上行同一 PCM，关闭时无法运行（不会绕过或降级为仅本地）。',
                    style: TextStyle(
                        fontSize: 11.5,
                        height: 1.4,
                        color: uploadOn
                            ? const Color(0xFF15803D)
                            : const Color(0xFFB45309)),
                  ),
                ),
                Switch(
                  value: uploadOn,
                  onChanged: runner.running
                      ? null
                      : (v) => runner.engines.setUploadAudio(v),
                ),
              ],
            ),
          ),
          if (runner.d1LocalProbeDetail.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('本机 Sherpa：${runner.d1LocalProbeDetail}',
                style: const TextStyle(fontSize: 10.5, color: Color(0xFF64748B))),
          ],
          if (runner.d1WarmupMessage != null) ...[
            const SizedBox(height: 8),
            StatusBanner(kind: BannerKind.info, text: runner.d1WarmupMessage!),
          ],
          if (runner.d1Notice != null) ...[
            const SizedBox(height: 8),
            StatusBanner(
                kind: donePairs == 8 ? BannerKind.success : BannerKind.warning,
                text: runner.d1Notice!),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF0F766E),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 18, vertical: 14)),
                onPressed: (runner.running || !hasEight)
                    ? null
                    : () => runner.runSameAudioPairBatch(items),
                icon: const Icon(Icons.fact_check),
                label: Text(hasEight
                    ? '运行 D1 严格同音频 8×2（含双侧预热，约 2–3 分钟）'
                    : 'D1 需要 8 条可用语料（当前 $availableCount/8）'),
              ),
              if (runner.running)
                OutlinedButton.icon(
                  onPressed: runner.requestStop,
                  icon: const Icon(Icons.stop),
                  label: const Text('在当前单元边界停止'),
                ),
              if (runner.totalUnits > 0)
                Text(
                  '${runner.doneUnits}/${runner.totalUnits} 单元'
                  '${runner.currentLabel.isEmpty ? "" : " · ${runner.currentLabel}"}',
                  style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                ),
            ],
          ),
          if (pairs.isNotEmpty) ...[
            const Divider(height: 22),
            ...pairs.map(_buildD1PairTile),
          ],
        ],
      ),
    );
  }

  Widget _buildSelectableCorpusTile(CorpusItem c) {
    final checked = runner.isSelected(c.itemId);
    return InkWell(
      onTap: runner.running ? null : () => runner.toggleSelection(c.itemId),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 40,
              child: Checkbox(
                value: checked,
                onChanged: runner.running
                    ? null
                    : (_) => runner.toggleSelection(c.itemId),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(c.itemId,
                          style: const TextStyle(
                              fontWeight: FontWeight.w800, fontSize: 13)),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 1),
                        decoration: BoxDecoration(
                            color: const Color(0xFFF1F5F9),
                            borderRadius: BorderRadius.circular(7)),
                        child: Text(c.scene.isEmpty ? '语料' : c.scene,
                            style: const TextStyle(
                                fontSize: 11, color: Color(0xFF475569))),
                      ),
                      const Spacer(),
                      Text(c.durationLabel,
                          style: const TextStyle(
                              fontSize: 11.5, color: Color(0xFF64748B))),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(c.refText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, height: 1.45)),
                  Text(c.available ? 'WAV 可用 · ${c.bytes} B' : '音频缺失',
                      style: TextStyle(
                          fontSize: 11,
                          color: c.available
                              ? const Color(0xFF059669)
                              : const Color(0xFFDC2626))),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============ Tab 4：报告导出 ============
  Widget _buildReportTab() {
    final rows = _filteredRows;
    final groups = BenchGroupSummary.groupAll(rows);
    return pageScrollView(
      onRefresh: _loadReport,
      children: [
        const SectionTitle('报告导出 · 分组汇总与明细'),
        _buildReportActionsCard(rows.length),
        const SizedBox(height: 12),
        _buildFilterCard(),
        const SizedBox(height: 16),
        if (_loadingReport)
          const LoadingView(label: '加载报告…')
        else if (_reportError != null)
          ErrorRetryView(message: _reportError!, onRetry: _loadReport)
        else if (_reportEmpty || _report == null)
          AppCard(
            child: Column(
              children: [
                const EmptyView(
                  icon: Icons.bar_chart_outlined,
                  title: '暂无对比测量数据',
                  subtitle:
                      '完成至少一次真实测量后，这里展示按测试模式/引擎/类型分组的均值、中位数、有效样本量与逐条明细。',
                ),
                OutlinedButton.icon(
                  onPressed: _showReportInfo,
                  icon: const Icon(Icons.info_outline, size: 18),
                  label: const Text('报告入口 · 暂无测量数据'),
                ),
              ],
            ),
          )
        else ...[
          Text('服务端共 ${_report!.count} 条；当前筛选 ${rows.length} 条；'
              '分组按 (测试模式, engine, kind) 聚合，不同口径不混算。',
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF64748B))),
          const SizedBox(height: 10),
          if (groups.isEmpty)
            const EmptyView(
                icon: Icons.filter_alt_off_outlined,
                title: '当前筛选无记录',
                subtitle: '请调整或清空筛选条件。')
          else
            ...groups.map((g) => _GroupSummaryCard(summary: g)),
          const SizedBox(height: 16),
          SectionTitle('逐条结果明细（${rows.length}）'),
          ...rows.reversed.map((r) => _RecordCard(record: r)),
        ],
      ],
    );
  }

  Widget _buildReportActionsCard(int filteredCount) {
    return AppCard(
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton.icon(
            onPressed: () => _openReport('html'),
            icon: const Icon(Icons.open_in_browser),
            label: Text(_serverFilters.isEmpty
                ? '打开 HTML 报告（全量）'
                : '打开筛选 HTML（$filteredCount 条）'),
          ),
          OutlinedButton.icon(
            onPressed: () => _openReport('csv'),
            icon: const Icon(Icons.download_outlined),
            label: const Text('导出 CSV（当前筛选）'),
          ),
          OutlinedButton.icon(
            onPressed: _loadReport,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('刷新'),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterCard() {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.filter_alt_outlined,
                  size: 18, color: Color(0xFF1D4ED8)),
              const SizedBox(width: 8),
              // C3-A：窄屏长标题交给 Expanded 换行，尾部“清空筛选”保持可见。
              const Expanded(
                child: Text('筛选（批次 / 模式 / 平台 / 设备 / 引擎 / 类型）',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, height: 1.3)),
              ),
              TextButton(onPressed: _resetFilters, child: const Text('清空筛选')),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [
              _filterDropdown(
                label: '测试模式',
                value: _fMode,
                options: BenchMode.all,
                display: BenchMode.label,
                onChanged: (v) => setState(() => _fMode = v),
              ),
              _filterDropdown(
                label: '引擎',
                value: _fEngine,
                options: const ['app', 'server'],
                display: (v) => v == 'app' ? '端侧 app' : '服务器 server',
                onChanged: (v) => setState(() => _fEngine = v),
              ),
              _filterDropdown(
                label: '类型',
                value: _fKind,
                options: const ['asr', 'tts'],
                display: (v) => v.toUpperCase(),
                onChanged: (v) => setState(() => _fKind = v),
              ),
              _filterDropdown(
                label: '批次',
                value: _fBatch,
                options: _distinct((r) => r.batchId),
                display: (v) => v,
                onChanged: (v) => setState(() => _fBatch = v),
              ),
              _filterDropdown(
                label: '平台',
                value: _fPlatform,
                options: _distinct((r) => r.platform),
                display: (v) => v,
                onChanged: (v) => setState(() => _fPlatform = v),
              ),
              _filterDropdown(
                label: '设备',
                value: _fDevice,
                options: _distinct((r) => r.device),
                display: (v) => v,
                onChanged: (v) => setState(() => _fDevice = v),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _filterDropdown({
    required String label,
    required String? value,
    required List<String> options,
    required String Function(String) display,
    required ValueChanged<String?> onChanged,
  }) {
    final unique = options.toSet().toList();
    return SizedBox(
      width: 210,
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          border: const OutlineInputBorder(),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String?>(
            isDense: true,
            isExpanded: true,
            value: value,
            hint: const Text('全部', style: TextStyle(fontSize: 12.5)),
            items: [
              const DropdownMenuItem<String?>(
                  value: null, child: Text('全部', style: TextStyle(fontSize: 12.5))),
              ...unique.map((v) => DropdownMenuItem<String?>(
                    value: v,
                    child: Text(display(v),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5)),
                  )),
            ],
            onChanged: onChanged,
          ),
        ),
      ),
    );
  }
}

// ============ 复用展示组件 ============

/// 单条指标卡片：完整字段 + 点击查看详情/notes。
class _RecordCard extends StatelessWidget {
  final BenchRecord record;
  const _RecordCard({required this.record});

  @override
  Widget build(BuildContext context) {
    final isApp = record.isApp;
    final badgeColor = isApp ? const Color(0xFF7C3AED) : const Color(0xFF1D4ED8);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        onTap: () => _showDetail(context),
        padding: const EdgeInsets.all(13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                      color: badgeColor.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(8)),
                  child: Text(record.engineLabel,
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: badgeColor)),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(8)),
                  child: Text(record.kind.toUpperCase(),
                      style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF475569))),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${record.itemId} · ${BenchMode.label(record.testMode)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
                if (record.id != null)
                  Text('#${record.id}',
                      style: const TextStyle(
                          fontSize: 11, color: Color(0xFF94A3B8))),
              ],
            ),
            const SizedBox(height: 8),
            if (record.refText.trim().isNotEmpty)
              Text('参考：${record.refText}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 12.5, height: 1.45, color: Color(0xFF64748B))),
            if (record.text.trim().isNotEmpty) ...[
              const SizedBox(height: 3),
              Text('结果：${record.text}',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 13.5,
                      height: 1.5,
                      color: Color(0xFF0F172A),
                      fontWeight: FontWeight.w600)),
            ],
            const SizedBox(height: 9),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _metricPill('首字/首包', _fmtMs(record.firstMs)),
                _metricPill('总耗时', _fmtMs(record.totalMs)),
                _metricPill('音频', _fmtMs(record.audioMs)),
                _metricPill('RTF', record.rtf == null ? '—' : record.rtf!.toStringAsFixed(3)),
                _metricPill('CER', record.cer == null ? '—' : '${(record.cer! * 100).toStringAsFixed(1)}%'),
                _metricPill('bytes', '${record.bytes}'),
              ],
            ),
            if (record.notes.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(record.notes,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: Color(0xFF94A3B8), height: 1.4)),
            ],
          ],
        ),
      ),
    );
  }

  static String _fmtMs(double? v) {
    if (v == null) return '—';
    if (v >= 10000) return '${(v / 1000).toStringAsFixed(2)}s';
    return '${v.toStringAsFixed(1)}ms';
  }

  Widget _metricPill(String k, String v) {
    final missing = v == '—';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: missing ? const Color(0xFFF8FAFC) : const Color(0xFFF8FAFF),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: const Color(0xFFE6EAF2)),
      ),
      child: Text.rich(
        TextSpan(children: [
          TextSpan(
              text: '$k ',
              style: const TextStyle(fontSize: 11, color: Color(0xFF64748B))),
          TextSpan(
              text: v,
              style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: missing
                      ? const Color(0xFFCBD5E1)
                      : const Color(0xFF1E293B))),
        ]),
      ),
    );
  }

  void _showDetail(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${record.engineLabel} · ${record.kind.toUpperCase()} · ${record.itemId}'),
        content: SizedBox(
          width: 620,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _kv('服务端 id', '${record.id ?? "—"}'),
                _kv('落库时间', record.createdAt ?? '—'),
                _kv('批次 batch_id', record.batchId),
                _kv('测试模式', '${record.testMode}（${BenchMode.label(record.testMode)}）'),
                _kv('platform / device', '${record.platform} / ${record.device}'),
                _kv('model', record.model),
                _kv('client_key', record.clientKey),
                const Divider(),
                _kv('参考文本 ref_text', record.refText),
                _kv('识别/合成文本 text', record.text),
                const Divider(),
                _kv('first_ms（首字/首包/start）', record.firstMs?.toStringAsFixed(2) ?? 'null（客观缺失）'),
                _kv('total_ms', record.totalMs?.toStringAsFixed(2) ?? 'null'),
                _kv('audio_ms', record.audioMs?.toStringAsFixed(2) ?? 'null'),
                _kv('rtf（服务端计算）', record.rtf?.toStringAsFixed(4) ?? 'null'),
                _kv('cer（服务端计算，TTS 为空）', record.cer == null ? 'null/空' : record.cer!.toStringAsFixed(4)),
                _kv('bytes（实际上下行字节）', '${record.bytes}'),
                const Divider(),
                _kv('notes（口径与原始计时）', record.notes),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭')),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(k,
              style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF1D4ED8))),
          const SizedBox(height: 2),
          SelectableText(v.isEmpty ? '（空）' : v,
              style: const TextStyle(fontSize: 12.5, height: 1.45)),
        ],
      ),
    );
  }
}

/// TTS 单引擎列：展示该句该端的最新一条记录。
class _TtsEngineColumn extends StatelessWidget {
  final BenchRecord? record;
  final String engineWire;
  const _TtsEngineColumn({required this.record, required this.engineWire});

  @override
  Widget build(BuildContext context) {
    final isApp = engineWire == 'app';
    final color = isApp ? const Color(0xFF7C3AED) : const Color(0xFF1D4ED8);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: record == null
          ? SizedBox(
              height: 86,
              child: Center(
                child: Text('${isApp ? "端侧 app" : "服务器 server"}：等待运行',
                    style: const TextStyle(
                        fontSize: 12.5, color: Color(0xFF94A3B8))),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(isApp ? Icons.phone_iphone : Icons.cloud,
                        size: 16, color: color),
                    const SizedBox(width: 6),
                    Text(isApp ? '端侧 app' : '服务器 server',
                        style: TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w800, color: color)),
                    const Spacer(),
                    if (record!.id != null)
                      Text('#${record!.id}',
                          style: const TextStyle(
                              fontSize: 11, color: Color(0xFF94A3B8))),
                  ],
                ),
                const SizedBox(height: 6),
                Text(record!.model.isEmpty ? record!.engineLabel : record!.model,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11.5, color: Color(0xFF475569))),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _mini('首/start', _ms(record!.firstMs)),
                    _mini('总/合成', _ms(record!.totalMs)),
                    _mini('音频', _ms(record!.audioMs)),
                    _mini('RTF', record!.rtf?.toStringAsFixed(3) ?? '—'),
                    _mini('bytes', '${record!.bytes}'),
                  ],
                ),
                const SizedBox(height: 6),
                Text(record!.notes,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 10.5, color: Color(0xFF94A3B8), height: 1.4)),
              ],
            ),
    );
  }

  static String _ms(double? v) => v == null ? '—' : '${v.toStringAsFixed(0)}ms';

  Widget _mini(String k, String v) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFE6EAF2))),
      child: Text.rich(TextSpan(children: [
        TextSpan(text: '$k ', style: const TextStyle(fontSize: 10.5, color: Color(0xFF64748B))),
        TextSpan(
            text: v,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
      ])),
    );
  }
}

/// 分组汇总卡：均值/中位数/有效样本量，缺失显示 —。
class _GroupSummaryCard extends StatelessWidget {
  final BenchGroupSummary summary;
  const _GroupSummaryCard({required this.summary});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.insights, size: 17, color: Color(0xFF1D4ED8)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(summary.title,
                      style: const TextStyle(
                          fontSize: 13.5, fontWeight: FontWeight.w800)),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                      color: const Color(0xFFE7F7EF),
                      borderRadius: BorderRadius.circular(8)),
                  child: Text('有效样本 n=${summary.n}',
                      style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF047857))),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 14,
              runSpacing: 8,
              children: [
                _stat('首字/首包 mean', _ms(summary.firstMean)),
                _stat('首字/首包 median', _ms(summary.firstMedian)),
                _stat('总耗时 mean', _ms(summary.totalMean)),
                _stat('总耗时 median', _ms(summary.totalMedian)),
                _stat('音频 mean', _ms(summary.audioMean)),
                _stat('音频 median', _ms(summary.audioMedian)),
                _stat('RTF mean', _num(summary.rtfMean, 3)),
                _stat('RTF median', _num(summary.rtfMedian, 3)),
                _stat('CER mean', _pct(summary.cerMean)),
                _stat('CER median', _pct(summary.cerMedian)),
                _stat('bytes mean', _num(summary.bytesMean, 0)),
                _stat('bytes median', _num(summary.bytesMedian, 0)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _ms(double? v) =>
      v == null ? '—' : (v >= 10000 ? '${(v / 1000).toStringAsFixed(2)}s' : '${v.toStringAsFixed(1)}ms');
  static String _num(double? v, int digits) =>
      v == null ? '—' : v.toStringAsFixed(digits);
  static String _pct(double? v) =>
      v == null ? '—' : '${(v * 100).toStringAsFixed(1)}%';

  Widget _stat(String label, String value) {
    final missing = value == '—';
    return SizedBox(
      width: 150,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10.5, color: Color(0xFF94A3B8))),
          const SizedBox(height: 2),
          Text(value,
              style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  color: missing ? const Color(0xFFCBD5E1) : const Color(0xFF1E293B))),
        ],
      ),
    );
  }
}

/// 失败列表 + 模式内重试。
class _FailureList extends StatelessWidget {
  final List<BenchFailure> failures;
  final VoidCallback onRetry;
  final bool busy;
  const _FailureList(
      {required this.failures, required this.onRetry, required this.busy});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      color: const Color(0xFFFDF3F3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // C3-A：窄屏标题与重试按钮用 Wrap 换行，避免固定 Row 溢出。
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Icon(Icons.error_outline, size: 18, color: Color(0xFFB91C1C)),
              Text('失败 ${failures.length} 条（已成功项不会重复提交）',
                  style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13.5,
                      color: Color(0xFFB91C1C))),
              OutlinedButton.icon(
                onPressed: busy ? null : onRetry,
                icon: const Icon(Icons.refresh, size: 17),
                label: const Text('重试本组失败'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ...failures.map((f) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.chevron_right,
                        size: 16, color: Color(0xFFB91C1C)),
                    Expanded(
                      child: Text('${f.itemId} · ${BenchMode.label(f.testMode)}：${f.message}',
                          style: const TextStyle(
                              fontSize: 12.5, height: 1.45, color: Color(0xFF7F1D1D))),
                    ),
                  ],
                ),
              )),
        ],
      ),
    );
  }
}
