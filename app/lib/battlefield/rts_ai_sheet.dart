import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'rts_ai_director.dart';
import 'rts_command_api.dart';
import 'rts_recorder.dart';

/// Opens the sleek **Command Console / AI Director** bottom sheet with 3 tabs:
/// 1. **`指令与 AI`** — natural language order input (0-token local fast path
///    first, permanent cache, compact LLM escalation), quick 1-tap RA2 action
///    chips, battle briefing card, and optional LLM API settings with
///    ultra-fast cheap model presets (`DeepSeek`, `Qwen Turbo`, `GLM-4-Flash`).
/// 2. **`事件流`** — live append-only Red Alert event stream (`api.eventLog`).
/// 3. **`API Schema`** — copyable JSON schema catalog + live world summary.
Future<void> showRtsAiCommandSheet({
  required BuildContext context,
  required RtsCommandApi api,
  required RtsAiDirector ai,
  RtsBlackboxRecorder? recorder,
  Listenable? gatewayListenable,
  VoidCallback? onOpenJarvisModelSettings,
  VoidCallback? onAfterMutate,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF0C1411),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (ctx) => FractionallySizedBox(
      heightFactor: 0.78,
      child: _RtsAiCommandSheetBody(
        api: api,
        ai: ai,
        recorder: recorder ?? RtsBlackboxRecorder.instance,
        gatewayListenable: gatewayListenable,
        onOpenJarvisModelSettings: onOpenJarvisModelSettings,
        onAfterMutate: onAfterMutate,
      ),
    ),
  );
}

class _RtsAiCommandSheetBody extends StatefulWidget {
  const _RtsAiCommandSheetBody({
    required this.api,
    required this.ai,
    required this.recorder,
    this.gatewayListenable,
    this.onOpenJarvisModelSettings,
    this.onAfterMutate,
  });

  final RtsCommandApi api;
  final RtsAiDirector ai;
  final RtsBlackboxRecorder recorder;
  final Listenable? gatewayListenable;
  final VoidCallback? onOpenJarvisModelSettings;
  final VoidCallback? onAfterMutate;

  @override
  State<_RtsAiCommandSheetBody> createState() => _RtsAiCommandSheetBodyState();
}

