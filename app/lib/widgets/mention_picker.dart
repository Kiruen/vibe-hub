import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';
import 'meta_sheets.dart';

class MentionItem {
  final String kind; // thread, chatgpt, dir, file, skill, project
  final String hostId;
  final String id;
  final String title;
  final String subtitle;
  final String? path;
  final String? badge;
  final Color? badgeColor;
  final String? trailingText;
  final List<String> tags;
  final int updatedAt;
  final String? ext;
  final int depth;
  final int serverUseCount;
  final int serverLastUsedAt;
  final bool isNoise;

  const MentionItem({
    required this.kind,
    required this.hostId,
    required this.id,
    required this.title,
    required this.subtitle,
    this.path,
    this.badge,
    this.badgeColor,
    this.trailingText,
    this.tags = const [],
    this.updatedAt = 0,
    this.ext,
    this.depth = 0,
    this.serverUseCount = 0,
    this.serverLastUsedAt = 0,
    this.isNoise = false,
  });

  String get uniqueKey => '$kind::$hostId::$id';
}

class MentionPickerSheet extends StatefulWidget {
  final CodexClient client;
  final String currentHostId;
  final String currentCwd;
  final String? currentThreadId;
  final ValueChanged<MentionItem> onSelect;

  const MentionPickerSheet({
    super.key,
    required this.client,
    required this.currentHostId,
    required this.currentCwd,
    this.currentThreadId,
    required this.onSelect,
  });

  @override
  State<MentionPickerSheet> createState() => _MentionPickerSheetState();
}

