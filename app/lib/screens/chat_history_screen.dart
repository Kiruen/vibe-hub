import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/codex_models.dart';
import '../services/chat_history_store.dart';
import '../services/codex_client.dart';

String _fmtBytes(int bytes) {
  if (bytes < 1024) return '${bytes}B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)}KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)}MB';
}

String _fmtChars(int n) {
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

String _fmtFullTime(int unixSec) {
  if (unixSec <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(unixSec * 1000).toLocal();
  String p(int n) => n.toString().padLeft(2, '0');
  return '${dt.year}-${p(dt.month)}-${p(dt.day)} ${p(dt.hour)}:${p(dt.minute)}:${p(dt.second)}';
}

String _fmtShortDate(int unixSec) {
  if (unixSec <= 0) return '未知日期';
  final dt = DateTime.fromMillisecondsSinceEpoch(unixSec * 1000).toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(dt.year, dt.month, dt.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  String p(int n) => n.toString().padLeft(2, '0');
  return '${dt.year}-${p(dt.month)}-${p(dt.day)}';
}

String _roleLabel(String kind, String? title) => switch (kind) {
  'user' => '用户',
  'assistant' => '助手',
  'reasoning' => '思考',
  'tool' => (title?.isNotEmpty == true) ? '工具 · $title' : '工具',
  'subagent' => (title?.isNotEmpty == true) ? '子代理 · $title' : '子代理',
  'plan' => '计划',
  _ => '系统',
};

Color _roleColor(String kind) => switch (kind) {
  'user' => const Color(0xFF60A5FA),
  'assistant' => const Color(0xFF34D399),
  'reasoning' => const Color(0xFFA78BFA),
  'tool' => const Color(0xFFFBBF24),
  'subagent' => const Color(0xFF38BDF8),
  _ => const Color(0xFF9CA3AF),
};

class ChatHistoryScreen extends StatefulWidget {
  const ChatHistoryScreen({
    super.key,
    required this.client,
    this.onJump,
  });

  final CodexClient client;
  final ValueChanged<CodexThread>? onJump;

  @override
  State<ChatHistoryScreen> createState() => _ChatHistoryScreenState();
}

class _ChatHistoryScreenState extends State<ChatHistoryScreen> {
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  bool _loading = true;
  String _roleFilter = 'all';
  String? _hostFilter;
  List<HistoryThreadSummary> _threads = const [];
  List<HistorySearchHit> _hits = const [];
  HistoryStats _stats = const HistoryStats(
    threadCount: 0,
    messageCount: 0,
    totalBytes: 0,
  );

  bool get _isSearchMode =>
      _searchCtrl.text.trim().isNotEmpty || _roleFilter != 'all';

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final stats = await ChatHistoryStore.shared.totalStats();
    final threads = await ChatHistoryStore.shared.listThreads(hostId: _hostFilter);
    List<HistorySearchHit> hits = const [];
    if (_isSearchMode) {
      hits = await ChatHistoryStore.shared.searchMessages(
        query: _searchCtrl.text,
        hostId: _hostFilter,
        role: _roleFilter,
      );
    }
    if (!mounted) return;
    setState(() {
      _stats = stats;
      _threads = threads;
      _hits = hits;
      _loading = false;
    });
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 220), () {
      if (mounted) unawaited(_reload());
    });
  }

  void _openDetail(HistoryThreadSummary summary, {String? initialQuery}) async {
    final liveThread = widget.client.allThreads
        .where((t) => t.hostId == summary.hostId && t.id == summary.threadId)
        .firstOrNull;
    final deleted = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ChatHistoryDetailScreen(
          summary: summary,
          initialQuery: initialQuery,
          onJump: widget.onJump != null
              ? () {
                  final target = liveThread ??
                      CodexThread(
                        id: summary.threadId,
                        hostId: summary.hostId,
                        title: summary.title,
                        preview: summary.lastPreview,
                        cwd: summary.cwd ?? '',
                        projectId: summary.projectId,
                        pinned: false,
                        status: 'idle',
                        updatedAt: summary.lastMessageAt,
                        createdAt: summary.firstMessageAt,
                        provider: summary.provider ?? 'codex',
                      );
                  Navigator.of(context).pop(); // detail
                  Navigator.of(context).pop(); // list
                  widget.onJump!(target);
                }
              : null,
        ),
      ),
    );
    if (deleted == true && mounted) unawaited(_reload());
  }

  Future<void> _confirmClearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1F),
        title: const Text('清空全部本地历史记录', style: TextStyle(color: Colors.white)),
        content: Text(
          '将删除本地自动归档的 ${_stats.threadCount} 个对话、${_stats.messageCount} 条记录'
          '${_stats.charCount > 0 ? '（${_fmtChars(_stats.charCount)} 字）' : ''}'
          '（${_fmtBytes(_stats.totalBytes)}），不影响电脑上的原始会话。',
          style: const TextStyle(color: Color(0xFFD4D4D8)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFEF4444)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ChatHistoryStore.shared.clearAll();
    if (!mounted) return;
    unawaited(_reload());
  }

  @override
  Widget build(BuildContext context) {
    final hosts = <String, String>{};
    for (final t in _threads) {
      hosts[t.hostId] = t.hostLabel;
    }
    return Scaffold(
      backgroundColor: const Color(0xFF0B0B0E),
      appBar: AppBar(
        backgroundColor: const Color(0xFF141417),
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('历史对话记录管理', style: TextStyle(fontSize: 16)),
            Text(
              '已归档 ${_stats.threadCount} 个对话 · ${_stats.messageCount} 条消息'
              '${_stats.charCount > 0 ? ' · ${_fmtChars(_stats.charCount)} 字' : ''}'
              ' · ${_fmtBytes(_stats.totalBytes)}',
              style: const TextStyle(color: Color(0xFF8E8E93), fontSize: 11),
            ),
          ],
        ),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (v) {
              if (v == 'refresh') unawaited(_reload());
              if (v == 'clear') unawaited(_confirmClearAll());
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'refresh', child: Text('刷新统计')),
              PopupMenuItem(
                value: 'clear',
                child: Text('清空全部归档', style: TextStyle(color: Color(0xFFFB7185))),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            color: const Color(0xFF141417),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            child: Column(
              children: [
                TextField(
                  controller: _searchCtrl,
                  onChanged: _onSearchChanged,
                  style: const TextStyle(color: Colors.white, fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText: '搜索所有对话里的关键词、命令或标题…',
                    hintStyle: const TextStyle(color: Color(0xFF71717A), fontSize: 13),
                    prefixIcon: const Icon(Icons.search_rounded, size: 18, color: Color(0xFF71717A)),
                    suffixIcon: _searchCtrl.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close_rounded, size: 16),
                            onPressed: () {
                              _searchCtrl.clear();
                              unawaited(_reload());
                            },
                          )
                        : null,
                    filled: true,
                    fillColor: const Color(0xFF1E1E24),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final entry in const [
                        ('all', '全部'),
                        ('user', '用户'),
                        ('assistant', '助手'),
                        ('tool', '工具/思考'),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(entry.$2, style: const TextStyle(fontSize: 11.5)),
                            selected: _roleFilter == entry.$1,
                            onSelected: (_) {
                              setState(() => _roleFilter = entry.$1);
                              unawaited(_reload());
                            },
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      if (hosts.length > 1) ...[
                        const SizedBox(width: 4),
                        ChoiceChip(
                          label: const Text('全部主机', style: TextStyle(fontSize: 11.5)),
                          selected: _hostFilter == null,
                          onSelected: (_) {
                            setState(() => _hostFilter = null);
                            unawaited(_reload());
                          },
                          visualDensity: VisualDensity.compact,
                        ),
                        for (final h in hosts.entries)
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: ChoiceChip(
                              label: Text(h.value, style: const TextStyle(fontSize: 11.5)),
                              selected: _hostFilter == h.key,
                              onSelected: (_) {
                                setState(() => _hostFilter = _hostFilter == h.key ? null : h.key);
                                unawaited(_reload());
                              },
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : _isSearchMode
                    ? _buildSearchResults()
                    : _buildThreadList(),
          ),
        ],
      ),
    );
  }

  Widget _buildThreadList() {
    if (_threads.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            '暂无本地归档记录。\n打开或同步过的对话会自动记录在这里，主机离线也能查阅与搜索。',
            textAlign: TextAlign.center,
            style: TextStyle(color: Color(0xFF71717A), fontSize: 13, height: 1.5),
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
      itemCount: _threads.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, idx) {
        final s = _threads[idx];
        return InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _openDetail(s),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF141418),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFF23232A), width: 0.7),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        s.hostLabel,
                        style: const TextStyle(color: Color(0xFF93C5FD), fontSize: 10),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        s.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      s.charCount > 0
                          ? '${s.messageCount} 条 · ${_fmtChars(s.charCount)} 字'
                          : '${s.messageCount} 条',
                      style: const TextStyle(color: Color(0xFF71717A), fontSize: 11),
                    ),
                  ],
                ),
                if (s.lastPreview.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    s.lastPreview,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 12, height: 1.35),
                  ),
                ],
                const SizedBox(height: 6),
                Row(
                  children: [
                    if (s.projectName?.isNotEmpty == true) ...[
                      Text(
                        s.projectName!,
                        style: const TextStyle(color: Color(0xFF6B7280), fontSize: 10.5),
                      ),
                      const SizedBox(width: 8),
                    ],
                    if (s.model?.isNotEmpty == true) ...[
                      Flexible(
                        child: Text(
                          s.model!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Color(0xFF6B7280), fontSize: 10.5),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    const Spacer(),
                    Text(
                      '${_fmtShortDate(s.lastMessageAt)} · ${_fmtBytes(s.sizeBytes)}',
                      style: const TextStyle(color: Color(0xFF6B7280), fontSize: 10.5),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSearchResults() {
    if (_hits.isEmpty) {
      return const Center(
        child: Text(
          '没有找到匹配的记录',
          style: TextStyle(color: Color(0xFF71717A), fontSize: 13),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
      itemCount: _hits.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, idx) {
        final hit = _hits[idx];
        final m = hit.message;
        final color = _roleColor(m.kind);
        final snippet = (m.text.trim().isNotEmpty ? m.text : (m.detail ?? ''))
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _openDetail(hit.thread, initialQuery: _searchCtrl.text.trim()),
          child: Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: const Color(0xFF141418),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF23232A), width: 0.7),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        _roleLabel(m.kind, m.title),
                        style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.w500),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        hit.thread.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xFFD4D4D8), fontSize: 12),
                      ),
                    ),
                    Text(
                      _fmtFullTime(m.createdAt),
                      style: const TextStyle(color: Color(0xFF6B7280), fontSize: 10),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  snippet,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 12.5, height: 1.35),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class ChatHistoryDetailScreen extends StatefulWidget {
  const ChatHistoryDetailScreen({
    super.key,
    required this.summary,
    this.initialQuery,
    this.onJump,
  });

  final HistoryThreadSummary summary;
  final String? initialQuery;
  final VoidCallback? onJump;

  @override
  State<ChatHistoryDetailScreen> createState() => _ChatHistoryDetailScreenState();
}

class _ChatHistoryDetailScreenState extends State<ChatHistoryDetailScreen> {
  final _filterCtrl = TextEditingController();
  bool _loading = true;
  String _roleFilter = 'all';
  List<HistoryMessage> _messages = const [];

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery != null && widget.initialQuery!.isNotEmpty) {
      _filterCtrl.text = widget.initialQuery!;
    }
    _load();
  }

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final list = await ChatHistoryStore.shared
        .loadMessages(widget.summary.hostId, widget.summary.threadId);
    if (!mounted) return;
    setState(() {
      _messages = list;
      _loading = false;
    });
  }

  Future<void> _exportMarkdown() async {
    final md = await ChatHistoryStore.shared
        .exportMarkdown(widget.summary.hostId, widget.summary.threadId);
    await Clipboard.setData(ClipboardData(text: md));
    if (!mounted) return;
    HapticFeedback.lightImpact();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('已复制完整 Markdown 历史记录'),
          duration: Duration(seconds: 2),
        ),
      );
  }

  Future<void> _deleteArchive() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1F),
        title: const Text('删除此对话本地归档', style: TextStyle(color: Colors.white)),
        content: const Text(
          '仅删除手机本地自动归档的历史记录，不影响电脑上的原始会话。',
          style: TextStyle(color: Color(0xFFD4D4D8)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFEF4444)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ChatHistoryStore.shared
        .deleteThread(widget.summary.hostId, widget.summary.threadId);
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final q = _filterCtrl.text.trim().toLowerCase();
    final filtered = _messages.where((m) {
      if (_roleFilter != 'all' && m.roleGroup != _roleFilter) return false;
      if (q.isEmpty) return true;
      final hay = '${m.title ?? ''} ${m.text} ${m.detail ?? ''}'.toLowerCase();
      return hay.contains(q);
    }).toList();

    return Scaffold(
      backgroundColor: const Color(0xFF0B0B0E),
      appBar: AppBar(
        backgroundColor: const Color(0xFF141417),
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.summary.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15),
            ),
            Text(
              () {
                final chars = _messages
                    .where((m) => m.kind == 'user' || m.kind == 'assistant')
                    .fold<int>(0, (sum, m) => sum + m.text.length);
                return '${widget.summary.hostLabel} · ${_messages.length} 条记录'
                    '${chars > 0 ? ' · ${_fmtChars(chars)} 字' : ''}'
                    ' · ${_fmtBytes(widget.summary.sizeBytes)}';
              }(),
              style: const TextStyle(color: Color(0xFF8E8E93), fontSize: 11),
            ),
          ],
        ),
        actions: [
          if (widget.onJump != null)
            IconButton(
              tooltip: '打开实时对话',
              icon: const Icon(Icons.open_in_new_rounded, size: 19),
              onPressed: widget.onJump,
            ),
          IconButton(
            tooltip: '复制完整 Markdown',
            icon: const Icon(Icons.copy_all_rounded, size: 19),
            onPressed: _exportMarkdown,
          ),
          IconButton(
            tooltip: '删除归档',
            icon: const Icon(Icons.delete_outline_rounded, size: 19),
            onPressed: _deleteArchive,
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            color: const Color(0xFF141417),
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
            child: Column(
              children: [
                TextField(
                  controller: _filterCtrl,
                  onChanged: (_) => setState(() {}),
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: '筛选本对话内的记录…',
                    hintStyle: const TextStyle(color: Color(0xFF71717A), fontSize: 12.5),
                    prefixIcon: const Icon(Icons.search_rounded, size: 17, color: Color(0xFF71717A)),
                    suffixIcon: _filterCtrl.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close_rounded, size: 15),
                            onPressed: () => setState(() => _filterCtrl.clear()),
                          )
                        : null,
                    filled: true,
                    fillColor: const Color(0xFF1E1E24),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(9),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    for (final entry in const [
                      ('all', '全部'),
                      ('user', '用户'),
                      ('assistant', '助手'),
                      ('tool', '工具/思考'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(entry.$2, style: const TextStyle(fontSize: 11)),
                          selected: _roleFilter == entry.$1,
                          onSelected: (_) => setState(() => _roleFilter = entry.$1),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : filtered.isEmpty
                    ? const Center(
                        child: Text(
                          '暂无符合条件的记录',
                          style: TextStyle(color: Color(0xFF71717A), fontSize: 13),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 28),
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (_, idx) {
                          final m = filtered[idx];
                          final color = _roleColor(m.kind);
                          return Container(
                            padding: const EdgeInsets.all(11),
                            decoration: BoxDecoration(
                              color: m.kind == 'user'
                                  ? const Color(0xFF161D2B)
                                  : const Color(0xFF141418),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: m.kind == 'user'
                                    ? const Color(0xFF283A5E)
                                    : const Color(0xFF23232A),
                                width: 0.7,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Text(
                                      _roleLabel(m.kind, m.title),
                                      style: TextStyle(
                                        color: color,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (m.attachmentCount > 0) ...[
                                      const SizedBox(width: 6),
                                      Text(
                                        '· ${m.attachmentCount} 附件',
                                        style: const TextStyle(color: Color(0xFF8E8E93), fontSize: 10.5),
                                      ),
                                    ],
                                    const Spacer(),
                                    Text(
                                      _fmtFullTime(m.createdAt),
                                      style: const TextStyle(color: Color(0xFF71717A), fontSize: 10),
                                    ),
                                    const SizedBox(width: 4),
                                    InkWell(
                                      borderRadius: BorderRadius.circular(5),
                                      onTap: () {
                                        Clipboard.setData(ClipboardData(text: m.text.isNotEmpty ? m.text : (m.detail ?? '')));
                                        HapticFeedback.selectionClick();
                                        ScaffoldMessenger.of(context)
                                          ..hideCurrentSnackBar()
                                          ..showSnackBar(const SnackBar(content: Text('已复制'), duration: Duration(seconds: 1)));
                                      },
                                      child: const Padding(
                                        padding: EdgeInsets.all(3),
                                        child: Icon(Icons.copy_rounded, size: 13, color: Color(0xFF71717A)),
                                      ),
                                    ),
                                  ],
                                ),
                                if (m.text.trim().isNotEmpty) ...[
                                  const SizedBox(height: 5),
                                  SelectableText(
                                    m.text.trim(),
                                    style: const TextStyle(
                                      color: Color(0xFFE4E4E7),
                                      fontSize: 12.5,
                                      height: 1.4,
                                    ),
                                  ),
                                ],
                                if (m.detail?.trim().isNotEmpty == true && m.kind != 'assistant') ...[
                                  const SizedBox(height: 5),
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(8),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF0E0E12),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: SelectableText(
                                      m.detail!.trim(),
                                      style: const TextStyle(
                                        color: Color(0xFFA1A1AA),
                                        fontSize: 11,
                                        fontFamily: 'monospace',
                                        height: 1.35,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
