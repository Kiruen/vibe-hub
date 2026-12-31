import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/codex_models.dart';
import '../models/harness_spec.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';
import 'codex_spinner.dart';
import 'attachment_widgets.dart';
import 'thread_resource_tab.dart';
import '../models/thread_resources.dart';
import 'model_picker_quota.dart';

/// Opens a T3-inspired thread overview dashboard sheet showing Git repos,
/// branch/worktree, quota, context usage, lineage (parent, subagents, side
/// chats), PR/Issue links, and item/tool statistics.
Future<void> showThreadDetailSheet(
  BuildContext context, {
  required CodexClient client,
  required String hostId,
  required String threadId,
  required String title,
  required String provider,
  required ResourcePage Function() current,
  required ValueChanged<ThreadResource> locate,
  required void Function(String,String) open,
  String? model,
  String? reasoningEffort,
  String? cwd,
  ContextUsageData? fallbackContextUsage,
  VoidCallback? onOpenContextSheet,
  void Function(String targetThreadId, String? targetTitle)? onOpenThread,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => ThreadDetailSheet(
      client: client,
      hostId: hostId,
      threadId: threadId,
      title: title,
      provider: provider,
      current: current, locate: locate, open: open,
      model: model,
      reasoningEffort: reasoningEffort,
      cwd: cwd,
      fallbackContextUsage: fallbackContextUsage,
      onOpenContextSheet: onOpenContextSheet,
      onOpenThread: onOpenThread,
    ),
  );
}

class ThreadDetailSheet extends StatefulWidget {
  const ThreadDetailSheet({
    super.key,
    required this.client,
    required this.hostId,
    required this.threadId,
    required this.title,
    required this.provider,
    this.current, this.locate, this.open,
    this.model,
    this.reasoningEffort,
    this.cwd,
    this.fallbackContextUsage,
    this.onOpenContextSheet,
    this.onOpenThread,
  });

  final CodexClient client;
  final String hostId;
  final String threadId;
  final String title;
  final String provider;
  final ResourcePage Function()? current;
  final ValueChanged<ThreadResource>? locate;
  final void Function(String,String)? open;
  final String? model;
  final String? reasoningEffort;
  final String? cwd;
  final ContextUsageData? fallbackContextUsage;
  final VoidCallback? onOpenContextSheet;
  final void Function(String targetThreadId, String? targetTitle)? onOpenThread;

  @override
  State<ThreadDetailSheet> createState() => _ThreadDetailSheetState();
}

class _ThreadDetailSheetState extends State<ThreadDetailSheet> {
  Map<String, dynamic>? _data;
  int _tab = 0;
  int _revision = 0;
  bool _visited = false;

  void _locate(ThreadResource r) {
    Navigator.pop(context);
    widget.locate?.call(r);
  }

  void _openResource(ThreadResource r) {
    if (r.target.isEmpty) {
      if (r.attachment?.isImage == true) {
        showDialog<void>(context: context, builder: (_) => Dialog(
          child: RemoteImageThumb(client: widget.client, hostId: widget.hostId, attachment: r.attachment!),
        ));
      } else {
        _locate(r);
      }
      return;
    }
    if (r.type == ResourceType.thread) Navigator.pop(context);
    if (r.target.startsWith('chatgpt://')) {
      final id = r.target.substring('chatgpt://'.length).split('?').first;
      widget.open?.call(r.name, Uri.https('chatgpt.com', '/c/$id').toString());
      return;
    }
    widget.open?.call(r.name, r.target);
  }

  bool _loading = true;
  String? _error;
  bool _showAllSubagents = false;
  bool _showAllRepos = false;
  final Set<String> _expandedSubagentIds = {};

  @override
  void initState() {
    super.initState();
    unawaited(_load(force: false));
  }

