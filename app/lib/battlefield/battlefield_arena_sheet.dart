import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'battlefield_models.dart';

/// Filter tabs inside the sub-legion combat detail bottom sheet.
enum ArenaDetailTab {
  all('全部行动'),
  read('READ 读'),
  write('WRITE 写'),
  cmd('CMD 令'),
  intermediate('中间产物'),
  finalProduct('最终产物');

  const ArenaDetailTab(this.label);
  final String label;
}

/// Interactive Modern Warfare tactical report sheet displaying concrete
/// operations, commands, file diffs, intermediate vs. final artifacts, and
/// merged native Codex child sources for a single sub-legion.
Future<void> showBattlefieldArenaSheet({
  required BuildContext context,
  required BattleArenaSnapshot arena,
  required VoidCallback onOpenChat,
  ArenaDetailTab initialTab = ArenaDetailTab.all,
  String? focusId,
  bool loading = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF0B1220),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => BattlefieldArenaSheetContent(
      arena: arena,
      onOpenChat: () {
        Navigator.of(ctx).pop();
        onOpenChat();
      },
      initialTab: initialTab,
      focusId: focusId,
      loading: loading,
    ),
  );
}

class BattlefieldArenaSheetContent extends StatefulWidget {
  const BattlefieldArenaSheetContent({
    super.key,
    required this.arena,
    required this.onOpenChat,
    this.initialTab = ArenaDetailTab.all,
    this.focusId,
    this.loading = false,
  });

  final BattleArenaSnapshot arena;
  final VoidCallback onOpenChat;
  final ArenaDetailTab initialTab;
  final String? focusId;
  final bool loading;

  @override
  State<BattlefieldArenaSheetContent> createState() =>
      _BattlefieldArenaSheetContentState();
}

