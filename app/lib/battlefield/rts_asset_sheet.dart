import 'package:flutter/material.dart';
import 'rts_asset_index.dart';

/// Opens the Red Alert **资产总览 / 全局检索** sheet backed by [RtsAssetIndex].
Future<void> showRtsAssetIndexSheet({
  required BuildContext context,
  required RtsAssetIndex index,
  VoidCallback? onRebuild,
  void Function(String? entityId, String? armyKey)? onFocusEntity,
  void Function(String path, String? armyKey)? onOpenFile,
  void Function(String armyKey, String? itemId, String? excerpt)?
      onJumpToChatItem,
  void Function(String armyKey)? onOpenChat,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.80,
      minChildSize: 0.50,
      maxChildSize: 0.95,
      builder: (_, scrollCtrl) => RtsAssetIndexSheet(
        index: index,
        scrollController: scrollCtrl,
        onRebuild: onRebuild,
        onFocusEntity: (entityId, armyKey) {
          Navigator.of(ctx).pop();
          onFocusEntity?.call(entityId, armyKey);
        },
        onOpenFile: (path, armyKey) {
          onOpenFile?.call(path, armyKey);
        },
        onJumpToChatItem: (armyKey, itemId, excerpt) {
          Navigator.of(ctx).pop();
          onJumpToChatItem?.call(armyKey, itemId, excerpt);
        },
        onOpenChat: (armyKey) {
          Navigator.of(ctx).pop();
          onOpenChat?.call(armyKey);
        },
      ),
    ),
  );
}

enum _AssetTab { all, files, artifacts, issues }

class RtsAssetIndexSheet extends StatefulWidget {
  const RtsAssetIndexSheet({
    super.key,
    required this.index,
    this.scrollController,
    this.onRebuild,
    this.onFocusEntity,
    this.onOpenFile,
    this.onJumpToChatItem,
    this.onOpenChat,
  });

  final RtsAssetIndex index;
  final ScrollController? scrollController;
  final VoidCallback? onRebuild;
  final void Function(String? entityId, String? armyKey)? onFocusEntity;
  final void Function(String path, String? armyKey)? onOpenFile;
  final void Function(String armyKey, String? itemId, String? excerpt)?
      onJumpToChatItem;
  final void Function(String armyKey)? onOpenChat;

  @override
  State<RtsAssetIndexSheet> createState() => _RtsAssetIndexSheetState();
}

