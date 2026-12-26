import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/codex_models.dart';
import '../services/codex_client.dart';
import '../services/thread_notes.dart';

void _message(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 1)),
    );
}

Future<void> addNote(BuildContext context, NoteScope scope, String text) async {
  try {
    final note = await ThreadNotesStore.shared.add(scope.key, text);
    if (!context.mounted || note == null) return;
    HapticFeedback.lightImpact();
    _message(context, scope.isGlobal ? '已加入全局笔记' : '已加入对话笔记');
  } catch (_) {
    if (context.mounted) _message(context, '保存失败，请重试');
  }
}

class NotebookMenu extends StatelessWidget {
  const NotebookMenu({
    super.key,
    required this.client,
    required this.scope,
    required this.readDraft,
    required this.onRestore,
    this.enabled = true,
    this.onChanged,
    this.canClip,
    this.onClip,
    this.readDesktopDraft,
  });

  final CodexClient client;
  final NoteScope scope;
  final String Function() readDraft;
  final Future<void> Function(String text, CodexThread? thread) onRestore;
  final bool enabled;
  final VoidCallback? onChanged;
  final bool Function()? canClip;
  final ValueChanged<String>? onClip;
  final Future<String?> Function()? readDesktopDraft;

  Future<void> _select(BuildContext context, String action) async {
    switch (action) {
      case 'list_notes':
        final selection = await showModalBottomSheet<(String, CodexThread?)>(
          context: context,
          useSafeArea: true,
          isScrollControlled: true,
          showDragHandle: true,
          backgroundColor: const Color(0xff1c1c1f),
          builder: (_) => _NotebookSheet(menu: this),
        );
        if (!context.mounted || selection == null) return;
        await onRestore(selection.$1, selection.$2);
      case 'new_note':
        if (await _edit(context, scope, initial: readDraft()) &&
            context.mounted) {
          onChanged?.call();
        }
      case 'draft_note':
        await addNote(context, scope, readDraft());
        if (context.mounted) onChanged?.call();
      case 'desktop_draft':
        final load = readDesktopDraft;
        if (load != null) {
          await showDialog<void>(
            context: context,
            builder: (_) => _DesktopDraftDialog(load: load),
          );
        }
      default:
        onClip?.call(action);
    }
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    enabled: enabled,
    tooltip: onClip == null ? '全部笔记本' : '笔记本与剪贴板',
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints(minWidth: 168),
    icon: const Icon(
      Icons.menu_book_rounded,
      size: 18,
      color: Color(0xffa1a1aa),
    ),
    onSelected: (action) => _select(context, action),
    itemBuilder: (_) {
      final clip = canClip?.call() ?? false;
      return [
        PopupMenuItem(
          value: 'list_notes',
          child: Text(scope.isGlobal ? '全部笔记本' : '对话笔记列表'),
        ),
        PopupMenuItem(
          value: 'new_note',
          child: Text(scope.isGlobal ? '加全局笔记' : '加笔记'),
        ),
        PopupMenuItem(
          value: 'draft_note',
          enabled: readDraft().trim().isNotEmpty,
          child: const Text('对话框内容加入到笔记'),
        ),
        if (onClip != null) ...[
          const PopupMenuDivider(),
          PopupMenuItem(
            value: 'target',
            enabled: clip,
            child: const Text('投送到其他对话'),
          ),
          PopupMenuItem(
            value: 'save',
            enabled: clip,
            child: const Text('存入剪贴板'),
          ),
          const PopupMenuItem(value: 'list', child: Text('剪贴板列表')),
        ],
        if (readDesktopDraft != null)
          const PopupMenuItem(
            value: 'desktop_draft',
            child: Text('查看电脑草稿'),
          ),
      ];
    },
  );
}

class _DesktopDraftDialog extends StatefulWidget {
  const _DesktopDraftDialog({required this.load});

  final Future<String?> Function() load;

  @override
  State<_DesktopDraftDialog> createState() => _DesktopDraftDialogState();
}