class _RtsAiCommandSheetBodyState extends State<_RtsAiCommandSheetBody>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);
  final TextEditingController _orderCtrl = TextEditingController();
  late final TextEditingController _baseUrlCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _apiKeyCtrl;

  bool _llmEnabled = false;
  bool _preferLocalFirst = true;
  bool _autoScheduleEnabled = true;
  bool _busy = false;
  bool _showLlmConfig = false;
  bool _showBlackboxLogs = true;
  String? _briefing;
  String? _lastStatus;
  String? _lastBadge;

  @override
  void initState() {
    super.initState();
    final cfg = widget.ai.config;
    _llmEnabled = cfg.enabled;
    _preferLocalFirst = widget.ai.preferLocalFirst;
    _autoScheduleEnabled = widget.ai.autoScheduleEnabled;
    _baseUrlCtrl = TextEditingController(text: cfg.baseUrl);
    _modelCtrl = TextEditingController(text: cfg.model);
    _apiKeyCtrl = TextEditingController(text: cfg.apiKey);
    widget.gatewayListenable?.addListener(_onGatewayChanged);
  }

  void _onGatewayChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.gatewayListenable?.removeListener(_onGatewayChanged);
    _tabs.dispose();
    _orderCtrl.dispose();
    _baseUrlCtrl.dispose();
    _modelCtrl.dispose();
    _apiKeyCtrl.dispose();
    super.dispose();
  }

  Future<void> _runNaturalOrder(String text, {bool forceLlm = false}) async {
    final clean = text.trim();
    if (clean.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      final outcome = await widget.ai.dispatchNaturalOrder(
        clean,
        widget.api,
        forceLlm: forceLlm,
      );
      if (!mounted) return;
      final okCount = outcome.results.where((r) => r.ok).length;
      final summary = outcome.results.map((r) => r.message).join('；');
      setState(() {
        _lastBadge = outcome.badgeText;
        _lastStatus = '已执行 $okCount/${outcome.results.length}：$summary';
      });
      widget.onAfterMutate?.call();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _runQuickApi(Map<String, dynamic> cmd) {
    final res = widget.api.execute(cmd, source: 'ui');
    setState(() {
      _lastBadge = 'API 直调 · 0ms · 0 Token';
      _lastStatus = res.message;
    });
    widget.onAfterMutate?.call();
  }

  Future<void> _loadBriefing({bool force = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final text = await widget.ai.summarizeBattle(widget.api, forceRefresh: force);
      if (mounted) setState(() => _briefing = text);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveLlmConfig() async {
    await widget.ai.saveConfig(RtsAiConfig(
      enabled: _llmEnabled,
      preferLocalFirst: _preferLocalFirst,
      baseUrl: _baseUrlCtrl.text.trim(),
      model: _modelCtrl.text.trim().isEmpty ? 'gpt-4o-mini' : _modelCtrl.text.trim(),
      apiKey: _apiKeyCtrl.text.trim(),
    ));
    if (!mounted) return;
    setState(() {
      _lastBadge = _llmEnabled ? 'LLM 已配置（本地优先极速）' : '已切换纯本地 0 Token';
      _showLlmConfig = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          const SizedBox(height: 8),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: const Color(0xFF33473A),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 12, 4),
            child: Row(
              children: [
                const Icon(Icons.terminal_rounded, color: Color(0xFFFDE047), size: 18),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '红警指挥台 · API / AI Director',
                    style: TextStyle(
                      color: Color(0xFFFDE047),
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Text(
                  '缓存 ${widget.ai.cachedRuleCount}',
                  style: const TextStyle(color: Color(0xFF86EFAC), fontSize: 10.5),
                ),
                const SizedBox(width: 6),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close_rounded, color: Color(0xFFCBD5E1), size: 20),
                ),
              ],
            ),
          ),
          TabBar(
            controller: _tabs,
            indicatorColor: const Color(0xFF4ADE80),
            labelColor: const Color(0xFF4ADE80),
            unselectedLabelColor: const Color(0xFF94A3B8),
            labelStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
            tabs: [
              const Tab(text: '指令与 AI'),
              Tab(text: '事件流 (${widget.api.eventLog.length})'),
              const Tab(text: 'API Schema'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _buildAiTab(),
                _buildEventLogTab(),
                _buildSchemaTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAiTab() {
    final quickActions = <({String label, Color color, Map<String, dynamic> cmd})>[
      (label: '建海军船坞', color: const Color(0xFF0EA5E9), cmd: {'cmd': 'build_structure', 'kind': 'navalYard'}),
      (label: '造驱逐舰', color: const Color(0xFF38BDF8), cmd: {'cmd': 'train_unit', 'kind': 'destroyer', 'count': 1}),
      (label: '造潜艇', color: const Color(0xFF0284C7), cmd: {'cmd': 'train_unit', 'kind': 'submarine', 'count': 1}),
      (label: '造天启坦', color: const Color(0xFFFB923C), cmd: {'cmd': 'train_unit', 'kind': 'apocalypse', 'count': 1}),
      (label: '造采矿车', color: const Color(0xFFFBBF24), cmd: {'cmd': 'train_unit', 'kind': 'harvester', 'count': 1}),
      (label: '造直升机', color: const Color(0xFF22D3EE), cmd: {'cmd': 'train_unit', 'kind': 'chopper', 'count': 1}),
      (label: '造兵营', color: const Color(0xFF4ADE80), cmd: {'cmd': 'build_structure', 'kind': 'barracks'}),
      (label: '建实验室', color: const Color(0xFFE879F9), cmd: {'cmd': 'build_structure', 'kind': 'battleLab'}),
      (label: '建靶堡', color: const Color(0xFFEF4444), cmd: {'cmd': 'spawn_resource', 'kind': 'hostileTarget'}),
      (label: '敌军突袭', color: const Color(0xFFF43F5E), cmd: {'cmd': 'spawn_enemy', 'kind': 'tank', 'count': 1}),
      (label: '敌方磁暴堡', color: const Color(0xFFE11D48), cmd: {'cmd': 'spawn_enemy', 'kind': 'bunker'}),
      (label: '扇形防线', color: const Color(0xFF34D399), cmd: {'cmd': 'arrange_formation', 'preset': 'perimeter'}),
      (label: '全军停火', color: const Color(0xFF94A3B8), cmd: {'cmd': 'stop_unit', 'all': true}),
    ];

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        // Live event-stream AI auto-orchestration toggle & telemetry
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.fromLTRB(11, 8, 8, 8),
          decoration: BoxDecoration(
            color: _autoScheduleEnabled
                ? const Color(0xFF0E2219)
                : const Color(0xFF161C19),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: _autoScheduleEnabled
                  ? const Color(0xFF22C55E).withValues(alpha: 0.55)
                  : const Color(0xFF33473A),
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.auto_awesome_rounded,
                color: _autoScheduleEnabled
                    ? const Color(0xFF4ADE80)
                    : const Color(0xFF64748B),
                size: 16,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'AI 实时事件流自动调度（${widget.ai.activeEngineLabel}）',
                      style: TextStyle(
                        color: _autoScheduleEnabled
                            ? const Color(0xFF86EFAC)
                            : const Color(0xFF94A3B8),
                        fontSize: 11.2,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '本地 ${widget.ai.autoLocalHits} · 缓存 ${widget.ai.autoCacheHits} · LLM ${widget.ai.autoLlmCalls}'
                      '${widget.ai.lastAutoDecision != null ? ' · 最近：${widget.ai.lastAutoDecision}' : ' · 待监听事件'}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFFCBD5E1),
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: _autoScheduleEnabled,
                activeColor: const Color(0xFF4ADE80),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: (v) async {
                  setState(() => _autoScheduleEnabled = v);
                  await widget.ai.setAutoScheduleEnabled(v);
                },
              ),
            ],
          ),
        ),
        // Natural language order bar
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: const Color(0xFF14201B),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFF33473A)),
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _orderCtrl,
                  style: const TextStyle(color: Color(0xFFF1F5F9), fontSize: 13),
                  decoration: const InputDecoration(
                    hintText: '输入指令，如：造2辆天启坦克和1艘驱逐舰 / 全军停火',
                    hintStyle: TextStyle(color: Color(0xFF64748B), fontSize: 12),
                    border: InputBorder.none,
                    isDense: true,
                  ),
                  onSubmitted: (v) => _runNaturalOrder(v),
                ),
              ),
              const SizedBox(width: 6),
              ElevatedButton(
                onPressed: _busy ? null : () => _runNaturalOrder(_orderCtrl.text),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF22C55E),
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  minimumSize: Size.zero,
                  textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                ),
                child: Text(_busy ? '执行中' : '执行'),
              ),
            ],
          ),
        ),
        if (_lastStatus != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: const Color(0xFF11241B),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: const Color(0xFF22C55E).withValues(alpha: 0.45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_lastBadge != null)
                  Text(
                    _lastBadge!,
                    style: const TextStyle(
                      color: Color(0xFF4ADE80),
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                const SizedBox(height: 2),
                Text(
                  _lastStatus!,
                  style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 11.5),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        const Text(
          '一键红警 API 指令（0ms / 0 Token）',
          style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final a in quickActions)
              GestureDetector(
                onTap: () => _runQuickApi(a.cmd),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: a.color.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: a.color.withValues(alpha: 0.65)),
                  ),
                  child: Text(
                    a.label,
                    style: TextStyle(
                      color: a.color,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 14),
        // Briefing card
        Container(
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: const Color(0xFF131D22),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: const Color(0xFF0EA5E9).withValues(alpha: 0.45)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.radar_rounded, color: Color(0xFF38BDF8), size: 16),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Text(
                      '战区参谋简报（45s 状态哈希缓存）',
                      style: TextStyle(
                        color: Color(0xFF7DD3FC),
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _busy ? null : () => _loadBriefing(force: _briefing != null),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      minimumSize: Size.zero,
                    ),
                    child: Text(
                      _briefing == null ? '生成简报' : '刷新',
                      style: const TextStyle(color: Color(0xFFFDE047), fontSize: 11.5),
                    ),
                  ),
                ],
              ),
              if (_briefing != null) ...[
                const SizedBox(height: 4),
                Text(
                  _briefing!,
                  style: const TextStyle(
                    color: Color(0xFFE2E8F0),
                    fontSize: 11.5,
                    height: 1.45,
                  ),
                ),
              ] else
                const Text(
                  '点击生成当前红警大地图态势、补给风险与行动建议。',
                  style: TextStyle(color: Color(0xFF64748B), fontSize: 11),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (widget.onOpenJarvisModelSettings != null)
          _buildSharedJarvisCard()
        else ...[
          // Expandable standalone LLM config (fallback when Jarvis session isn't attached)
          InkWell(
            onTap: () => setState(() => _showLlmConfig = !_showLlmConfig),
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
              decoration: BoxDecoration(
                color: const Color(0xFF141D19),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFF33473A)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.bolt_rounded, color: Color(0xFFFBBF24), size: 17),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'LLM API 设置 · ${_llmEnabled ? widget.ai.config.model : "当前纯本地 0 Token"}',
                      style: const TextStyle(
                        color: Color(0xFFE2E8F0),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Icon(
                    _showLlmConfig ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    color: const Color(0xFF94A3B8),
                  ),
                ],
              ),
            ),
          ),
          if (_showLlmConfig) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: const Color(0xFF111916),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF33473A)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('启用轻量 LLM 兜底', style: TextStyle(color: Colors.white, fontSize: 12.5)),
                  subtitle: const Text('默认关闭，不硬编码任何密钥', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 10.5)),
                  value: _llmEnabled,
                  activeColor: const Color(0xFF4ADE80),
                  onChanged: (v) => setState(() => _llmEnabled = v),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('本地极速优先（推荐）', style: TextStyle(color: Colors.white, fontSize: 12.5)),
                  subtitle: const Text('常规指令 0ms / 0 Token，仅模糊指令走 LLM', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 10.5)),
                  value: _preferLocalFirst,
                  activeColor: const Color(0xFF4ADE80),
                  onChanged: (v) => setState(() => _preferLocalFirst = v),
                ),
                const SizedBox(height: 4),
                const Text('高性价比极速预设：', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 10.5)),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final p in RtsAiConfig.fastPresets)
                      GestureDetector(
                        onTap: () {
                          _baseUrlCtrl.text = p.baseUrl;
                          _modelCtrl.text = p.model;
                          setState(() => _llmEnabled = true);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E2924),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: const Color(0xFF3F5243)),
                          ),
                          child: Text(
                            p.label,
                            style: const TextStyle(color: Color(0xFF86EFAC), fontSize: 10.5, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                _cfgField(_baseUrlCtrl, 'Base URL（OpenAI 兼容）', 'https://api.deepseek.com/v1'),
                const SizedBox(height: 6),
                _cfgField(_modelCtrl, 'Model（建议 Flash / Turbo / Mini）', 'deepseek-chat'),
                const SizedBox(height: 6),
                _cfgField(_apiKeyCtrl, 'API Key（仅保存在本机）', 'sk-...', obscure: true),
                const SizedBox(height: 10),
                Row(
                  children: [
                    TextButton(
                      onPressed: () async {
                        await widget.ai.clearCache();
                        if (mounted) {
                          setState(() => _lastBadge = '已清空本地规则缓存');
                        }
                      },
                      child: const Text('清缓存', style: TextStyle(color: Color(0xFFF87171), fontSize: 11.5)),
                    ),
                    const Spacer(),
                    ElevatedButton(
                      onPressed: _saveLlmConfig,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF4ADE80),
                        foregroundColor: Colors.black,
                      ),
                      child: const Text('保存设置', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
        ],
      ],
    );
  }

  Widget _buildSharedJarvisCard() {
    final ready = widget.ai.isUsingJarvisGateway;
    final gw = widget.ai.attachedGateway;
    final cachedTok = gw?.cached;
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: const Color(0xFF121C18),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: (ready ? const Color(0xFF4ADE80) : const Color(0xFFFBBF24))
              .withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.bolt_rounded,
                color: ready ? const Color(0xFF4ADE80) : const Color(0xFFFBBF24),
                size: 17,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '已复用贾维斯 LLM 接口',
                  style: TextStyle(
                    color: ready ? const Color(0xFF86EFAC) : const Color(0xFFFDE68A),
                    fontSize: 12.2,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: (ready ? const Color(0xFF22C55E) : const Color(0xFFF59E0B))
                      .withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  ready ? '共享就绪' : '本地兜底',
                  style: TextStyle(
                    color: ready ? const Color(0xFF4ADE80) : const Color(0xFFFBBF24),
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            '当前引擎：${widget.ai.activeEngineLabel}'
            '${cachedTok != null && cachedTok > 0 ? " · 提示词已缓存 $cachedTok tok" : ""}',
            style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 11.2),
          ),
          const SizedBox(height: 2),
          const Text(
            '与贾维斯共用同一套模型、密钥及 Bridge 自动代理，零重复配置。',
            style: TextStyle(color: Color(0xFF94A3B8), fontSize: 10.5),
          ),
          const SizedBox(height: 4),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('本地极速优先（推荐）', style: TextStyle(color: Colors.white, fontSize: 12)),
            subtitle: const Text('常规指令 0ms / 0 Token，仅模糊/未命中缓存指令调用贾维斯模型', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 10.2)),
            value: _preferLocalFirst,
            activeColor: const Color(0xFF4ADE80),
            onChanged: (v) async {
              setState(() => _preferLocalFirst = v);
              await widget.ai.setPreferLocalFirst(v);
            },
          ),
          Row(
            children: [
              TextButton(
                onPressed: () async {
                  await widget.ai.clearCache();
                  if (mounted) {
                    setState(() => _lastBadge = '已清空本地规则缓存');
                  }
                },
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  minimumSize: Size.zero,
                ),
                child: const Text('清缓存', style: TextStyle(color: Color(0xFFF87171), fontSize: 11.5)),
              ),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: widget.onOpenJarvisModelSettings,
                icon: const Icon(Icons.tune_rounded, size: 15),
                label: const Text('贾维斯 LLM 配置'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF86EFAC),
                  side: const BorderSide(color: Color(0xFF335C44)),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: Size.zero,
                  textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _cfgField(TextEditingController c, String label, String hint, {bool obscure = false}) {
    return TextField(
      controller: c,
      obscureText: obscure,
      style: const TextStyle(color: Colors.white, fontSize: 12),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
        hintText: hint,
        hintStyle: const TextStyle(color: Color(0xFF475569), fontSize: 11),
        isDense: true,
        filled: true,
        fillColor: const Color(0xFF0A120F),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: Color(0xFF33473A)),
        ),
      ),
    );
  }

  Widget _buildEventLogTab() {
    return AnimatedBuilder(
      animation: widget.recorder,
      builder: (context, _) {
        final rec = widget.recorder;
        final bgLogs = rec.recentEntries(limit: 180);
        final liveLogs = widget.api.eventLog.toList();
        return Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              decoration: const BoxDecoration(
                color: Color(0xFF0E1915),
                border: Border(
                  bottom: BorderSide(color: Color(0xFF1F2D25)),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        rec.enabled ? Icons.fiber_manual_record_rounded : Icons.pause_circle_outline_rounded,
                        size: 13,
                        color: rec.enabled ? const Color(0xFF22C55E) : const Color(0xFF94A3B8),
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          '后台黑匣子：${rec.enabled ? "存档中" : "已暂停"} · ${rec.totalRecordedCount} 条/${rec.archiveFileCount}卷 · 无上限 · ${rec.formatDiskSize()}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFE2E8F0),
                            fontSize: 11.2,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Switch.adaptive(
                        value: rec.enabled,
                        activeColor: const Color(0xFF22C55E),
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onChanged: (v) => unawaited(rec.setEnabled(v)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      ChoiceChip(
                        label: Text('后台录像 (${bgLogs.length})', style: const TextStyle(fontSize: 10.5)),
                        selected: _showBlackboxLogs,
                        selectedColor: const Color(0xFF22C55E).withValues(alpha: 0.25),
                        backgroundColor: const Color(0xFF16221D),
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() => _showBlackboxLogs = true),
                      ),
                      ChoiceChip(
                        label: Text('本局事件 (${liveLogs.length})', style: const TextStyle(fontSize: 10.5)),
                        selected: !_showBlackboxLogs,
                        selectedColor: const Color(0xFF38BDF8).withValues(alpha: 0.25),
                        backgroundColor: const Color(0xFF16221D),
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() => _showBlackboxLogs = false),
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.copy_rounded, size: 13, color: Color(0xFF4ADE80)),
                        label: const Text('复制JSONL', style: TextStyle(fontSize: 10.5, color: Color(0xFF86EFAC))),
                        backgroundColor: const Color(0xFF16221D),
                        visualDensity: VisualDensity.compact,
                        onPressed: () async {
                          final messenger = ScaffoldMessenger.of(context);
                          final text = await rec.exportJsonl();
                          await Clipboard.setData(ClipboardData(text: text));
                          if (mounted) {
                            messenger.showSnackBar(
                              const SnackBar(
                                content: Text('已复制完整黑匣子录像 JSONL'),
                                duration: Duration(milliseconds: 1400),
                              ),
                            );
                          }
                        },
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.delete_outline_rounded, size: 13, color: Color(0xFFF87171)),
                        label: const Text('清空', style: TextStyle(fontSize: 10.5, color: Color(0xFFFCA5A5))),
                        backgroundColor: const Color(0xFF16221D),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => unawaited(rec.clear()),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: _showBlackboxLogs
                  ? (bgLogs.isEmpty
                      ? const Center(
                          child: Text(
                            '后台黑匣子暂无记录，等待对话事件或战斗操作...',
                            style: TextStyle(color: Color(0xFF64748B), fontSize: 12),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
                          itemCount: bgLogs.length,
                          separatorBuilder: (_, __) =>
                              const Divider(color: Color(0xFF1F2D25), height: 1),
                          itemBuilder: (_, i) {
                            final ev = bgLogs[i];
                            final dt = DateTime.fromMillisecondsSinceEpoch(ev.ts);
                            final hh = dt.hour.toString().padLeft(2, '0');
                            final mm = dt.minute.toString().padLeft(2, '0');
                            final ss = dt.second.toString().padLeft(2, '0');
                            final dotColor = ev.ok
                                ? const Color(0xFF4ADE80)
                                : const Color(0xFFEF4444);
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Icon(Icons.circle, size: 6.5, color: dotColor),
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              '$hh:$mm:$ss',
                                              style: const TextStyle(
                                                color: Color(0xFF64748B),
                                                fontSize: 9.8,
                                                fontFamily: 'monospace',
                                              ),
                                            ),
                                            const SizedBox(width: 5),
                                            Flexible(
                                              child: Text(
                                                '#${ev.seq} ${ev.verb}',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  color: Color(0xFFFDE047),
                                                  fontSize: 10.6,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 5),
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                  horizontal: 4.5, vertical: 1),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF1E2924),
                                                borderRadius: BorderRadius.circular(4),
                                              ),
                                              child: Text(
                                                ev.source,
                                                style: const TextStyle(
                                                    color: Color(0xFF94A3B8), fontSize: 9.2),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          ev.summary,
                                          style: const TextStyle(
                                              color: Color(0xFFE2E8F0), fontSize: 11.2),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ))
                  : (liveLogs.isEmpty
                      ? const Center(
                          child: Text(
                            '本局暂无事件记录，执行指令或等待实时同步后会显示在这里。',
                            style: TextStyle(color: Color(0xFF64748B), fontSize: 12),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
                          itemCount: liveLogs.length,
                          separatorBuilder: (_, __) =>
                              const Divider(color: Color(0xFF1F2D25), height: 1),
                          itemBuilder: (_, i) {
                            final ev = liveLogs[i];
                            final dotColor = ev.ok
                                ? const Color(0xFF4ADE80)
                                : const Color(0xFFEF4444);
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 7),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Icon(Icons.circle, size: 7, color: dotColor),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              '#${ev.seq} ${ev.verb}',
                                              style: const TextStyle(
                                                color: Color(0xFFFDE047),
                                                fontSize: 11,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                  horizontal: 5, vertical: 1),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF1E2924),
                                                borderRadius: BorderRadius.circular(4),
                                              ),
                                              child: Text(
                                                ev.source,
                                                style: const TextStyle(
                                                    color: Color(0xFF94A3B8), fontSize: 9.5),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          ev.summary,
                                          style: const TextStyle(
                                              color: Color(0xFFE2E8F0), fontSize: 11.5),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        )),
            ),
          ],
        );
      },
    );
  }

  Widget _buildSchemaTab() {
    final pretty = const JsonEncoder.withIndent('  ').convert({
      'world': widget.api.queryWorldSummary(),
      'commands': RtsCommandApi.schema(),
    });
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '可被 UI / LLM / 自动化脚本统一调用的指令集',
                  style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
                ),
              ),
              TextButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: pretty));
                  setState(() => _lastBadge = '已复制 API Schema JSON');
                },
                icon: const Icon(Icons.copy_rounded, size: 14, color: Color(0xFF4ADE80)),
                label: const Text('复制 JSON', style: TextStyle(color: Color(0xFF4ADE80), fontSize: 11.5)),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
            child: SelectableText(
              pretty,
              style: const TextStyle(
                color: Color(0xFF86EFAC),
                fontSize: 10.5,
                fontFamily: 'monospace',
                height: 1.38,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
