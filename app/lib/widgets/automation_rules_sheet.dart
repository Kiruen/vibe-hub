import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import '../models/codex_models.dart';
import '../models/rule_models.dart';
import '../services/codex_client.dart';

Future<void> showAutomationRulesSheet({
  required BuildContext context,
  required CodexClient client,
  required String hostId,
  required String scope, // 'global' | 'thread'
  String threadId = '',
  String threadTitle = '',
  String cwd = '',
  String initialDraftText = '',
  List<PendingAttachment> initialAttachments = const [],
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => AutomationRulesSheet(
      client: client,
      initialHostId: hostId,
      scope: scope,
      threadId: threadId,
      threadTitle: threadTitle,
      cwd: cwd,
      initialDraftText: initialDraftText,
      initialAttachments: initialAttachments,
    ),
  );
}

class AutomationRulesSheet extends StatefulWidget {
  final CodexClient client;
  final String initialHostId;
  final String scope;
  final String threadId;
  final String threadTitle;
  final String cwd;
  final String initialDraftText;
  final List<PendingAttachment> initialAttachments;

  const AutomationRulesSheet({
    super.key,
    required this.client,
    required this.initialHostId,
    required this.scope,
    this.threadId = '',
    this.threadTitle = '',
    this.cwd = '',
    this.initialDraftText = '',
    this.initialAttachments = const [],
  });

  @override
  State<AutomationRulesSheet> createState() => _AutomationRulesSheetState();
}