class _DesktopDraftDialogState extends State<_DesktopDraftDialog> {
  late final _request = Future<String?>.sync(widget.load);

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
        future: _request,
        builder: (context, snapshot) {
          final text = snapshot.data;
          return AlertDialog(
            scrollable: true,
            title: const Text('电脑草稿'),
            content: switch (snapshot.connectionState) {
              ConnectionState.done when snapshot.hasError =>
                const Text('读取失败，请确认主机在线且 Bridge 已更新。'),
              ConnectionState.done when text != null => SelectableText(text),
              ConnectionState.done => const Text('这条对话暂无电脑草稿。'),
              _ => const Text('正在读取…'),
            },
            actions: [
              if (text != null)
                TextButton(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: text));
                    if (context.mounted) _message(context, '已复制电脑草稿');
                  },
                  child: const Text('复制'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
            ],
          );
        },
      );
}

Future<bool> _edit(
  BuildContext context,
  NoteScope scope, {
  ThreadNote? note,
  String initial = '',
}) async {
  var text = note?.text ?? initial;
  var saving = false;
  String? error;
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => PopScope(
            canPop: !saving,
            child: AlertDialog(
              scrollable: true,
              backgroundColor: const Color(0xff1c1c1f),
              title: Text(
                note != null
                    ? '编辑笔记'
                    : scope.isGlobal
                    ? '加全局笔记'
                    : '加笔记',
              ),
              content: SizedBox(
                width: double.maxFinite,
                child: TextFormField(
                  initialValue: text,
                  autofocus: true,
                  minLines: 3,
                  maxLines: 8,
                  readOnly: saving,
                  decoration: InputDecoration(
                    hintText: scope.isGlobal ? '全局笔记' : '对话笔记',
                    errorText: error,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (value) => update(() {
                    text = value;
                    error = null;
                  }),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: saving || text.trim().isEmpty
                      ? null
                      : () async {
                          if (saving) return;
                          update(() => saving = true);
                          try {
                            final store = ThreadNotesStore.shared;
                            if (note == null) {
                              await store.add(scope.key, text);
                            } else {
                              await store.update(scope.key, note.id, text);
                            }
                            if (ctx.mounted) Navigator.pop(ctx, true);
                          } catch (_) {
                            if (ctx.mounted)
                              update(() {
                                saving = false;
                                error = '保存失败，请重试';
                              });
                          }
                        },
                  child: const Text('保存'),
                ),
              ],
            ),
          ),
        ),
      ) ??
      false;
}

class _NotebookSheet extends StatefulWidget {
  const _NotebookSheet({required this.menu});
  final NotebookMenu menu;

  @override
  State<_NotebookSheet> createState() => _NotebookSheetState();
}

