import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/codex_models.dart';
import '../screens/chat_history_screen.dart';
import '../screens/quick_commands_screen.dart';
import '../services/chat_history_store.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';
import '../services/thread_notes.dart';
import 'attachment_widgets.dart';
import 'rich_markdown.dart';

final _noteAttachmentMarker = RegExp(r'\[\[附件:(\d+)\]\]');

void _message(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 1)),
    );
}

Future<void> addNote(BuildContext context, NoteScope scope, String text) async {
  if (text.trim().isEmpty) {
    _message(context, '内容为空，未保存');
    return;
  }
  try {
    final note = await ThreadNotesStore.shared.add(scope.key, text);
    if (!context.mounted || note == null) return;
    HapticFeedback.lightImpact();
    _message(context, scope.isGlobal ? '已加入全局笔记本' : '已加入笔记本');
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
    this.onJump,
    this.projectScope,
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
  final ValueChanged<CodexThread>? onJump;
  final NoteScope? projectScope;

  Future<void> _select(BuildContext context, String action) async {
    switch (action) {
      case 'list_notes':
        final selection = await showModalBottomSheet<(String, CodexThread?, bool)>(
          context: context,
          useSafeArea: true,
          isScrollControlled: true,
          showDragHandle: true,
          backgroundColor: const Color(0xff1c1c1f),
          builder: (_) => _NotebookSheet(menu: this),
        );
        if (!context.mounted || selection == null) return;
        if (selection.$3) {
          final thread = selection.$2;
          if (thread != null) onJump?.call(thread);
        } else {
          await onRestore(selection.$1, selection.$2);
        }
      case 'chat_history':
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ChatHistoryScreen(client: client, onJump: onJump),
          ),
        );
      case 'current_chat_history':
        final hid = scope.hostId;
        final tid = scope.threadId;
        if (hid != null && tid != null) {
          final list = await ChatHistoryStore.shared.listThreads(hostId: hid);
          final found = list.where((t) => t.threadId == tid).firstOrNull;
          final live = client.allThreads
              .where((t) => t.hostId == hid && t.id == tid)
              .firstOrNull;
          final summary = found ??
              HistoryThreadSummary(
                hostId: hid,
                hostLabel: client.hostShortLabel(hid),
                threadId: tid,
                title: live?.title ?? tid,
                projectId: live?.projectId,
                cwd: live?.cwd,
                provider: live?.provider,
              );
          if (!context.mounted) return;
          await Navigator.of(context).push(
            MaterialPageRoute<bool>(
              builder: (_) => ChatHistoryDetailScreen(summary: summary),
            ),
          );
        }
      case 'new_note':
        if (await _edit(context, scope) && context.mounted) {
          onChanged?.call();
        }
      case 'machine_note':
        final host = scope.hostId;
        if (host != null && await _edit(context, NoteScope.machine(host)) && context.mounted) onChanged?.call();
      case 'project_note':
        final project = projectScope;
        if (project != null && await _edit(context, project) && context.mounted) onChanged?.call();
      case 'draft_note':
        await addNote(context, scope, readDraft());
        if (context.mounted) onChanged?.call();
      case 'save_quick_cmd':
        final draftText = readDraft().trim();
        final saved = await showQuickCommandEditor(
          context,
          initialContent: draftText,
        );
        if (context.mounted && saved != null) {
          HapticFeedback.lightImpact();
          _message(context, '已保存为快捷指令');
        }
      case 'insert_quick_cmd':
        final cmd = await showQuickCommandPicker(context);
        if (context.mounted && cmd != null) {
          await onRestore(cmd.content, null);
        }
      case 'manage_quick_cmds':
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const QuickCommandsScreen(),
          ),
        );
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
    iconSize: 16.5,
    style: const ButtonStyle(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      minimumSize: WidgetStatePropertyAll(Size.zero),
      padding: WidgetStatePropertyAll(EdgeInsets.zero),
    ),
    constraints: const BoxConstraints(minWidth: 168),
    icon: const Icon(
      Icons.menu_book_rounded,
      size: 16.5,
      color: Color(0xffa1a1aa),
    ),
    onSelected: (action) => _select(context, action),
    itemBuilder: (_) {
      final clip = canClip?.call() ?? false;
      const itemHeight = 34.0;
      const itemPadding = EdgeInsets.symmetric(horizontal: 14);
      const itemStyle = TextStyle(fontSize: 13.5);
      PopupMenuItem<String> item(
        String value,
        String label, {
        bool enabled = true,
      }) =>
          PopupMenuItem(
            value: value,
            enabled: enabled,
            height: itemHeight,
            padding: itemPadding,
            child: Text(label, style: itemStyle),
          );
      return [
        item('list_notes', scope.isGlobal ? '全部笔记本' : '对话笔记列表'),
        if (scope.threadId != null && scope.hostId != null)
          item('current_chat_history', '当前对话历史记录'),
        item('chat_history', '历史对话记录管理'),
        item('new_note', scope.isGlobal ? '加全局笔记' : '加笔记'),
        if (projectScope != null) item('project_note', '加项目笔记'),
        if (scope.hostId != null) item('machine_note', '加机器笔记'),
        item(
          'draft_note',
          '对话框内容加入到笔记',
          enabled: readDraft().trim().isNotEmpty,
        ),
        const PopupMenuDivider(height: 6),
        item('insert_quick_cmd', '键入快捷指令'),
        item(
          'save_quick_cmd',
          '保存为快捷指令',
          enabled: readDraft().trim().isNotEmpty,
        ),
        item('manage_quick_cmds', '快捷指令管理'),
        if (onClip != null) ...[
          const PopupMenuDivider(height: 6),
          item('target', '投送到其他对话', enabled: clip),
          item('save', '存入剪贴板', enabled: clip),
          item('list', '剪贴板列表'),
        ],
        if (readDesktopDraft != null) item('desktop_draft', '查看电脑草稿'),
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
          final raw = snapshot.data;
          final text = raw != null && raw.trim().isNotEmpty ? raw : null;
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

Future<bool> _edit(BuildContext context, NoteScope scope, {ThreadNote? note}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _NoteEditor(scope: scope, note: note),
    ) ?? false;

class _NoteEditor extends StatefulWidget {
  const _NoteEditor({required this.scope, this.note});

  final NoteScope scope;
  final ThreadNote? note;

  @override
  State<_NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<_NoteEditor> {
  final store = ThreadNotesStore.shared;
  late final _text = TextEditingController(text: widget.note?.text ?? '');
  final _files = <PendingAttachment>[];
  bool _loading = false;
  bool _saving = false;
  bool _preview = false;
  bool _mediaChanged = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final note = widget.note;
    if (note != null && note.attachmentCount > 0) {
      _loading = true;
      _restore(note);
    }
  }

  Future<void> _restore(ThreadNote note) async {
    try {
      final files = await store.attachments(note);
      if (!mounted) return;
      setState(() {
        _files.addAll(files);
        if (files.length != note.attachmentCount) _error = '部分附件无法读取';
      });
    } catch (_) {
      if (mounted) setState(() => _error = '附件无法读取');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _insert(String left, [String? right, String placeholder = '文字']) {
    final current = _text.text;
    final selection = _text.selection;
    final from = selection.isValid ? selection.start : current.length;
    final to = selection.isValid ? selection.end : current.length;
    final selected = from == to ? placeholder : current.substring(from, to);
    final value = right == null ? left : '$left$selected$right';
    setState(() => _text.value = TextEditingValue(
      text: current.replaceRange(from, to, value),
      selection: right == null
          ? TextSelection.collapsed(offset: from + value.length)
          : TextSelection(baseOffset: from + left.length, extentOffset: from + left.length + selected.length),
    ));
  }

  Future<void> _pickFiles(bool images) async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: images ? FileType.image : FileType.any,
        withData: true,
        allowMultiple: true,
      );
      if (!mounted || picked == null) return;
      final files = picked.files.where((file) =>
        file.bytes?.isNotEmpty == true && file.size <= 15 * 1024 * 1024).toList();
      if (files.length != picked.count || _files.length + files.length > 10) {
        setState(() => _error = '每条笔记最多 10 个附件，单个附件不超过 15 MB');
        return;
      }
      _mediaChanged = true;
      for (final file in files) {
        _files.add(PendingAttachment(kind: images ? 'image' : 'file', name: file.name,
          mime: images ? 'image/${file.extension ?? 'jpeg'}' : 'application/octet-stream',
          bytes: file.bytes!));
        _insert('\n[[附件:${_files.length}]]\n');
      }
    } catch (_) {
      if (mounted) setState(() => _error = '无法打开附件选择器');
    }
  }

  void _remove(int index) {
    _mediaChanged = true;
    setState(() {
      _files.removeAt(index);
      final updated = _text.text.replaceAllMapped(_noteAttachmentMarker, (m) {
        final n = int.parse(m[1]!);
        if (n == index + 1) return '';
        return n > index + 1 ? '[[附件:${n - 1}]]' : m[0]!;
      });
      final clamped = _text.selection.baseOffset.clamp(0, updated.length);
      _text.value = TextEditingValue(
        text: updated,
        selection: TextSelection.collapsed(offset: clamped),
      );
    });
  }

  void _open(PendingAttachment file) async {
    final bytes = file.bytes is Uint8List ? file.bytes as Uint8List : Uint8List.fromList(file.bytes);
    if (file.isImage) {
      openImageLightbox(context, bytes: bytes, title: file.name);
      return;
    }
    try {
      final path = await FilePicker.platform.saveFile(fileName: file.name, bytes: bytes);
      if (mounted && path != null) _message(context, '已保存附件');
    } catch (_) {
      if (mounted) _message(context, '无法保存附件');
    }
  }

  Widget _chip(int index, {bool edit = false}) {
    final file = _files[index];
    return InputChip(
      avatar: Icon(file.isImage ? Icons.image_outlined : Icons.attach_file, size: 16),
      label: Text(file.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      onPressed: () => _open(file),
      onDeleted: edit ? () => _remove(index) : null,
    );
  }

  List<Widget> _formatted() {
    final children = <Widget>[];
    final seen = <int>{};
    var offset = 0;
    for (final match in _noteAttachmentMarker.allMatches(_text.text)) {
      final index = int.parse(match[1]!) - 1;
      if (index < 0 || index >= _files.length) continue;
      if (match.start > offset) {
        children.add(RichMarkdownView(data: _text.text.substring(offset, match.start)));
      }
      final file = _files[index];
      if (file.isImage) {
        children.add(GestureDetector(
          onTap: () => _open(file),
          child: EinkPhotoGuard(
            child: Image.memory(
              file.bytes is Uint8List ? file.bytes as Uint8List : Uint8List.fromList(file.bytes),
              height: 130,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined, size: 28, color: Colors.white38),
            ),
          ),
        ));
      } else {
        children.add(_chip(index));
      }
      seen.add(index);
      offset = match.end;
    }
    if (offset < _text.text.length) children.add(RichMarkdownView(data: _text.text.substring(offset)));
    for (var i = 0; i < _files.length; i++) {
      if (!seen.contains(i)) children.add(_chip(i));
    }
    return children;
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() { _saving = true; _error = null; });
    try {
      final note = widget.note;
      if (note == null) {
        await store.add(widget.scope.key, _text.text, attachments: _files);
      } else {
        await store.update(widget.scope.key, note.id, _text.text, attachments: _mediaChanged ? _files : null);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) setState(() { _saving = false; _error = '保存失败，请重试'; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = widget.scope;
    return AlertDialog(
      scrollable: true,
      title: Text(widget.note != null ? '编辑笔记' : scope.isGlobal ? '加全局笔记'
        : scope.threadId != null ? '加笔记' : scope.projectId != null ? '加项目笔记' : '加机器笔记'),
      content: SizedBox(width: 440, child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(children: [
            IconButton(tooltip: '粗体', icon: const Icon(Icons.format_bold), onPressed: _saving || _preview ? null : () => _insert('**', '**')),
            IconButton(tooltip: '斜体', icon: const Icon(Icons.format_italic), onPressed: _saving || _preview ? null : () => _insert('*', '*')),
            PopupMenuButton<String>(
              tooltip: '插入表情',
              enabled: !_saving && !_preview,
              icon: const Icon(Icons.emoji_emotions_outlined),
              onSelected: _insert,
              itemBuilder: (_) => [for (final emoji in const ['🙂', '👍', '✅', '⭐', '📌', '💡', '❤️']) PopupMenuItem(value: emoji, child: Text(emoji))],
            ),
            IconButton(tooltip: '插入图片', icon: const Icon(Icons.image_outlined), onPressed: _saving || _loading || _preview ? null : () => _pickFiles(true)),
            IconButton(tooltip: '插入文件', icon: const Icon(Icons.attach_file), onPressed: _saving || _loading || _preview ? null : () => _pickFiles(false)),
            IconButton(tooltip: _preview ? '返回编辑' : '预览笔记',
              icon: Icon(_preview ? Icons.edit_outlined : Icons.visibility_outlined),
              onPressed: _saving ? null : () => setState(() => _preview = !_preview)),
          ]),
          if (_loading) const LinearProgressIndicator(),
          if (_preview)
            ..._formatted()
          else ...[
            TextField(
              controller: _text,
              minLines: 3,
              maxLines: 8,
              readOnly: _saving,
              decoration: const InputDecoration(hintText: '输入笔记', border: OutlineInputBorder()),
              onChanged: (_) => setState(() {}),
            ),
            Wrap(spacing: 6, children: [for (var i = 0; i < _files.length; i++) _chip(i, edit: !_saving)]),
          ],
          if (_error != null) Text(_error!, style: const TextStyle(color: Colors.redAccent)),
        ],
      )),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: _saving || _loading || (_text.text.trim().isEmpty && _files.isEmpty) ? null : _save,
          child: const Text('保存')),
      ],
    );
  }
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
  final _searchCtrl = TextEditingController();
  bool failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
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
      {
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
            if (thread != null && menu.onJump != null)
              ListTile(
                leading: const Icon(Icons.open_in_new_rounded),
                title: const Text('打开对应会话'),
                onTap: () => Navigator.pop(ctx, 'jump'),
              ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('编辑'),
              onTap: () => Navigator.pop(ctx, 'edit'),
            ),
            ListTile(
              leading: const Icon(Icons.bolt_rounded, color: Color(0xFFFBBF24)),
              title: const Text('存为快捷指令'),
              onTap: () => Navigator.pop(ctx, 'save_quick_cmd'),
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
        Navigator.pop(context, (note.text.replaceAll(_noteAttachmentMarker, '').trim(), thread, false));
      case 'jump':
        Navigator.pop(context, ('', thread, true));
      case 'save_quick_cmd':
        final cleanText = note.text.replaceAll(_noteAttachmentMarker, '').trim();
        if (cleanText.isEmpty) {
          _message(context, '笔记正文为空');
          return;
        }
        final saved = await showQuickCommandEditor(context, initialContent: cleanText);
        if (mounted && saved != null) {
          HapticFeedback.lightImpact();
          _message(context, '已存为快捷指令');
        }
      case 'copy':
        await Clipboard.setData(ClipboardData(text: note.text.replaceAll(_noteAttachmentMarker, '').trim()));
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

  String _formatNoteTime(int createdAt) {
    if (createdAt <= 0) return '';
    final ms = createdAt > 1000000000000 ? createdAt : createdAt * 1000;
    final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.month}/${dt.day} ${two(dt.hour)}:${two(dt.minute)}';
  }

  Widget _row(NoteScope group, ThreadNote note) {
    final cleanText = note.text.replaceAll(_noteAttachmentMarker, '📎').trim();
    final metaParts = <String>[
      if (note.attachmentCount > 0) '📎 ${note.attachmentCount}',
      if (note.createdAt > 0) _formatNoteTime(note.createdAt),
    ];
    return ListTile(
      key: ValueKey(note.id),
      title: Text(
        cleanText.isEmpty ? '${note.attachmentCount} 个附件' : cleanText,
        maxLines: 5,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14, height: 1.45),
      ),
      subtitle: metaParts.isNotEmpty
          ? Text(
              metaParts.join(' · '),
              style: const TextStyle(fontSize: 11, color: Colors.white38),
            )
          : null,
      onTap: () => _editNote(group, note),
      onLongPress: () => _actions(group, note),
      trailing: IconButton(
        tooltip: '笔记操作',
        icon: const Icon(Icons.more_horiz_rounded),
        onPressed: () => _actions(group, note),
      ),
    );
  }

  Widget _threadGroup(NoteScope group) {
    final thread = _threads[group.key];
    return ExpansionTile(
      key: PageStorageKey(group.key),
      tilePadding: const EdgeInsets.only(left: 30, right: 16),
      title: Text(thread?.title ?? group.threadId ?? group.key,
        maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text('${buckets![group]!.length} 条笔记'),
      children: [
        if (thread != null && menu.onJump != null)
          ListTile(
            leading: const Icon(Icons.open_in_new_rounded),
            title: const Text('打开对应会话'),
            onTap: () => Navigator.pop(context, ('', thread, true)),
          ),
        for (final note in buckets![group]!) _row(group, note),
      ],
    );
  }

  Widget _machine(String? host) {
    final groups = _machines[host]!;
    final machine = host == null ? null : NoteScope.machine(host);
    final projects = <String, List<NoteScope>>{};
    final projectNames = {
      for (final project in menu.client.hosts[host]?.projects ?? const <CodexProject>[])
        project.id: project.name,
    };
    final unmatched = <NoteScope>[];
    for (final group in groups) {
      if (group == machine) continue;
      final project = group.projectId ?? _threads[group.key]?.projectId;
      if (host == null || project == null || project.isEmpty) {
        unmatched.add(group);
      } else {
        (projects[project] ??= []).add(group);
      }
    }
    return ExpansionTile(
      key: PageStorageKey(('machine', host)),
      leading: const Icon(Icons.computer_outlined),
      title: Text(host != null && menu.client.hosts.containsKey(host)
        ? menu.client.hostShortLabel(host) : host ?? '未知机器'),
      children: [
        if (machine != null) ...[
          ListTile(leading: const Icon(Icons.add), title: const Text('加机器笔记'),
            onTap: () => _editNote(machine, null)),
          for (final note in buckets![machine] ?? const <ThreadNote>[]) _row(machine, note),
        ],
        for (final entry in projects.entries)
          ExpansionTile(
            key: PageStorageKey(('project', host, entry.key)),
            title: Text(projectNames[entry.key] ?? entry.key),
            leading: const Icon(Icons.folder_outlined),
            children: [
              ListTile(leading: const Icon(Icons.add), title: const Text('加项目笔记'),
                onTap: () => _editNote(NoteScope.project(host!, entry.key), null)),
              for (final group in entry.value)
                if (group.threadId != null)
                  _threadGroup(group)
                else
                  for (final note in buckets![group]!) _row(group, note),
            ],
          ),
        for (final group in unmatched) _threadGroup(group),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final allItems = buckets?[scope] ?? const <ThreadNote>[];
    final items = q.isEmpty
        ? allItems
        : allItems.where((n) => n.text.toLowerCase().contains(q)).toList();
    final hosts = _machines.keys.toList()
      ..sort((a, b) => (a ?? '').compareTo(b ?? ''));
    final showSearch = scope.isGlobal || allItems.length > 3;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .8,
        child: SafeArea(
        top: false,
        child: Column(
          children: [
            ListTile(
              title: Text(scope.isGlobal ? '全部笔记本' : '对话笔记 (${allItems.length})'),
              trailing: TextButton.icon(
                onPressed: () => _editNote(scope, null),
                icon: const Icon(Icons.add),
                label: Text(scope.isGlobal ? '加全局笔记' : '加笔记'),
              ),
            ),
            if (showSearch)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Container(
                  height: 36,
                  decoration: BoxDecoration(
                    color: const Color(0xFF252529),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      const Icon(Icons.search_rounded, size: 17, color: Colors.white38),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          style: const TextStyle(color: Colors.white, fontSize: 13),
                          decoration: const InputDecoration(
                            hintText: '搜索笔记…',
                            hintStyle: TextStyle(color: Colors.white38, fontSize: 12.5),
                            border: InputBorder.none,
                            isDense: true,
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      if (q.isNotEmpty)
                        GestureDetector(
                          onTap: () {
                            _searchCtrl.clear();
                            setState(() {});
                          },
                          child: const Icon(Icons.close_rounded, size: 15, color: Colors.white38),
                        ),
                    ],
                  ),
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
    ),
    );
  }
}