class _BattlefieldArenaSheetContentState
    extends State<BattlefieldArenaSheetContent> {
  late ArenaDetailTab _tab = widget.initialTab;
  final TextEditingController _searchCtrl = TextEditingController();
  late final Set<String> _expandedIds = {
    if (widget.focusId != null) widget.focusId!,
  };

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<BattleOpDetail> _filteredOps() {
    final q = _searchCtrl.text.trim().toLowerCase();
    return widget.arena.allOps.where((op) {
      switch (_tab) {
        case ArenaDetailTab.all:
          break;
        case ArenaDetailTab.read:
          if (op.kind != TacticalOpKind.read) return false;
        case ArenaDetailTab.write:
          if (op.kind != TacticalOpKind.write &&
              op.kind != TacticalOpKind.edit) {
            return false;
          }
        case ArenaDetailTab.cmd:
          if (op.kind != TacticalOpKind.command &&
              op.kind != TacticalOpKind.subagent &&
              op.kind != TacticalOpKind.plan &&
              op.kind != TacticalOpKind.reasoning &&
              op.kind != TacticalOpKind.error) {
            return false;
          }
        case ArenaDetailTab.intermediate:
        case ArenaDetailTab.finalProduct:
          return false;
      }
      if (q.isNotEmpty) {
        final hit = op.command.toLowerCase().contains(q) ||
            op.detail.toLowerCase().contains(q) ||
            op.changedFiles.any((f) => f.toLowerCase().contains(q));
        if (!hit) return false;
      }
      return true;
    }).toList();
  }

  List<BattleArtifactNode> _filteredArtifacts() {
    final q = _searchCtrl.text.trim().toLowerCase();
    final wantFinal = _tab == ArenaDetailTab.finalProduct;
    return widget.arena.allArtifacts.where((a) {
      if (wantFinal && a.tier != ArtifactTier.finalProduct) return false;
      if (!wantFinal && a.tier != ArtifactTier.intermediate) return false;
      if (q.isNotEmpty) {
        if (!a.path.toLowerCase().contains(q) &&
            !a.label.toLowerCase().contains(q)) {
          return false;
        }
      }
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final arena = widget.arena;
    final army = arena.army;
    final sum = arena.summary;
    final isArtifactTab = _tab == ArenaDetailTab.intermediate ||
        _tab == ArenaDetailTab.finalProduct;
    final ops = isArtifactTab ? const <BattleOpDetail>[] : _filteredOps();
    final artifacts =
        isArtifactTab ? _filteredArtifacts() : const <BattleArtifactNode>[];
    final showSearch =
        arena.allOps.length > 6 || arena.allArtifacts.length > 6;

    final interCount = arena.allArtifacts
        .where((a) => a.tier == ArtifactTier.intermediate)
        .length;
    final finalCount = arena.allArtifacts
        .where((a) => a.tier == ArtifactTier.finalProduct)
        .length;

    return DraggableScrollableSheet(
      initialChildSize: 0.72,
      minChildSize: 0.42,
      maxChildSize: 0.94,
      expand: false,
      builder: (context, scrollCtrl) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag handle
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF334155),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
              // Header
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: army.unitClass.color
                                    .withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: army.unitClass.color
                                      .withValues(alpha: 0.6),
                                ),
                              ),
                              child: Text(
                                army.unitClass.className,
                                style: TextStyle(
                                  color: army.unitClass.color,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '${army.hostLabel} · ${army.projectLabel}',
                              style: const TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (arena.sourceCount > 1) ...[
                              const SizedBox(width: 6),
                              Text(
                                '含${arena.sourceCount - 1}个原生子源',
                                style: const TextStyle(
                                  color: Color(0xFFA78BFA),
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '战况明细 · ${army.rawTitle}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFF8FAFC),
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: widget.onOpenChat,
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF38BDF8),
                      foregroundColor: const Color(0xFF082F49),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.forum_rounded, size: 14),
                    label: const Text(
                      '进入对话',
                      style:
                          TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Summary badges
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  _MiniStat('READ 读', sum.readOps, const Color(0xFF38BDF8)),
                  _MiniStat('WRITE 写', sum.writeOps, const Color(0xFFFB923C)),
                  _MiniStat('CMD 令', sum.cmdOps, const Color(0xFFF87171)),
                  _MiniStat('雷达 算', sum.reasoningOps, const Color(0xFFC084FC)),
                  _MiniStat('中间产物', interCount, const Color(0xFFFBBF24)),
                  _MiniStat('最终产物', finalCount, const Color(0xFF34D399)),
                  if (sum.activeBgCount > 0)
                    _MiniStat('后台运行', sum.activeBgCount, const Color(0xFFEF4444)),
                ],
              ),
              const SizedBox(height: 8),
              // Filter tabs
              SizedBox(
                height: 30,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: ArenaDetailTab.values.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 6),
                  itemBuilder: (_, i) {
                    final tab = ArenaDetailTab.values[i];
                    final sel = tab == _tab;
                    final count = switch (tab) {
                      ArenaDetailTab.all => arena.allOps.length,
                      ArenaDetailTab.read => arena.allOps
                          .where((o) => o.kind == TacticalOpKind.read)
                          .length,
                      ArenaDetailTab.write => arena.allOps
                          .where((o) =>
                              o.kind == TacticalOpKind.write ||
                              o.kind == TacticalOpKind.edit)
                          .length,
                      ArenaDetailTab.cmd => arena.allOps
                          .where((o) =>
                              o.kind == TacticalOpKind.command ||
                              o.kind == TacticalOpKind.subagent ||
                              o.kind == TacticalOpKind.plan ||
                              o.kind == TacticalOpKind.reasoning ||
                              o.kind == TacticalOpKind.error)
                          .length,
                      ArenaDetailTab.intermediate => interCount,
                      ArenaDetailTab.finalProduct => finalCount,
                    };
                    return ChoiceChip(
                      label: Text(
                        '${tab.label} $count',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: sel
                              ? const Color(0xFF0B1220)
                              : const Color(0xFFCBD5E1),
                        ),
                      ),
                      selected: sel,
                      selectedColor: const Color(0xFFFACC15),
                      backgroundColor: const Color(0xFF1E293B),
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => _tab = tab),
                    );
                  },
                ),
              ),
              if (showSearch) ...[
                const SizedBox(height: 8),
                SizedBox(
                  height: 36,
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => setState(() {}),
                    style: const TextStyle(
                      color: Color(0xFFF1F5F9),
                      fontSize: 12,
                    ),
                    decoration: InputDecoration(
                      hintText: '搜索命令、文件路径或操作关键字…',
                      hintStyle: const TextStyle(
                        color: Color(0xFF64748B),
                        fontSize: 11.5,
                      ),
                      prefixIcon: const Icon(Icons.search_rounded,
                          size: 16, color: Color(0xFF94A3B8)),
                      filled: true,
                      fillColor: const Color(0xFF131D2E),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 0),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide:
                            const BorderSide(color: Color(0xFF334155)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide:
                            const BorderSide(color: Color(0xFF334155)),
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              // Body list
              Expanded(
                child: widget.loading && !arena.hasRealData
                    ? const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: Color(0xFF38BDF8),
                            ),
                            SizedBox(height: 10),
                            Text(
                              '正在同步该下级军团的详细战况…',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      )
                    : !arena.hasRealData
                        ? const Center(
                            child: Text(
                              '暂无可展示的行动明细（可能主机离线或该会话尚无工具/文件记录）',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 12,
                              ),
                            ),
                          )
                        : isArtifactTab
                            ? artifacts.isEmpty
                                ? const Center(
                                    child: Text(
                                      '当前筛选下暂无产物记录',
                                      style: TextStyle(
                                        color: Color(0xFF94A3B8),
                                        fontSize: 12,
                                      ),
                                    ),
                                  )
                                : ListView.separated(
                                    controller: scrollCtrl,
                                    itemCount: artifacts.length,
                                    separatorBuilder: (_, __) =>
                                        const SizedBox(height: 6),
                                    itemBuilder: (_, i) => _ArtifactTile(
                                      node: artifacts[i],
                                      highlighted:
                                          artifacts[i].id == widget.focusId,
                                    ),
                                  )
                            : ops.isEmpty
                                ? const Center(
                                    child: Text(
                                      '当前筛选下暂无操作记录',
                                      style: TextStyle(
                                        color: Color(0xFF94A3B8),
                                        fontSize: 12,
                                      ),
                                    ),
                                  )
                                : ListView.separated(
                                    controller: scrollCtrl,
                                    itemCount: ops.length,
                                    separatorBuilder: (_, __) =>
                                        const SizedBox(height: 6),
                                    itemBuilder: (_, i) {
                                      final op = ops[i];
                                      final expanded =
                                          _expandedIds.contains(op.id);
                                      return _OpDetailTile(
                                        op: op,
                                        expanded: expanded,
                                        highlighted: op.id == widget.focusId,
                                        onToggle: () => setState(() {
                                          if (expanded) {
                                            _expandedIds.remove(op.id);
                                          } else {
                                            _expandedIds.add(op.id);
                                          }
                                        }),
                                      );
                                    },
                                  ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat(this.label, this.count, this.color);
  final String label;
  final int count;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        '$label $count',
        style: TextStyle(
          color: color,
          fontSize: 10.2,
          fontWeight: FontWeight.w700,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

class _OpDetailTile extends StatelessWidget {
  const _OpDetailTile({
    required this.op,
    required this.expanded,
    required this.highlighted,
    required this.onToggle,
  });

  final BattleOpDetail op;
  final bool expanded;
  final bool highlighted;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final borderColor = highlighted
        ? const Color(0xFFFACC15)
        : (op.failed
            ? const Color(0xFFEF4444)
            : (op.active ? const Color(0xFF38BDF8) : const Color(0xFF233044)));
    final statusText =
        op.active ? '运行中' : (op.failed ? '失败' : '已完成');
    final statusColor = op.active
        ? const Color(0xFFFACC15)
        : (op.failed ? const Color(0xFFF87171) : const Color(0xFF34D399));

    return Material(
      color: highlighted ? const Color(0xFF1A263A) : const Color(0xFF131D2E),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onToggle,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: borderColor, width: highlighted ? 1.5 : 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: op.kind.color.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      op.kind.label,
                      style: TextStyle(
                        color: op.kind.color,
                        fontSize: 9.8,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    statusText,
                    style: TextStyle(
                      color: statusColor,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (op.fromChildLabel != null) ...[
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        '原生·${op.fromChildLabel}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFA78BFA),
                          fontSize: 9.8,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (op.additions > 0 || op.deletions > 0)
                    Text(
                      '+${op.additions}/-${op.deletions}',
                      style: const TextStyle(
                        color: Color(0xFFFB923C),
                        fontSize: 10.2,
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  const SizedBox(width: 4),
                  Icon(
                    expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 16,
                    color: const Color(0xFF64748B),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                op.command.isNotEmpty ? op.command : op.label,
                maxLines: expanded ? 6 : 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Color(0xFFF1F5F9),
                  fontSize: 11.8,
                  fontFamily: 'monospace',
                  height: 1.3,
                ),
              ),
              if (op.changedFiles.isNotEmpty) ...[
                const SizedBox(height: 5),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final f in op.changedFiles.take(expanded ? 12 : 3))
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E293B),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          f,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFFDBA74),
                            fontSize: 9.8,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              if (expanded && op.detail.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0A101C),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: SelectableText(
                    op.detail,
                    style: const TextStyle(
                      color: Color(0xFFCBD5E1),
                      fontSize: 10.6,
                      fontFamily: 'monospace',
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ArtifactTile extends StatelessWidget {
  const _ArtifactTile({
    required this.node,
    required this.highlighted,
  });

  final BattleArtifactNode node;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final tierColor = node.tier.color;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: highlighted ? const Color(0xFF1A263A) : const Color(0xFF131D2E),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: highlighted ? const Color(0xFFFACC15) : tierColor.withValues(alpha: 0.45),
          width: highlighted ? 1.5 : 1,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 5,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: tierColor.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        node.tier.label,
                        style: TextStyle(
                          color: tierColor,
                          fontSize: 9.8,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    if (node.isRead)
                      const _MiniStat('读', 1, Color(0xFF38BDF8)),
                    if (node.isWrite)
                      const _MiniStat('写', 1, Color(0xFFFB923C)),
                    Text(
                      '×${node.hits}',
                      style: const TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 10.2,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (node.additions > 0 || node.deletions > 0)
                      Text(
                        '+${node.additions}/-${node.deletions}',
                        style: const TextStyle(
                          color: Color(0xFFFB923C),
                          fontSize: 10.2,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  node.path,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFFF1F5F9),
                    fontSize: 11.4,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '复制路径',
            visualDensity: VisualDensity.compact,
            onPressed: () {
              Clipboard.setData(ClipboardData(text: node.path));
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                  const SnackBar(
                    content: Text('已复制产物路径'),
                    duration: Duration(seconds: 1),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
            },
            icon: const Icon(
              Icons.copy_rounded,
              size: 16,
              color: Color(0xFF94A3B8),
            ),
          ),
        ],
      ),
    );
  }
}
