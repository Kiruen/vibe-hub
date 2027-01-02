import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/codex_models.dart';
import '../screens/chat_history_screen.dart';
import '../screens/quick_commands_screen.dart';
import '../services/chat_history_store.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';
import '../services/notes_sync.dart';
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

Future<ThreadNote?> addNote(
  BuildContext context,
  NoteScope scope,
  String text, {
  String? sourceItemId,
  String? sourceExcerpt,
  String? sourceContext,
  int? sourceOrdinal,
  int? sourceCreatedAt,
  String? sourceRole,
}) async {
  if (text.trim().isEmpty) {
    _message(context, '内容为空，未保存');
    return null;
  }
  final store = ThreadNotesStore.forKind(scope.kind);
  final label = scope.kind.isFavorite
      ? (scope.isGlobal ? '已加入全局收藏' : '已加入收藏')
      : (scope.isGlobal ? '已加入全局笔记本' : '已加入笔记本');
  try {
    final note = await store.add(
      scope.key,
      text,
      sourceItemId: sourceItemId,
      sourceExcerpt: sourceExcerpt,
      sourceContext: sourceContext,
      sourceOrdinal: sourceOrdinal,
      sourceCreatedAt: sourceCreatedAt,
      sourceRole: sourceRole,
    );
    if (!context.mounted || note == null) return null;
    HapticFeedback.lightImpact();
    _message(context, label);
    return note;
  } catch (_) {
    if (context.mounted) _message(context, '保存失败，请重试');
    return null;
  }
}