  Future<void> _load({bool force = false}) async {
    if (!mounted) return;
    setState(() {
      if (force) _revision++;
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.client.request(
        widget.hostId,
        'thread.details',
        {'threadId': widget.threadId, 'force': force},
        timeout: const Duration(seconds: 12),
      );
      if (!mounted) return;
      setState(() {
        _data = res;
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

  String _formatTokens(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}m';
    if (n >= 1000) return '${(n / 1000).round()}k';
    return '$n';
  }

  String _formatDuration(int sec) {
    if (sec <= 0) return '';
    if (sec < 60) return '${sec}s';
    final m = sec ~/ 60;
    final s = sec % 60;
    if (m < 60) return s > 0 ? '${m}m ${s}s' : '${m}m';
    return '${m ~/ 60}h ${m % 60}m';
  }

  void _copy(String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    HapticFeedback.lightImpact();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已复制$label'), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Widget _sectionLabel(String text, {Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 6),
      child: Row(
        children: [
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Color(0xFF94A3B8),
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
              ),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            Flexible(
              flex: 2,
              child: Align(
                alignment: Alignment.centerRight,
                child: trailing,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _card({required Widget child, EdgeInsetsGeometry padding = const EdgeInsets.all(12)}) {
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: const Color(0xFF18181D),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF27272F), width: 0.8),
      ),
      child: child,
    );
  }

  static String _fmtChars(int n) {
    if (n >= 100000000) return '${(n / 100000000).toStringAsFixed(2)}亿';
    if (n >= 1000000) return '${(n / 10000).toStringAsFixed(0)}万';
    if (n >= 10000) return '${(n / 10000).toStringAsFixed(1)}万';
    final s = n.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return buf.toString();
  }

  Widget _buildStatTile(String label, String value, Color accent) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        decoration: BoxDecoration(
          color: const Color(0xFF18181D),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: accent.withValues(alpha: 0.24), width: 0.7),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                maxLines: 1,
                style: TextStyle(
                  color: accent,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'monospace',
                ),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 10.5),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRepos(List<Map<String, dynamic>> repos, String cwd, String worktreePath) {
    final visible = _showAllRepos ? repos : repos.take(5).toList();
    final hasHidden = repos.length > 5 && !_showAllRepos;
    final pathToShow = worktreePath.isNotEmpty ? worktreePath : cwd;
    return _card(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (repos.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text(
                '未检测到 Git 仓库',
                style: TextStyle(color: Color(0xFF71717A), fontSize: 12),
              ),
            )
          else ...[
            for (var i = 0; i < visible.length; i++) ...[
              if (i > 0)
                const Divider(height: 12, color: Color(0xFF23232B)),
              Builder(builder: (_) {
                final r = visible[i];
                final name = (r['name'] ?? '').toString();
                final branch = (r['branch'] ?? '').toString();
                final add = (r['additions'] as num?)?.toInt() ?? 0;
                final del = (r['deletions'] as num?)?.toInt() ?? 0;
                final changed = (r['changedFiles'] as num?)?.toInt() ?? 0;
                final dirty = r['dirty'] == true || changed > 0;
                final mentioned = r['mentioned'] == true;
                return Row(
                  children: [
                    Icon(
                      mentioned ? Icons.star_rounded : Icons.folder_outlined,
                      size: 14,
                      color: mentioned
                          ? const Color(0xFF60A5FA)
                          : (dirty ? const Color(0xFFFBBF24) : const Color(0xFF71717A)),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            flex: 3,
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: mentioned ? const Color(0xFF93C5FD) : Colors.white,
                                fontSize: 12.5,
                                fontWeight: mentioned ? FontWeight.w600 : FontWeight.w500,
                              ),
                            ),
                          ),
                          if (branch.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Flexible(
                              flex: 2,
                              child: Text(
                                branch,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFF94A3B8),
                                  fontSize: 11,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '+$add',
                      style: TextStyle(
                        color: add > 0 ? const Color(0xFF34D399) : const Color(0xFF52525B),
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '-$del',
                      style: TextStyle(
                        color: del > 0 ? const Color(0xFFF87171) : const Color(0xFF52525B),
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                );
              }),
            ],
            if (hasHidden)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: GestureDetector(
                  onTap: () => setState(() => _showAllRepos = true),
                  child: Text(
                    '展开其余 ${repos.length - 5} 个仓库',
                    style: const TextStyle(color: Color(0xFF60A5FA), fontSize: 11.5),
                  ),
                ),
              ),
          ],
          if (pathToShow.isNotEmpty) ...[
            const Divider(height: 14, color: Color(0xFF23232B)),
            InkWell(
              onTap: () => _copy(pathToShow, worktreePath.isNotEmpty ? '工作树路径' : '工作目录'),
              child: Row(
                children: [
                  Icon(
                    worktreePath.isNotEmpty ? Icons.account_tree_outlined : Icons.terminal_rounded,
                    size: 13,
                    color: const Color(0xFF71717A),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      pathToShow,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFFA1A1AA),
                        fontSize: 11,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  const Icon(Icons.copy_rounded, size: 13, color: Color(0xFF71717A)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildContextBar(ContextUsageData? ctx) {
    if (ctx == null || ctx.limit <= 0) return const SizedBox.shrink();
    final pct = ctx.percent.clamp(0, 100);
    final Color color = pct >= 85
        ? const Color(0xFFEF4444)
        : pct >= 65
            ? const Color(0xFFF59E0B)
            : const Color(0xFF38BDF8);
    return InkWell(
      onTap: widget.onOpenContextSheet == null
          ? null
          : () {
              Navigator.pop(context);
              widget.onOpenContextSheet?.call();
            },
      borderRadius: BorderRadius.circular(12),
      child: _card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text(
                  '上下文占用',
                  style: TextStyle(color: Color(0xFFE4E4E7), fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
                if (ctx.estimated) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: const Color(0xFF27272F),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text('估算', style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 9.5)),
                  ),
                ],
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${_formatTokens(ctx.used)} / ${_formatTokens(ctx.limit)} ($pct%)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      color: color,
                      fontSize: 12,
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: ctx.ratio.clamp(0.0, 1.0),
                minHeight: 5,
                backgroundColor: const Color(0xFF27272F),
                valueColor: AlwaysStoppedAnimation<Color>(color),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSubagentRow(Map<String, dynamic> s) {
    final id = (s['id'] ?? '').toString();
    final title = (s['title'] ?? '子代理').toString();
    final status = (s['status'] ?? 'completed').toString();
    final childId = (s['childThreadId'] ?? '').toString();
    final prompt = (s['prompt'] ?? '').toString().trim();
    final result = (s['result'] ?? '').toString().trim();
    final dur = _formatDuration((s['durationSec'] as num?)?.toInt() ?? 0);
    final isRunning = status == 'inProgress';
    final isFailed = status == 'failed';
    final expanded = _expandedSubagentIds.contains(id);
    final hasBody = prompt.isNotEmpty || result.isNotEmpty;

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF18181D),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isRunning
              ? const Color(0xFF38BDF8).withValues(alpha: 0.45)
              : isFailed
                  ? const Color(0xFFEF4444).withValues(alpha: 0.35)
                  : const Color(0xFF27272F),
          width: 0.75,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () {
          if (hasBody) {
            setState(() {
              if (expanded) {
                _expandedSubagentIds.remove(id);
              } else {
                _expandedSubagentIds.add(id);
              }
            });
          } else if (childId.isNotEmpty && widget.onOpenThread != null) {
            Navigator.pop(context);
            widget.onOpenThread!(childId, title);
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (isRunning)
                    const CodexArcSpinner(size: 13, strokeWidth: 1.6)
                  else
                    Icon(
                      isFailed ? Icons.error_outline_rounded : Icons.smart_toy_outlined,
                      size: 14,
                      color: isFailed ? const Color(0xFFF87171) : const Color(0xFF93C5FD),
                    ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w500),
                    ),
                  ),
                  if (dur.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(
                        dur,
                        style: const TextStyle(color: Color(0xFF71717A), fontSize: 11, fontFamily: 'monospace'),
                      ),
                    ),
                  if (childId.isNotEmpty && widget.onOpenThread != null)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.only(left: 4),
                      constraints: const BoxConstraints.tightFor(width: 24, height: 24),
                      tooltip: '打开子代理会话',
                      icon: const Icon(Icons.open_in_new_rounded, size: 14, color: Color(0xFF93C5FD)),
                      onPressed: () {
                        Navigator.pop(context);
                        widget.onOpenThread!(childId, title);
                      },
                    ),
                ],
              ),
              if (expanded && hasBody) ...[
                const SizedBox(height: 6),
                if (prompt.isNotEmpty)
                  Text(
                    prompt,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 11.5, height: 1.35),
                  ),
                if (result.isNotEmpty) ...[
                  if (prompt.isNotEmpty) const Divider(height: 10, color: Color(0xFF23232B)),
                  Text(
                    result,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 11.5, height: 1.35),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLinkList(List<dynamic> entries, String prefix, IconData icon) {
    return _card(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        children: [
          for (var i = 0; i < entries.length; i++) ...[
            if (i > 0) const Divider(height: 10, color: Color(0xFF23232B)),
            Builder(builder: (_) {
              final e = entries[i] is Map ? Map<String, dynamic>.from(entries[i] as Map) : <String, dynamic>{};
              final url = (e['url'] ?? '').toString();
              final numVal = e['number']?.toString() ?? '';
              final label = (e['title'] ?? (numVal.isNotEmpty ? '$prefix #$numVal' : url)).toString();
              final state = (e['state'] ?? '').toString();
              return InkWell(
                onTap: url.isNotEmpty ? () => _openUrl(url) : null,
                child: Row(
                  children: [
                    Icon(icon, size: 14, color: const Color(0xFF60A5FA)),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xFFE4E4E7), fontSize: 12),
                      ),
                    ),
                    if (state.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Text(
                          state,
                          style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 10.5),
                        ),
                      ),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.sizeOf(context).height * 0.88;
    final data = _data;
    final provider = (data?['provider'] ?? widget.provider).toString();
    final spec = HarnessRegistry.byId(provider);
    final model = (data?['model'] ?? widget.model ?? '').toString();
    final effort = (data?['reasoningEffort'] ?? widget.reasoningEffort ?? '').toString();
    final status = (data?['status'] ?? 'idle').toString();
    final projectTitle = (data?['projectTitle'] ?? '').toString();
    final branch = (data?['branch'] ?? '').toString();
    final worktreePath = (data?['worktreePath'] ?? '').toString();
    final cwd = (data?['cwd'] ?? widget.cwd ?? '').toString();
    final repos = (data?['repos'] is List)
        ? (data!['repos'] as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList()
        : <Map<String, dynamic>>[];
    final subagents = (data?['subagents'] is List)
        ? (data!['subagents'] as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList()
        : <Map<String, dynamic>>[];
    final sideChats = (data?['sideChats'] is List)
        ? (data!['sideChats'] as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList()
        : <Map<String, dynamic>>[];
    final prs = data?['pullRequests'] is List ? data!['pullRequests'] as List : const [];
    final issues = data?['issues'] is List ? data!['issues'] as List : const [];
    final parentMap = (data?['lineage'] is Map && data!['lineage']['parent'] is Map)
        ? Map<String, dynamic>.from(data['lineage']['parent'] as Map)
        : null;
    final stats = data?['stats'] is Map ? Map<String, dynamic>.from(data!['stats'] as Map) : const <String, dynamic>{};
    final ctxJson = data?['contextUsage'];
    final ctxUsage = ctxJson is Map
        ? ContextUsageData.fromJson(Map<String, dynamic>.from(ctxJson))
        : widget.fallbackContextUsage;
    final visibleSubagents = _showAllSubagents ? subagents : subagents.take(6).toList();

    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final compact = keyboard > 0 && MediaQuery.sizeOf(context).height - keyboard < 360;
    return DefaultTabController(length: 3, child: Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: Container(
      constraints: BoxConstraints(maxHeight: maxH),
      decoration: const BoxDecoration(
        color: Color(0xFF111114),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: const Color(0xFF3F3F46),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            if (!compact) Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (status == 'active') ...[
                              const CodexArcSpinner(size: 13, strokeWidth: 1.7),
                              const SizedBox(width: 6),
                            ],
                            Expanded(
                              child: Text(
                                switch (status) {
                                  'paused' => '会话详情 · 已暂停',
                                  'stopped' => '会话详情 · 已终止',
                                  _ => '会话详情',
                                },
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            widget.client.hostShortLabel(widget.hostId),
                            spec.label,
                            if (model.isNotEmpty) model,
                            if (effort.isNotEmpty) effort,
                            if (projectTitle.isNotEmpty) projectTitle,
                            if (branch.isNotEmpty) branch,
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: _loading ? null : () => _load(force: true),
                    icon: _loading
                        ? const SizedBox.square(
                            dimension: 15,
                            child: EinkCircularIndicator(
                              strokeWidth: 1.6,
                              valueColor: AlwaysStoppedAnimation<Color>(Color(0xFFA1A1AA)),
                            ),
                          )
                        : const Icon(Icons.refresh_rounded, size: 19, color: Color(0xFFA1A1AA)),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded, size: 20, color: Color(0xFFA1A1AA)),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Color(0xFF23232B)),
            if (!compact) TabBar(
              onTap: (i) {
                FocusScope.of(context).unfocus();
                setState(() { _tab = i; _visited = _visited || i == 2; });
              },
              labelColor: const Color(0xff93c5fd),
              unselectedLabelColor: const Color(0xffa1a1aa),
              indicatorColor: const Color(0xff60a5fa),
              dividerColor: const Color(0xff27272a),
              labelPadding: EdgeInsets.zero,
              tabs: const [Tab(text: '概览'), Tab(text: '工作区'), Tab(text: '资源')],
            ),
            Expanded(
              child: IndexedStack(index: _tab, children: [
              ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
                children: [
                  if (_error != null)
                    Container(
                      margin: const EdgeInsets.only(top: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF2B1417),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFF7F1D1D), width: 0.7),
                      ),
                      child: Text(
                        '获取详情失败：$_error',
                        style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 12),
                      ),
                    ),
                  _sectionLabel(
                    '统计概览',
                    trailing: stats['isFullHistory'] == false
                        ? const Text('仅已载入部分', style: TextStyle(color: Color(0xFF71717A), fontSize: 10.5))
                        : null,
                  ),
                  Row(
                    children: [
                      _buildStatTile('消息', '${stats['messages'] ?? '—'}', const Color(0xFFA5B4FC)),
                      const SizedBox(width: 6),
                      _buildStatTile(
                        '字数',
                        stats['chars'] is num ? _fmtChars((stats['chars'] as num).toInt()) : '—',
                        const Color(0xFF38BDF8),
                      ),
                      const SizedBox(width: 6),
                      _buildStatTile('工具', '${stats['tools'] ?? '—'}', const Color(0xFF60A5FA)),
                      const SizedBox(width: 6),
                      _buildStatTile('子代理', '${stats['subagents'] ?? subagents.length}', const Color(0xFF2DD4BF)),
                      const SizedBox(width: 6),
                      _buildStatTile(
                        (stats['fileEdits'] as num?) != null ? '改文件次' : '改文件',
                        '${stats['fileEdits'] ?? stats['filesChanged'] ?? '—'}',
                        const Color(0xFFFBBF24),
                      ),
                    ],
                  ),
                  if (((stats['automationMessages'] as num?)?.toInt() ?? 0) > 0 ||
                      ((stats['systemMessages'] as num?)?.toInt() ?? 0) > 0) ...[
                    const SizedBox(height: 5),
                    Text(
                      [
                        '已剔除',
                        if (((stats['automationMessages'] as num?)?.toInt() ?? 0) > 0)
                          '自动化 ${(stats['automationMessages'] as num).toInt()} 条',
                        if (((stats['systemMessages'] as num?)?.toInt() ?? 0) > 0)
                          '系统/注入 ${(stats['systemMessages'] as num).toInt()} 条',
                      ].join(' · '),
                      style: const TextStyle(color: Color(0xFF71717A), fontSize: 10.5),
                    ),
                  ],
                  _sectionLabel('额度'),
                  _card(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    child: ModelPickerQuota(
                      client: widget.client,
                      hostId: widget.hostId,
                      provider: provider,
                    ),
                  ),
                  if (ctxUsage != null) ...[
                    _sectionLabel('上下文'),
                    _buildContextBar(ctxUsage),
                  ],
                ],
              ),
              ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
                children: [
                  _sectionLabel(
                    '工作区仓库',
                    trailing: const Text(
                      '磁盘未提交改动 · 非仅本会话',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Color(0xFF71717A), fontSize: 10.5),
                    ),
                  ),
                  _buildRepos(repos, cwd, worktreePath),
                  if (prs.isNotEmpty) ...[
                    _sectionLabel('关联 PR (${prs.length})'),
                    _buildLinkList(prs, 'PR', Icons.merge_type_rounded),
                  ],
                  if (issues.isNotEmpty) ...[
                    _sectionLabel('关联 Issue (${issues.length})'),
                    _buildLinkList(issues, 'Issue', Icons.bug_report_outlined),
                  ],
                  if (parentMap != null || subagents.isNotEmpty || sideChats.isNotEmpty) ...[
                    _sectionLabel('谱系 · Lineage'),
                    if (parentMap != null) ...[
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: _card(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                          child: InkWell(
                            onTap: widget.onOpenThread == null
                                ? null
                                : () {
                                    final tid = (parentMap['threadId'] ?? '').toString();
                                    if (tid.isEmpty) return;
                                    Navigator.pop(context);
                                    widget.onOpenThread!(tid, parentMap['title']?.toString());
                                  },
                            child: Row(
                              children: [
                                const Icon(Icons.subdirectory_arrow_left_rounded, size: 15, color: Color(0xFF93C5FD)),
                                const SizedBox(width: 7),
                                Expanded(
                                  child: Text(
                                    '父会话 · ${(parentMap['title'] ?? '父对话').toString()}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white, fontSize: 12.5),
                                  ),
                                ),
                                const Icon(Icons.chevron_right_rounded, size: 16, color: Color(0xFF71717A)),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                    for (final s in visibleSubagents) _buildSubagentRow(s),
                    if (subagents.length > 6 && !_showAllSubagents)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: GestureDetector(
                          onTap: () => setState(() => _showAllSubagents = true),
                          child: Text(
                            '展开其余 ${subagents.length - 6} 个子代理',
                            style: const TextStyle(color: Color(0xFF60A5FA), fontSize: 12),
                          ),
                        ),
                      ),
                    if (sideChats.isNotEmpty) ...[
                      const Padding(
                        padding: EdgeInsets.only(top: 4, bottom: 5),
                        child: Text('子会话 / Side chats', style: TextStyle(color: Color(0xFF71717A), fontSize: 11)),
                      ),
                      for (final sc in sideChats)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: _card(
                            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                            child: InkWell(
                              onTap: widget.onOpenThread == null
                                  ? null
                                  : () {
                                      final tid = (sc['threadId'] ?? '').toString();
                                      if (tid.isEmpty) return;
                                      Navigator.pop(context);
                                      widget.onOpenThread!(tid, sc['title']?.toString());
                                    },
                              child: Row(
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: sc['status'] == 'active'
                                          ? const Color(0xFF34D399)
                                          : const Color(0xFF52525B),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      (sc['title'] ?? '子会话').toString(),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: Colors.white, fontSize: 12.5),
                                    ),
                                  ),
                                  Text(
                                    HarnessRegistry.byId((sc['provider'] ?? '').toString()).label,
                                    style: const TextStyle(color: Color(0xFF71717A), fontSize: 11),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ],
                ],
              ),
              if (_visited) ThreadResourceTab(
                client: widget.client, hostId: widget.hostId,
                current: widget.current ?? () => (items: <ChatItem>[], more: false, before: null),
                older: (before) => widget.client.loadOlder(widget.hostId, widget.threadId, before),
                open: _openResource, locate: _locate, revision: _revision,
                related: [...prs, ...issues],
              ),
              ]),
            ),
          ],
        ),
      ),
    )));
  }
}
