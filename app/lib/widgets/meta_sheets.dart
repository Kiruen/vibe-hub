import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/codex_models.dart';
import '../services/codex_client.dart';
import '../services/thread_ai_categories.dart';

String _prettyDisplayPath(String raw) {
  if (raw.startsWith(r'\\?\UNC\')) {
    return r'\\' + raw.substring(8);
  }
  if (raw.startsWith(r'\\?\')) {
    return raw.substring(4);
  }
  return raw;
}

const List<String> kTopicTags = ['重要', '待跟进', '生产', '排障', '灵感', '归档'];
const List<String> kReviewTags = [
  '满意',
  '好方案',
  '部分完成',
  '待验证',
  '不满意',
  '需返工',
  '卡住了',
  '踩坑',
];
const List<String> kPresetTags = [...kTopicTags, ...kReviewTags];

Color reviewTagColor(String tag) {
  switch (tag) {
    case '满意':
    case '好方案':
      return const Color(0xFF2DD4BF);
    case '部分完成':
    case '踩坑':
      return const Color(0xFFFBBF24);
    case '待验证':
      return const Color(0xFF38BDF8);
    case '需返工':
      return const Color(0xFFFB923C);
    case '不满意':
    case '卡住了':
      return const Color(0xFFFB7185);
    default:
      return const Color(0xFFA5B4FC);
  }
}

final _emojiTagRe = RegExp(
  r'[\u2600-\u27BF\u2B50\u2B55\u231A-\u23FF\u2934-\u2935\u3030\u303D\u3297\u3299\u{1F000}-\u{1FAFF}]',
  unicode: true,
);

/// Formats a tag label for display without prepending `#` to review/icon or emoji tags.
String formatTagLabel(String tag) {
  final trimmed = tag.trim();
  if (trimmed.isEmpty) return '';
  if (reviewTagIcon(trimmed) != null || _emojiTagRe.hasMatch(trimmed)) {
    return trimmed;
  }
  return '#$trimmed';
}

IconData? reviewTagIcon(String tag) {
  switch (tag) {
    case '满意':
      return Icons.check_rounded;
    case '好方案':
      return Icons.auto_awesome_rounded;
    case '部分完成':
      return Icons.timelapse_rounded;
    case '待验证':
      return Icons.help_outline_rounded;
    case '不满意':
      return Icons.thumb_down_outlined;
    case '需返工':
      return Icons.replay_rounded;
    case '卡住了':
      return Icons.block_rounded;
    case '踩坑':
      return Icons.warning_amber_rounded;
    default:
      return null;
  }
}

class ThreadActionSheet extends StatefulWidget {
  final CodexClient client;
  final CodexThread thread;

  const ThreadActionSheet({
    super.key,
    required this.client,
    required this.thread,
  });

  @override
  State<ThreadActionSheet> createState() => _ThreadActionSheetState();
}

class _ThreadActionSheetState extends State<ThreadActionSheet> {
  late final TextEditingController _aliasCtrl;
  late final TextEditingController _noteCtrl;
  late final TextEditingController _tagCtrl;
  late List<String> _tags;
  late bool _pinned;
  late bool _hidden;

  @override
  void initState() {
    super.initState();
    final meta = widget.client.getThreadMeta(widget.thread.hostId, widget.thread.id);
    _aliasCtrl = TextEditingController(text: meta.alias ?? '');
    _noteCtrl = TextEditingController(text: meta.note ?? '');
    _tagCtrl = TextEditingController();
    _tags = List<String>.from(meta.tags);
    _pinned = meta.pinned ?? widget.thread.pinned;
    _hidden = meta.hidden;
  }

  @override
  void dispose() {
    _aliasCtrl.dispose();
    _noteCtrl.dispose();
    _tagCtrl.dispose();
    super.dispose();
  }

  void _persistFlagsAndTags() {
    final cur = widget.client.getThreadMeta(widget.thread.hostId, widget.thread.id);
    widget.client.updateThreadMeta(
      widget.thread.hostId,
      widget.thread.id,
      cur.copyWith(
        tags: List<String>.from(_tags),
        pinned: _pinned,
        hidden: _hidden,
      ),
    );
  }

  void _addTag(String raw) {
    final parts = raw
        .split(RegExp(r'[,，;；]'))
        .map((s) => s.trim().replaceFirst(RegExp(r'^#+'), ''))
        .where((s) => s.isNotEmpty)
        .toList();
    if (parts.isEmpty) return;
    var changed = false;
    setState(() {
      for (final t in parts) {
        widget.client.addCustomTag(t);
        if (!_tags.contains(t)) {
          _tags.add(t);
          changed = true;
        }
      }
    });
    _tagCtrl.clear();
    if (changed) {
      HapticFeedback.selectionClick();
      _persistFlagsAndTags();
    }
  }

  void _save() {
    HapticFeedback.mediumImpact();
    final cur = widget.client.getThreadMeta(widget.thread.hostId, widget.thread.id);
    final alias = _aliasCtrl.text.trim();
    final note = _noteCtrl.text.trim();
    widget.client.updateThreadMeta(
      widget.thread.hostId,
      widget.thread.id,
      cur.copyWith(
        alias: alias.isEmpty ? null : alias,
        clearAlias: alias.isEmpty,
        note: note.isEmpty ? null : note,
        clearNote: note.isEmpty,
      ),
    );
    Navigator.pop(context);
  }

  Future<void> _moveAiCategory() async {
    final client = widget.client;
    final thread = widget.thread;
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _AiCategoryPicker(
        category: client.getThreadMeta(thread.hostId, thread.id).aiCategory,
        categories: threadAiCategoryNames(client),
      ),
    );
    if (!mounted || name == null) return;
    client.setThreadAiCategory(thread, normalizeAiCategory(name), manual: true);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.client;
    final t = widget.thread;
    final isUnread = c.isThreadUnread(t);
    final hostColor = c.hostColor(t.hostId);
    final hostLabel = c.hostShortLabel(t.hostId);
    final proj = c.findProjectForHost(t.hostId, t.projectId);
    final mq = MediaQuery.of(context);
    final bottomInset = math.max(mq.viewInsets.bottom, mq.viewPadding.bottom);

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF141417),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFF3A3A3C),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              t.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(color: hostColor, shape: BoxShape.circle),
                ),
                const SizedBox(width: 6),
                Text(
                  '${proj?.name ?? "未分组"} · $hostLabel',
                  style: const TextStyle(color: Color(0xFF8E8E93), fontSize: 12.5),
                ),
              ],
            ),
            if (t.cwd.isNotEmpty) ...[
              const SizedBox(height: 5),
              GestureDetector(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: t.cwd));
                  HapticFeedback.selectionClick();
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('已复制工作区路径', style: TextStyle(color: Colors.white)),
                      duration: Duration(seconds: 1),
                      backgroundColor: Color(0xFF27272E),
                    ),
                  );
                },
                child: Row(
                  children: [
                    const Icon(Icons.folder_open_rounded,
                        size: 13, color: Color(0xFF71717A)),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        _prettyDisplayPath(t.cwd),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF71717A),
                          fontSize: 11.5,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                    const Icon(Icons.copy_rounded,
                        size: 12, color: Color(0xFF9CA3AF)),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _actionChip(
                  icon: _pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                  label: _pinned ? '已置顶' : '置顶',
                  active: _pinned,
                  onTap: () {
                    setState(() => _pinned = !_pinned);
                    _persistFlagsAndTags();
                  },
                ),
                _actionChip(
                  icon: isUnread
                      ? Icons.mark_chat_read_outlined
                      : Icons.mark_chat_unread_outlined,
                  label: isUnread ? '标为已读' : '标为未读',
                  active: isUnread,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    c.toggleThreadUnread(t);
                    setState(() {});
                  },
                ),
                _actionChip(
                  icon: _hidden
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  label: _hidden ? '取消隐藏' : '本地隐藏',
                  active: _hidden,
                  onTap: () {
                    setState(() => _hidden = !_hidden);
                    _persistFlagsAndTags();
                  },
                ),
                _actionChip(
                  icon: Icons.copy_rounded,
                  label: '复制标题',
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: t.title));
                    HapticFeedback.selectionClick();
                    if (!context.mounted) return;
                    Navigator.pop(context);
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(
                        const SnackBar(
                          content: Text('已复制标题', style: TextStyle(color: Colors.white)),
                          duration: Duration(seconds: 1),
                          backgroundColor: Color(0xFF27272E),
                        ),
                      );
                  },
                ),
              ],
            ),
            const SizedBox(height: 16),
            _field('自定义别名（独立显示，不影响 Codex）', _aliasCtrl, '留空则显示原标题'),
            const SizedBox(height: 10),
            _field('备注 / 备忘（可被搜索检索）', _noteCtrl, '记录进展、待办或关键词…',
                maxLines: 2),
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: const Icon(Icons.folder_outlined, size: 19),
              title: Text('AI 分类 · ${c.getThreadMeta(t.hostId, t.id).aiCategory ?? "待分类"}'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: _moveAiCategory,
            ),
            const SizedBox(height: 12),
            const Text(
              '标签索引',
              style: TextStyle(color: Color(0xFF8E8E93), fontSize: 12),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                ...kTopicTags.map((tag) {
                  final selected = _tags.contains(tag);
                  return GestureDetector(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        if (selected) {
                          _tags.remove(tag);
                        } else {
                          _tags.add(tag);
                        }
                      });
                      _persistFlagsAndTags();
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: selected
                            ? const Color(0xFF312E81)
                            : const Color(0xFF1F1F24),
                        borderRadius: BorderRadius.circular(99),
                        border: Border.all(
                          color: selected
                              ? const Color(0xFFA5B4FC)
                              : const Color(0xFF2E2E34),
                          width: 0.8,
                        ),
                      ),
                      child: Text(
                        formatTagLabel(tag),
                        style: TextStyle(
                          color: selected
                              ? const Color(0xFFE0E7FF)
                              : const Color(0xFFA1A1AA),
                          fontSize: 12,
                        ),
                      ),
                    ),
                  );
                }),
                ..._tags
                    .where((tag) => !kPresetTags.contains(tag))
                    .map((tag) => GestureDetector(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() => _tags.remove(tag));
                            _persistFlagsAndTags();
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: const Color(0xFF312E81),
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: Text(
                              '${formatTagLabel(tag)} ×',
                              style: const TextStyle(
                                color: Color(0xFFE0E7FF),
                                fontSize: 12,
                              ),
                            ),
                          ),
                        )),
              ],
            ),
            Builder(builder: (_) {
              final savedExtras = widget.client.allUserTags
                  .where((t) => !kPresetTags.contains(t) && !_tags.contains(t))
                  .toList()
                ..sort();
              if (savedExtras.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '已保存自定义标签（点击选用，长按删除）',
                      style: TextStyle(color: Color(0xFF71717A), fontSize: 11),
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: savedExtras
                          .map(
                            (tag) => GestureDetector(
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() {
                                  if (!_tags.contains(tag)) _tags.add(tag);
                                });
                                _persistFlagsAndTags();
                              },
                              onLongPress: () async {
                                HapticFeedback.mediumImpact();
                                final confirmed = await showDialog<bool>(
                                  context: context,
                                  builder: (dctx) => AlertDialog(
                                    backgroundColor: const Color(0xFF1C1C1F),
                                    title: const Text('删除自定义标签', style: TextStyle(color: Colors.white, fontSize: 16)),
                                    content: Text('确认永久删除标签「${formatTagLabel(tag)}」？', style: const TextStyle(color: Color(0xFFD4D4D8))),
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
                                if (confirmed != true) return;
                                await widget.client.removeCustomTag(tag);
                                if (mounted) setState(() {});
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 4.5),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF1F1F24),
                                  borderRadius: BorderRadius.circular(99),
                                  border: Border.all(
                                    color: const Color(0xFF3F3F46),
                                    width: 0.7,
                                  ),
                                ),
                                child: Text(
                                  formatTagLabel(tag),
                                  style: const TextStyle(
                                    color: Color(0xFFD4D4D8),
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ],
                ),
              );
            }),
            const SizedBox(height: 10),
            const Text(
              '结果与评价',
              style: TextStyle(color: Color(0xFF8E8E93), fontSize: 12),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: kReviewTags.map((tag) {
                final selected = _tags.contains(tag);
                final accent = reviewTagColor(tag);
                final icon = reviewTagIcon(tag);
                return GestureDetector(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() {
                      if (selected) {
                        _tags.remove(tag);
                      } else {
                        _tags.add(tag);
                      }
                    });
                    _persistFlagsAndTags();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: selected
                          ? accent.withValues(alpha: 0.18)
                          : const Color(0xFF1F1F24),
                      borderRadius: BorderRadius.circular(99),
                      border: Border.all(
                        color: selected
                            ? accent.withValues(alpha: 0.85)
                            : const Color(0xFF2E2E34),
                        width: 0.85,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (icon != null) ...[
                          Icon(
                            icon,
                            size: 13,
                            color: selected ? accent : accent.withValues(alpha: 0.78),
                          ),
                          const SizedBox(width: 4),
                        ],
                        Text(
                          tag,
                          style: TextStyle(
                            color: selected ? accent : const Color(0xFFD4D4D8),
                            fontSize: 12,
                            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 28,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: const [
                  '⭐',
                  '🔥',
                  '🐛',
                  '🚀',
                  '📌',
                  '💡',
                  '✅',
                  '⚠️',
                  '❤️',
                  '🎯',
                  '🧠',
                  '📝',
                ].map((emoji) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: GestureDetector(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        final cur = _tagCtrl.text;
                        final sel = _tagCtrl.selection;
                        final start =
                            (sel.isValid && sel.start >= 0) ? sel.start : cur.length;
                        final end =
                            (sel.isValid && sel.end >= 0) ? sel.end : cur.length;
                        final next = cur.replaceRange(start, end, emoji);
                        _tagCtrl.value = TextEditingValue(
                          text: next,
                          selection: TextSelection.collapsed(
                              offset: start + emoji.length),
                        );
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: const Color(0xFF1F1F24),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(emoji, style: const TextStyle(fontSize: 13.5)),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _tagCtrl,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: InputDecoration(
                      hintText: '添加自定义标签（支持表情符号）…',
                      hintStyle:
                          const TextStyle(color: Color(0xFF71717A), fontSize: 13),
                      filled: true,
                      fillColor: const Color(0xFF1C1C20),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onSubmitted: _addTag,
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => _addTag(_tagCtrl.text),
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFFA5B4FC),
                    backgroundColor: const Color(0xFF1F1F24),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                  child: const Text('添加'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Center(
              child: Text(
                '置顶、已读、隐藏与标签已即改即存',
                style: TextStyle(color: Color(0xFF71717A), fontSize: 11),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _save,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                child: const Text('保存别名与备注',
                    style: TextStyle(fontWeight: FontWeight.w600)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AiCategoryPicker extends StatefulWidget {
  const _AiCategoryPicker({required this.category, required this.categories});

  final String? category;
  final List<String> categories;

  @override
  State<_AiCategoryPicker> createState() => _AiCategoryPickerState();
}

class _AiCategoryPickerState extends State<_AiCategoryPicker> {
  late final _controller = TextEditingController(text: widget.category);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _move() {
    final normalized = normalizeAiCategory(_controller.text);
    if (normalized == null) return;
    final existing = widget.categories
        .where((name) => name.toLowerCase() == normalized.toLowerCase())
        .firstOrNull;
    Navigator.pop(context, existing ?? normalized);
  }

  @override
  Widget build(BuildContext context) {
    final query = _controller.text.trim().toLowerCase();
    final unchanged = query == widget.category?.toLowerCase();
    return AlertDialog(
      title: const Text('移动到分类'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _controller,
            decoration: const InputDecoration(labelText: '搜索或新建分类'),
            maxLength: aiCategoryNameLimit,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _move(),
          ),
          for (final name in widget.categories
              .where((name) => unchanged || name.toLowerCase().contains(query))
              .take(25))
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(name),
              selected: name == widget.category,
              onTap: () => Navigator.pop(context, name),
            ),
        ],
      ),
      actions: [
        if (widget.category != null)
          TextButton(
            onPressed: () => Navigator.pop(context, ''),
            child: const Text('移回待分类'),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: normalizeAiCategory(_controller.text) == null ? null : _move,
          child: const Text('移动'),
        ),
      ],
    );
  }
}

class ProjectActionSheet extends StatefulWidget {
  final CodexClient client;
  final HostProjectRef projectRef;

  const ProjectActionSheet({
    super.key,
    required this.client,
    required this.projectRef,
  });

  @override
  State<ProjectActionSheet> createState() => _ProjectActionSheetState();
}

class _ProjectActionSheetState extends State<ProjectActionSheet> {
  late final TextEditingController _aliasCtrl;
  late final TextEditingController _noteCtrl;
  late bool _pinned;

  @override
  void initState() {
    super.initState();
    final meta = widget.client
        .getProjectMeta(widget.projectRef.hostId, widget.projectRef.project.id);
    _aliasCtrl = TextEditingController(text: meta.alias ?? '');
    _noteCtrl = TextEditingController(text: meta.note ?? '');
    _pinned = meta.pinned ?? widget.projectRef.project.pinned;
  }

  @override
  void dispose() {
    _aliasCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  void _persistPinned() {
    final cur = widget.client
        .getProjectMeta(widget.projectRef.hostId, widget.projectRef.project.id);
    widget.client.updateProjectMeta(
      widget.projectRef.hostId,
      widget.projectRef.project.id,
      cur.copyWith(pinned: _pinned),
    );
  }

  void _save() {
    HapticFeedback.mediumImpact();
    final cur = widget.client
        .getProjectMeta(widget.projectRef.hostId, widget.projectRef.project.id);
    final alias = _aliasCtrl.text.trim();
    final note = _noteCtrl.text.trim();
    widget.client.updateProjectMeta(
      widget.projectRef.hostId,
      widget.projectRef.project.id,
      cur.copyWith(
        alias: alias.isEmpty ? null : alias,
        clearAlias: alias.isEmpty,
        note: note.isEmpty ? null : note,
        clearNote: note.isEmpty,
      ),
    );
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.client;
    final ref = widget.projectRef;
    final hostColor = c.hostColor(ref.hostId);
    final hostLabel = c.hostShortLabel(ref.hostId);
    final mq = MediaQuery.of(context);
    final bottomInset = math.max(mq.viewInsets.bottom, mq.viewPadding.bottom);

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF141417),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFF3A3A3C),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                const Icon(Icons.folder_outlined,
                    color: Colors.white, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    ref.project.name,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: hostColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    hostLabel,
                    style: TextStyle(
                      color: hostColor,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              _prettyDisplayPath(ref.project.path),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFF71717A), fontSize: 12),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _actionChip(
                  icon:
                      _pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                  label: _pinned ? '已置顶项目' : '置顶项目',
                  active: _pinned,
                  onTap: () {
                    setState(() => _pinned = !_pinned);
                    _persistPinned();
                  },
                ),
                _actionChip(
                  icon: Icons.done_all_rounded,
                  label: '该项目全部已读',
                  onTap: () {
                    HapticFeedback.lightImpact();
                    c.markAllRead(hostId: ref.hostId, projectId: ref.project.id);
                    Navigator.pop(context);
                  },
                ),
              ],
            ),
            const SizedBox(height: 16),
            _field('项目自定义别名', _aliasCtrl, '如：Capable（126 主库）'),
            const SizedBox(height: 10),
            _field('项目备注', _noteCtrl, '记录项目用途、部署地址等…', maxLines: 2),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _save,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                child: const Text('保存项目设置',
                    style: TextStyle(fontWeight: FontWeight.w600)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _actionChip({
  required IconData icon,
  required String label,
  bool active = false,
  required VoidCallback onTap,
}) {
  return GestureDetector(
    onTap: () {
      HapticFeedback.selectionClick();
      onTap();
    },
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: active ? const Color(0xFF2B2B34) : const Color(0xFF1E1E22),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: active ? const Color(0xFFA5B4FC) : const Color(0xFF2E2E34),
          width: 0.8,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon,
              size: 15,
              color: active ? const Color(0xFFA5B4FC) : const Color(0xFFD4D4D8)),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: active ? Colors.white : const Color(0xFFD4D4D8),
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    ),
  );
}

Widget _field(String label, TextEditingController ctrl, String hint,
    {int maxLines = 1}) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label,
          style: const TextStyle(color: Color(0xFF8E8E93), fontSize: 12)),
      const SizedBox(height: 5),
      TextField(
        controller: ctrl,
        maxLines: maxLines,
        style: const TextStyle(color: Colors.white, fontSize: 13.5),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: const TextStyle(color: Color(0xFF8E8E93), fontSize: 13),
          filled: true,
          fillColor: const Color(0xFF1C1C20),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    ],
  );
}