class _RtsAssetIndexSheetState extends State<RtsAssetIndexSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  _AssetTab _tab = _AssetTab.all;
  bool _sharedOnly = false;
  bool _activeFilesOnly = false;
  bool _monumentsOnly = false;
  bool _finalOnly = false;
  bool _unresolvedOnly = true;
  final Set<String> _expandedFileKeys = {};

  String get _query => _searchCtrl.text.trim();

  @override
  void initState() {
    super.initState();
    widget.index.addListener(_onIndexChanged);
  }

  @override
  void dispose() {
    widget.index.removeListener(_onIndexChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onIndexChanged() {
    if (mounted) setState(() {});
  }

  String _formatLatency(int micros) {
    if (micros < 1000) return '$micros μs';
    return '${(micros / 1000.0).toStringAsFixed(2)}ms';
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 KB';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024.0).toStringAsFixed(1)} KB';
    return '${(bytes / (1024.0 * 1024.0)).toStringAsFixed(2)} MB';
  }

  void _showSqliteInfo(BuildContext context, RtsAssetIndexStats stats) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 4),
        backgroundColor: const Color(0xFF0F1E18),
        content: Text(
          stats.sqliteEnabled
              ? 'SQLite WAL 已同步 · ${_formatBytes(stats.sqliteSizeBytes)} · '
                  '图边 ${stats.graphEdgeCount}\n${stats.sqlitePath}'
              : 'SQLite 未就绪，当前使用内存 + JSON 兜底',
          style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 12),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final stats = widget.index.stats;
    final bottomPad = MediaQuery.viewPaddingOf(context).bottom + 24;

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0A120F),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border.all(
          color: const Color(0xFF4ADE80).withValues(alpha: 0.36),
          width: 1.2,
        ),
      ),
      child: Column(
        children: [
          const SizedBox(height: 8),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: const Color(0xFF475569),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 6),
            child: Row(
              children: [
                const Icon(Icons.inventory_2_rounded,
                    color: Color(0xFF4ADE80), size: 20),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '资产总览与全局检索',
                    style: TextStyle(
                      color: Color(0xFFF8FAFC),
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: const Color(0xFF34D399).withValues(alpha: 0.5),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    _formatLatency(stats.lastQueryMicros),
                    style: const TextStyle(
                      color: Color(0xFF6EE7B7),
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (widget.onRebuild != null)
                  IconButton(
                    tooltip: '重建索引',
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.onRebuild,
                    icon: const Icon(Icons.refresh_rounded,
                        color: Color(0xFF38BDF8), size: 20),
                  ),
                IconButton(
                  tooltip: '关闭',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded,
                      color: Color(0xFF94A3B8), size: 20),
                ),
              ],
            ),
          ),

          // Compact 4-table telemetry strip
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _StatBadge('对话', '${stats.threadCount}', const Color(0xFF38BDF8)),
                _StatBadge('文件', '${stats.fileCount}', const Color(0xFF94A3B8)),
                _StatBadge('共享', '${stats.sharedFileCount}', const Color(0xFF67E8F9)),
                _StatBadge('产物', '${stats.artifactCount}', const Color(0xFFFDE047)),
                _StatBadge(
                  '未决阻碍',
                  '${stats.unresolvedIssueCount}',
                  stats.unresolvedIssueCount > 0
                      ? const Color(0xFFF87171)
                      : const Color(0xFF4ADE80),
                ),
                GestureDetector(
                  onTap: () => _showSqliteInfo(context, stats),
                  child: _StatBadge(
                    stats.sqliteEnabled ? 'SQLite WAL' : 'JSON兜底',
                    stats.sqliteEnabled
                        ? _formatBytes(stats.sqliteSizeBytes)
                        : '待同步',
                    stats.sqliteEnabled
                        ? const Color(0xFF34D399)
                        : const Color(0xFFFBBF24),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),

          // Search box
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(color: Color(0xFFF8FAFC), fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: const Color(0xFF13201B),
                hintText: '搜索文件、APK 产物、阻碍原文引证、对话…',
                hintStyle: const TextStyle(
                  color: Color(0xFF64748B),
                  fontSize: 12.5,
                ),
                prefixIcon: const Icon(Icons.search_rounded,
                    color: Color(0xFF4ADE80), size: 18),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() {});
                        },
                        icon: const Icon(Icons.clear_rounded,
                            color: Color(0xFF94A3B8), size: 16),
                      ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                    color: const Color(0xFF334155).withValues(alpha: 0.7),
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                    color: const Color(0xFF334155).withValues(alpha: 0.7),
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: Color(0xFF4ADE80)),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),

          // Domain tabs
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                _TabChip(
                  label: '全局',
                  selected: _tab == _AssetTab.all,
                  accent: const Color(0xFF4ADE80),
                  onTap: () => setState(() => _tab = _AssetTab.all),
                ),
                const SizedBox(width: 6),
                _TabChip(
                  label: '文件 (${stats.fileCount})',
                  selected: _tab == _AssetTab.files,
                  accent: const Color(0xFF67E8F9),
                  onTap: () => setState(() => _tab = _AssetTab.files),
                ),
                const SizedBox(width: 6),
                _TabChip(
                  label: '产物 (${stats.artifactCount})',
                  selected: _tab == _AssetTab.artifacts,
                  accent: const Color(0xFFFDE047),
                  onTap: () => setState(() => _tab = _AssetTab.artifacts),
                ),
                const SizedBox(width: 6),
                _TabChip(
                  label: '阻碍 (${stats.unresolvedIssueCount})',
                  selected: _tab == _AssetTab.issues,
                  accent: const Color(0xFFF87171),
                  onTap: () => setState(() => _tab = _AssetTab.issues),
                ),
              ],
            ),
          ),
          if (_tab != _AssetTab.all)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 6,
                  children: _buildSubFilters(),
                ),
              ),
            ),
          const SizedBox(height: 6),
          const Divider(height: 1, color: Color(0xFF1E293B)),

          Expanded(
            child: _buildBody(bottomPad),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildSubFilters() {
    switch (_tab) {
      case _AssetTab.files:
        return [
          _MiniToggle(
            label: '仅共享',
            active: _sharedOnly,
            accent: const Color(0xFF67E8F9),
            onTap: () => setState(() => _sharedOnly = !_sharedOnly),
          ),
          _MiniToggle(
            label: '仅活跃',
            active: _activeFilesOnly,
            accent: const Color(0xFF4ADE80),
            onTap: () => setState(() => _activeFilesOnly = !_activeFilesOnly),
          ),
        ];
      case _AssetTab.artifacts:
        return [
          _MiniToggle(
            label: '仅纪念碑/APK',
            active: _monumentsOnly,
            accent: const Color(0xFFFDE047),
            onTap: () => setState(() => _monumentsOnly = !_monumentsOnly),
          ),
          _MiniToggle(
            label: '仅最终产物',
            active: _finalOnly,
            accent: const Color(0xFF34D399),
            onTap: () => setState(() => _finalOnly = !_finalOnly),
          ),
        ];
      case _AssetTab.issues:
        return [
          _MiniToggle(
            label: _unresolvedOnly ? '只看未解决' : '显示全部(含已解决)',
            active: _unresolvedOnly,
            accent: const Color(0xFFF87171),
            onTap: () => setState(() => _unresolvedOnly = !_unresolvedOnly),
          ),
        ];
      case _AssetTab.all:
        return const [];
    }
  }

  Widget _buildBody(double bottomPad) {
    switch (_tab) {
      case _AssetTab.all:
        final res = widget.index.searchAll(_query, limitPerSection: 12);
        if (res.totalCount == 0) {
          return _emptyState('暂无匹配的索引记录，点右上角刷新可全量重建');
        }
        final children = <Widget>[];
        if (res.issues.isNotEmpty) {
          children.add(_sectionHeader('阻碍与真实敌军 (${res.issues.length})', const Color(0xFFF87171)));
          for (final item in res.issues) {
            children.add(_buildIssueCard(item));
          }
        }
        if (res.files.isNotEmpty) {
          children.add(_sectionHeader('文件与共享节点 (${res.files.length})', const Color(0xFF67E8F9)));
          for (final item in res.files) {
            children.add(_buildFileCard(item));
          }
        }
        if (res.artifacts.isNotEmpty) {
          children.add(_sectionHeader('产物与纪念碑 (${res.artifacts.length})', const Color(0xFFFDE047)));
          for (final item in res.artifacts) {
            children.add(_buildArtifactCard(item));
          }
        }
        if (res.threads.isNotEmpty) {
          children.add(_sectionHeader('相关对话 (${res.threads.length})', const Color(0xFF38BDF8)));
          for (final item in res.threads) {
            children.add(_buildThreadCard(item));
          }
        }
        return ListView(
          controller: widget.scrollController,
          padding: EdgeInsets.fromLTRB(14, 8, 14, bottomPad),
          children: children,
        );

      case _AssetTab.files:
        final list = widget.index.listFiles(
          query: _query,
          sharedOnly: _sharedOnly,
          activeOnly: _activeFilesOnly,
        );
        if (list.isEmpty) return _emptyState('没有符合条件的文件索引');
        return ListView.builder(
          controller: widget.scrollController,
          padding: EdgeInsets.fromLTRB(14, 8, 14, bottomPad),
          itemCount: list.length,
          itemBuilder: (_, i) => _buildFileCard(list[i]),
        );

      case _AssetTab.artifacts:
        final list = widget.index.listArtifacts(
          query: _query,
          monumentsOnly: _monumentsOnly,
          finalOnly: _finalOnly,
        );
        if (list.isEmpty) return _emptyState('没有符合条件的产物记录');
        return ListView.builder(
          controller: widget.scrollController,
          padding: EdgeInsets.fromLTRB(14, 8, 14, bottomPad),
          itemCount: list.length,
          itemBuilder: (_, i) => _buildArtifactCard(list[i]),
        );

      case _AssetTab.issues:
        final list = widget.index.listIssues(
          query: _query,
          unresolvedOnly: _unresolvedOnly,
        );
        if (list.isEmpty) {
          return _emptyState(_unresolvedOnly ? '当前没有未解决的真实阻碍' : '没有符合条件的阻碍记录');
        }
        return ListView.builder(
          controller: widget.scrollController,
          padding: EdgeInsets.fromLTRB(14, 8, 14, bottomPad),
          itemCount: list.length,
          itemBuilder: (_, i) => _buildIssueCard(list[i]),
        );
    }
  }

  Widget _sectionHeader(String title, Color accent) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 10, 2, 6),
      child: Text(
        title,
        style: TextStyle(
          color: accent,
          fontSize: 12,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
  }

  Widget _emptyState(String msg) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          msg,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
        ),
      ),
    );
  }

  Widget _buildFileCard(RtsIndexedFile f) {
    final expanded = _expandedFileKeys.contains(f.fileKey);
    final refs = expanded ? widget.index.threadsForFile(f.fileKey) : const <RtsFileThreadRef>[];
    final firstArmyKey = refs.isNotEmpty
        ? refs.first.link.armyKey
        : widget.index.threadsForFile(f.fileKey).firstOrNull?.link.armyKey;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF111C18),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: f.isShared
              ? const Color(0xFF67E8F9).withValues(alpha: 0.45)
              : const Color(0xFF1E293B),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() {
              if (expanded) {
                _expandedFileKeys.remove(f.fileKey);
              } else {
                _expandedFileKeys.add(f.fileKey);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        f.isShared
                            ? Icons.hub_rounded
                            : Icons.insert_drive_file_rounded,
                        size: 16,
                        color: f.isShared
                            ? const Color(0xFF67E8F9)
                            : const Color(0xFF94A3B8),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          f.displayName,
                          style: const TextStyle(
                            color: Color(0xFFF8FAFC),
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      if (f.isShared)
                        _TinyTag('共享×${f.threadCount}', const Color(0xFF67E8F9)),
                      const SizedBox(width: 4),
                      Icon(
                        expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        color: const Color(0xFF94A3B8),
                        size: 18,
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    f.fullPath,
                    style: const TextStyle(
                      color: Color(0xFF64748B),
                      fontSize: 11,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      _TinyTag('读 ${f.readCount}', const Color(0xFF38BDF8)),
                      _TinyTag('写 ${f.writeCount}', const Color(0xFFFBBF24)),
                      if (f.diffAdded > 0 || f.diffRemoved > 0)
                        _TinyTag('+${f.diffAdded}/-${f.diffRemoved}',
                            const Color(0xFF4ADE80)),
                      if (widget.onOpenFile != null)
                        _ActionChip(
                          label: '打开文件',
                          icon: Icons.open_in_new_rounded,
                          color: const Color(0xFF67E8F9),
                          onTap: () => widget.onOpenFile!(f.fullPath, firstArmyKey),
                        ),
                      if (widget.onFocusEntity != null && f.entityId != null)
                        _ActionChip(
                          label: '定位沙盘',
                          icon: Icons.gps_fixed_rounded,
                          color: const Color(0xFFFDE047),
                          onTap: () => widget.onFocusEntity!(f.entityId, firstArmyKey),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            const Divider(height: 1, color: Color(0xFF1E293B)),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
              child: refs.isEmpty
                  ? const Text(
                      '暂无反向对话关联',
                      style: TextStyle(color: Color(0xFF64748B), fontSize: 11.5),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '关联对话 (${refs.length})',
                          style: const TextStyle(
                            color: Color(0xFF94A3B8),
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        for (final r in refs)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '• ${r.displayTitle} (读${r.link.readCount}/写${r.link.writeCount})',
                                    style: const TextStyle(
                                      color: Color(0xFFE2E8F0),
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ),
                                if (widget.onJumpToChatItem != null)
                                  _ActionChip(
                                    label: '定位消息',
                                    icon: Icons.my_location_rounded,
                                    color: const Color(0xFF4ADE80),
                                    onTap: () => widget.onJumpToChatItem!(
                                      r.link.armyKey,
                                      r.link.lastItemId,
                                      f.displayName,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildArtifactCard(RtsIndexedArtifact a) {
    final accent = a.kind == 'apk' || a.isMonument
        ? const Color(0xFFFDE047)
        : const Color(0xFF34D399);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF111C18),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.42)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                a.kind == 'apk'
                    ? Icons.android_rounded
                    : (a.isMonument
                        ? Icons.account_balance_rounded
                        : Icons.description_rounded),
                size: 16,
                color: accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  a.displayName,
                  style: const TextStyle(
                    color: Color(0xFFF8FAFC),
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              _TinyTag(a.kind.toUpperCase(), accent),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            a.fullPath,
            style: const TextStyle(color: Color(0xFF64748B), fontSize: 11),
          ),
          const SizedBox(height: 4),
          Text(
            '所属对话：${a.armyTitle.isNotEmpty ? a.armyTitle : a.armyKey}',
            style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 11.5),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              if (widget.onOpenFile != null)
                _ActionChip(
                  label: '打开文件',
                  icon: Icons.open_in_new_rounded,
                  color: const Color(0xFF67E8F9),
                  onTap: () => widget.onOpenFile!(a.fullPath, a.armyKey),
                ),
              if (widget.onJumpToChatItem != null && a.armyKey.isNotEmpty)
                _ActionChip(
                  label: '定位消息',
                  icon: Icons.my_location_rounded,
                  color: const Color(0xFF4ADE80),
                  onTap: () => widget.onJumpToChatItem!(
                    a.armyKey,
                    a.sourceItemId,
                    a.displayName,
                  ),
                ),
              if (widget.onFocusEntity != null)
                _ActionChip(
                  label: '定位沙盘',
                  icon: Icons.gps_fixed_rounded,
                  color: const Color(0xFFFDE047),
                  onTap: () => widget.onFocusEntity!(a.entityId, a.armyKey),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildIssueCard(RtsIndexedIssue issue) {
    final accent =
        issue.resolved ? const Color(0xFF4ADE80) : const Color(0xFFF87171);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF171214),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                issue.resolved
                    ? Icons.check_circle_rounded
                    : Icons.warning_amber_rounded,
                size: 16,
                color: accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  issue.fullName,
                  style: const TextStyle(
                    color: Color(0xFFF8FAFC),
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              _TinyTag(issue.resolved ? '已解决' : issue.sourceType, accent),
            ],
          ),
          const SizedBox(height: 4),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.30),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              issue.sourceQuote,
              style: const TextStyle(
                color: Color(0xFFFECDD3),
                fontSize: 11,
                fontFamily: 'monospace',
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '所属对话：${issue.armyTitle.isNotEmpty ? issue.armyTitle : issue.armyKey}',
            style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 11.5),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              if (widget.onJumpToChatItem != null)
                _ActionChip(
                  label: '定位消息',
                  icon: Icons.my_location_rounded,
                  color: const Color(0xFF4ADE80),
                  onTap: () => widget.onJumpToChatItem!(
                    issue.armyKey,
                    issue.sourceItemId,
                    issue.sourceQuote,
                  ),
                ),
              if (widget.onFocusEntity != null)
                _ActionChip(
                  label: '定位沙盘',
                  icon: Icons.gps_fixed_rounded,
                  color: const Color(0xFFFDE047),
                  onTap: () => widget.onFocusEntity!(issue.entityId, issue.armyKey),
                ),
              if (widget.onOpenChat != null)
                _ActionChip(
                  label: '进入对话',
                  icon: Icons.chat_rounded,
                  color: const Color(0xFF38BDF8),
                  onTap: () => widget.onOpenChat!(issue.armyKey),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildThreadCard(RtsIndexedThread t) {
    final accent = t.isLiveActive
        ? const Color(0xFF4ADE80)
        : (t.hasPendingPrompt
            ? const Color(0xFFFBBF24)
            : const Color(0xFF38BDF8));
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF111C18),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.36)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  t.title,
                  style: const TextStyle(
                    color: Color(0xFFF8FAFC),
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              _TinyTag(t.phase.isNotEmpty ? t.phase : t.stance, accent),
            ],
          ),
          if (t.lastEventSummary.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              t.lastEventSummary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11.2),
            ),
          ],
          const SizedBox(height: 5),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              if (widget.onFocusEntity != null)
                _ActionChip(
                  label: '定位基地车',
                  icon: Icons.gps_fixed_rounded,
                  color: const Color(0xFFFDE047),
                  onTap: () => widget.onFocusEntity!('army:${t.armyKey}', t.armyKey),
                ),
              if (widget.onOpenChat != null)
                _ActionChip(
                  label: '进入对话',
                  icon: Icons.chat_rounded,
                  color: const Color(0xFF38BDF8),
                  onTap: () => widget.onOpenChat!(t.armyKey),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatBadge extends StatelessWidget {
  const _StatBadge(this.label, this.value, this.color);
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.42), width: 0.8),
      ),
      child: Text(
        '$label $value',
        style: TextStyle(
          color: color,
          fontSize: 10.8,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _TabChip extends StatelessWidget {
  const _TabChip({
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: 0.22)
              : const Color(0xFF13201B),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? accent : const Color(0xFF334155),
            width: selected ? 1.2 : 0.9,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? accent : const Color(0xFFCBD5E1),
            fontSize: 11.5,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}

class _MiniToggle extends StatelessWidget {
  const _MiniToggle({
    required this.label,
    required this.active,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final bool active;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: active
              ? accent.withValues(alpha: 0.18)
              : const Color(0xFF0F172A),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: active ? accent : const Color(0xFF334155),
            width: 0.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? accent : const Color(0xFF94A3B8),
            fontSize: 10.6,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _TinyTag extends StatelessWidget {
  const _TinyTag(this.text, this.color);
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _ActionChip extends StatelessWidget {
  const _ActionChip({
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: color.withValues(alpha: 0.55), width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 3),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 10.6,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