/// Shows a detail modal when the user taps an underlined note or favorite in chat.
Future<void> showAnnotationDetailSheet(
  BuildContext context, {
  required NoteKind kind,
  required NoteScope scope,
  required ThreadNote note,
  VoidCallback? onJumpToSource,
  ValueChanged<String>? onQuote,
  ValueChanged<String>? onInsert,
  VoidCallback? onChanged,
}) async {
  final store = ThreadNotesStore.forKind(kind);
  final isFav = kind.isFavorite;
  final eink = EinkScope.isEnabled(context);
  final accent = eink
      ? Colors.black
      : (isFav ? const Color(0xFFFBBF24) : const Color(0xFF60A5FA));
  final excerpt = (note.sourceExcerpt ?? '').trim();
  final cleanBody = note.text.replaceAll(_noteAttachmentMarker, '').trim();
  final actionText = cleanBody.isNotEmpty ? cleanBody : excerpt;
  final showExcerpt = excerpt.isNotEmpty && excerpt != cleanBody;
  String formatTime(int ts) {
    if (ts <= 0) return '';
    final ms = ts > 1000000000000 ? ts : ts * 1000;
    final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}/${dt.month}/${dt.day} ${two(dt.hour)}:${two(dt.minute)}';
  }

  final action = await showModalBottomSheet<String>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: eink ? Colors.white : const Color(0xFF1C1C1F),
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    isFav ? Icons.star_rounded : Icons.menu_book_rounded,
                    size: 18,
                    color: accent,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    isFav ? '收藏详情' : '笔记详情',
                    style: TextStyle(
                      color: eink ? Colors.black : Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  if (note.createdAt > 0)
                    Text(
                      formatTime(note.createdAt),
                      style: TextStyle(
                        color: eink ? Colors.black54 : const Color(0xFF71717A),
                        fontSize: 11.5,
                      ),
                    ),
                ],
              ),
              if (showExcerpt) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: eink ? const Color(0xFFF4F4F5) : const Color(0xFF252529),
                    borderRadius: BorderRadius.circular(8),
                    border: Border(left: BorderSide(color: accent, width: 2.5)),
                  ),
                  child: Text(
                    excerpt,
                    style: TextStyle(
                      color: eink ? Colors.black87 : const Color(0xFFD4D4D8),
                      fontSize: 13,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              if (cleanBody.isNotEmpty)
                RichMarkdownView(data: cleanBody, fontSize: 14.5, selectable: true)
              else if (note.attachmentCount > 0)
                Text(
                  '${note.attachmentCount} 个附件',
                  style: TextStyle(color: eink ? Colors.black54 : Colors.white54),
                ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (onJumpToSource != null)
                    FilledButton.tonalIcon(
                      onPressed: () => Navigator.pop(ctx, 'jump'),
                      icon: const Icon(Icons.my_location_rounded, size: 16),
                      label: const Text('定位到原位置'),
                    ),
                  if (onQuote != null && actionText.isNotEmpty)
                    OutlinedButton.icon(
                      onPressed: () => Navigator.pop(ctx, 'quote'),
                      icon: const Icon(Icons.format_quote_rounded, size: 16),
                      label: const Text('加入引用'),
                    ),
                  if (onInsert != null && actionText.isNotEmpty)
                    OutlinedButton.icon(
                      onPressed: () => Navigator.pop(ctx, 'insert'),
                      icon: const Icon(Icons.input_rounded, size: 16),
                      label: const Text('插入对话框'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.pop(ctx, 'edit'),
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: const Text('编辑'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.pop(ctx, 'copy'),
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('复制'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.pop(ctx, 'delete'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: eink ? Colors.black : Colors.redAccent,
                    ),
                    icon: const Icon(Icons.delete_outline, size: 16),
                    label: const Text('删除'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
  if (!context.mounted || action == null) return;
  switch (action) {
    case 'jump':
      onJumpToSource?.call();
    case 'quote':
      onQuote?.call(actionText);
    case 'insert':
      onInsert?.call(actionText);
    case 'edit':
      if (await _edit(context, scope, note: note) && context.mounted) {
        onChanged?.call();
      }
    case 'copy':
      await Clipboard.setData(ClipboardData(text: cleanBody));
      if (context.mounted) _message(context, '已复制${kind.noun}');
    case 'delete':
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('删除这条${kind.noun}？'),
          content: Text(
            cleanBody.isEmpty ? excerpt : cleanBody,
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
      if (!context.mounted || confirmed != true) return;
      try {
        await store.remove(scope.key, note.id);
        onChanged?.call();
        if (context.mounted) _message(context, '已删除${kind.noun}');
      } catch (_) {
        if (context.mounted) _message(context, '删除失败，请重试');
      }
  }
}

class _SheetSelection {
  const _SheetSelection({
    this.text = '',
    this.thread,
    this.jump = false,
    this.quote = false,
    this.anchorNote,
  });

  final String text;
  final CodexThread? thread;
  final bool jump;
  final bool quote;
  final ThreadNote? anchorNote;
}

class NotebookMenu extends StatelessWidget {
  const NotebookMenu({
    super.key,
    required this.client,
    required this.scope,
    required this.readDraft,
    required this.onRestore,
    this.onQuote,
    this.enabled = true,
    this.onChanged,
    this.canClip,
    this.onClip,
    this.readDesktopDraft,
    this.onJump,
    this.onJumpToAnchor,
    this.projectScope,
  });

  final CodexClient client;
  final NoteScope scope;
  final String Function() readDraft;
  final Future<void> Function(String text, CodexThread? thread) onRestore;
  final Future<void> Function(String text, CodexThread? thread)? onQuote;
  final bool enabled;
  final VoidCallback? onChanged;
  final bool Function()? canClip;
  final ValueChanged<String>? onClip;
  final Future<String?> Function()? readDesktopDraft;
  final ValueChanged<CodexThread>? onJump;
  final void Function(CodexThread thread, ThreadNote note)? onJumpToAnchor;
  final NoteScope? projectScope;

  bool get _isFav => scope.kind.isFavorite;

  Future<void> _select(BuildContext context, String action) async {
    switch (action) {
      case 'list_notes':
        final selection = await showModalBottomSheet<_SheetSelection>(
          context: context,
          useSafeArea: true,
          isScrollControlled: true,
          showDragHandle: true,
          backgroundColor: const Color(0xff1c1c1f),
          builder: (_) => _NotebookSheet(menu: this),
        );
        if (!context.mounted || selection == null) return;
        if (selection.jump) {
          final thread = selection.thread;
          final anchorNote = selection.anchorNote;
          if (thread != null && anchorNote != null && onJumpToAnchor != null) {
            onJumpToAnchor!(thread, anchorNote);
          } else if (thread != null) {
            onJump?.call(thread);
          }
        } else if (selection.quote && onQuote != null) {
          await onQuote!(selection.text, selection.thread);
        } else {
          await onRestore(selection.text, selection.thread);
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
        if (host != null &&
            await _edit(context, NoteScope.machine(host, kind: scope.kind)) &&
            context.mounted) {
          onChanged?.call();
        }
      case 'project_note':
        final project = projectScope;
        if (project != null && await _edit(context, project) && context.mounted) {
          onChanged?.call();
        }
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
  Widget build(BuildContext context) {
    final noun = scope.kind.noun;
    final tooltip = _isFav
        ? (scope.isGlobal ? '全部收藏' : '收藏')
        : (onClip == null ? '全部笔记本' : '笔记本与剪贴板');
    return PopupMenuButton<String>(
      enabled: enabled,
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      iconSize: _isFav ? 17 : 16.5,
      style: const ButtonStyle(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        minimumSize: WidgetStatePropertyAll(Size.zero),
        padding: WidgetStatePropertyAll(EdgeInsets.zero),
      ),
      constraints: const BoxConstraints(minWidth: 168),
      icon: Icon(
        _isFav ? Icons.star_outline_rounded : Icons.menu_book_rounded,
        size: _isFav ? 17 : 16.5,
        color: _isFav ? const Color(0xFFFBBF24) : const Color(0xffa1a1aa),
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
        if (_isFav) {
          return [
            item('list_notes', scope.isGlobal ? '全部收藏' : '对话收藏列表'),
            item('new_note', scope.isGlobal ? '加全局收藏' : '加收藏'),
            if (projectScope != null) item('project_note', '加项目收藏'),
            if (scope.hostId != null) item('machine_note', '加机器收藏'),
            item(
              'draft_note',
              '对话框内容加入到收藏',
              enabled: readDraft().trim().isNotEmpty,
            ),
          ];
        }
        return [
          item('list_notes', scope.isGlobal ? '全部笔记本' : '对话笔记列表'),
          if (scope.threadId != null && scope.hostId != null)
            item('current_chat_history', '当前对话历史记录'),
          item('chat_history', '历史对话记录管理'),
          item('new_note', scope.isGlobal ? '加全局$noun' : '加$noun'),
          if (projectScope != null) item('project_note', '加项目$noun'),
          if (scope.hostId != null) item('machine_note', '加机器$noun'),
          item(
            'draft_note',
            '对话框内容加入到$noun',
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
  late final store = ThreadNotesStore.forKind(widget.scope.kind);
  late final _text = TextEditingController(text: widget.note?.text ?? '');
  final _files = <PendingAttachment>[];
  bool _loading = false;
  bool _saving = false;
  bool _preview = false;
  bool _mediaChanged = false;
  String? _error;

  String get _noun => widget.scope.kind.noun;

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
        setState(() => _error = '每条$_noun最多 10 个附件，单个附件不超过 15 MB');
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
      title: Text(widget.note != null ? '编辑$_noun' : scope.isGlobal ? '加全局$_noun'
        : scope.threadId != null ? '加$_noun' : scope.projectId != null ? '加项目$_noun' : '加机器$_noun'),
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
            IconButton(tooltip: _preview ? '返回编辑' : '预览$_noun',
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
              decoration: InputDecoration(hintText: '输入$_noun', border: const OutlineInputBorder()),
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
  NoteKind get kind => scope.kind;
  bool get isFav => kind.isFavorite;
  String get noun => kind.noun;
  late final store = ThreadNotesStore.forKind(kind);
  Map<NoteScope, List<ThreadNote>>? buckets;
  final _threads = <String, CodexThread>{};
  final _machines = <String?, List<NoteScope>>{};
  final _searchCtrl = TextEditingController();
  bool failed = false;

  @override
  void initState() {
    super.initState();
    store.changes.addListener(_onStoreChanged);
    _load();
    if (!menu.client.demoMode) {
      menu.client.notesSync.attach();
      menu.client.notesSync.scheduleSync(delay: const Duration(milliseconds: 100));
    }
  }

  void _onStoreChanged() {
    if (mounted) _load(changed: true);
  }

  @override
  void dispose() {
    store.changes.removeListener(_onStoreChanged);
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
      for (final thread in menu.client.allThreads) {
        final key = ThreadNotesStore.storageKey(thread.hostId, thread.id, kind: kind);
        if (rows.containsKey(key)) _threads[key] = thread;
      }
      final groups = <NoteScope, List<ThreadNote>>{};
      final hosts = menu.client.hosts.keys;
      for (final entry in rows.entries) {
        final thread = _threads[entry.key];
        final group = !scope.isGlobal
            ? scope
            : thread == null
            ? NoteScope.fromKey(entry.key, hosts, kind: kind)
            : NoteScope.thread(thread.hostId, thread.id, kind: kind);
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

  CodexThread? _threadFor(NoteScope group) {
    final existing = _threads[group.key];
    if (existing != null) return existing;
    if (group.hostId == null || group.threadId == null) return null;
    return menu.client.allThreads
        .where((t) => t.hostId == group.hostId && t.id == group.threadId)
        .firstOrNull;
  }

  bool _canJumpToAnchor(NoteScope group, ThreadNote note) {
    if (!note.hasSource) return false;
    final thread = _threadFor(group);
    return thread != null && (menu.onJumpToAnchor != null || menu.onJump != null);
  }

  void _jumpToAnchor(NoteScope group, ThreadNote note) {
    final thread = _threadFor(group);
    if (thread == null) return;
    Navigator.pop(
      context,
      _SheetSelection(thread: thread, jump: true, anchorNote: note),
    );
  }

  Future<void> _editNote(NoteScope group, ThreadNote? note) async {
    final saved = await _edit(
      context,
      group,
      note: note,
    );
    if (mounted && saved) await _load(changed: true);
  }

  Future<void> _openDetail(NoteScope group, ThreadNote note) async {
    final thread = _threadFor(group);
    final canJumpAnchor = _canJumpToAnchor(group, note);
    final canUseComposer = scope == group || thread != null;
    await showAnnotationDetailSheet(
      context,
      kind: kind,
      scope: group,
      note: note,
      onJumpToSource: canJumpAnchor ? () => _jumpToAnchor(group, note) : null,
      onQuote: (menu.onQuote != null && canUseComposer)
          ? (text) {
              if (!mounted) return;
              Navigator.pop(
                context,
                _SheetSelection(text: text, thread: thread, quote: true),
              );
            }
          : null,
      onInsert: canUseComposer
          ? (text) {
              if (!mounted) return;
              Navigator.pop(
                context,
                _SheetSelection(text: text, thread: thread),
              );
            }
          : null,
      onChanged: () => _load(changed: true),
    );
  }

  Future<void> _actions(NoteScope group, ThreadNote note) async {
    final thread = _threadFor(group);
    final canJumpAnchor = _canJumpToAnchor(group, note);
    final cleanText = note.text.replaceAll(_noteAttachmentMarker, '').trim();
    final actionText = cleanText.isNotEmpty
        ? cleanText
        : (note.sourceExcerpt ?? '').trim();
    final accent = annotationAccentColor(
      kind,
      eink: EinkScope.isEnabled(context),
    );
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xff1c1c1f),
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: Icon(
                isFav ? Icons.star_rounded : Icons.menu_book_rounded,
                color: accent,
              ),
              title: Text('查看$noun详情'),
              onTap: () => Navigator.pop(ctx, 'detail'),
            ),
            if (canJumpAnchor)
              ListTile(
                leading: Icon(
                  Icons.my_location_rounded,
                  color: accent,
                ),
                title: const Text('跳到对应位置'),
                onTap: () => Navigator.pop(ctx, 'jump_anchor'),
              ),
            if (menu.onQuote != null &&
                actionText.isNotEmpty &&
                (scope == group || thread != null))
              ListTile(
                leading: const Icon(Icons.format_quote_rounded),
                title: const Text('加入引用'),
                onTap: () => Navigator.pop(ctx, 'quote'),
              ),
            if (actionText.isNotEmpty && (scope == group || thread != null))
              ListTile(
                leading: const Icon(Icons.input_rounded),
                title: Text(thread != null ? '插入到该对话输入框' : '插入对话框'),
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
      case 'detail':
        await _openDetail(group, note);
      case 'jump_anchor':
        _jumpToAnchor(group, note);
      case 'quote':
        Navigator.pop(
          context,
          _SheetSelection(text: actionText, thread: thread, quote: true),
        );
      case 'restore':
        Navigator.pop(
          context,
          _SheetSelection(text: actionText, thread: thread),
        );
      case 'jump':
        Navigator.pop(context, _SheetSelection(thread: thread, jump: true));
      case 'save_quick_cmd':
        final cleanText = note.text.replaceAll(_noteAttachmentMarker, '').trim();
        if (cleanText.isEmpty) {
          _message(context, '$noun正文为空');
          return;
        }
        final saved = await showQuickCommandEditor(context, initialContent: cleanText);
        if (mounted && saved != null) {
          HapticFeedback.lightImpact();
          _message(context, '已存为快捷指令');
        }
      case 'copy':
        await Clipboard.setData(ClipboardData(text: note.text.replaceAll(_noteAttachmentMarker, '').trim()));
        if (mounted) _message(context, '已复制$noun');
      case 'edit':
        await _editNote(group, note);
      case 'delete':
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('删除这条$noun？'),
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
    final eink = EinkScope.isEnabled(context);
    final accent = annotationAccentColor(kind, eink: eink);
    final cleanText = note.text.replaceAll(_noteAttachmentMarker, '📎').trim();
    final canJumpAnchor = _canJumpToAnchor(group, note);
    final metaParts = <String>[
      if (canJumpAnchor) '可定位',
      if (note.attachmentCount > 0) '📎 ${note.attachmentCount}',
      if (note.createdAt > 0) _formatNoteTime(note.createdAt),
    ];
    return ListTile(
      key: ValueKey(note.id),
      leading: Icon(
        isFav ? Icons.star_rounded : Icons.menu_book_rounded,
        size: 17,
        color: accent,
      ),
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
      onTap: () => _openDetail(group, note),
      onLongPress: () => _actions(group, note),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (canJumpAnchor)
            IconButton(
              tooltip: '跳到对应位置',
              icon: Icon(
                Icons.my_location_rounded,
                size: 18,
                color: accent,
              ),
              onPressed: () => _jumpToAnchor(group, note),
            ),
          IconButton(
            tooltip: '$noun操作',
            icon: const Icon(Icons.more_horiz_rounded),
            onPressed: () => _actions(group, note),
          ),
        ],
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
      subtitle: Text('${buckets![group]!.length} 条$noun'),
      children: [
        if (thread != null && menu.onJump != null)
          ListTile(
            leading: const Icon(Icons.open_in_new_rounded),
            title: const Text('打开对应会话'),
            onTap: () => Navigator.pop(context, _SheetSelection(thread: thread, jump: true)),
          ),
        for (final note in buckets![group]!) _row(group, note),
      ],
    );
  }

  Widget _machine(String? host) {
    final groups = _machines[host]!;
    final machine = host == null ? null : NoteScope.machine(host, kind: kind);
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
      key: PageStorageKey(('machine', kind.name, host)),
      leading: const Icon(Icons.computer_outlined),
      title: Text(host != null && menu.client.hosts.containsKey(host)
        ? menu.client.hostShortLabel(host) : host ?? '未知机器'),
      children: [
        if (machine != null) ...[
          ListTile(leading: const Icon(Icons.add), title: Text('加机器$noun'),
            onTap: () => _editNote(machine, null)),
          for (final note in buckets![machine] ?? const <ThreadNote>[]) _row(machine, note),
        ],
        for (final entry in projects.entries)
          ExpansionTile(
            key: PageStorageKey(('project', kind.name, host, entry.key)),
            title: Text(projectNames[entry.key] ?? entry.key),
            leading: const Icon(Icons.folder_outlined),
            children: [
              ListTile(leading: const Icon(Icons.add), title: Text('加项目$noun'),
                onTap: () => _editNote(NoteScope.project(host!, entry.key, kind: kind), null)),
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
              title: Text(scope.isGlobal
                  ? (isFav ? '全部收藏' : '全部笔记本')
                  : '对话$noun (${allItems.length})'),
              subtitle: ValueListenableBuilder<NotesSyncStatus>(
                valueListenable: menu.client.notesSync.status,
                builder: (context, syncStatus, _) {
                  final sync = menu.client.notesSync;
                  final eink = EinkScope.isEnabled(context);
                  final (IconData icon, String label, Color color) = switch (syncStatus) {
                    NotesSyncStatus.syncing => (
                        Icons.sync_rounded,
                        '正在与电脑端同步…',
                        eink ? Colors.black87 : const Color(0xFF60A5FA),
                      ),
                    NotesSyncStatus.synced => (
                        Icons.cloud_done_outlined,
                        sync.lastHostLabel != null
                            ? '已多端同步 · ${sync.lastHostLabel}'
                            : '已多端同步 · 电脑端统一',
                        eink ? Colors.black87 : const Color(0xFF34D399),
                      ),
                    NotesSyncStatus.error => (
                        Icons.sync_problem_outlined,
                        '同步失败 · 点此重试',
                        eink ? Colors.black : const Color(0xFFF87171),
                      ),
                    NotesSyncStatus.offline => (
                        Icons.cloud_off_outlined,
                        '离线本地 · 连上电脑后自动同步',
                        eink ? Colors.black54 : Colors.white54,
                      ),
                    NotesSyncStatus.idle => (
                        Icons.cloud_queue_outlined,
                        '电脑端统一 · 点此同步',
                        eink ? Colors.black54 : Colors.white54,
                      ),
                  };
                  return GestureDetector(
                    onTap: () => menu.client.notesSync.syncNow(forceFull: true),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, size: 12.5, color: color),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11, color: color),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              trailing: TextButton.icon(
                onPressed: () => _editNote(scope, null),
                icon: const Icon(Icons.add),
                label: Text(scope.isGlobal ? '加全局$noun' : '加$noun'),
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
                          decoration: InputDecoration(
                            hintText: '搜索$noun…',
                            hintStyle: const TextStyle(color: Colors.white38, fontSize: 12.5),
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
                            leading: Icon(isFav ? Icons.star_rounded : Icons.public,
                              color: isFav ? const Color(0xFFFBBF24) : null),
                            title: Text('${isFav ? '全局收藏' : '全局笔记本'} (${items.length})'),
                          ),
                        if (items.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              '还没有$noun',
                              style: const TextStyle(color: Colors.white54),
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