class _AutomationRulesSheetState extends State<AutomationRulesSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  late String _hostId;
  bool _loading = true;
  bool _submitting = false;
  bool _fetchingQuota = false;
  String? _error;

  RuleCatalogMeta? _meta;
  List<AutomationRule> _rules = [];
  List<RuleLogEntry> _logs = [];
  List<QuotaResetOption> _quotaOptions = [];

  // Draft rule editor state
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _messageCtrl = TextEditingController();
  final TextEditingController _patternCtrl = TextEditingController();
  final TextEditingController _llmPromptCtrl = TextEditingController();
  final TextEditingController _delayCtrl = TextEditingController(text: '300');
  final TextEditingController _cronCtrl = TextEditingController(text: '09:00');
  final TextEditingController _runAtCtrl = TextEditingController();
  final TextEditingController _notifyTitleCtrl =
      TextEditingController(text: 'VibeHub 规则提醒 · {{rule.name}}');
  final TextEditingController _notifyBodyCtrl =
      TextEditingController(text: '{{event.summary}}');
  final TextEditingController _webhookUrlCtrl = TextEditingController();
  final TextEditingController _cooldownCtrl = TextEditingController(text: '0');

  // Config controllers
  final TextEditingController _capclipWsCtrl = TextEditingController();
  final TextEditingController _capclipGroupCtrl = TextEditingController();
  final TextEditingController _llmBaseCtrl = TextEditingController();
  final TextEditingController _llmModelCtrl = TextEditingController();
  final TextEditingController _codexQuotaUrlCtrl = TextEditingController();
  final TextEditingController _codexQuotaKeyCtrl = TextEditingController();
  final TextEditingController _agyQuotaUrlCtrl = TextEditingController();
  final TextEditingController _agyQuotaKeyCtrl = TextEditingController();
  String _codexQuotaMode = 'auto';
  String _agyQuotaMode = 'auto';
  String _quotaTestSummary = '';

  String _selectedTriggerType = 'time.at';
  String _selectedActionType = 'chat.send_draft';
  int? _runAtMs;
  bool _oneShot = true;
  bool _dryRun = false;
  late String _targetCwd;
  late List<PendingAttachment> _attachments;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _hostId = widget.initialHostId;
    _targetCwd = widget.cwd;
    _attachments = List<PendingAttachment>.from(widget.initialAttachments);
    _messageCtrl.text = widget.initialDraftText;
    _selectedActionType =
        widget.scope == 'global' ? 'chat.new_thread' : (widget.initialDraftText.trim().isNotEmpty ? 'chat.send_draft' : 'chat.send');
    _loadAll();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _nameCtrl.dispose();
    _messageCtrl.dispose();
    _patternCtrl.dispose();
    _llmPromptCtrl.dispose();
    _delayCtrl.dispose();
    _cronCtrl.dispose();
    _runAtCtrl.dispose();
    _notifyTitleCtrl.dispose();
    _notifyBodyCtrl.dispose();
    _webhookUrlCtrl.dispose();
    _cooldownCtrl.dispose();
    _capclipWsCtrl.dispose();
    _capclipGroupCtrl.dispose();
    _llmBaseCtrl.dispose();
    _llmModelCtrl.dispose();
    _codexQuotaUrlCtrl.dispose();
    _codexQuotaKeyCtrl.dispose();
    _agyQuotaUrlCtrl.dispose();
    _agyQuotaKeyCtrl.dispose();
    super.dispose();
  }

  bool _configHydrated = false;
  Future<void> _loadAll({bool hydrateConfig = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        widget.client.fetchRulesMeta(_hostId),
        widget.client.fetchRules(
          _hostId,
          scope: widget.scope == 'thread' ? 'thread' : null,
          threadId: widget.scope == 'thread' ? widget.threadId : null,
        ),
        widget.client.fetchRuleLogs(_hostId, limit: 40),
      ]);
      if (!mounted) return;
      final metaJson = results[0];
      final listJson = results[1];
      final logsJson = results[2];
      final meta = RuleCatalogMeta.fromJson(metaJson);
      final rules = ((listJson['rules'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => AutomationRule.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      final logs = ((logsJson['logs'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => RuleLogEntry.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      final cfg = meta.config;
      if (!_configHydrated || hydrateConfig) {
        _configHydrated = true;
        _capclipWsCtrl.text = (cfg['capclipWsUrl'] ?? '').toString();
        _capclipGroupCtrl.text = (cfg['capclipGroupId'] ?? '').toString();
        _llmBaseCtrl.text = (cfg['llmBase'] ?? cfg['jarvisBase'] ?? '').toString();
        _llmModelCtrl.text = (cfg['llmModel'] ?? cfg['jarvisModel'] ?? '').toString();
      }
      final qs = cfg['quotaSources'] is Map
          ? Map<String, dynamic>.from(cfg['quotaSources'] as Map)
          : const <String, dynamic>{};
      final codexQs = qs['codex'] is Map
          ? Map<String, dynamic>.from(qs['codex'] as Map)
          : const <String, dynamic>{};
      final agyQs = qs['antigravity'] is Map
          ? Map<String, dynamic>.from(qs['antigravity'] as Map)
          : const <String, dynamic>{};
      _codexQuotaMode = (codexQs['mode'] ?? 'auto').toString();
      if (!['auto', 'chatgpt', 'sub2api', 'custom_http', 'disabled']
          .contains(_codexQuotaMode)) {
        _codexQuotaMode = 'auto';
      }
      _codexQuotaUrlCtrl.text = (codexQs['url'] ?? '').toString();
      _codexQuotaKeyCtrl.text = (codexQs['apiKey'] ?? '').toString();
      _agyQuotaMode = (agyQs['mode'] ?? 'auto').toString();
      if (!['auto', 'cli', 'custom_http', 'disabled'].contains(_agyQuotaMode)) {
        _agyQuotaMode = 'auto';
      }
      _agyQuotaUrlCtrl.text = (agyQs['url'] ?? '').toString();
      _agyQuotaKeyCtrl.text = (agyQs['apiKey'] ?? '').toString();
      if (!mounted) return;
      setState(() {
        _meta = meta;
        _rules = rules;
        _logs = logs;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _fetchQuotaPreset() async {
    setState(() => _fetchingQuota = true);
    try {
      final res = await widget.client.fetchQuotaResetPreset(_hostId, force: true);
      final opts = ((res['options'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => QuotaResetOption.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      if (!mounted) return;
      setState(() {
        _quotaOptions = opts;
        _fetchingQuota = false;
      });
      if (opts.isEmpty) {
        _toast('当前账号未返回可用额度重置时间，可手动输入时间');
      } else {
        _applyQuotaOption(opts.first);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _fetchingQuota = false);
      _toast('获取额度恢复时间失败: $e');
    }
  }

  void _applyQuotaOption(QuotaResetOption opt) {
    final dt = DateTime.fromMillisecondsSinceEpoch(opt.suggestedAtMs).toLocal();
    final formatted = _formatLocalDateTime(dt);
    setState(() {
      _selectedTriggerType = 'time.at';
      _runAtMs = opt.suggestedAtMs;
      _runAtCtrl.text = formatted;
      if (_nameCtrl.text.trim().isEmpty) {
        _nameCtrl.text = '${opt.label}后自动发送';
      }
    });
    _toast('已填入「${opt.label}」+ ${opt.bufferSeconds}s，可继续编辑');
  }

  String _formatLocalDateTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  int? _parseRunAtMs(String raw) {
    final s = raw.trim().replaceFirst(' ', 'T');
    if (s.isEmpty) return _runAtMs;
    final parsed = DateTime.tryParse(s);
    return parsed?.millisecondsSinceEpoch;
  }

  Future<void> _pickAttachment() async {
    try {
      final result = await FilePicker.platform.pickFiles(allowMultiple: true);
      if (result == null) return;
      final added = <PendingAttachment>[];
      for (final f in result.files) {
        final path = f.path;
        if (path == null) continue;
        final file = File(path);
        final bytes = await file.readAsBytes();
        if (bytes.length > 15 * 1024 * 1024) {
          _toast('跳过 ${f.name}（超过 15MB）');
          continue;
        }
        final ext = (f.extension ?? '').toLowerCase();
        final isImg = ['png', 'jpg', 'jpeg', 'webp', 'gif'].contains(ext);
        added.add(PendingAttachment(
          kind: isImg ? 'image' : 'file',
          name: f.name,
          mime: isImg ? 'image/${ext == 'jpg' ? 'jpeg' : ext}' : 'application/octet-stream',
          bytes: bytes,
        ));
      }
      if (!mounted || added.isEmpty) return;
      setState(() {
        _attachments = [..._attachments, ...added].take(10).toList();
      });
    } catch (e) {
      _toast('添加附件失败: $e');
    }
  }

  Map<String, dynamic> _buildTriggerConfig() {
    switch (_selectedTriggerType) {
      case 'time.at':
        final ms = _parseRunAtMs(_runAtCtrl.text) ??
            (DateTime.now().millisecondsSinceEpoch + 300000);
        return {'runAt': ms, 'bufferSeconds': 0};
      case 'time.delay':
        return {'delaySeconds': int.tryParse(_delayCtrl.text.trim()) ?? 300};
      case 'time.cron':
        final val = _cronCtrl.text.trim();
        if (val.contains(' ')) return {'cron': val};
        return {'time': val, 'weekdays': [1, 2, 3, 4, 5]};
      case 'time.interval':
        return {'intervalMinutes': int.tryParse(_delayCtrl.text.trim()) ?? 60};
      case 'time.idle_for':
        return {'idleMinutes': int.tryParse(_delayCtrl.text.trim()) ?? 30};
      case 'reply.regex':
      case 'user.message_regex':
      case 'reply.mentions_error':
      case 'reply.asks_confirmation':
        return {'pattern': _patternCtrl.text.trim(), 'flags': 'i'};
      case 'reply.contains':
        return {
          'keywords': _patternCtrl.text
              .split(RegExp(r'[,，\n]'))
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList(),
          'matchMode': 'any',
        };
      case 'llm.judge_reply':
      case 'llm.judge_context':
        return {'prompt': _llmPromptCtrl.text.trim(), 'minConfidence': 0.6};
      case 'llm.score_threshold':
        return {
          'criteria': _llmPromptCtrl.text.trim(),
          'operator': '>=',
          'threshold': 7,
        };
      default:
        return Map<String, dynamic>.from(
          _meta?.findTrigger(_selectedTriggerType)?.defaultConfig ?? const {},
        );
    }
  }

  Map<String, dynamic> _buildActionConfig() {
    switch (_selectedActionType) {
      case 'chat.send':
      case 'chat.queue_add':
        return {
          'text': _messageCtrl.text,
          'threadId': widget.threadId,
          'useRuleAttachments': _attachments.isNotEmpty,
        };
      case 'chat.send_draft':
        return {
          'threadId': widget.threadId,
          'useRuleAttachments': _attachments.isNotEmpty,
        };
      case 'chat.new_thread':
        return {
          'cwd': _targetCwd,
          'text': _messageCtrl.text,
          'useRuleAttachments': _attachments.isNotEmpty,
        };
      case 'notify.capclip':
        return {
          'title': _notifyTitleCtrl.text.trim(),
          'text': _notifyBodyCtrl.text.trim(),
          'source': 'vibe-hub',
          'category': 'automation',
          'score': 7,
        };
      case 'notify.desktop_toast':
        return {
          'title': _notifyTitleCtrl.text.trim(),
          'body': _notifyBodyCtrl.text.trim(),
        };
      case 'notify.vibehub_event':
        return {
          'eventType': 'rule.notify',
          'title': _notifyTitleCtrl.text.trim(),
          'summary': _notifyBodyCtrl.text.trim(),
        };
      case 'notify.webhook':
        return {'url': _webhookUrlCtrl.text.trim(), 'method': 'POST'};
      default:
        return Map<String, dynamic>.from(
          _meta?.findAction(_selectedActionType)?.defaultConfig ?? const {},
        );
    }
  }

  void _applyRecipe(RuleRecipe r) {
    final trigType = (r.trigger['type'] ?? 'time.delay').toString();
    final trigCfg = r.trigger['config'] is Map
        ? Map<String, dynamic>.from(r.trigger['config'] as Map)
        : const <String, dynamic>{};
    final act = r.actions.isNotEmpty ? r.actions.first : const <String, dynamic>{};
    final actType = (act['type'] ?? 'chat.send_draft').toString();
    final actCfg = act['config'] is Map
        ? Map<String, dynamic>.from(act['config'] as Map)
        : const <String, dynamic>{};

    setState(() {
      _nameCtrl.text = r.name;
      _selectedTriggerType = trigType;
      _selectedActionType = actType;
      _oneShot = r.oneShot;
      if (trigCfg['pattern'] != null) {
        _patternCtrl.text = trigCfg['pattern'].toString();
      }
      if (trigCfg['prompt'] != null) {
        _llmPromptCtrl.text = trigCfg['prompt'].toString();
      }
      if (trigCfg['delaySeconds'] != null) {
        _delayCtrl.text = trigCfg['delaySeconds'].toString();
      }
      if (trigCfg['idleMinutes'] != null) {
        _delayCtrl.text = trigCfg['idleMinutes'].toString();
      }
      if (actCfg['title'] != null) _notifyTitleCtrl.text = actCfg['title'].toString();
      if (actCfg['text'] != null && actType.startsWith('notify.')) {
        _notifyBodyCtrl.text = actCfg['text'].toString();
      } else if (actCfg['text'] != null && _messageCtrl.text.isEmpty) {
        _messageCtrl.text = actCfg['text'].toString();
      }
    });
    _toast('已套用模板「${r.name}」');
  }

  Future<void> _submitRule() async {
    setState(() => _submitting = true);
    try {
      final trigDef = _meta?.findTrigger(_selectedTriggerType);
      final name = _nameCtrl.text.trim().isNotEmpty
          ? _nameCtrl.text.trim()
          : (trigDef?.label ?? '延时规则');
      final payload = <String, dynamic>{
        'name': name,
        'scope': widget.scope,
        'threadId': widget.scope == 'thread' ? widget.threadId : '',
        'cwd': _targetCwd,
        'enabled': true,
        'oneShot': _oneShot,
        'dryRun': _dryRun,
        'origin': Platform.isAndroid || Platform.isIOS ? 'mobile-delegated' : 'desktop',
        'cooldownSeconds': int.tryParse(_cooldownCtrl.text.trim()) ?? 0,
        'draftText': _messageCtrl.text,
        'trigger': {
          'type': _selectedTriggerType,
          'config': _buildTriggerConfig(),
        },
        'actions': [
          {
            'type': _selectedActionType,
            'config': _buildActionConfig(),
          },
        ],
        if (_attachments.isNotEmpty)
          'attachments': encodePendingAttachmentsForRule(_attachments),
      };
      await widget.client.createRule(_hostId, payload);
      HapticFeedback.mediumImpact();
      _toast('规则已下发到 PC 端「${_meta?.hostName ?? _hostId}」持续监控');
      await _loadAll();
      _tabs.animateTo(1);
    } catch (e) {
      _toast('创建失败: $e');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(msg, style: const TextStyle(color: Colors.white)),
        duration: const Duration(seconds: 2),
        backgroundColor: const Color(0xFF27272E),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hostLabel = widget.client.hosts[_hostId]?.name ?? _meta?.hostName ?? _hostId;
    final mq = MediaQuery.of(context);
    return Container(
      height: mq.size.height * 0.88,
      decoration: const BoxDecoration(
        color: Color(0xFF141417),
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: const Color(0xFF3A3A3C),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
            child: Row(
              children: [
                const Icon(Icons.schedule_send_rounded,
                    color: Color(0xFF65DCBA), size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.scope == 'global' ? '全局延迟规则（大厅）' : '对话延迟规则',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '委托监控端：$hostLabel${widget.threadTitle.isNotEmpty ? ' · ${widget.threadTitle}' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFA1A1AA),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.scope == 'global' && widget.client.hostList.length > 1)
                  PopupMenuButton<String>(
                    color: const Color(0xFF202024),
                    tooltip: '切换执行主机',
                    icon: const Icon(Icons.computer_rounded,
                        color: Color(0xFFA1A1AA), size: 20),
                    onSelected: (id) {
                      setState(() => _hostId = id);
                      _loadAll();
                    },
                    itemBuilder: (_) => widget.client.hostList
                        .map((h) => PopupMenuItem<String>(
                              value: h.id,
                              child: Text(h.name,
                                  style: const TextStyle(color: Colors.white)),
                            ))
                        .toList(),
                  ),
                IconButton(
                  tooltip: '刷新',
                  onPressed: _loadAll,
                  icon: const Icon(Icons.refresh_rounded,
                      color: Color(0xFFA1A1AA), size: 20),
                ),
              ],
            ),
          ),
          TabBar(
            controller: _tabs,
            indicatorColor: const Color(0xFF65DCBA),
            labelColor: Colors.white,
            unselectedLabelColor: const Color(0xFF8E8E93),
            tabs: [
              const Tab(text: '新建规则'),
              Tab(text: '规则列表 (${_rules.length})'),
              const Tab(text: '日志与设置'),
            ],
          ),
          const Divider(color: Color(0xFF26262B), height: 1),
          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(color: Color(0xFF65DCBA)),
                  )
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            '无法连接主机规则引擎：$_error',
                            style: const TextStyle(color: Color(0xFFFCA5A5)),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    : TabBarView(
                        controller: _tabs,
                        children: [
                          _buildCreateTab(),
                          _buildListTab(),
                          _buildLogsAndSettingsTab(),
                        ],
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildCreateTab() {
    final meta = _meta!;
    final triggerDef = meta.findTrigger(_selectedTriggerType);
    final actionDef = meta.findAction(_selectedActionType);
    final visibleRecipes = meta.recipes
        .where((r) => r.scope == 'both' || r.scope == widget.scope)
        .toList();

    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        24 + MediaQuery.of(context).viewInsets.bottom,
      ),
      children: [
        const Text('快捷模板',
            style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: visibleRecipes
              .map(
                (r) => ActionChip(
                  backgroundColor: const Color(0xFF1F2227),
                  side: const BorderSide(color: Color(0xFF32363E)),
                  label: Text(r.name,
                      style:
                          const TextStyle(color: Colors.white, fontSize: 12)),
                  onPressed: () => _applyRecipe(r),
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 16),
        _fieldLabel('规则名称'),
        _darkInput(_nameCtrl, hint: '例如：5h额度恢复后继续执行'),
        const SizedBox(height: 12),
        _fieldLabel('触发条件（共 ${meta.triggers.length} 种）'),
        _buildCategorizedPickerField(
          title: '选择触发条件',
          selectedLabel: triggerDef != null
              ? '[${triggerDef.category}] ${triggerDef.label}'
              : '请选择触发条件',
          accent: const Color(0xFFA5B4FC),
          onTap: () async {
            final picked = await _showRuleOptionPicker(
              context: context,
              title: '选择触发条件（${meta.triggers.length} 种）',
              selectedValue: _selectedTriggerType,
              options: meta.triggers
                  .map((t) => _RulePickerOption(
                        value: t.type,
                        category: t.category,
                        label: t.label,
                        description: t.description,
                      ))
                  .toList(),
            );
            if (picked != null && mounted) {
              setState(() => _selectedTriggerType = picked);
            }
          },
        ),
        if (triggerDef != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(triggerDef.description,
                style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 12)),
          ),
        const SizedBox(height: 10),
        _buildTriggerParams(),
        const SizedBox(height: 16),
        _fieldLabel('执行动作（共 ${meta.actions.length} 种）'),
        _buildCategorizedPickerField(
          title: '选择执行动作',
          selectedLabel: actionDef != null
              ? '[${actionDef.category}] ${actionDef.label}'
              : '请选择执行动作',
          accent: const Color(0xFF2DD4BF),
          onTap: () async {
            final picked = await _showRuleOptionPicker(
              context: context,
              title: '选择执行动作（${meta.actions.length} 种）',
              selectedValue: _selectedActionType,
              options: meta.actions
                  .map((a) => _RulePickerOption(
                        value: a.type,
                        category: a.category,
                        label: a.label,
                        description: a.description,
                      ))
                  .toList(),
            );
            if (picked != null && mounted) {
              setState(() => _selectedActionType = picked);
            }
          },
        ),
        if (actionDef != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(actionDef.description,
                style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 12)),
          ),
        const SizedBox(height: 10),
        _buildActionParams(),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('触发一次后自动停用',
                    style: TextStyle(color: Colors.white, fontSize: 13)),
                value: _oneShot,
                activeColor: const Color(0xFF65DCBA),
                onChanged: (v) => setState(() => _oneShot = v),
              ),
            ),
            Expanded(
              child: SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('仅演练不执行',
                    style: TextStyle(color: Colors.white, fontSize: 13)),
                value: _dryRun,
                activeColor: const Color(0xFFF59E0B),
                onChanged: (v) => setState(() => _dryRun = v),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _fieldLabel('冷却秒数（防重复触发）'),
        _darkInput(_cooldownCtrl,
            hint: '0', keyboardType: TextInputType.number),
        const SizedBox(height: 18),
        SizedBox(
          width: double.infinity,
          height: 46,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF65DCBA),
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: _submitting ? null : _submitRule,
            icon: _submitting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.black),
                  )
                : const Icon(Icons.rocket_launch_rounded, size: 18),
            label: Text(_submitting ? '正在下发到 PC 端…' : '创建并委托 PC 端监控'),
          ),
        ),
      ],
    );
  }

  Widget _buildTriggerParams() {
    switch (_selectedTriggerType) {
      case 'time.at':
      case 'quota.primary_reset':
      case 'quota.secondary_reset':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _fetchingQuota ? null : _fetchQuotaPreset,
                  icon: _fetchingQuota
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.bolt_rounded, size: 16),
                  label: const Text('一键获取下次小时/周额度恢复时间'),
                ),
                ..._quotaOptions.map(
                  (opt) => ActionChip(
                    backgroundColor: const Color(0xFF1A2B26),
                    label: Text(
                      '${opt.label}${opt.usedPct != null ? ' (${opt.usedPct}%)' : ''}',
                      style: const TextStyle(
                          color: Color(0xFF65DCBA), fontSize: 12),
                    ),
                    onPressed: () => _applyQuotaOption(opt),
                  ),
                ),
              ],
            ),
            if (_selectedTriggerType == 'time.at') ...[
              const SizedBox(height: 8),
              _darkInput(_runAtCtrl,
                  hint: 'YYYY-MM-DD HH:mm（填入后可继续编辑微调）'),
            ],
          ],
        );
      case 'time.delay':
        return _darkInput(_delayCtrl,
            hint: '延迟秒数（如 300 = 5 分钟）',
            keyboardType: TextInputType.number);
      case 'time.interval':
        return _darkInput(_delayCtrl,
            hint: '间隔分钟数（如 60）', keyboardType: TextInputType.number);
      case 'time.idle_for':
        return _darkInput(_delayCtrl,
            hint: '空闲分钟数（如 30）', keyboardType: TextInputType.number);
      case 'time.cron':
        return _darkInput(_cronCtrl,
            hint: '09:00 或 5 段 Cron（如 0 9 * * 1-5）');
      case 'reply.regex':
      case 'user.message_regex':
      case 'reply.mentions_error':
      case 'reply.asks_confirmation':
        return _darkInput(_patternCtrl,
            hint: '正则表达式，如 (全部通过|部署成功)');
      case 'reply.contains':
        return _darkInput(_patternCtrl, hint: '关键词，逗号分隔');
      case 'llm.judge_reply':
      case 'llm.judge_context':
      case 'llm.score_threshold':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _darkInput(
              _llmPromptCtrl,
              hint: '输入给 Jarvis LLM 的判断标准（例如：已完成所有测试且无阻塞错误）',
              maxLines: 3,
            ),
            if (_meta != null && !_meta!.llmAvailable)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  '⚠️ 当前主机未检测到 jarvis-model.json，可在「日志与设置」中补充 LLM 地址。',
                  style: TextStyle(color: Color(0xFFFBBF24), fontSize: 11.5),
                ),
              ),
          ],
        );
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildActionParams() {
    if (_selectedActionType.startsWith('notify.capclip') ||
        _selectedActionType == 'notify.desktop_toast' ||
        _selectedActionType == 'notify.vibehub_event') {
      return Column(
        children: [
          _darkInput(_notifyTitleCtrl, hint: '通知标题（支持 {{thread.title}} 等变量）'),
          const SizedBox(height: 8),
          _darkInput(_notifyBodyCtrl,
              hint: '通知正文（支持 {{event.summary}} / {{match.0}}）', maxLines: 2),
          if (_selectedActionType == 'notify.capclip' &&
              _meta != null &&
              !_meta!.capclipConfigured)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                '⚠️ 请先在「日志与设置」填写 Capclip Sync Server 地址和 Group ID。',
                style: TextStyle(color: Color(0xFFFBBF24), fontSize: 11.5),
              ),
            ),
        ],
      );
    }
    if (_selectedActionType == 'notify.webhook') {
      return _darkInput(_webhookUrlCtrl, hint: 'https://example.com/webhook');
    }
    if (_selectedActionType.startsWith('chat.')) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _darkInput(_messageCtrl,
              hint: '要发送的消息内容（支持 {{match.0}} / {{llm.reason}}）',
              maxLines: 3),
          const SizedBox(height: 8),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _pickAttachment,
                icon: const Icon(Icons.attach_file_rounded, size: 16),
                label: Text('添加附件（${_attachments.length}/10）'),
              ),
              if (_attachments.isNotEmpty) ...[
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => setState(() => _attachments.clear()),
                  child: const Text('清空附件'),
                ),
              ],
            ],
          ),
          if (_attachments.isNotEmpty)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: _attachments
                  .asMap()
                  .entries
                  .map(
                    (e) => Chip(
                      backgroundColor: const Color(0xFF232329),
                      label: Text(e.value.name,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 11)),
                      onDeleted: () =>
                          setState(() => _attachments.removeAt(e.key)),
                    ),
                  )
                  .toList(),
            ),
        ],
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildListTab() {
    if (_rules.isEmpty) {
      return const Center(
        child: Text('暂无规则，在「新建规则」中创建第一条延迟消息/自动化规则。',
            style: TextStyle(color: Color(0xFF8E8E93), fontSize: 13)),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: _rules.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (_, idx) {
        final r = _rules[idx];
        final trigLabel =
            _meta?.findTrigger(r.triggerType)?.label ?? r.triggerType;
        final actLabel = r.actions.isNotEmpty
            ? (_meta?.findAction((r.actions.first['type'] ?? '').toString())
                    ?.label ??
                (r.actions.first['type'] ?? '').toString())
            : '无动作';
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF1B1B1F),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: r.enabled
                  ? const Color(0xFF2F5E4E)
                  : const Color(0xFF2C2C32),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      r.name,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                  Switch(
                    value: r.enabled,
                    activeColor: const Color(0xFF65DCBA),
                    onChanged: (v) async {
                      try {
                        await widget.client.toggleRule(_hostId, r.id, v);
                        if (mounted) await _loadAll();
                      } catch (e) {
                        if (mounted) _toast('切换失败：$e');
                      }
                    },
                  ),
                ],
              ),
              Text(
                '条件：$trigLabel  →  动作：$actLabel${r.attachmentCount > 0 ? ' (含${r.attachmentCount}附件)' : ''}',
                style:
                    const TextStyle(color: Color(0xFFA1A1AA), fontSize: 12.5),
              ),
              if (r.enabled && r.nextTriggerAtMs != null) ...[
                const SizedBox(height: 4),
                Builder(builder: (_) {
                  final targetMs = r.nextTriggerAtMs!;
                  final dt = DateTime.fromMillisecondsSinceEpoch(targetMs).toLocal();
                  final hh = dt.hour.toString().padLeft(2, '0');
                  final mm = dt.minute.toString().padLeft(2, '0');
                  final ss = dt.second.toString().padLeft(2, '0');
                  final diffSec = ((targetMs - DateTime.now().millisecondsSinceEpoch) / 1000).round();
                  final etaText = diffSec <= 0
                      ? '已到点，等待轮询触发'
                      : (diffSec < 60
                          ? '约 ${diffSec}s 后'
                          : (diffSec < 3600
                              ? '约 ${(diffSec / 60).ceil()} 分钟后'
                              : '约 ${(diffSec / 3600).toStringAsFixed(1)} 小时后'));
                  return Text(
                    '预计触发：$hh:$mm:$ss（$etaText）',
                    style: const TextStyle(
                      color: Color(0xFF65DCBA),
                      fontSize: 11.8,
                      fontWeight: FontWeight.w600,
                    ),
                  );
                }),
              ],
              if (r.draftText.trim().isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  '待发内容：${r.draftText.trim()}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFF71717A), fontSize: 11.5),
                ),
              ],
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  _badge(r.scope == 'global' ? '全局' : '对话内'),
                  if (r.origin.contains('mobile')) _badge('手机委托'),
                  if (r.oneShot) _badge('单次'),
                  if (r.dryRun) _badge('演练'),
                  _badge('已运行 ${r.runCount} 次'),
                  if (r.lastStatus == 'error')
                    _badge('上次失败', color: const Color(0xFF7F1D1D)),
                ],
              ),
              if (r.lastError.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(r.lastError,
                      style: const TextStyle(
                          color: Color(0xFFFCA5A5), fontSize: 11.5)),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () async {
                      try {
                        await widget.client.runRuleNow(_hostId, r.id);
                        if (!mounted) return;
                        _toast('已立即执行「${r.name}」');
                        await _loadAll();
                      } catch (e) {
                        if (mounted) _toast('执行失败：$e');
                      }
                    },
                    icon: const Icon(Icons.play_arrow_rounded, size: 16),
                    label: const Text('立即执行'),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      try {
                        await widget.client.cloneRule(_hostId, r.id);
                        if (mounted) await _loadAll();
                      } catch (e) {
                        if (mounted) _toast('复制失败：$e');
                      }
                    },
                    icon: const Icon(Icons.copy_rounded, size: 15),
                    label: const Text('复制'),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '删除',
                    icon: const Icon(Icons.delete_outline_rounded,
                        color: Color(0xFFF87171), size: 18),
                    onPressed: () async {
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (dctx) => AlertDialog(
                          backgroundColor: const Color(0xFF1C1C1F),
                          title: const Text('确认删除规则', style: TextStyle(color: Colors.white, fontSize: 16)),
                          content: Text('确定删除「${r.name}」？删除后不可恢复。', style: const TextStyle(color: Color(0xFFD4D4D8))),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(dctx, false),
                              child: const Text('取消'),
                            ),
                            FilledButton(
                              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFEF4444)),
                              onPressed: () => Navigator.pop(dctx, true),
                              child: const Text('删除'),
                            ),
                          ],
                        ),
                      );
                      if (confirmed != true || !mounted) return;
                      try {
                        await widget.client.deleteRule(_hostId, r.id);
                        if (mounted) await _loadAll();
                      } catch (e) {
                        if (mounted) _toast('删除失败：$e');
                      }
                    },
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildLogsAndSettingsTab() {
    final paused = _meta?.config['paused'] == true;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('全局暂停本机规则引擎',
              style: TextStyle(color: Colors.white, fontSize: 14)),
          subtitle: const Text('暂停期间所有触发条件均不执行',
              style: TextStyle(color: Color(0xFF8E8E93), fontSize: 12)),
          value: paused,
          activeColor: const Color(0xFFF59E0B),
          onChanged: (v) async {
            await widget.client.saveRulesConfig(_hostId, {'paused': v});
            await _loadAll();
          },
        ),
        const Divider(color: Color(0xFF27272C)),
        _fieldLabel('Capclip Sync Server (ws://.../ws 或 http://...)'),
        _darkInput(_capclipWsCtrl, hint: 'ws://192.168.0.x:8765/ws'),
        const SizedBox(height: 8),
        _fieldLabel('Capclip 同步组 Group ID'),
        _darkInput(_capclipGroupCtrl, hint: '填写手机 Capclip 的同步组 ID'),
        const SizedBox(height: 8),
        _fieldLabel('LLM Base URL（留空默认复用 jarvis-model.json）'),
        _darkInput(_llmBaseCtrl, hint: 'http://.../v1'),
        const SizedBox(height: 8),
        _fieldLabel('LLM Model'),
        _darkInput(_llmModelCtrl, hint: '留空默认复用 Jarvis 模型'),
        const SizedBox(height: 14),
        const Divider(color: Color(0xFF27272C)),
        const SizedBox(height: 6),
        _fieldLabel('Codex 额度检查方式'),
        _darkDropdown<String>(
          value: _codexQuotaMode,
          items: const [
            DropdownMenuItem(
              value: 'auto',
              child: Text('自动（OAuth 优先，否则中转站 /v1/usage）',
                  style: TextStyle(color: Colors.white, fontSize: 13)),
            ),
            DropdownMenuItem(
              value: 'chatgpt',
              child: Text('ChatGPT 官方 OAuth（wham/usage）',
                  style: TextStyle(color: Colors.white, fontSize: 13)),
            ),
            DropdownMenuItem(
              value: 'sub2api',
              child: Text('Sub2API 中转站（/v1/usage）',
                  style: TextStyle(color: Colors.white, fontSize: 13)),
            ),
            DropdownMenuItem(
              value: 'custom_http',
              child: Text('自定义 HTTP JSON 接口',
                  style: TextStyle(color: Colors.white, fontSize: 13)),
            ),
            DropdownMenuItem(
              value: 'disabled',
              child: Text('禁用 Codex 额度检查',
                  style: TextStyle(color: Colors.white, fontSize: 13)),
            ),
          ],
          onChanged: (v) {
            if (v != null) setState(() => _codexQuotaMode = v);
          },
        ),
        if (_codexQuotaMode == 'sub2api' || _codexQuotaMode == 'custom_http') ...[
          const SizedBox(height: 8),
          _fieldLabel('Codex 额度 URL（留空自动推导 config.toml base_url + /usage）'),
          _darkInput(_codexQuotaUrlCtrl, hint: 'https://relay.example.com/v1/usage'),
          const SizedBox(height: 8),
          _fieldLabel('Codex 额度 API Key（留空自动读取 auth.json）'),
          _darkInput(_codexQuotaKeyCtrl, hint: '留空自动读取，或输入新 Key'),
        ],
        const SizedBox(height: 12),
        _fieldLabel('Antigravity 额度检查方式'),
        _darkDropdown<String>(
          value: _agyQuotaMode,
          items: const [
            DropdownMenuItem(
              value: 'auto',
              child: Text('自动（本机 CLI）',
                  style: TextStyle(color: Colors.white, fontSize: 13)),
            ),
            DropdownMenuItem(
              value: 'cli',
              child: Text('本机 CLI',
                  style: TextStyle(color: Colors.white, fontSize: 13)),
            ),
            DropdownMenuItem(
              value: 'custom_http',
              child: Text('自定义 HTTP JSON 接口',
                  style: TextStyle(color: Colors.white, fontSize: 13)),
            ),
            DropdownMenuItem(
              value: 'disabled',
              child: Text('禁用 Antigravity 额度检查',
                  style: TextStyle(color: Colors.white, fontSize: 13)),
            ),
          ],
          onChanged: (v) {
            if (v != null) setState(() => _agyQuotaMode = v);
          },
        ),
        if (_agyQuotaMode == 'custom_http') ...[
          const SizedBox(height: 8),
          _fieldLabel('Antigravity 额度 URL'),
          _darkInput(_agyQuotaUrlCtrl, hint: 'https://example.com/usage'),
          const SizedBox(height: 8),
          _fieldLabel('Antigravity API Key'),
          _darkInput(_agyQuotaKeyCtrl, hint: '可选'),
        ],
        if (_quotaTestSummary.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF172026),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF28424F)),
            ),
            child: Text(
              _quotaTestSummary,
              style: const TextStyle(color: Color(0xFFBAE6FD), fontSize: 12),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ElevatedButton(
              onPressed: () async {
                await widget.client.saveRulesConfig(_hostId, {
                  'capclipWsUrl': _capclipWsCtrl.text.trim(),
                  'capclipGroupId': _capclipGroupCtrl.text.trim(),
                  'llmBase': _llmBaseCtrl.text.trim(),
                  'llmModel': _llmModelCtrl.text.trim(),
                  'quotaSources': {
                    'codex': {
                      'mode': _codexQuotaMode,
                      'url': _codexQuotaUrlCtrl.text.trim(),
                      'apiKey': _codexQuotaKeyCtrl.text.trim(),
                    },
                    'antigravity': {
                      'mode': _agyQuotaMode,
                      'url': _agyQuotaUrlCtrl.text.trim(),
                      'apiKey': _agyQuotaKeyCtrl.text.trim(),
                    },
                  },
                });
                _toast('已保存配置');
                await _loadAll();
              },
              child: const Text('保存配置'),
            ),
            OutlinedButton(
              onPressed: () async {
                try {
                  final res = await widget.client.fetchQuotaResetPreset(
                    _hostId,
                    force: true,
                    quotaSources: {
                      'codex': {
                        'mode': _codexQuotaMode,
                        'url': _codexQuotaUrlCtrl.text.trim(),
                        'apiKey': _codexQuotaKeyCtrl.text.trim(),
                      },
                      'antigravity': {
                        'mode': _agyQuotaMode,
                        'url': _agyQuotaUrlCtrl.text.trim(),
                        'apiKey': _agyQuotaKeyCtrl.text.trim(),
                      },
                    },
                  );
                  final codex = res['codex'] is Map
                      ? Map<String, dynamic>.from(res['codex'] as Map)
                      : const <String, dynamic>{};
                  final parts = <String>[];
                  final src = (codex['source'] ?? _codexQuotaMode).toString();
                  if (codex['error'] != null) {
                    parts.add('codex[$src] 失败: ${codex['error']}');
                  } else if (codex['loggedIn'] == true) {
                    final plan = (codex['planType'] ?? '').toString();
                    final pPct = codex['primaryUsedPct'];
                    final sPct = codex['secondaryUsedPct'];
                    final rem = codex['remaining'];
                    final unit = (codex['unit'] ?? '').toString();
                    parts.add(
                      'codex[$src]${plan.isNotEmpty ? ' ($plan)' : ''}: '
                      '${codex['primaryLabel'] ?? '5h'} ${pPct ?? '-'}% / '
                      '${codex['secondaryLabel'] ?? '周'} ${sPct ?? '-'}%'
                      '${rem is num ? ' · 剩余 ${unit == 'USD' ? '\$' : ''}${rem.toStringAsFixed(2)}' : ''}',
                    );
                  } else {
                    parts.add('codex[$src]: 未登录或已禁用');
                  }
                  final opts = (res['options'] as List?) ?? const [];
                  if (opts.isNotEmpty) {
                    parts.add('已获取到 ${opts.length} 个恢复时间预设');
                  }
                  if (!mounted) return;
                  setState(() => _quotaTestSummary = parts.join('\n'));
                  _toast('额度检查测试完成');
                } catch (e) {
                  if (!mounted) return;
                  setState(() => _quotaTestSummary = '额度检查失败: $e');
                  _toast('额度检查失败: $e');
                }
              },
              child: const Text('测试额度检查'),
            ),
            OutlinedButton(
              onPressed: () async {
                try {
                  await widget.client.testRulesCapclip(
                    _hostId,
                    wsUrl: _capclipWsCtrl.text.trim(),
                    groupId: _capclipGroupCtrl.text.trim(),
                  );
                  _toast('Capclip 测试通知已发出');
                } catch (e) {
                  _toast('Capclip 测试失败: $e');
                }
              },
              child: const Text('测试 Capclip 通知'),
            ),
            OutlinedButton(
              onPressed: () async {
                try {
                  final r = await widget.client.testRulesLlm(_hostId);
                  _toast('LLM 测试成功：${r['model']}');
                } catch (e) {
                  _toast('LLM 测试失败: $e');
                }
              },
              child: const Text('测试 LLM 判定'),
            ),
          ],
        ),
        const SizedBox(height: 20),
        _fieldLabel('最近执行日志'),
        if (_logs.isEmpty)
          const Text('暂无执行记录',
              style: TextStyle(color: Color(0xFF8E8E93), fontSize: 12.5))
        else
          ..._logs.take(20).map(
                (l) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1B1B1F),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              l.ok
                                  ? Icons.check_circle_outline_rounded
                                  : Icons.error_outline_rounded,
                              size: 14,
                              color: l.ok
                                  ? const Color(0xFF34D399)
                                  : const Color(0xFFF87171),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${l.ruleName} · ${l.reason}${l.dryRun ? ' (演练)' : ''}',
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 12.5),
                              ),
                            ),
                          ],
                        ),
                        if (l.error.isNotEmpty)
                          Text(l.error,
                              style: const TextStyle(
                                  color: Color(0xFFFCA5A5), fontSize: 11.5)),
                      ],
                    ),
                  ),
                ),
              ),
      ],
    );
  }

  Widget _badge(String text, {Color color = const Color(0xFF27272E)}) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(text,
            style: const TextStyle(color: Color(0xFFD4D4D8), fontSize: 11)),
      );

  Widget _fieldLabel(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            style: const TextStyle(
                color: Color(0xFFD4D4D8),
                fontSize: 12.5,
                fontWeight: FontWeight.w500)),
      );

  Widget _darkInput(
    TextEditingController ctrl, {
    String hint = '',
    int maxLines = 1,
    TextInputType? keyboardType,
  }) =>
      TextField(
        controller: ctrl,
        maxLines: maxLines,
        keyboardType: keyboardType,
        style: const TextStyle(color: Colors.white, fontSize: 13.5),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: const TextStyle(color: Color(0xFF71717A), fontSize: 13),
          filled: true,
          fillColor: const Color(0xFF1F1F24),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: Color(0xFF2F2F36)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: Color(0xFF2F2F36)),
          ),
        ),
      );

  Widget _darkDropdown<T>({
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: const Color(0xFF1F1F24),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFF2F2F36)),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: value,
            isExpanded: true,
            dropdownColor: const Color(0xFF1F1F24),
            items: items,
            onChanged: onChanged,
          ),
        ),
      );

  Widget _buildCategorizedPickerField({
    required String title,
    required String selectedLabel,
    required Color accent,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: const Color(0xFF1F1F24),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFF2F2F36)),
        ),
        child: Row(
          children: [
            Icon(Icons.manage_search_rounded, size: 17, color: accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                selectedLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
            const Icon(Icons.unfold_more_rounded, size: 18, color: Color(0xFFA1A1AA)),
          ],
        ),
      ),
    );
  }
}

