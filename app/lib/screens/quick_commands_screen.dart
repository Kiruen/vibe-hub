import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/quick_commands.dart';

Future<QuickCommand?> showQuickCommandEditor(
  BuildContext context, {
  QuickCommand? existing,
  String? initialContent,
  String? initialTitle,
}) {
  return showDialog<QuickCommand>(
    context: context,
    builder: (_) => _QuickCommandEditorDialog(
      existing: existing,
      initialContent: initialContent,
      initialTitle: initialTitle,
    ),
  );
}

Future<QuickCommand?> showQuickCommandPicker(
  BuildContext context, {
  String title = '键入快捷指令',
}) {
  return showModalBottomSheet<QuickCommand>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF141417),
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (_) => _QuickCommandPickerSheet(title: title),
  );
}

class _QuickCommandEditorDialog extends StatefulWidget {
  const _QuickCommandEditorDialog({
    this.existing,
    this.initialContent,
    this.initialTitle,
  });

  final QuickCommand? existing;
  final String? initialContent;
  final String? initialTitle;

  @override
  State<_QuickCommandEditorDialog> createState() =>
      _QuickCommandEditorDialogState();
}

class _QuickCommandEditorDialogState extends State<_QuickCommandEditorDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _contentCtrl;
  late final TextEditingController _categoryCtrl;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final content = widget.existing?.content ?? widget.initialContent ?? '';
    _titleCtrl = TextEditingController(
      text: widget.existing?.title ?? widget.initialTitle ?? '',
    );
    _contentCtrl = TextEditingController(text: content);
    _categoryCtrl = TextEditingController(
      text: widget.existing?.category ?? '通用',
    );
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _contentCtrl.dispose();
    _categoryCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final content = _contentCtrl.text.trim();
    if (content.isEmpty || _saving) return;
    setState(() => _saving = true);
    final store = QuickCommandsStore.shared;
    final category = _categoryCtrl.text.trim().isEmpty
        ? '通用'
        : _categoryCtrl.text.trim();
    final title = _titleCtrl.text.trim();
    if (widget.existing != null) {
      await store.update(
        widget.existing!.id,
        title: title,
        content: content,
        category: category,
      );
      if (mounted) {
        Navigator.pop(
          context,
          widget.existing!.copyWith(
            title: title.isEmpty ? QuickCommandsStore.deriveTitle(content) : title,
            content: content,
            category: category,
          ),
        );
      }
    } else {
      final created = await store.add(
        title: title,
        content: content,
        category: category,
      );
      if (mounted) Navigator.pop(context, created);
    }
  }

  @override
  Widget build(BuildContext context) {
    final suggestions = QuickCommandsStore.shared.categories;
    return AlertDialog(
      backgroundColor: const Color(0xFF1C1C1F),
      scrollable: true,
      title: Text(
        widget.existing != null ? '编辑快捷指令' : '保存为快捷指令',
        style: const TextStyle(color: Colors.white, fontSize: 17),
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _titleCtrl,
              style: const TextStyle(color: Colors.white, fontSize: 14),
              decoration: const InputDecoration(
                labelText: '名称（可选，留空自动截取正文）',
                labelStyle: TextStyle(color: Color(0xFF9CA3AF), fontSize: 12.5),
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _categoryCtrl,
              style: const TextStyle(color: Colors.white, fontSize: 14),
              decoration: const InputDecoration(
                labelText: '分类',
                labelStyle: TextStyle(color: Color(0xFF9CA3AF), fontSize: 12.5),
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: {
                ...suggestions,
                '工作流',
                '开发',
                '总结',
                '通用',
              }
                  .map(
                    (cat) => GestureDetector(
                      onTap: () => setState(() => _categoryCtrl.text = cat),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(
                          color: _categoryCtrl.text.trim() == cat
                              ? const Color(0xFF312E81)
                              : const Color(0xFF27272A),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          cat,
                          style: const TextStyle(
                              color: Color(0xFFE4E4E7), fontSize: 11),
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _contentCtrl,
              minLines: 4,
              maxLines: 9,
              autofocus: widget.initialContent == null ||
                  widget.initialContent!.trim().isEmpty,
              style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.45),
              decoration: const InputDecoration(
                labelText: '指令内容',
                alignLabelWithHint: true,
                labelStyle: TextStyle(color: Color(0xFF9CA3AF), fontSize: 12.5),
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed:
              _saving || _contentCtrl.text.trim().isEmpty ? null : _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _QuickCommandPickerSheet extends StatefulWidget {
  const _QuickCommandPickerSheet({required this.title});
  final String title;

  @override
  State<_QuickCommandPickerSheet> createState() =>
      _QuickCommandPickerSheetState();
}

class _QuickCommandPickerSheetState extends State<_QuickCommandPickerSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _category = '全部';

  @override
  void initState() {
    super.initState();
    QuickCommandsStore.shared.ensureLoaded();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = QuickCommandsStore.shared;
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        final q = _searchCtrl.text.trim().toLowerCase();
        final cats = ['全部', ...store.categories];
        final list = store.items.where((e) {
          if (_category != '全部' && e.category != _category) return false;
          if (q.isEmpty) return true;
          return e.title.toLowerCase().contains(q) ||
              e.content.toLowerCase().contains(q) ||
              e.category.toLowerCase().contains(q);
        }).toList()
          ..sort((a, b) {
            if (a.useCount != b.useCount) return b.useCount.compareTo(a.useCount);
            return b.updatedAt.compareTo(a.updatedAt);
          });

        return SafeArea(
          top: false,
          child: FractionallySizedBox(
            heightFactor: 0.72,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
                  child: Row(
                    children: [
                      const Icon(Icons.bolt_rounded,
                          color: Color(0xFFFBBF24), size: 20),
                      const SizedBox(width: 8),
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
                      TextButton.icon(
                        onPressed: () async {
                          await showQuickCommandEditor(context);
                        },
                        icon: const Icon(Icons.add, size: 17),
                        label: const Text('新增'),
                      ),
                      IconButton(
                        tooltip: '管理快捷指令',
                        icon: const Icon(Icons.settings_outlined,
                            color: Color(0xFFA1A1AA), size: 19),
                        onPressed: () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const QuickCommandsScreen(),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Container(
                    height: 38,
                    decoration: BoxDecoration(
                      color: const Color(0xFF1F1F24),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        const Icon(Icons.search_rounded,
                            color: Color(0xFF71717A), size: 18),
                        const SizedBox(width: 6),
                        Expanded(
                          child: TextField(
                            controller: _searchCtrl,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 13.5),
                            decoration: const InputDecoration(
                              hintText: '搜索名称、内容或分类…',
                              hintStyle: TextStyle(
                                  color: Color(0xFF71717A), fontSize: 13),
                              border: InputBorder.none,
                              isDense: true,
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        if (_searchCtrl.text.isNotEmpty)
                          GestureDetector(
                            onTap: () {
                              _searchCtrl.clear();
                              setState(() {});
                            },
                            child: const Icon(Icons.close_rounded,
                                color: Color(0xFF71717A), size: 16),
                          ),
                      ],
                    ),
                  ),
                ),
                if (cats.length > 2)
                  SizedBox(
                    height: 32,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      children: cats.map((cat) {
                        final sel = _category == cat;
                        return Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(cat),
                            selected: sel,
                            onSelected: (_) => setState(() => _category = cat),
                            visualDensity: VisualDensity.compact,
                            labelStyle: TextStyle(
                              fontSize: 11.5,
                              color: sel
                                  ? Colors.white
                                  : const Color(0xFFA1A1AA),
                            ),
                            backgroundColor: const Color(0xFF1A1A1F),
                            selectedColor: const Color(0xFF312E81),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                const SizedBox(height: 6),
                const Divider(color: Color(0xFF232328), height: 1),
                Expanded(
                  child: list.isEmpty
                      ? const Center(
                          child: Text(
                            '暂无匹配的快捷指令',
                            style: TextStyle(color: Color(0xFF71717A)),
                          ),
                        )
                      : ListView.separated(
                          itemCount: list.length,
                          separatorBuilder: (_, __) => const Divider(
                              color: Color(0xFF1D1D22), height: 1),
                          itemBuilder: (_, idx) {
                            final cmd = list[idx];
                            return ListTile(
                              onTap: () {
                                HapticFeedback.selectionClick();
                                store.recordUse(cmd.id);
                                Navigator.pop(context, cmd);
                              },
                              leading: const Icon(Icons.bolt_rounded,
                                  color: Color(0xFFFBBF24), size: 19),
                              title: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      cmd.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF27272A),
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Text(
                                      cmd.category,
                                      style: const TextStyle(
                                        color: Color(0xFFA1A1AA),
                                        fontSize: 10,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              subtitle: Text(
                                cmd.content,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFF8E8E93),
                                  fontSize: 12,
                                  height: 1.35,
                                ),
                              ),
                              trailing: cmd.useCount > 0
                                  ? Text(
                                      '×${cmd.useCount}',
                                      style: const TextStyle(
                                        color: Color(0xFF71717A),
                                        fontSize: 11,
                                      ),
                                    )
                                  : null,
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class QuickCommandsScreen extends StatefulWidget {
  const QuickCommandsScreen({super.key});

  @override
  State<QuickCommandsScreen> createState() => _QuickCommandsScreenState();
}

class _QuickCommandsScreenState extends State<QuickCommandsScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _category = '全部';

  @override
  void initState() {
    super.initState();
    QuickCommandsStore.shared.ensureLoaded();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 1)),
      );
  }

  Future<void> _importFromClipboard() async {
    final data = await Clipboard.getData('text/plain');
    final raw = data?.text?.trim() ?? '';
    if (raw.isEmpty) {
      _toast('剪贴板为空');
      return;
    }
    try {
      final count = await QuickCommandsStore.shared.importJson(raw);
      _toast(count > 0 ? '已导入 $count 条快捷指令' : '没有新增条目（可能全部重复）');
    } catch (e) {
      _toast('导入失败：格式无效');
    }
  }

  Future<void> _delete(QuickCommand cmd) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1F),
        title: const Text('删除快捷指令？', style: TextStyle(color: Colors.white)),
        content: Text(
          cmd.title,
          style: const TextStyle(color: Color(0xFFA1A1AA)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (ok == true) {
      await QuickCommandsStore.shared.remove(cmd.id);
      _toast('已删除');
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = QuickCommandsStore.shared;
    return Scaffold(
      backgroundColor: const Color(0xFF0A0A0A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0A0A0A),
        surfaceTintColor: Colors.transparent,
        title: const Text(
          '快捷指令管理',
          style: TextStyle(color: Colors.white, fontSize: 17),
        ),
        actions: [
          PopupMenuButton<String>(
            tooltip: '导入 / 导出',
            icon: const Icon(Icons.more_horiz_rounded, color: Colors.white),
            onSelected: (v) async {
              if (v == 'export') {
                await Clipboard.setData(ClipboardData(text: store.exportJson()));
                _toast('已导出 JSON 到剪贴板');
              } else if (v == 'import') {
                await _importFromClipboard();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'export', child: Text('导出 JSON 到剪贴板')),
              PopupMenuItem(value: 'import', child: Text('从剪贴板导入 JSON')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: const Color(0xFF6366F1),
        foregroundColor: Colors.white,
        onPressed: () async {
          final created = await showQuickCommandEditor(context);
          if (created != null) _toast('已添加「${created.title}」');
        },
        icon: const Icon(Icons.add_rounded),
        label: const Text('新建指令'),
      ),
      body: AnimatedBuilder(
        animation: store,
        builder: (context, _) {
          final q = _searchCtrl.text.trim().toLowerCase();
          final cats = ['全部', ...store.categories];
          final filtered = store.items.where((e) {
            if (_category != '全部' && e.category != _category) return false;
            if (q.isEmpty) return true;
            return e.title.toLowerCase().contains(q) ||
                e.content.toLowerCase().contains(q) ||
                e.category.toLowerCase().contains(q);
          }).toList();
          final canReorder = _category == '全部' && q.isEmpty;

          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                child: Container(
                  height: 40,
                  decoration: BoxDecoration(
                    color: const Color(0xFF18181C),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: const Color(0xFF27272A), width: 0.8),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      const Icon(Icons.search_rounded,
                          color: Color(0xFF71717A), size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 14),
                          decoration: const InputDecoration(
                            hintText: '搜索快捷指令…',
                            hintStyle: TextStyle(
                                color: Color(0xFF71717A), fontSize: 13.5),
                            border: InputBorder.none,
                            isDense: true,
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      if (_searchCtrl.text.isNotEmpty)
                        GestureDetector(
                          onTap: () {
                            _searchCtrl.clear();
                            setState(() {});
                          },
                          child: const Icon(Icons.close_rounded,
                              color: Color(0xFF71717A), size: 16),
                        ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                height: 36,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: cats.map((cat) {
                    final sel = _category == cat;
                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(cat),
                        selected: sel,
                        onSelected: (_) => setState(() => _category = cat),
                        visualDensity: VisualDensity.compact,
                        backgroundColor: const Color(0xFF18181C),
                        selectedColor: const Color(0xFF312E81),
                        labelStyle: TextStyle(
                          fontSize: 12,
                          color: sel ? Colors.white : const Color(0xFFA1A1AA),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Text(
                      '共 ${filtered.length} 条${canReorder ? " · 长按拖动排序" : ""}',
                      style: const TextStyle(
                        color: Color(0xFF71717A),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              const Divider(color: Color(0xFF202025), height: 1),
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.bolt_outlined,
                                color: Color(0xFF52525B), size: 42),
                            const SizedBox(height: 10),
                            const Text(
                              '还没有快捷指令',
                              style: TextStyle(
                                  color: Color(0xFFA1A1AA), fontSize: 14),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              '可在划选文字菜单或笔记本菜单中一键保存',
                              style: TextStyle(
                                  color: Color(0xFF71717A), fontSize: 12),
                            ),
                          ],
                        ),
                      )
                    : canReorder
                        ? ReorderableListView.builder(
                            padding: const EdgeInsets.only(bottom: 88),
                            itemCount: filtered.length,
                            onReorder: store.reorder,
                            itemBuilder: (_, idx) =>
                                _buildTile(filtered[idx], showDrag: true),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.only(bottom: 88),
                            itemCount: filtered.length,
                            itemBuilder: (_, idx) =>
                                _buildTile(filtered[idx], showDrag: false),
                          ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTile(QuickCommand cmd, {required bool showDrag}) {
    return Container(
      key: ValueKey(cmd.id),
      margin: const EdgeInsets.fromLTRB(14, 6, 14, 0),
      decoration: BoxDecoration(
        color: const Color(0xFF151519),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF25252B), width: 0.7),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
        onTap: () => showQuickCommandEditor(context, existing: cmd),
        title: Row(
          children: [
            const Icon(Icons.bolt_rounded, color: Color(0xFFFBBF24), size: 17),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                cmd.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: const Color(0xFF232234),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                cmd.category,
                style: const TextStyle(
                  color: Color(0xFFA5B4FC),
                  fontSize: 10,
                ),
              ),
            ),
            if (cmd.useCount > 0) ...[
              const SizedBox(width: 6),
              Text(
                '×${cmd.useCount}',
                style: const TextStyle(color: Color(0xFF71717A), fontSize: 11),
              ),
            ],
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            cmd.content,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Color(0xFFA1A1AA),
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert_rounded,
                  color: Color(0xFF71717A), size: 19),
              onSelected: (v) async {
                switch (v) {
                  case 'edit':
                    await showQuickCommandEditor(context, existing: cmd);
                  case 'copy':
                    await Clipboard.setData(ClipboardData(text: cmd.content));
                    _toast('已复制内容');
                  case 'dup':
                    await QuickCommandsStore.shared.add(
                      title: '${cmd.title} (副本)',
                      content: cmd.content,
                      category: cmd.category,
                    );
                    _toast('已复制副本');
                  case 'delete':
                    await _delete(cmd);
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'edit', child: Text('编辑')),
                PopupMenuItem(value: 'copy', child: Text('复制内容')),
                PopupMenuItem(value: 'dup', child: Text('创建副本')),
                PopupMenuItem(
                  value: 'delete',
                  child: Text('删除', style: TextStyle(color: Colors.redAccent)),
                ),
              ],
            ),
            if (showDrag)
              const Padding(
                padding: EdgeInsets.only(right: 4),
                child: Icon(Icons.drag_handle_rounded,
                    color: Color(0xFF52525B), size: 20),
              ),
          ],
        ),
      ),
    );
  }
}