class _NotebookSheetState extends State<_NotebookSheet> {
  NotebookMenu get menu => widget.menu;
  NoteScope get scope => menu.scope;
  final store = ThreadNotesStore.shared;
  Map<NoteScope, List<ThreadNote>>? buckets;
  final _threads = <String, CodexThread>{};
  final _machines = <String?, List<NoteScope>>{};
  bool failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool changed = false}) async {
    if (changed) menu.onChanged?.call();
    try {
      final rows = scope.isGlobal
          ? await store.listAll()
          : {scope.key: await store.list(scope.key)};
      if (!mounted) return;
      _threads.clear();
      _machines.clear();
      if (scope.isGlobal) {
        for (final thread in menu.client.allThreads) {
          final key = ThreadNotesStore.storageKey(thread.hostId, thread.id);
          if (rows.containsKey(key)) _threads[key] = thread;
        }
      }
      final groups = <NoteScope, List<ThreadNote>>{};
      final hosts = menu.client.hosts.keys;
      for (final entry in rows.entries) {
        final thread = _threads[entry.key];
        final group = !scope.isGlobal
            ? scope
            : thread == null
            ? NoteScope.fromKey(entry.key, hosts)
            : NoteScope.thread(thread.hostId, thread.id);
        groups[group] = entry.value;
        if (scope.isGlobal && !group.isGlobal) {
          (_machines[group.hostId] ??= []).add(group);
        }
      }
      for (final scopes in _machines.values) {
        scopes.sort(
          (a, b) =>
              groups[b]!.first.createdAt.compareTo(groups[a]!.first.createdAt),
        );
      }
      setState(() {
        failed = false;
        buckets = groups;
      });
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  Future<void> _editNote(NoteScope group, ThreadNote? note) async {
    final saved = await _edit(
      context,
      group,
      note: note,
      initial: note == null ? menu.readDraft() : '',
    );
    if (mounted && saved) await _load(changed: true);
  }

  Future<void> _actions(NoteScope group, ThreadNote note) async {
    final thread = _threads[group.key];
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xff1c1c1f),
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            if (scope == group || thread != null)
              ListTile(
                leading: const Icon(Icons.restore_rounded),
                title: Text(thread != null ? '恢复到该对话输入框' : '恢复到输入框'),
                onTap: () => Navigator.pop(ctx, 'restore'),
              ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('编辑'),
              onTap: () => Navigator.pop(ctx, 'edit'),
            ),
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('复制'),
              onTap: () => Navigator.pop(ctx, 'copy'),
            ),
            ListTile(
              leading: const Icon(
                Icons.delete_outline,
                color: Colors.redAccent,
              ),
              title: const Text('删除'),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'restore':
        Navigator.pop(context, (note.text, thread));
      case 'copy':
        await Clipboard.setData(ClipboardData(text: note.text));
        if (mounted) _message(context, '已复制笔记');
      case 'edit':
        await _editNote(group, note);
      case 'delete':
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('删除这条笔记？'),
            content: Text(
              note.text,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('删除'),
              ),
            ],
          ),
        );
        if (!mounted || confirmed != true) return;
        try {
          await store.remove(group.key, note.id);
          if (mounted) await _load(changed: true);
        } catch (_) {
          if (mounted) _message(context, '删除失败，请重试');
        }
    }
  }

  Widget _row(NoteScope group, ThreadNote note) => ListTile(
    key: ValueKey(note.id),
    title: Text(
      note.text,
      maxLines: 5,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 14, height: 1.45),
    ),
    onTap: () => _editNote(group, note),
    onLongPress: () => _actions(group, note),
    trailing: IconButton(
      tooltip: '笔记操作',
      icon: const Icon(Icons.more_horiz_rounded),
      onPressed: () => _actions(group, note),
    ),
  );

  Widget _machine(String? host) {
    final groups = _machines[host]!;
    final known = host != null && menu.client.hosts.containsKey(host);
    return ExpansionTile(
      key: PageStorageKey(('machine', host)),
      leading: const Icon(Icons.computer_outlined),
      title: Text(known ? menu.client.hostShortLabel(host) : host ?? '未知机器'),
      subtitle: Text('${groups.length} 个对话'),
      children: [
        for (final group in groups)
          ExpansionTile(
            key: PageStorageKey(group.key),
            tilePadding: const EdgeInsets.only(left: 30, right: 16),
            title: Text(
              _threads[group.key]?.title ?? group.threadId ?? group.key,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text('${buckets![group]!.length} 条笔记'),
            children: [for (final note in buckets![group]!) _row(group, note)],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = buckets?[scope] ?? const <ThreadNote>[];
    final hosts = _machines.keys.toList()
      ..sort((a, b) => (a ?? '').compareTo(b ?? ''));
    return FractionallySizedBox(
      heightFactor: .8,
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            ListTile(
              title: Text(scope.isGlobal ? '全部笔记本' : '对话笔记 (${items.length})'),
              trailing: TextButton.icon(
                onPressed: () => _editNote(scope, null),
                icon: const Icon(Icons.add),
                label: Text(scope.isGlobal ? '加全局笔记' : '加笔记'),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: failed
                  ? Center(
                      child: TextButton(
                        onPressed: _load,
                        child: const Text('重新加载'),
                      ),
                    )
                  : buckets == null
                  ? const Center(child: CircularProgressIndicator())
                  : ListView(
                      children: [
                        if (scope.isGlobal)
                          ListTile(
                            leading: const Icon(Icons.public),
                            title: Text('全局笔记本 (${items.length})'),
                          ),
                        if (items.isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(16),
                            child: Text(
                              '还没有笔记',
                              style: TextStyle(color: Colors.white54),
                            ),
                          ),
                        for (final note in items) _row(scope, note),
                        if (hosts.isNotEmpty) const Divider(),
                        for (final host in hosts) _machine(host),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