class _RulePickerOption {
  final String value;
  final String category;
  final String label;
  final String description;
  const _RulePickerOption({
    required this.value,
    required this.category,
    required this.label,
    required this.description,
  });
}

Future<String?> _showRuleOptionPicker({
  required BuildContext context,
  required String title,
  required String? selectedValue,
  required List<_RulePickerOption> options,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF141418),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _RuleOptionPickerSheet(
      title: title,
      selectedValue: selectedValue,
      options: options,
    ),
  );
}

class _RuleOptionPickerSheet extends StatefulWidget {
  final String title;
  final String? selectedValue;
  final List<_RulePickerOption> options;
  const _RuleOptionPickerSheet({
    required this.title,
    required this.selectedValue,
    required this.options,
  });

  @override
  State<_RuleOptionPickerSheet> createState() => _RuleOptionPickerSheetState();
}

class _RuleOptionPickerSheetState extends State<_RuleOptionPickerSheet> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  final Set<String> _expanded = {};

  @override
  void initState() {
    super.initState();
    // Auto-expand the category containing the currently selected value
    for (final o in widget.options) {
      if (o.value == widget.selectedValue) {
        _expanded.add(o.category);
        break;
      }
    }
    if (_expanded.isEmpty && widget.options.isNotEmpty) {
      _expanded.add(widget.options.first.category);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final grouped = <String, List<_RulePickerOption>>{};
    for (final o in widget.options) {
      if (q.isNotEmpty) {
        final hay = '${o.category} ${o.label} ${o.description} ${o.value}'.toLowerCase();
        if (!hay.contains(q)) continue;
      }
      grouped.putIfAbsent(o.category, () => []).add(o);
    }
    final categories = grouped.keys.toList();
    final allExpanded = categories.isNotEmpty && categories.every(_expanded.contains);

    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.78,
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: const Color(0xFF3F3F46),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      setState(() {
                        if (allExpanded) {
                          _expanded.clear();
                        } else {
                          _expanded.addAll(categories);
                        }
                      });
                    },
                    child: Text(
                      allExpanded ? '全部折叠' : '全部展开',
                      style: const TextStyle(color: Color(0xFF2DD4BF), fontSize: 12.5),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _query = v),
                style: const TextStyle(color: Colors.white, fontSize: 13.5),
                decoration: InputDecoration(
                  hintText: '搜索名称、分类、描述或类型…',
                  hintStyle: const TextStyle(color: Color(0xFF8E8E93), fontSize: 13),
                  prefixIcon: const Icon(Icons.search_rounded, size: 19, color: Color(0xFF9CA3AF)),
                  suffixIcon: _query.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18, color: Color(0xFF9CA3AF)),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _query = '');
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: const Color(0xFF1F1F26),
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: Color(0xFF2E2E36)),
                  ),
                ),
              ),
            ),
            Expanded(
              child: categories.isEmpty
                  ? const Center(
                      child: Text(
                        '没有匹配的选项',
                        style: TextStyle(color: Color(0xFF9CA3AF), fontSize: 13),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
                      itemCount: categories.length,
                      itemBuilder: (context, idx) {
                        final cat = categories[idx];
                        final items = grouped[cat]!;
                        final isOpen = q.isNotEmpty || _expanded.contains(cat);
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1B1B22),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFF292932), width: 0.8),
                          ),
                          child: Column(
                            children: [
                              InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () {
                                  if (q.isNotEmpty) return;
                                  setState(() {
                                    if (isOpen) {
                                      _expanded.remove(cat);
                                    } else {
                                      _expanded.add(cat);
                                    }
                                  });
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                  child: Row(
                                    children: [
                                      Icon(
                                        isOpen
                                            ? Icons.keyboard_arrow_down_rounded
                                            : Icons.keyboard_arrow_right_rounded,
                                        size: 18,
                                        color: const Color(0xFF9CA3AF),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          cat,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF262630),
                                          borderRadius: BorderRadius.circular(99),
                                        ),
                                        child: Text(
                                          '${items.length}',
                                          style: const TextStyle(
                                            color: Color(0xFFA1A1AA),
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (isOpen) ...[
                                const Divider(color: Color(0xFF262630), height: 1),
                                ...items.map((o) {
                                  final selected = o.value == widget.selectedValue;
                                  return InkWell(
                                    onTap: () => Navigator.of(context).pop(o.value),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                      decoration: BoxDecoration(
                                        color: selected
                                            ? const Color(0xFF2DD4BF).withValues(alpha: 0.12)
                                            : null,
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  o.label,
                                                  style: TextStyle(
                                                    color: selected ? const Color(0xFF5EEAD4) : Colors.white,
                                                    fontSize: 13,
                                                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                                                  ),
                                                ),
                                                if (o.description.isNotEmpty) ...[
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    o.description,
                                                    maxLines: 2,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      color: Color(0xFF9CA3AF),
                                                      fontSize: 11.5,
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                          if (selected)
                                            const Icon(Icons.check_rounded, size: 18, color: Color(0xFF2DD4BF)),
                                        ],
                                      ),
                                    ),
                                  );
                                }),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