class _MentionPickerSheetState extends State<MentionPickerSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _tab = 'dir'; // all, dir, thread, chatgpt, file, skill, project
  String _subTab = 'direct';
  String _query = '';
  bool _refreshing = false;

  List<MentionItem> _remoteDirs = [];
  List<MentionItem> _remoteFiles = [];
  List<MentionItem> _remoteSkills = [];
  List<MentionItem> _remoteChatGpt = [];

  @override
  void initState() {
    super.initState();
    _hydrateFromCache();
    _loadCatalog(forceRefresh: false);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _hydrateFromCache() {
    final c = widget.client;
    final primary = c.getCachedMentionCatalog(widget.currentHostId, widget.currentCwd);
    if (primary != null) {
      _parseCatalogIntoState(widget.currentHostId, primary, isPrimaryHost: true);
    }
    for (final h in c.hostList) {
      if (h.id == widget.currentHostId) continue;
      final cached = c.getCachedMentionCatalog(h.id, '');
      if (cached != null) {
        _parseCatalogIntoState(h.id, cached, isPrimaryHost: false);
      }
    }
  }

  Future<void> _loadCatalog({bool forceRefresh = false}) async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    final c = widget.client;
    try {
      final futures = <Future<void>>[];
      // Primary host: files + skills + ChatGPT chats
      futures.add(
        c
            .fetchMentionCatalog(widget.currentHostId, widget.currentCwd,
                forceRefresh: forceRefresh)
            .then((res) {
          if (mounted) {
            setState(() => _parseCatalogIntoState(widget.currentHostId, res,
                isPrimaryHost: true));
          }
        }).catchError((_) {}),
      );
      // Other online hosts: pull their ChatGPT chats too so all accounts are unified!
      for (final h in c.hostList) {
        if (!h.online || h.id == widget.currentHostId) continue;
        futures.add(
          c
              .fetchMentionCatalog(h.id, '', forceRefresh: forceRefresh)
              .then((res) {
            if (mounted) {
              setState(() =>
                  _parseCatalogIntoState(h.id, res, isPrimaryHost: false));
            }
          }).catchError((_) {}),
        );
      }
      await Future.wait(futures);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  void _parseCatalogIntoState(
    String hostId,
    Map<String, dynamic> res, {
    required bool isPrimaryHost,
  }) {
    final hostLabel = widget.client.hostShortLabel(hostId);
    if (isPrimaryHost) {
      _remoteDirs = ((res['dirs'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) {
            final depth = (e['depth'] is num) ? (e['depth'] as num).toInt() : 0;
            final rel = (e['relPath'] ?? e['name'] ?? '').toString();
            final useCount = (e['useCount'] is num) ? (e['useCount'] as num).toInt() : 0;
            final lastUsedAt = (e['lastUsedAt'] is num) ? (e['lastUsedAt'] as num).toInt() : 0;
            final isNoise = e['noise'] == true;
            return MentionItem(
              kind: 'dir',
              hostId: hostId,
              id: (e['path'] ?? '').toString(),
              title: (e['name'] ?? '').toString(),
              subtitle: rel,
              path: (e['path'] ?? '').toString(),
              badge: depth == 0 ? '子目录' : 'DIR',
              badgeColor: isNoise
                  ? const Color(0xFF71717A)
                  : (depth == 0
                      ? const Color(0xFF38BDF8)
                      : const Color(0xFF60A5FA)),
              depth: depth,
              serverUseCount: useCount,
              serverLastUsedAt: lastUsedAt,
              isNoise: isNoise,
            );
          })
          .toList();

      _remoteFiles = ((res['files'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) {
            final ext = (e['ext'] ?? '').toString().toLowerCase();
            final size = (e['size'] is num) ? (e['size'] as num).toInt() : 0;
            return MentionItem(
              kind: 'file',
              hostId: hostId,
              id: (e['path'] ?? '').toString(),
              title: (e['name'] ?? '').toString(),
              subtitle: (e['relPath'] ?? '').toString(),
              path: (e['path'] ?? '').toString(),
              badge: ext.isNotEmpty ? ext.toUpperCase() : 'FILE',
              badgeColor: _extColor(ext),
              trailingText: size > 0 ? _formatSize(size) : null,
              ext: ext,
            );
          })
          .toList();

      _remoteSkills = ((res['skills'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => MentionItem(
                kind: 'skill',
                hostId: hostId,
                id: (e['name'] ?? e['id'] ?? '').toString(),
                title: (e['name'] ?? e['id'] ?? '').toString(),
                subtitle: (e['description'] ?? 'Codex Skill').toString(),
                path: e['path']?.toString(),
                badge: 'Skill',
                badgeColor: const Color(0xFFFBBF24),
              ))
          .toList();
    }

    final incomingGpt = ((res['chatgptChats'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) {
          final ts =
              (e['updatedAt'] is num) ? (e['updatedAt'] as num).toInt() : 0;
          return MentionItem(
            kind: 'chatgpt',
            hostId: hostId,
            id: (e['id'] ?? '').toString(),
            title: (e['title'] ?? 'ChatGPT 对话').toString(),
            subtitle: 'ChatGPT 云端对话 · 经由 $hostLabel',
            badge: 'ChatGPT',
            badgeColor: const Color(0xFF10B981),
            trailingText: _formatRelTime(ts),
            updatedAt: ts,
          );
        })
        .toList();

    if (incomingGpt.isNotEmpty) {
      final merged = <String, MentionItem>{
        for (final g in _remoteChatGpt)
          if (g.hostId != hostId) '${g.hostId}\u0000${g.id}': g,
        for (final g in incomingGpt) '${g.hostId}\u0000${g.id}': g,
      };
      final list = merged.values.toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      _remoteChatGpt = list;
    }
  }

  static Color _extColor(String ext) {
    switch (ext) {
      case 'dart':
        return const Color(0xFF38BDF8);
      case 'py':
        return const Color(0xFFFACC15);
      case 'js':
      case 'mjs':
      case 'ts':
      case 'tsx':
        return const Color(0xFFF59E0B);
      case 'md':
      case 'txt':
        return const Color(0xFFA5B4FC);
      case 'kt':
      case 'java':
        return const Color(0xFFC084FC);
      case 'json':
      case 'yaml':
      case 'yml':
      case 'toml':
        return const Color(0xFF34D399);
      default:
        return const Color(0xFF94A3B8);
    }
  }

  static String _formatSize(int bytes) {
    if (bytes < 1024) return '${bytes}B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)}KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';
  }

  static String _formatRelTime(int unixSec) {
    if (unixSec <= 0) return '';
    final ms = unixSec > 1000000000000 ? unixSec : unixSec * 1000;
    final diff =
        DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    if (diff.inDays == 1) return '昨天';
    if (diff.inDays < 30) return '${diff.inDays}d';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${dt.month}/${dt.day}';
  }

  List<({String id, String label})> _secondaryTabs() {
    final c = widget.client;
    switch (_tab) {
      case 'thread':
        return [
          (id: 'all', label: '全部主机'),
          ...c.hostList.map((h) => (id: 'host:${h.id}', label: c.hostShortLabel(h.id))),
          (id: 'active', label: '进行中'),
          (id: 'pinned', label: '已置顶'),
          (id: 'tagged', label: '有备注/标签'),
        ];
      case 'chatgpt':
        return const [
          (id: 'all', label: '全部'),
          (id: 'today', label: '今天'),
          (id: 'week', label: '过去 7 天'),
          (id: 'earlier', label: '更早'),
        ];
      case 'dir':
        return const [
          (id: 'direct', label: '直属子目录'),
          (id: 'all', label: '全部目录'),
        ];
      case 'file':
        return const [
          (id: 'all', label: '全部'),
          (id: 'code', label: '代码'),
          (id: 'doc', label: '文档'),
          (id: 'config', label: '配置/脚本'),
        ];
      case 'project':
        return [
          (id: 'all', label: '全部主机'),
          ...c.hostList.map((h) => (id: 'host:${h.id}', label: c.hostShortLabel(h.id))),
          (id: 'pinned', label: '已置顶'),
        ];
      default:
        return const [];
    }
  }

  List<MentionItem> _buildItems() {
    final c = widget.client;
    final q = _query.trim().toLowerCase();
    final out = <MentionItem>[];

    bool match(String a, String b) =>
        q.isEmpty || a.toLowerCase().contains(q) || b.toLowerCase().contains(q);

    // 0. Project directories (shown first in `dir` tab and top of `all` tab)
    if (_tab == 'all' || _tab == 'dir') {
      var added = 0;
      for (final d in _remoteDirs) {
        if (_tab == 'dir' && _subTab == 'direct' && q.isEmpty && d.depth != 0) {
          continue;
        }
        if (match(d.title, d.subtitle)) {
          out.add(d);
          added++;
          if (_tab == 'all' && added >= 8) break;
        }
      }
    }

    // 1. ChatGPT conversations
    if (_tab == 'all' || _tab == 'chatgpt') {
      final now = DateTime.now();
      final todaySec =
          DateTime(now.year, now.month, now.day).millisecondsSinceEpoch ~/ 1000;
      final weekSec = todaySec - 7 * 86400;
      var added = 0;
      for (final g in _remoteChatGpt) {
        if (_tab == 'chatgpt') {
          if (_subTab == 'today' && g.updatedAt < todaySec) continue;
          if (_subTab == 'week' &&
              (g.updatedAt >= todaySec || g.updatedAt < weekSec)) {
            continue;
          }
          if (_subTab == 'earlier' && g.updatedAt >= weekSec) continue;
        }
        if (match(g.title, g.subtitle)) {
          out.add(g);
          added++;
          if (_tab == 'all' && added >= 5) break;
        }
      }
    }

    // 2. Cross-host Codex threads
    if (_tab == 'all' || _tab == 'thread') {
      var added = 0;
      for (final t in c.allThreads) {
        if (t.isArchived || t.id == widget.currentThreadId) continue;
        final meta = c.getThreadMeta(t.hostId, t.id);
        if (meta.hidden) continue;
        if (_tab == 'thread') {
          if (_subTab.startsWith('host:') && t.hostId != _subTab.substring(5)) {
            continue;
          }
          if (_subTab == 'active' && !t.isActive) continue;
          if (_subTab == 'pinned' && !(meta.pinned ?? t.pinned)) continue;
          if (_subTab == 'tagged' &&
              meta.tags.isEmpty &&
              (meta.note?.isEmpty ?? true)) {
            continue;
          }
        }
        final title = meta.alias ?? t.title;
        final proj = c.findProjectForHost(t.hostId, t.projectId)?.name ?? '未分组';
        final hostLabel = c.hostShortLabel(t.hostId);
        final isCross = t.hostId != widget.currentHostId;
        final sub = [
          proj,
          if (meta.note != null && meta.note!.isNotEmpty) meta.note!,
        ].join(' · ');
        if (match(title, '$sub $hostLabel ${meta.tags.join(" ")}')) {
          out.add(MentionItem(
            kind: 'thread',
            hostId: t.hostId,
            id: t.id,
            title: title,
            subtitle: sub,
            path: t.cwd,
            badge: isCross ? '跨设备 · $hostLabel' : hostLabel,
            badgeColor: c.hostColor(t.hostId),
            trailingText: t.isActive ? '运行中' : _formatRelTime(t.updatedAt),
            tags: meta.tags,
            updatedAt: t.updatedAt,
          ));
          added++;
          if (_tab == 'all' && added >= 10) break;
        }
      }
    }

    // 3. Workspace files
    if (_tab == 'all' || _tab == 'file') {
      const codeExts = {'dart', 'py', 'js', 'mjs', 'ts', 'tsx', 'kt', 'java', 'cs', 'cpp', 'rs', 'go'};
      const docExts = {'md', 'txt', 'rst', 'pdf'};
      const cfgExts = {'json', 'yaml', 'yml', 'toml', 'env', 'ps1', 'sh', 'xml', 'gradle', 'kts'};
      var added = 0;
      for (final f in _remoteFiles) {
        if (_tab == 'file') {
          final e = f.ext ?? '';
          if (_subTab == 'code' && !codeExts.contains(e)) continue;
          if (_subTab == 'doc' && !docExts.contains(e)) continue;
          if (_subTab == 'config' && !cfgExts.contains(e)) continue;
        }
        if (match(f.title, f.subtitle)) {
          out.add(f);
          added++;
          if (_tab == 'all' && added >= 8) break;
        }
      }
    }

    // 4. Skills
    if (_tab == 'all' || _tab == 'skill') {
      var added = 0;
      for (final s in _remoteSkills) {
        if (match(s.title, s.subtitle)) {
          out.add(s);
          added++;
          if (_tab == 'all' && added >= 6) break;
        }
      }
    }

    // 5. Cross-host Projects
    if (_tab == 'all' || _tab == 'project') {
      var added = 0;
      for (final ref in c.allHostProjects) {
        final pMeta = c.getProjectMeta(ref.hostId, ref.project.id);
        if (_tab == 'project') {
          if (_subTab.startsWith('host:') &&
              ref.hostId != _subTab.substring(5)) {
            continue;
          }
          if (_subTab == 'pinned' && !(pMeta.pinned ?? ref.project.pinned)) {
            continue;
          }
        }
        final title = pMeta.alias ?? ref.project.name;
        final hostLabel = c.hostShortLabel(ref.hostId);
        final cnt = (c.hosts[ref.hostId]?.threads.values ?? const [])
            .where((t) => t.projectId == ref.project.id && !t.isArchived)
            .length;
        final sub = pMeta.note?.isNotEmpty == true
            ? '${pMeta.note} · ${ref.project.path}'
            : ref.project.path;
        if (match(title, '$hostLabel $sub')) {
          out.add(MentionItem(
            kind: 'project',
            hostId: ref.hostId,
            id: ref.project.id,
            title: title,
            subtitle: sub,
            path: ref.project.path,
            badge: hostLabel,
            badgeColor: c.hostColor(ref.hostId),
            trailingText: '$cnt 对话',
          ));
          added++;
          if (_tab == 'all' && added >= 6) break;
        }
      }
    }
    // Float most frequently used @ mentions (including host-sniffed directory usage) to the top!
    final indexed = out.asMap().entries.toList();
    indexed.sort((a, b) {
      final la = c.getMentionUsageCount(a.value.kind, a.value.id);
      final lb = c.getMentionUsageCount(b.value.kind, b.value.id);
      final sa = la * 3 + a.value.serverUseCount;
      final sb = lb * 3 + b.value.serverUseCount;
      if (sa != sb) return sb.compareTo(sa);
      final ta = math.max(c.getMentionLastUsedAt(a.value.kind, a.value.id), a.value.serverLastUsedAt * 1000);
      final tb = math.max(c.getMentionLastUsedAt(b.value.kind, b.value.id), b.value.serverLastUsedAt * 1000);
      if (ta != tb) return tb.compareTo(ta);
      if (a.value.kind == 'dir' && b.value.kind == 'dir' && a.value.isNoise != b.value.isNoise) {
        return a.value.isNoise ? 1 : -1;
      }
      return a.key.compareTo(b.key);
    });
    return indexed.map((e) => e.value).toList();
  }

  IconData _iconFor(MentionItem item) {
    switch (item.kind) {
      case 'chatgpt':
        return Icons.auto_awesome_rounded;
      case 'thread':
        return Icons.chat_bubble_outline_rounded;
      case 'dir':
        return Icons.folder_copy_outlined;
      case 'file':
        return Icons.description_outlined;
      case 'skill':
        return Icons.extension_outlined;
      case 'project':
        return Icons.folder_outlined;
      default:
        return Icons.link_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _buildItems();
    final subTabs = _secondaryTabs();
    final mq = MediaQuery.of(context);
    final bottomInset = math.max(mq.viewInsets.bottom, mq.viewPadding.bottom);
    final sheetHeight = math.min(
      mq.size.height * 0.78 + bottomInset,
      mq.size.height - mq.viewPadding.top - 12,
    );

    return Container(
      height: sheetHeight,
      decoration: const BoxDecoration(
        color: Color(0xFF141417),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(bottom: bottomInset),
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
          // Search bar + force refresh
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    height: 42,
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E1E24),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        const Text('@',
                            style: TextStyle(
                                color: Color(0xFFA5B4FC),
                                fontSize: 16,
                                fontWeight: FontWeight.w700)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _searchCtrl,
                            autofocus: true,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 14.5),
                            decoration: const InputDecoration(
                              hintText: '搜索 ChatGPT、跨机对话、文件、Skills…',
                              hintStyle: TextStyle(
                                  color: Color(0xFF71717A), fontSize: 13.5),
                              border: InputBorder.none,
                              isDense: true,
                            ),
                            onChanged: (v) => setState(() => _query = v),
                          ),
                        ),
                        if (_query.isNotEmpty)
                          GestureDetector(
                            onTap: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                            child: const Padding(
                              padding: EdgeInsets.only(left: 4),
                              child: Icon(Icons.close_rounded,
                                  color: Color(0xFF71717A), size: 17),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: '刷新缓存',
                  icon: _refreshing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: EinkCircularIndicator(
                            strokeWidth: 1.8,
                            color: Color(0xFFA5B4FC),
                          ),
                        )
                      : const Icon(Icons.refresh_rounded,
                          color: Color(0xFFA1A1AA), size: 20),
                  onPressed:
                      _refreshing ? null : () => _loadCatalog(forceRefresh: true),
                ),
              ],
            ),
          ),
          // Level-1 Primary Tabs
          SizedBox(
            height: 36,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                _primaryChip('dir',
                    '目录${_remoteDirs.isNotEmpty ? " ${_remoteDirs.length}" : ""}'),
                _primaryChip('all', '全部'),
                _primaryChip('file',
                    '文件${_remoteFiles.isNotEmpty ? " ${_remoteFiles.length}" : ""}'),
                _primaryChip('skill',
                    'Skills${_remoteSkills.isNotEmpty ? " ${_remoteSkills.length}" : ""}'),
                _primaryChip('thread', 'Codex 对话'),
                _primaryChip('chatgpt',
                    'ChatGPT${_remoteChatGpt.isNotEmpty ? " ${_remoteChatGpt.length}" : ""}'),
                _primaryChip('project', '项目'),
              ],
            ),
          ),
          // Level-2 Secondary Sub-Tabs
          if (subTabs.isNotEmpty) ...[
            const SizedBox(height: 6),
            SizedBox(
              height: 30,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: subTabs
                    .map((s) => _secondaryChip(s.id, s.label))
                    .toList(),
              ),
            ),
          ],
          const SizedBox(height: 8),
          const Divider(color: Color(0xFF232328), height: 1),
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _refreshing ? '正在拉取列表…' : '没有匹配的可引用内容',
                          style: const TextStyle(
                              color: Color(0xFF71717A), fontSize: 13.5),
                        ),
                        if (!_refreshing) ...[
                          const SizedBox(height: 10),
                          if (_query.isNotEmpty)
                            TextButton(
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _query = '');
                              },
                              child: const Text('清空搜索'),
                            )
                          else if (_tab == 'dir' && _subTab == 'direct')
                            TextButton(
                              onPressed: () => setState(() => _subTab = 'all'),
                              child: const Text('查看全部子目录'),
                            )
                          else
                            TextButton(
                              onPressed: () => _loadCatalog(forceRefresh: true),
                              child: const Text('重新加载'),
                            ),
                        ],
                      ],
                    ),
                  )
                : ListView.separated(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    itemCount: items.length,
                    separatorBuilder: (_, __) =>
                        const Divider(color: Color(0xFF1D1D22), height: 1),
                    itemBuilder: (_, idx) => _buildRow(items[idx]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildRow(MentionItem item) {
    final badgeColor = item.badgeColor ?? const Color(0xFFA5B4FC);
    final localUseCount = widget.client.getMentionUsageCount(item.kind, item.id);
    final totalUseCount = localUseCount + item.serverUseCount;
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        widget.client.recordMentionUsage(item.kind, item.id);
        Navigator.pop(context);
        widget.onSelect(item);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(_iconFor(item), color: badgeColor, size: 19),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (totalUseCount > 0) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: localUseCount > 0
                                ? const Color(0xFF2D2518)
                                : const Color(0xFF172731),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            localUseCount > 0
                                ? '★ 常用 ×$totalUseCount'
                                : '常提 ×${item.serverUseCount}',
                            style: TextStyle(
                              color: localUseCount > 0
                                  ? const Color(0xFFFBBF24)
                                  : const Color(0xFF7DD3FC),
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      if (item.badge != null) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(
                              color: badgeColor.withValues(alpha: 0.35),
                              width: 0.6,
                            ),
                          ),
                          child: Text(
                            item.badge!,
                            style: TextStyle(
                              color: badgeColor,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              height: 1.1,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          item.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Color(0xFF8E8E93), fontSize: 11.5),
                        ),
                      ),
                    ],
                  ),
                  if (item.tags.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 4,
                      children: item.tags
                          .take(3)
                          .map((tag) => Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 5.5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF232234),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  formatTagLabel(tag),
                                  style: const TextStyle(
                                      color: Color(0xFFA5B4FC), fontSize: 10),
                                ),
                              ))
                          .toList(),
                    ),
                  ],
                ],
              ),
            ),
            if (item.trailingText != null && item.trailingText!.isNotEmpty) ...[
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  item.trailingText!,
                  style: TextStyle(
                    color: item.trailingText == '运行中'
                        ? const Color(0xFFA5B4FC)
                        : const Color(0xFF636366),
                    fontSize: 11,
                    fontWeight: item.trailingText == '运行中'
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _primaryChip(String id, String label) {
    final sel = _tab == id;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          setState(() {
            _tab = id;
            _subTab = id == 'dir' ? 'direct' : 'all';
          });
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: sel ? const Color(0xFF2B2B34) : const Color(0xFF1A1A1F),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: sel ? const Color(0xFFA5B4FC) : const Color(0xFF27272D),
              width: 0.85,
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              color: sel ? Colors.white : const Color(0xFFA1A1AA),
              fontSize: 12.5,
              fontWeight: sel ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }

  Widget _secondaryChip(String id, String label) {
    final sel = _subTab == id;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          setState(() => _subTab = id);
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: sel ? const Color(0xFF232234) : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: sel ? const Color(0xFF818CF8) : const Color(0xFF26262C),
              width: 0.75,
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              color: sel ? const Color(0xFFE0E7FF) : const Color(0xFF8E8E93),
              fontSize: 11.5,
              fontWeight: sel ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }
}
