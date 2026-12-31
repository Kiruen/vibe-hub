import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/codex_models.dart';
import '../services/eink_mode.dart';

/// Compact centered summary pill: "5 个文件已更改 +230 -5"
class ChangedFilesSummaryPill extends StatelessWidget {
  final List<FileDiffEntry> files;
  final VoidCallback onTap;

  const ChangedFilesSummaryPill({
    super.key,
    required this.files,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    if (files.isEmpty) return const SizedBox.shrink();
    final totalAdd = files.fold<int>(0, (s, f) => s + f.additions);
    final totalDel = files.fold<int>(0, (s, f) => s + f.deletions);

    return Center(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: GestureDetector(
          onTap: () {
            HapticFeedback.lightImpact();
            onTap();
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            decoration: BoxDecoration(
              color: const Color(0xFF1C1C20),
              borderRadius: BorderRadius.circular(99),
              border: Border.all(color: const Color(0xFF2F2F36), width: 0.9),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${files.length} 个文件已更改',
                  style: const TextStyle(
                    color: Color(0xFFD4D4D8),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (totalAdd > 0 || totalDel > 0) ...[
                  const SizedBox(width: 8),
                  Text(
                    '+$totalAdd',
                    style: const TextStyle(
                      color: Color(0xFF4ADE80),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '-$totalDel',
                    style: const TextStyle(
                      color: Color(0xFFF87171),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

void showChangedFilesSheet(BuildContext context, List<FileDiffEntry> files) {
  FocusManager.instance.primaryFocus?.unfocus();
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF141417),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.62,
      minChildSize: 0.35,
      maxChildSize: 0.9,
      builder: (ctx, scrollCtrl) {
        final totalAdd = files.fold<int>(0, (s, f) => s + f.additions);
        final totalDel = files.fold<int>(0, (s, f) => s + f.deletions);
        return SafeArea(
          top: false,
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
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 10),
              child: Row(
                children: [
                  Text(
                    '${files.length} 个文件已更改',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (totalAdd > 0 || totalDel > 0) ...[
                    Text('+$totalAdd',
                        style: const TextStyle(
                            color: Color(0xFF4ADE80),
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600)),
                    const SizedBox(width: 6),
                    Text('-$totalDel',
                        style: const TextStyle(
                            color: Color(0xFFF87171),
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600)),
                  ],
                ],
              ),
            ),
            const Divider(color: Color(0xFF232328), height: 1),
            Expanded(
              child: ListView.separated(
                controller: scrollCtrl,
                itemCount: files.length,
                separatorBuilder: (_, __) =>
                    const Divider(color: Color(0xFF1E1E23), height: 1),
                itemBuilder: (_, idx) {
                  final f = files[idx];
                  return ListTile(
                    dense: true,
                    leading: const Icon(Icons.description_outlined,
                        color: Color(0xFFA5B4FC), size: 19),
                    title: Text(
                      f.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    subtitle: Text(
                      f.path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Color(0xFF71717A), fontSize: 11.5),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (f.additions > 0)
                          Text('+${f.additions}',
                              style: const TextStyle(
                                  color: Color(0xFF4ADE80),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600)),
                        if (f.deletions > 0) ...[
                          const SizedBox(width: 5),
                          Text('-${f.deletions}',
                              style: const TextStyle(
                                  color: Color(0xFFF87171),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600)),
                        ],
                        const SizedBox(width: 4),
                        const Icon(Icons.chevron_right_rounded,
                            color: Color(0xFF636366), size: 18),
                      ],
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => DiffDetailScreen(
                            files: files,
                            initialIndex: idx,
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
        );
      },
    ),
  );
}

class DiffDetailScreen extends StatefulWidget {
  final List<FileDiffEntry> files;
  final int initialIndex;

  const DiffDetailScreen({
    super.key,
    required this.files,
    this.initialIndex = 0,
  });

  @override
  State<DiffDetailScreen> createState() => _DiffDetailScreenState();
}

class _DiffDetailScreenState extends State<DiffDetailScreen> {
  late int _index;

  @override
  void initState() {
    super.initState();
    _index = widget.files.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, widget.files.length - 1);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.files.isEmpty) {
      return Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: const Text('文件变更'),
        ),
        body: const Center(
          child: Text(
            '暂无可展示的 Diff 内容',
            style: TextStyle(color: Color(0xFF8E8E93), fontSize: 14),
          ),
        ),
      );
    }
    final current = widget.files[_index];
    final lines = current.diff.isEmpty
        ? const <String>[]
        : current.diff.split('\n');

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              current.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
            ),
            Text(
              current.path,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: Color(0xFF8E8E93)),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: Center(
              child: Row(
                children: [
                  Text('+${current.additions}',
                      style: const TextStyle(
                          color: Color(0xFF4ADE80),
                          fontSize: 13,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(width: 6),
                  Text('-${current.deletions}',
                      style: const TextStyle(
                          color: Color(0xFFF87171),
                          fontSize: 13,
                          fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          if (widget.files.length > 1)
            SizedBox(
              height: 40,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                itemCount: widget.files.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, idx) {
                  final f = widget.files[idx];
                  final sel = idx == _index;
                  return GestureDetector(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _index = idx);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: sel
                            ? const Color(0xFF282830)
                            : const Color(0xFF141417),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: sel
                              ? const Color(0xFFA5B4FC)
                              : const Color(0xFF25252B),
                          width: 0.8,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        f.name,
                        style: TextStyle(
                          color: sel ? Colors.white : const Color(0xFFA1A1AA),
                          fontSize: 12.5,
                          fontWeight:
                              sel ? FontWeight.w600 : FontWeight.normal,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          const SizedBox(height: 8),
          const Divider(color: Color(0xFF1E1E24), height: 1),
          Expanded(
            child: lines.isEmpty
                ? const Center(
                    child: Text(
                      '暂无可展示的 Diff 内容',
                      style: TextStyle(color: Color(0xFF8E8E93), fontSize: 14),
                    ),
                  )
                : SelectionArea(
                    child: ListView.builder(
                      physics: EinkTheme.scrollPhysicsFor(context),
                      itemCount: lines.length,
                      itemBuilder: (_, idx) {
                        final line = lines[idx];
                        Color bg = Colors.transparent;
                        Color fg = const Color(0xFFD4D4D8);
                        if (line.startsWith('+') && !line.startsWith('+++')) {
                          bg = const Color(0xFF0D2818);
                          fg = const Color(0xFF4ADE80);
                        } else if (line.startsWith('-') &&
                            !line.startsWith('---')) {
                          bg = const Color(0xFF2D1215);
                          fg = const Color(0xFFF87171);
                        } else if (line.startsWith('@@')) {
                          bg = const Color(0xFF141B2D);
                          fg = const Color(0xFF93C5FD);
                        } else if (line.startsWith('+++') ||
                            line.startsWith('---')) {
                          fg = const Color(0xFF71717A);
                        }
                        return Container(
                          width: double.infinity,
                          color: bg,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 1.5,
                          ),
                          child: Text(
                            line.isEmpty ? ' ' : line,
                            softWrap: true,
                            style: TextStyle(
                              color: fg,
                              fontFamily: 'monospace',
                              fontSize: 12.5,
                              height: 1.45,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
