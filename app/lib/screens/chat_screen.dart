import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/codex_models.dart';
import '../models/chat_timeline.dart';
import '../models/harness_spec.dart';
import '../models/thread_resources.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';
import '../jarvis/controls.dart';
import '../battlefield/battlefield_screen.dart';
import 'stats_screen.dart';
import '../services/floating_ball_service.dart';
import '../services/attachment_drafts.dart';
import '../services/chat_history_store.dart';
import '../services/draft_clipboard.dart';
import '../services/quick_commands.dart';
import '../services/thread_notes.dart';
import '../widgets/notebook_menu.dart';
import '../screens/quick_commands_screen.dart';
import '../widgets/automation_rules_sheet.dart';
import '../widgets/recent_photos.dart';
import '../widgets/attachment_widgets.dart';
import '../widgets/branch_target_sheet.dart';
import '../widgets/chat_quotes.dart';
import '../widgets/composer_placeholders.dart';
import '../widgets/codex_spinner.dart';
import '../widgets/connection_sheet.dart';
import '../widgets/diff_viewer.dart';
import '../widgets/file_preview_sheet.dart';
import '../widgets/mention_picker.dart';
import '../widgets/meta_sheets.dart';
import '../widgets/model_picker_quota.dart';
import '../widgets/rich_markdown.dart';
import '../widgets/resource_source_flash.dart';
import '../widgets/thread_detail_sheet.dart';
import '../widgets/thread_resource_thumbnail.dart';

/// Extracts an embedded reasoning-effort suffix such as `-xhigh` from model slugs
/// like `gemini-helium-xhigh` or `claude-opus-5-5-high`.
String? extractEmbeddedEffort(String? slug) {
  if (slug == null || slug.isEmpty) return null;
  final m = RegExp(r'-(low|medium|high|xhigh|max)$', caseSensitive: false)
      .firstMatch(slug.trim());
  return m?.group(1)?.toLowerCase();
}

/// Removes an embedded reasoning-effort suffix from a model slug.
String stripEmbeddedEffortSuffix(String slug) {
  return slug.trim().replaceFirst(
      RegExp(r'-(low|medium|high|xhigh|max)$', caseSensitive: false), '');
}

/// Returns the provider IDs allowed in the model picker for a given harness.
List<String> allowedProvidersForHarness(String harnessId) {
  switch (harnessId.toLowerCase()) {
    case 'gemini-cli':
      return const ['gemini-cli'];
    case 'gemini':
      return const ['gemini'];
    case 'chatgpt':
      return const ['chatgpt'];
    case 'antigravity':
      return const ['antigravity'];
    case 't3':
      return const ['codex', 'antigravity'];
    case 'codex':
    default:
      return const ['codex'];
  }
}

/// Estimates context window token usage client-side when a harness (such as
/// Gemini Web, ChatGPT Web, or an older Bridge) does not return rollout counts.
ContextUsageData? estimateClientContextUsage(
  List<ChatItem> items, {
  required String source,
  int limit = 200000,
}) {
  if (items.isEmpty || limit <= 0) return null;
  int estimateText(String text) {
    if (text.isEmpty) return 0;
    int cjk = 0;
    for (var i = 0; i < text.length; i++) {
      final c = text.codeUnitAt(i);
      if (c >= 0x2e80 && c <= 0x9fff) cjk++;
    }
    final other = text.length - cjk;
    return (cjk / 1.5 + other / 3.8).ceil();
  }

  int input = 0;
  int output = 0;
  int reasoning = 0;
  for (final it in items) {
    final buf = [it.text, it.title, it.detail]
        .whereType<String>()
        .where((s) => s.isNotEmpty)
        .join('\n');
    final tok = estimateText(buf);
    if (it.kind == 'user') {
      input += tok;
    } else if (it.kind == 'assistant') {
      output += tok;
    } else if (it.kind == 'reasoning') {
      reasoning += tok;
    } else {
      input += tok;
    }
  }
  final used = input + output + reasoning;
  if (used <= 0) return null;
  return ContextUsageData(
    used: used,
    limit: limit,
    percent: ((used / limit) * 100).round().clamp(0, 100),
    input: input,
    cachedInput: 0,
    output: output,
    reasoning: reasoning,
    sessionTotal: used,
    usageScope: 'estimate',
    source: source,
    estimated: true,
  );
}

class ChatScreen extends StatefulWidget {
  static String draftKey(
    String hostId,
    String threadId,
    String cwd, {
    bool chatGpt = false,
    bool gemini = false,
  }) {
    final prefix = chatGpt ? 'chatgpt' : (gemini ? 'gemini' : 'new');
    final tid = threadId.isEmpty ? '${prefix}_${hostId}_$cwd' : threadId;
    return 'vibe_draft_${hostId}_$tid';
  }

  final CodexClient client;
  final CodexThread thread;
  final bool embedded;
  final String? initialAction;
  final bool initialChatGptMode;
  final bool initialGeminiMode;
  final DraftClip? initialClip;
  final String? initialAnchorId;
  final int? initialAnchorOrdinal;
  final String? initialAnchorExcerpt;

  const ChatScreen({
    super.key,
    required this.client,
    required this.thread,
    this.embedded = false,
    this.initialAction,
    this.initialChatGptMode = false,
    this.initialGeminiMode = false,
    this.initialClip,
    this.initialAnchorId,
    this.initialAnchorOrdinal,
    this.initialAnchorExcerpt,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ClipTargetDialog extends StatefulWidget {
  const _ClipTargetDialog({required this.threads});
  final List<CodexThread> threads;

  @override
  State<_ClipTargetDialog> createState() => _ClipTargetDialogState();
}

class _ClipTargetDialogState extends State<_ClipTargetDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final threads = widget.threads.where((thread) =>
      '${thread.title} ${thread.hostId} ${thread.cwd}'.toLowerCase().contains(_query)).toList();
    return AlertDialog(
      backgroundColor: const Color(0xFF1C1C1F),
      title: const Text('投送到对话', style: TextStyle(fontSize: 16)),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 320,
          maxHeight: MediaQuery.sizeOf(context).height * 0.45,
        ),
        child: SizedBox(width: 320, child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(decoration: const InputDecoration(hintText: '搜索对话', isDense: true, prefixIcon: Icon(Icons.search, size: 18)), onChanged: (value) => setState(() => _query = value.trim().toLowerCase())),
          Flexible(child: threads.isEmpty ? const Center(child: Text('暂无匹配会话')) : ListView.builder(
            shrinkWrap: true,
            itemCount: threads.length,
            itemBuilder: (_, index) {
              final thread = threads[index];
              return ListTile(dense: true, title: Text(thread.title, maxLines: 1, overflow: TextOverflow.ellipsis), subtitle: Text(thread.hostId, maxLines: 1), onTap: () => Navigator.pop(context, thread));
            },
          )),
        ])),
      ),
    );
  }
}

class _ClipListDialog extends StatefulWidget {
  const _ClipListDialog({required this.clips});
  final List<DraftClip> clips;

  @override
  State<_ClipListDialog> createState() => _ClipListDialogState();
}

class _ClipListDialogState extends State<_ClipListDialog> {
  late final List<DraftClip> _clips = List.of(widget.clips);

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: const Color(0xFF1C1C1F),
    title: const Text('剪贴板', style: TextStyle(fontSize: 16)),
    content: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: 320,
        maxHeight: MediaQuery.sizeOf(context).height * 0.42,
      ),
      child: SizedBox(width: 320, child: _clips.isEmpty
        ? const Center(child: Text('暂无保存的内容'))
        : ListView.builder(shrinkWrap: true, itemCount: _clips.length, itemBuilder: (_, index) {
            final clip = _clips[index];
            return ListTile(
              dense: true,
              title: Text(clip.text.trim().isEmpty ? '附件' : clip.text, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text([if (clip.source.isNotEmpty) clip.source, if (clip.attachments.isNotEmpty) '${clip.attachments.length} 个附件'].join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () => Navigator.pop(context, clip),
              trailing: IconButton(icon: const Icon(Icons.close, size: 16), tooltip: '删除', onPressed: () async {
                try {
                  await DraftClipboard.shared.remove(clip.id);
                  if (mounted) setState(() => _clips.remove(clip));
                } catch (error) {
                  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败: $error')));
                }
              }),
            );
          })),
    ),
  );
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final ScrollController _scrollCtrl = ScrollController();
  final ComposerPlaceholderController _inputCtrl = ComposerPlaceholderController();

  String _mentionDisplayToken(MentionItem m) => m.kind == 'skill'
      ? '\$${m.title}'
      : (m.kind == 'dir' && m.subtitle.isNotEmpty
          ? '@${m.subtitle}'
          : '@${m.title}');

  void _syncComposerMentionTokens() {
    _inputCtrl.mentionTokens = _pendingMentions.map(_mentionDisplayToken).toList();
  }
  final FocusNode _focusNode = FocusNode();
  final ImagePicker _imagePicker = ImagePicker();
  Timer? _livenessTimer;
  Timer? _draftSaveTimer;
  final ValueNotifier<int> _elapsedTick = ValueNotifier<int>(0);
  bool _initialClipApplied = false;
  bool _initialAnchorHandled = false;
  bool _referenceMode = false;
  String? _highlightedItemId;
  final GlobalKey _highlightedItemKey = GlobalKey();
  int _scrollToHighlightToken = 0;
  int _lastRenderedRowCount = 0;
  int _lastHighlightedRowIndex = -1;
  ThreadResource? _sourceResource;
  int _sourceFlashId = 0;
  String? _highlightedExcerpt;
  String _loadedAnnotationKey = '';
  Map<String, List<ChatInlineAnnotation>> _annotationsByItem = const {};

  String get _draftStorageKey => ChatScreen.draftKey(
    _activeHostId,
    _threadId,
    (_isChatGptDraft || _isGeminiDraft) ? widget.thread.cwd : _codexThread.cwd,
    chatGpt: _isChatGptDraft,
    gemini: _isGeminiDraft,
  );

  Future<void> _restoreDraft() async {
    final key = _draftStorageKey;
    final generation = ++_draftGeneration;
    if (mounted) setState(() => _restoringDraft = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted || generation != _draftGeneration || key != _draftStorageKey) return;
      final saved = prefs.getString(key);
      final quotes = prefs.getStringList('quotes:$key') ?? const [];
      for (var index = 0; index + 1 < quotes.length; index += 2) {
        final quote = (author: quotes[index], text: quotes[index + 1]);
        if (!_pendingQuotes.contains(quote)) _pendingQuotes.add(quote);
      }
      if (saved != null && saved.isNotEmpty && mounted && _inputCtrl.text.isEmpty) {
        _inputCtrl.removeListener(_onDraftChanged);
        _inputCtrl.text = saved;
        _inputCtrl.selection = TextSelection.collapsed(offset: saved.length);
        _inputCtrl.addListener(_onDraftChanged);
      }
      if (Platform.isAndroid) {
        final restored = await AttachmentDrafts.shared.load(key);
        if (mounted && generation == _draftGeneration && key == _draftStorageKey && restored.isNotEmpty) {
          setState(() => _pendingAttachments.insertAll(0, restored));
          _saveAttachments();
        }
      }
    } catch (e) {
      if (mounted) setState(() => _error = '恢复草稿失败: $e');
    } finally {
      if (mounted && generation == _draftGeneration) {
        setState(() => _restoringDraft = false);
        final clip = widget.initialClip;
        if (!_initialClipApplied && clip != null) {
          _initialClipApplied = true;
          _applyClip(clip);
        }
      }
    }
  }

  Future<String?> _readDesktopDraft() async {
    final result = await widget.client.request(
      _activeHostId,
      'thread.desktopDraft',
      {'threadId': _threadId},
      timeout: const Duration(seconds: 6),
    );
    return result['text'] as String?;
  }

  DraftClip _currentClip() {
    final text = _inputCtrl.text;
    final missingMentions = _pendingMentions
        .where((m) =>
            m.kind != 'skill' &&
            !text.contains('@${m.title}') &&
            !text.contains('\$${m.title}'))
        .map((m) => '@${m.title}')
        .join(' ');
    return DraftClip(
      source: _title,
      text: [
        ..._pendingQuotes.map((quote) => _quoteBlock(quote.text)),
        if (missingMentions.isNotEmpty) missingMentions,
        text,
      ].where((part) => part.isNotEmpty).join('\n'),
      attachments: List.of(_pendingAttachments),
    );
  }

  void _applyClip(DraftClip clip) {
    if (!mounted || _sending || _restoringDraft) return;
    if (_pendingAttachments.length + clip.attachments.length > 10) {
      setState(() => _error = '附件超过 10 个，请先移除部分附件');
      return;
    }
    final current = _inputCtrl.text;
    final next = [current, clip.text].where((part) => part.isNotEmpty).join('\n');
    setState(() {
      _inputCtrl.value = TextEditingValue(text: next, selection: TextSelection.collapsed(offset: next.length));
      _pendingAttachments.addAll(clip.copyAttachments());
    });
    _flushDraft();
    _saveAttachments();
  }

  NoteScope get _noteScope => _threadId.isEmpty
      ? const NoteScope.global()
      : NoteScope.thread(_activeHostId, _threadId);

  NoteScope get _favScope => _threadId.isEmpty
      ? const NoteScope.global(kind: NoteKind.favorite)
      : NoteScope.thread(_activeHostId, _threadId, kind: NoteKind.favorite);

  void _onNotesStoreChanged() {
    if (!mounted) return;
    unawaited(_loadThreadAnnotations());
  }

  Future<void> _loadThreadAnnotations() async {
    final noteKey = _noteScope.key;
    final favKey = _favScope.key;
    _loadedAnnotationKey = '$noteKey|$favKey';
    try {
      final results = await Future.wait([
        ThreadNotesStore.shared.list(noteKey),
        ThreadNotesStore.favorites.list(favKey),
      ]);
      if (!mounted || '$noteKey|$favKey' != _loadedAnnotationKey) return;
      final map = <String, List<ChatInlineAnnotation>>{};
      void addAll(NoteKind kind, List<ThreadNote> list) {
        for (final n in list) {
          final id = (n.sourceItemId ?? '').trim();
          final excerpt = (n.sourceExcerpt ?? '').trim();
          if (id.isEmpty || excerpt.isEmpty) continue;
          (map[id] ??= []).add(ChatInlineAnnotation(kind: kind, note: n));
        }
      }
      addAll(NoteKind.favorite, results[1]);
      addAll(NoteKind.note, results[0]);
      setState(() => _annotationsByItem = map);
    } catch (_) {
      // Non-fatal: chat content still renders cleanly without inline annotations.
    }
  }

  Future<void> _addThreadNote(
    String text, {
    ChatItem? item,
    String? excerpt,
    String? sourceContext,
  }) => addNote(
    context,
    _noteScope,
    text,
    sourceItemId: item?.id,
    sourceExcerpt: excerpt ?? (item != null ? text : null),
    sourceContext: sourceContext,
    sourceCreatedAt: item?.createdAt,
    sourceRole: item?.kind,
  );

  Future<void> _addThreadFavorite(
    String text, {
    ChatItem? item,
    String? excerpt,
    String? sourceContext,
  }) => addNote(
    context,
    _favScope,
    text,
    sourceItemId: item?.id,
    sourceExcerpt: excerpt ?? (item != null ? text : null),
    sourceContext: sourceContext,
    sourceCreatedAt: item?.createdAt,
    sourceRole: item?.kind,
  );

  void _openAnnotationDetail(ChatInlineAnnotation ann) {
    final scope = ann.kind.isFavorite ? _favScope : _noteScope;
    final author = ann.kind.isFavorite ? '收藏' : '笔记';
    showAnnotationDetailSheet(
      context,
      kind: ann.kind,
      scope: scope,
      note: ann.note,
      onJumpToSource: ann.itemId.isNotEmpty
          ? () => _jumpToNoteAnchor(ann.note)
          : null,
      onQuote: (text) => _addQuote(text, author),
      onInsert: (text) {
        if (_isReadOnlyDuplicate) {
          _notifyReadOnly();
          return;
        }
        _restoreNoteToInput(text);
      },
      onChanged: _loadThreadAnnotations,
    );
  }

  void _restoreNoteToInput(String text) {
    final current = _inputCtrl.text;
    final next = [current, text].where((p) => p.trim().isNotEmpty).join('\n');
    setState(() {
      _inputCtrl.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
    });
    _flushDraft();
    _focusNode.requestFocus();
  }

  Future<void> _clipboardAction(String action) async {
    final clip = _currentClip();
    try {
      if (action == 'save') {
        await DraftClipboard.shared.save(clip);
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已存入剪贴板'), duration: Duration(seconds: 1)));
      } else if (action == 'target') {
        final target = await showDialog<CodexThread>(context: context, builder: (_) => _ClipTargetDialog(
          threads: widget.client.allThreads.where((t) => !t.isArchived && (t.id != _threadId || t.hostId != _activeHostId)).toList(),
        ));
        if (!mounted || target == null) return;
        _flushDraft();
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChatScreen(client: widget.client, thread: target, initialClip: clip)));
      } else {
        final clips = await DraftClipboard.shared.list();
        if (!mounted) return;
        final selected = await showDialog<DraftClip>(context: context, builder: (_) => _ClipListDialog(clips: clips));
        if (selected != null && mounted) _applyClip(selected);
      }
    } catch (error) {
      if (mounted) setState(() => _error = '剪贴板操作失败: $error');
    }
  }
  int _draftGeneration = 0;
  bool _restoringDraft = false;
  Future<void> _draftWrites = Future.value();

  final _thumbBytes = Expando<Uint8List>();
  void _saveAttachments({String? clearKey}) {
    if (!Platform.isAndroid) return;
    unawaited(AttachmentDrafts.shared.save(clearKey ?? _draftStorageKey,
        clearKey == null ? _pendingAttachments : []).catchError((Object e) {
      if (mounted) setState(() => _error = '附件未能保存到草稿: $e');
    }));
  }

  void _addFiles(List<PendingAttachment> files) {
    if (!mounted || _sending || _restoringDraft) return;
    if (files.length + _pendingAttachments.length > 10 ||
        files.any((f) => f.bytes.isEmpty || f.bytes.length > 15 * 1024 * 1024)) {
      setState(() => _error = '最多 10 个附件，每个需非空且不超过 15MB');
      return;
    }
    var imageCount = _pendingAttachments.where((a) => a.isImage).length;
    var fileCount = _pendingAttachments.length - imageCount;
    final tokens = <String>[];
    for (final f in files) {
      if (f.isImage) {
        imageCount += 1;
        tokens.add(formatImagePlaceholder(imageCount));
      } else {
        fileCount += 1;
        tokens.add(formatFilePlaceholder(fileCount, f.name));
      }
    }
    setState(() {
      _pendingAttachments.addAll(files);
      _inputCtrl.value = insertPlaceholderTokens(_inputCtrl.value, tokens);
    });
    _flushDraft();
    _saveAttachments();
  }

  Future<void> _capture(String type) async {
    Navigator.pop(context);
    try {
      final data = await mediaChannel.invokeMapMethod<String, dynamic>('capture', type);
      final name = data?['name'];
      final mime = data?['mime'];
      final bytes = data?['bytes'];
      if (name is String && mime is String && bytes is List<int>) {
        _addFiles([PendingAttachment(kind: 'file', name: name, mime: mime, bytes: bytes)]);
      } else if (data != null && mounted) {
        setState(() => _error = '录制附件返回数据格式无效');
      }
    } catch (e) {
      if (mounted) setState(() => _error = '录制附件失败: $e');
    }
  }

  Future<void> _recent([List<Map>? selection]) async {
    try {
      if (selection == null) Navigator.pop(context);
      final remaining = 10 - _pendingAttachments.length;
      if (remaining <= 0) throw Exception('附件已满');
      final photos = selection ?? await pickRecent(context, remaining);
      if (photos == null) return;
      final files = <PendingAttachment>[];
      for (final photo in photos) {
        final id = photo['id'];
        final name = photo['name'];
        final mime = photo['mime'];
        if (id == null || name is! String || mime is! String) continue;
        final bytes = await mediaChannel.invokeMethod<Uint8List>('imageBytes', id);
        if (bytes != null) {
          files.add(PendingAttachment(kind: 'image', name: name, mime: mime, bytes: bytes));
        }
      }
      _addFiles(files);
    } catch (e) {
      if (mounted) setState(() => _error = '读取图片失败: $e');
    }
  }

  void _onDraftChanged() {
    final key = _draftStorageKey;
    final txt = _inputCtrl.text;
    _draftSaveTimer?.cancel();
    _draftSaveTimer = Timer(const Duration(milliseconds: 250), () => _writeTextDraft(key, txt));
  }

  Future<void> _writeTextDraft(String key, String txt) {
    _draftWrites = _draftWrites.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (txt.trim().isEmpty) {
          await prefs.remove(key);
        } else {
          await prefs.setString(key, txt);
        }
      } catch (_) {}
    });
    return _draftWrites;
  }

  Future<void> _writeQuoteDraft(String key, List<String> content) {
    _draftWrites = _draftWrites.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (content.isEmpty) {
          await prefs.remove('quotes:$key');
        } else {
          await prefs.setStringList('quotes:$key', content);
        }
      } catch (_) {}
    });
    return _draftWrites;
  }

  void _flushDraft() {
    _draftSaveTimer?.cancel();
    if (!_restoringDraft && !_sending) {
      final key = _draftStorageKey;
      unawaited(_writeTextDraft(key, _inputCtrl.text));
      unawaited(_writeQuoteDraft(key, [
        for (final quote in _pendingQuotes) ...[quote.author, quote.text],
      ]));
    }
  }
  DateTime _lastEventAt = DateTime.now();
  void _switchDraft(VoidCallback change) {
    if (_sending) return;
    _flushDraft();
    final before = _draftStorageKey;
    setState(change);
    if (before == _draftStorageKey) return;
    _inputCtrl.removeListener(_onDraftChanged);
    _inputCtrl.clear();
    _inputCtrl.addListener(_onDraftChanged);
    _pendingAttachments.clear();
    _pendingMentions.clear();
    _syncComposerMentionTokens();
    _pendingQuotes.clear();
    unawaited(_restoreDraft());
  }
  DateTime? _activeSince;
  bool _resyncing = false;

  final List<ChatItem> _items = [];
  List<ChatItem> _queuedItems = [];
  int _queuePollTicks = 0;
  bool _queueLoading = false;
  bool _queueSupported = true;
  bool _queueCanStart = false;
  bool _queueCanSteer = false;
  bool _queueCanCancel = false;
  bool _queueCanWait = false;
  String? _waitingQueueId;
  Timer? _queueRetryDelay;
  bool _startingQueuedItem = false;
  DateTime? _queueCheckedAt;
  int _queueRevision = 0;
  List<ChatItem>? _reading;
  final _answers = <String, Map<String, String>>{};
  bool _paged = false;
  final List<PromptRequest> _prompts = [];
  final List<PendingAttachment> _pendingAttachments = [];
  final List<MentionItem> _pendingMentions = [];
  final Set<String> _dismissedQuestionIds = {};
  final Set<String> _expandedTools = {};

  static const MethodChannel _voiceChannel =
      MethodChannel('com.capable.vibe_hub/voice');

  bool _loading = true;
  bool _loadingOlder = false;
  bool _olderLoadFailed = false;
  DateTime? _lastOlderErrorAt;
  bool _sending = false;
  bool _releasingWriter = false;
  bool _hasMore = false;
  int? _beforeOrdinal;
  String _status = 'idle';
  bool _interrupting = false;
  bool get _isPaused => _status == 'paused';
  bool get _isRunning => _status == 'active';
  String get _taskStatusLabel => switch (_status) {
        'active' => '运行中',
        'paused' => '已暂停',
        'stopped' => '已终止',
        'archived' => '已归档',
        _ => _isDraft ? '新会话' : '空闲',
      };

  bool get _hasComposerContent => _inputCtrl.text.trim().isNotEmpty ||
      _pendingAttachments.isNotEmpty ||
      _pendingMentions.isNotEmpty ||
      _pendingQuotes.isNotEmpty;
  String _title = '';
  String? _error;
  bool _showScrollDown = false;
  String _selectedProvider = 'codex';
  bool _autoApproveCommands = false;
  bool _draftAutoApproveCommands = true;
  bool _changingCommandApproval = false;
  ContextUsageData? _contextUsage;
  List<ScheduledTaskData> _scheduledTasks = const [];
  BranchOrigin? _branchOrigin;
  bool _handoffBannerDismissed = false;
  bool _draftHideNonTextItems = true;
  bool _draftHideNonTextTouched = false;
  bool? _lastSyncedHideNonText;
  final Set<String> _expandedFoldBlocks = <String>{};
  final Set<String> _collapsedFoldBlocks = <String>{};
  String? _selectedModel; // null = host default
  String? _selectedEffort; // null = host default
  bool _userOverrodeModel = false;
  bool _wasHostOnline = false;
  final List<DraftQuote> _pendingQuotes = [];

  static String _quoteBlock(String text) =>
      '<quoted_message>\n$text\n</quoted_message>';

  void _addQuote(String value, String author) {
    if (_isReadOnlyDuplicate) {
      _notifyReadOnly();
      return;
    }
    final text = value.trim();
    if (text.isEmpty || _sending || _restoringDraft) return;
    if (_pendingQuotes.any((quote) => quote.text == text && quote.author == author)) return;
    HapticFeedback.selectionClick();
    setState(() {
      _pendingQuotes.add((author: author, text: text));
      _inputCtrl.value = insertPlaceholderTokens(
        _inputCtrl.value,
        [formatQuotePlaceholder(_pendingQuotes.length)],
      );
    });
    _flushDraft();
  }

  void _removeQuote(DraftQuote quote) {
    if (_sending || _restoringDraft || _interrupting) return;
    final idx = _pendingQuotes.indexOf(quote);
    if (idx < 0) return;
    setState(() {
      _pendingQuotes.removeAt(idx);
      _inputCtrl.value = removeAndRenumberQuoteToken(_inputCtrl.value, idx + 1);
    });
    _flushDraft();
  }

  Future<void> _editQuote(DraftQuote quote) async {
    if (_sending || _restoringDraft) return;
    final draftKey = _draftStorageKey;
    var edited = quote.text;
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('编辑引用'),
        content: TextFormField(
          initialValue: quote.text,
          minLines: 3,
          maxLines: 8,
          onChanged: (text) => edited = text,
          decoration: InputDecoration(labelText: quote.author),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, edited.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (!mounted || _sending || draftKey != _draftStorageKey ||
        value == null || value.isEmpty || value == quote.text) {
      return;
    }
    final index = _pendingQuotes.indexOf(quote);
    if (index < 0) return;
    final updated = (author: quote.author, text: value);
    setState(() {
      if (_pendingQuotes.contains(updated)) {
        _pendingQuotes.removeAt(index);
      } else {
        _pendingQuotes[index] = updated;
      }
    });
    _flushDraft();
  }

  bool _isRouteCurrent = true;
  int _emptyResyncTicks = 0;

  late String _threadId;
  late String _activeHostId;
  late CodexThread _codexThread;
  late bool _isChatGptDraft;
  late bool _isGeminiDraft;
  String? _chatGptConvId;
  String? _geminiConvId;
  String? _geminiResponseId;
  String? _geminiChoiceId;
  String? _activeGeminiMessageId;
  String? _t3DraftModelProvider;
  String get _activeHarnessId {
    if (_isGeminiDraft ||
        _geminiConvId != null ||
        _threadId.startsWith('gemini:')) {
      return 'gemini';
    }
    if (_isChatGptDraft ||
        _chatGptConvId != null ||
        _threadId.startsWith('chatgpt:')) {
      return 'chatgpt';
    }
    if (_threadId.startsWith('t3:') ||
        (_isDraft && _selectedProvider == 't3')) {
      return 't3';
    }
    if (_selectedProvider == 'gemini-cli') return 'gemini-cli';
    if (_selectedProvider == 'antigravity') return 'antigravity';
    if (_selectedProvider == 'gemini') return 'gemini';
    return 'codex';
  }
  bool get _isDraft =>
      _threadId.isEmpty && _chatGptConvId == null && _geminiConvId == null;
  CodexThread? get _owningT3Thread => _threadId.isEmpty || _threadId.startsWith('t3:')
      ? null
      : widget.client.findOwningT3Thread(_activeHostId, _threadId);
  bool get _isReadOnlyDuplicate => _owningT3Thread != null;

  String get _threadMetaId {
    if (_threadId.isNotEmpty) return _threadId;
    if (_chatGptConvId != null && _chatGptConvId!.isNotEmpty) {
      return 'chatgpt:$_chatGptConvId';
    }
    if (_geminiConvId != null &&
        _geminiConvId!.isNotEmpty &&
        _geminiConvId != 'pending') {
      return 'gemini:$_geminiConvId';
    }
    return '';
  }

  bool get _hideNonTextItems {
    final id = _threadMetaId;
    if (id.isEmpty) return _draftHideNonTextItems;
    return widget.client.getThreadMeta(_activeHostId, id).hideNonTextItems ??
        true;
  }

  void _setHideNonTextItems(bool next) {
    _expandedFoldBlocks.clear();
    _collapsedFoldBlocks.clear();
    final id = _threadMetaId;
    if (id.isEmpty) {
      setState(() {
        _draftHideNonTextItems = next;
        _draftHideNonTextTouched = true;
        _lastSyncedHideNonText = next;
      });
      return;
    }
    _lastSyncedHideNonText = next;
    widget.client.setThreadHideNonTextItems(_activeHostId, id, next);
    setState(() {});
  }

  void _toggleFoldBlock(String blockKey, {required bool expand}) {
    setState(() {
      if (expand) {
        _collapsedFoldBlocks.remove(blockKey);
        if (_hideNonTextItems) _expandedFoldBlocks.add(blockKey);
      } else {
        _expandedFoldBlocks.remove(blockKey);
        if (!_hideNonTextItems) _collapsedFoldBlocks.add(blockKey);
      }
    });
  }

  String _formatCompactBlockDuration(int seconds) {
    if (seconds < 60) return '${seconds}s';
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    final s = seconds % 60;
    if (h > 0) return m > 0 ? '${h}h ${m}m' : '${h}h';
    return s > 0 ? '${m}m ${s}s' : '${m}m';
  }

  void _flushDraftHideNonText() {
    if (!_draftHideNonTextTouched) return;
    final id = _threadMetaId;
    if (id.isEmpty) return;
    _draftHideNonTextTouched = false;
    _lastSyncedHideNonText = _draftHideNonTextItems;
    widget.client
        .setThreadHideNonTextItems(_activeHostId, id, _draftHideNonTextItems);
  }

  void _syncModelFromSnapshot(ThreadSnapshotData snap) {
    if (_isDraft || _userOverrodeModel) return;
    if (snap.provider?.isNotEmpty == true) {
      _selectedProvider = snap.provider!;
    }
    if (snap.model?.isNotEmpty == true) {
      _selectedModel = snap.model;
    }
    if (snap.reasoningEffort?.isNotEmpty == true) {
      _selectedEffort = snap.reasoningEffort;
    }
  }

  void _archiveHistory(Iterable<ChatItem> items, {bool immediate = false}) {
    if (_isDraft || _threadId.isEmpty) return;
    final host = widget.client.hosts[_activeHostId];
    final projectName = host?.projects
        .where((p) => p.id == _codexThread.projectId)
        .firstOrNull
        ?.name;
    ChatHistoryStore.shared.recordThread(
      hostId: _activeHostId,
      hostLabel: widget.client.hostShortLabel(_activeHostId),
      threadId: _threadId,
      title: _title.isNotEmpty ? _title : _codexThread.title,
      projectId: _codexThread.projectId,
      projectName: projectName,
      provider: _selectedProvider,
      model: _selectedModel,
      cwd: _codexThread.cwd,
      items: items,
      immediate: immediate,
    );
  }

  void _onClientMetaChanged() {
    if (!mounted) return;
    final onlineNow =
        widget.client.transportForHost(_activeHostId) != ActiveTransport.disconnected;
    final justCameOnline = onlineNow && !_wasHostOnline;
    _wasHostOnline = onlineNow;
    if (justCameOnline && !_isDraft && _threadId.isNotEmpty) {
      unawaited(_silentResync());
    }
    final id = _threadMetaId;
    if (id.isEmpty) return;
    final next =
        widget.client.getThreadMeta(_activeHostId, id).hideNonTextItems ?? true;
    if (next != _lastSyncedHideNonText) {
      _lastSyncedHideNonText = next;
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _threadId = widget.thread.id;
    JarvisControls.of(widget.client).attach(_handlePanel, visibleThread: _visibleThread, actions: _pageActions);
    _codexThread = widget.thread;
    _isChatGptDraft = widget.initialChatGptMode;
    _isGeminiDraft = widget.initialGeminiMode;
    if (_isGeminiDraft) {
      _selectedProvider = 'gemini';
    } else if (_threadId.isEmpty && !_isChatGptDraft) {
      _selectedProvider = 't3';
    }
    _activeHostId = _isChatGptDraft
        ? (widget.client.preferredChatGptHostId(
                currentHostId: widget.thread.hostId) ??
            widget.thread.hostId)
        : _isGeminiDraft
            ? (widget.client.preferredGeminiHostId(
                    currentHostId: widget.thread.hostId) ??
                widget.thread.hostId)
            : widget.thread.hostId;
    _title = widget.thread.title;
    _status = widget.thread.status;
    _branchOrigin = widget.thread.forkedFrom;
    if (_status == 'active') {
      _activeSince = _epochToDateTime(widget.thread.activeSince);
    }
    _lastSyncedHideNonText = _hideNonTextItems;
    _wasHostOnline =
        widget.client.transportForHost(_activeHostId) != ActiveTransport.disconnected;
    widget.client.addListener(_onClientMetaChanged);
    widget.client.addThreadEventListener(_onThreadEvent);
    widget.client.addGeminiDeltaListener(_onGeminiDelta);
    ThreadNotesStore.shared.changes.addListener(_onNotesStoreChanged);
    ThreadNotesStore.favorites.changes.addListener(_onNotesStoreChanged);
    unawaited(_loadThreadAnnotations());
    _scrollCtrl.addListener(_onScroll);
    _inputCtrl.addListener(_onDraftChanged);
    unawaited(_restoreDraft());
    _livenessTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted || _threadId.isEmpty) return;
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
          !_isRouteCurrent) {
        return;
      }
      _queuePollTicks++;
      // Poll queue every 2s when active or items are queued; throttle to 12s (30s in E-ink mode) when idle.
      final idlePollMod = widget.client.einkMode ? 15 : 6;
      if (_status == 'active' ||
          _queuedItems.isNotEmpty ||
          _queuePollTicks % idlePollMod == 0) {
        unawaited(_refreshQueue());
      }
      if (_status == 'active') {
        _emptyResyncTicks = 0;
        // Auto-resync silently if no event arrived for >6s while active (eliminates freeze/missed WS packets)
        if (DateTime.now().difference(_lastEventAt).inSeconds >= 6) {
          unawaited(_silentResync());
        }
        // Only tick the elapsed badge instead of rebuilding the entire ChatScreen every 2s.
        _elapsedTick.value++;
      } else {
        _activeSince = null;
        if (_items.isEmpty &&
            !_loading &&
            !_isDraft &&
            widget.client.transportForHost(_activeHostId) !=
                ActiveTransport.disconnected) {
          _emptyResyncTicks++;
          // Back off after initial checks so idle empty threads don't hammer the bridge forever.
          if (_emptyResyncTicks <= 3 || _emptyResyncTicks % 15 == 0) {
            unawaited(_silentResync());
          }
        }
      }
    });
    if (_isDraft) {
      _loading = false;
      final action = widget.initialAction;
      if (action != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          switch (action) {
            case 'attach':
              _openAttachmentMenu();
              break;
            case 'mention':
              _openMentionPicker();
              break;
            case 'model':
              _openModelEffortSheet();
              break;
            case 'voice':
              _startVoiceInput();
              break;
            case 'focus':
              _focusNode.requestFocus();
              break;
          }
        });
      }
    } else {
      _loadInitial();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _threadId.isNotEmpty) {
      unawaited(_silentResync());
    } else if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      _flushDraft();
    }
  }

  Future<void> _silentResync() async {
    if (_resyncing || _threadId.isEmpty || !mounted) return;
    _resyncing = true;
    try {
      final before = _lastEventAt;
      final snap = await widget.client.subscribeThread(_activeHostId, _threadId);
      if (!mounted || snap.threadId != _threadId) return;
      if (_lastEventAt != before) {
        // Live events arrived while the snapshot was in flight: preserve newer
        // status/activeSince and streaming items, only backfill missed IDs.
        final existingById = {for (final item in _items) item.id: item};
        final hasMissing =
            snap.items.any((item) => !existingById.containsKey(item.id));
        if (!hasMissing) return;
        final preserved = [
          for (final item in snap.items) existingById[item.id] ?? item,
        ];
        setState(() {
          mergeItems(_items, preserved);
          _queuedItems = pendingQueueItems(_items, _queuedItems);
          if (!_paged) {
            _hasMore = snap.more;
            _beforeOrdinal = snap.before;
          }
        });
        _archiveHistory(_items);
        return;
      }
      _applyResyncSnapshot(snap);
    } catch (_) {
    } finally {
      _resyncing = false;
    }
  }

  Future<void> _refreshQueue({bool force = false}) async {
    if (!mounted || _isDraft || _geminiConvId != null || _chatGptConvId != null ||
        !_queueSupported || _queueLoading || _sending || _startingQueuedItem) {
      return;
    }
    if (!force && _queueCheckedAt != null &&
        DateTime.now().difference(_queueCheckedAt!) < const Duration(seconds: 4)) {
      return;
    }
    _queueLoading = true;
    _queueCheckedAt = DateTime.now();
    final threadId = _threadId;
    final hostId = _activeHostId;
    final revision = _queueRevision;
    try {
      final result = await widget.client.request(hostId, 'thread.queue', {'threadId': threadId},
          timeout: const Duration(seconds: 8));
      if (!mounted || threadId != _threadId || hostId != _activeHostId ||
          _sending || revision != _queueRevision) {
        return;
      }
      final items = ((result['items'] as List?) ?? []).whereType<Map>()
          .map((item) => ChatItem.fromJson(Map<String, dynamic>.from(item))).toList();
      final next = pendingQueueItems(_items, items);
      final canStart = result['canStart'] == true;
      final canSteer = result['canSteer'] == true;
      final canCancel = result['canCancel'] == true;
      final canWait = result['canWait'] == true;
      if (next.isEmpty && _queuedItems.isEmpty && _waitingQueueId == null &&
          canStart == _queueCanStart && canSteer == _queueCanSteer && canCancel == _queueCanCancel) {
        return;
      }
      setState(() {
        _queuedItems = next;
        _queueCanStart = canStart;
        _queueCanSteer = canSteer;
        _queueCanCancel = canCancel;
        _queueCanWait = canWait;
        if (_waitingQueueId != next.firstOrNull?.id) _waitingQueueId = null;
      });
      if (_waitingQueueId != null && canStart &&
          _queueRetryDelay?.isActive != true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          ModalRoute.of(context)?.isCurrent == true) {
        unawaited(_continueQueue(next.first));
      }
    } catch (e) {
      if (e.toString().contains('操作不受支持')) _queueSupported = false;
    } finally {
      _queueLoading = false;
    }
  }

  Future<void> _continueQueue(ChatItem item) async {
    if (_startingQueuedItem || _sending || !item.id.startsWith('queue-')) return;
    final threadId = _threadId;
    final hostId = _activeHostId;
    setState(() {
      _startingQueuedItem = true;
      _waitingQueueId = null;
      _queueRevision++;
    });
    try {
      final result = await widget.client.request(hostId, 'thread.queueStart', {
        'threadId': threadId,
        'queueId': item.id.substring('queue-'.length),
      }, timeout: const Duration(seconds: 55));
      if (result['delivery'] == 'waiting' && mounted && threadId == _threadId && hostId == _activeHostId) {
        _waitForQueue(item);
      }
    } catch (error) {
      if (mounted && threadId == _threadId && hostId == _activeHostId) {
        // Earlier bridges reported a confirmed writer conflict as an error.
        if (error.toString().contains('桌面 Codex 正占用此会话')) {
          _waitForQueue(item);
          return;
        }
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error.toString().replaceFirst('Exception: ', '')),
        ));
      }
    } finally {
      if (mounted) {
        setState(() => _startingQueuedItem = false);
        if (threadId == _threadId && hostId == _activeHostId) {
          unawaited(_silentResync());
          unawaited(_refreshQueue(force: true));
        }
      }
    }
  }

  void _waitForQueue(ChatItem item) {
    setState(() {
      _waitingQueueId = item.id;
      _queueRetryDelay?.cancel();
      _queueRetryDelay = Timer(const Duration(seconds: 10), () {
        if (_waitingQueueId == item.id) unawaited(_refreshQueue(force: true));
      });
    });
  }

  Future<void> _cancelQueuedItem(ChatItem item) async {
    if (_startingQueuedItem || !item.id.startsWith('queue-')) return;
    final threadId = _threadId;
    final hostId = _activeHostId;
    setState(() {
      _startingQueuedItem = true;
      _queueRevision++;
    });
    try {
      await widget.client.request(hostId, 'thread.queueCancel', {
        'threadId': threadId,
        'queueId': item.id.substring('queue-'.length),
      }, timeout: const Duration(seconds: 20));
      if (mounted && threadId == _threadId && hostId == _activeHostId) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已取消排队消息'), duration: Duration(seconds: 2)),
        );
      }
    } catch (error) {
      if (mounted && threadId == _threadId && hostId == _activeHostId) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error.toString().replaceFirst('Exception: ', '')),
        ));
      }
    } finally {
      if (mounted) {
        setState(() => _startingQueuedItem = false);
        if (threadId == _threadId && hostId == _activeHostId) {
          unawaited(_silentResync());
          unawaited(_refreshQueue(force: true));
        }
      }
    }
  }

  Widget _queueAction(ChatItem item) {
    if (_waitingQueueId == item.id) {
      return _miniQueueChip(
        label: '等待空闲 · 取消',
        color: const Color(0xFFFBBF24),
        onTap: () => setState(() => _waitingQueueId = null),
      );
    }
    final canAct = _queueCanSteer || _queueCanStart || _queueCanWait;
    final label = _startingQueuedItem
        ? '处理中…'
        : _queueCanSteer
            ? '立即插话'
            : (_queueCanStart ? '继续队列' : '空闲后继续');
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (canAct)
          _miniQueueChip(
            label: label,
            color: _queueCanSteer ? const Color(0xFF34D399) : const Color(0xFF818CF8),
            onTap: _startingQueuedItem
                ? null
                : () {
                    if (_queueCanSteer || _queueCanStart) {
                      unawaited(_continueQueue(item));
                    } else {
                      _waitForQueue(item);
                    }
                  },
          ),
        if (_queueCanCancel) ...[
          const SizedBox(width: 6),
          _miniQueueChip(
            label: '取消',
            color: const Color(0xFF94A3B8),
            onTap: _startingQueuedItem ? null : () => unawaited(_cancelQueuedItem(item)),
          ),
        ],
      ],
    );
  }

  Widget _miniQueueChip({
    required String label,
    required Color color,
    VoidCallback? onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: color.withValues(alpha: 0.35), width: 0.7),
        ),
        child: Text(
          label,
          style: TextStyle(color: color, fontSize: 10.5, fontWeight: FontWeight.w500),
        ),
      ),
    );
  }

  DateTime? _epochToDateTime(int? epoch) {
    if (epoch == null || epoch <= 0) return null;
    final ms = epoch > 1000000000000 ? epoch : epoch * 1000;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  void _applyResyncSnapshot(ThreadSnapshotData snap) {
    _lastEventAt = DateTime.now();
    setState(() {
      _title = snap.title;
      _status = snap.status;
      _error = null;
      _autoApproveCommands = snap.autoApproveCommands;
      _scheduledTasks = snap.scheduledTasks;
      if (snap.contextUsage != null) _contextUsage = snap.contextUsage;
      if (snap.forkedFrom != null) _branchOrigin = snap.forkedFrom;
      if (_status == 'active') {
        _activeSince = _epochToDateTime(snap.activeSince) ?? _activeSince;
      } else {
        _activeSince = null;
      }
      mergeItems(_items, snap.items);
      _syncModelFromSnapshot(snap);
      _queuedItems = pendingQueueItems(_items, _queuedItems);
      _prompts
        ..clear()
        ..addAll(snap.prompts);
      if (!_paged) {
        _hasMore = snap.more;
        _beforeOrdinal = snap.before;
      }
    });
    _archiveHistory(_items);
  }

  @override
  void dispose() {
    JarvisControls.of(widget.client).detach(_handlePanel);
    WidgetsBinding.instance.removeObserver(this);
    _livenessTimer?.cancel();
    _elapsedTick.dispose();
    _queueRetryDelay?.cancel();
    widget.client.removeListener(_onClientMetaChanged);
    widget.client.removeThreadEventListener(_onThreadEvent);
    widget.client.removeGeminiDeltaListener(_onGeminiDelta);
    ThreadNotesStore.shared.changes.removeListener(_onNotesStoreChanged);
    ThreadNotesStore.favorites.changes.removeListener(_onNotesStoreChanged);
    if (_threadId.isNotEmpty) {
      ChatHistoryStore.shared.flushThread(_activeHostId, _threadId);
      final fb = FloatingBallService.of(widget.client);
      if (fb.activeChatKey == '$_activeHostId::$_threadId') {
        fb.activeChatKey = null;
      }
      unawaited(widget.client.unsubscribeThread(_activeHostId, _threadId));
    }
    _scrollCtrl.dispose();
    _flushDraft();
    _inputCtrl.removeListener(_onDraftChanged);
    _inputCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  // With reverse: true, offset 0.0 IS the very bottom (newest message)!
  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    if (_referenceMode) return;
    final pos = _scrollCtrl.position;
    final shouldShow = pos.pixels > 24;
    if (shouldShow) {
      _reading ??= List.of(_items);
    } else {
      _reading = null;
    }
    if (shouldShow != _showScrollDown) {
      setState(() => _showScrollDown = shouldShow);
    }
    // Auto-load older messages when scrolling/pulling toward the oldest edge (no button tap needed).
    if (_hasMore && !_loadingOlder && _beforeOrdinal != null && _threadId.isNotEmpty) {
      final nearOldest = pos.maxScrollExtent > 0
          ? pos.pixels >= pos.maxScrollExtent - 200
          : pos.pixels > 16;
      final retryReady = _lastOlderErrorAt == null ||
          DateTime.now().difference(_lastOlderErrorAt!).inSeconds >= 3;
      if (nearOldest && retryReady) {
        unawaited(_loadOlder());
      }
    }
  }

  bool get _panelVisible => mounted && ModalRoute.of(context)?.isCurrent == true &&
      !(Scaffold.maybeOf(context)?.isDrawerOpen ?? false);

  String? _visibleThread() => _panelVisible && _threadId.isNotEmpty
      ? widget.client.threadMetaKey(_activeHostId, _threadId)
      : null;

  String _foldActivity(bool hide) {
    if (_hideNonTextItems != hide || _expandedFoldBlocks.isNotEmpty || _collapsedFoldBlocks.isNotEmpty) {
      _setHideNonTextItems(hide);
    }
    return hide ? '过程记录已按段折叠。' : '过程记录都展开了。';
  }

  PageAction _foldAction(bool hide) {
    final verb = hide ? '折叠' : '展开';
    return PageAction('${verb}非文字内容', () => _foldActivity(hide), aliases: [
      for (final what in ['非文字内容','非文字消息','非文字消息内容','非文本消息','非文本内容','过程记录','工具调用','全部过程记录']) ...[
        '$verb$what', '把$what$verb',
        if (hide) '把${what}折叠起来',
      ],
      if (hide) ...['折叠非文字内容（仅保留最新动静）','收起过程记录','只看文字','折叠全部非文字消息'],
      if (!hide) '显示全部过程记录',
    ]);
  }

  Iterable<PageAction> _pageActions() sync* {
    if (!_panelVisible) return;
    yield _foldAction(true);
    yield _foldAction(false);
    yield PageAction('查看折叠状态', () {
      if (_expandedFoldBlocks.isNotEmpty) return '默认折叠，有${_expandedFoldBlocks.length}段单独展开了。';
      if (_collapsedFoldBlocks.isNotEmpty) return '默认展开，有${_collapsedFoldBlocks.length}段单独收起来了。';
      return _hideNonTextItems ? '过程记录已按段折叠。' : '过程记录都展开着。';
    }, aliases: const ['现在折叠了吗','过程记录折叠了吗']);
    final usage = _contextUsage;
    if (usage != null) {
      yield PageAction('查看上下文用量', () => '上下文用了百分之${usage.percent}，上限是${usage.limit}。',
        aliases: const ['上下文用了多少']);
    }
    final owner = _owningT3Thread;
    if (owner != null) {
      yield PageAction('打开T3', () {
        _openOwningT3Thread(owner);
        return '正在切到接管这个对话的T3。';
      });
    } else if (_canTakeOver && widget.client.hosts[_activeHostId]?.online == true &&
        HarnessRegistry.classifyThread(threadId: _threadId, provider: _codexThread.provider, cwd: _codexThread.cwd).id == HarnessRegistry.codex.id) {
      yield PageAction('由T3接管对话', _runTakeover, target: _visibleThread(),
        aliases: const ['让T3接管当前对话','T3接管当前会话','让T3接管这个会话','让T三接管当前对话'],
        confirmation: '${_status == "active" ? "任务还在跑。" : ""}要让T3接管${widget.client.hostShortLabel(_activeHostId)}上的$_title，原窗口会变成只读');
    }
    yield* StatsScreen.navigation(context, widget.client);
  }

  Future<String?> _handlePanel(PanelCommand cmd) async {
    if (!_panelVisible) return null;
    switch (cmd.action) {
      case PanelAction.location:
        return _isDraft ? '新会话草稿。' : '${widget.client.hostShortLabel(_activeHostId)}，$_title。';
      case PanelAction.readDraft:
        final text = _inputCtrl.text.trim();
        return text.isEmpty ? '输入框为空。' : String.fromCharCodes(text.runes.take(180));
      case PanelAction.latest:
      case PanelAction.oldest:
      case PanelAction.up:
      case PanelAction.down:
        if (!_scrollCtrl.hasClients) return '尚无可滚动的消息。';
        final p = _scrollCtrl.position;
        final step = p.viewportDimension * .85;
        // Chat uses a reversed list: older messages have larger offsets.
        final target = switch (cmd.action) {
          PanelAction.latest => p.minScrollExtent,
          PanelAction.oldest => p.maxScrollExtent,
          PanelAction.up => p.pixels + step,
          _ => p.pixels - step,
        };
        final offset = target.clamp(p.minScrollExtent, p.maxScrollExtent).toDouble();
        if (offset == p.pixels) return '已到边界。';
        _scrollCtrl.jumpTo(offset);
        return '已滚动。';
      case PanelAction.threads:
        _openQuickThreadSwitch();
        return '已打开会话列表。';
      case PanelAction.tools:
        _openComposerToolsSheet();
        return '已打开工具菜单。';
      case PanelAction.models:
        _openModelEffortSheet();
        return '已请求打开模型选择。';
      case PanelAction.attachments:
        _openAttachmentMenu();
        return '已打开附件菜单。';
      case PanelAction.running:
        _openRunningTasksSheet();
        return '已打开运行面板。';
      default:
        return null;
    }
  }

  void _scrollToLatest({bool animated = true}) {
    _scrollToHighlightToken++;
    if (_referenceMode) {
      setState(() {
        _referenceMode = false;
        _highlightedItemId = null;
        _sourceResource = null;
        _highlightedExcerpt = null;
        _reading = null;
        _paged = false;
        _showScrollDown = false;
      });
      unawaited(_loadInitial());
      return;
    }
    if (mounted && (_reading != null || _highlightedItemId != null)) {
      setState(() {
        _reading = null;
        _highlightedItemId = null;
        _sourceResource = null;
        _highlightedExcerpt = null;
        _showScrollDown = false;
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      if (animated) {
        _scrollCtrl.animateTo(
          0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      } else {
        _scrollCtrl.jumpTo(0);
      }
    });
  }

  Future<void> _loadInitial() async {
    final cached = widget.client.getCachedSnapshot(_activeHostId, _threadId);
    if (cached != null) {
      setState(() {
        _title = cached.title;
        _status = cached.status;
        if (_status == 'active') {
          _activeSince = _epochToDateTime(cached.activeSince) ?? _activeSince;
        } else {
          _activeSince = null;
        }
        _autoApproveCommands = cached.autoApproveCommands;
        _scheduledTasks = cached.scheduledTasks;
        _contextUsage = cached.contextUsage;
        if (cached.forkedFrom != null) _branchOrigin = cached.forkedFrom;
        _items
          ..clear()
          ..addAll(cached.items);
        _prompts
          ..clear()
          ..addAll(cached.prompts);
        _hasMore = cached.more;
        _beforeOrdinal = cached.before;
        _loading = false;
        _error = null;
      });
      _scrollToLatest(animated: false);
    } else {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      ThreadSnapshotData snap;
      try {
        snap = await widget.client.subscribeThread(_activeHostId, _threadId);
      } catch (_) {
        if (!mounted) return;
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (!mounted) return;
        snap = await widget.client.subscribeThread(_activeHostId, _threadId);
      }
      if (!mounted) return;
      setState(() {
        _title = snap.title;
        _status = snap.status;
        if (_status == 'active') {
          _activeSince = _epochToDateTime(snap.activeSince) ?? _activeSince;
        } else {
          _activeSince = null;
        }
        _autoApproveCommands = snap.autoApproveCommands;
        if (snap.contextUsage != null) _contextUsage = snap.contextUsage;
        if (snap.forkedFrom != null) _branchOrigin = snap.forkedFrom;
        _syncModelFromSnapshot(snap);
        _items
          ..clear()
          ..addAll(snap.items);
        _prompts
          ..clear()
          ..addAll(snap.prompts);
        _hasMore = snap.more;
        _beforeOrdinal = snap.before;
        _loading = false;
        _error = null;
      });
      _archiveHistory(_items);
      if (!_initialAnchorHandled && widget.initialAnchorId != null) {
        _initialAnchorHandled=true;
        if (await _openAnchor(snap.items)) return;
        if (!mounted) return;
      }
      _scrollToLatest(animated: false);
      unawaited(_refreshQueue(force: true));
    } catch (e) {
      if (!mounted) return;
      if (cached != null) {
        // Keep instant cached view visible while _livenessTimer retries silently.
        return;
      }
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _jumpToNoteAnchor(ThreadNote note) async {
    final targetId = (note.sourceItemId ?? '').trim();
    final targetExcerpt = (note.sourceExcerpt ?? '').trim();
    if (targetId.isEmpty && targetExcerpt.isEmpty) return;
    await _openAnchor(
      _items,
      anchorId: targetId.isEmpty ? null : targetId,
      anchorOrdinal: note.sourceOrdinal,
      anchorExcerpt: targetExcerpt.isEmpty ? null : targetExcerpt,
    );
  }

  Future<void> _locateQuote(String text, {ChatItem? reply, int? number}) async {
    _unfocus();
    final timeline = _reading ?? _items;
    final replyIndex = reply == null ? -1 : timeline.indexWhere((e) => e.id == reply.id);
    final found = await _openAnchor(
      replyIndex < 0 ? timeline : timeline.sublist(0, replyIndex),
      anchorId: '',
      anchorExcerpt: text,
      fromQuote: true,
    );
    if (!found && mounted) {
      _showTextSelectionSheet(text, title: number == null ? '引用' : '引用 $number');
    }
  }

  Future<bool> _openAnchor(
    List<ChatItem> items, {
    String? anchorId,
    int? anchorOrdinal,
    int? pageCursor,
    String? anchorExcerpt,
    ThreadResource? resource,
    bool fromQuote = false,
  }) async {
    final id = (anchorId ?? widget.initialAnchorId ?? '').trim();
    final ordinal = fromQuote ? null : anchorOrdinal ?? widget.initialAnchorOrdinal;
    final excerpt = (anchorExcerpt ?? widget.initialAnchorExcerpt ?? '').trim();
    if (id.isEmpty && excerpt.isEmpty) return false;
    var page = List<ChatItem>.of(items);
    var more = _hasMore;
    var before = _beforeOrdinal;

    final quote = fromQuote ? QuoteMatch(excerpt) : null;
    int findIndex(List<ChatItem> list) {
      if (quote != null) return list.lastIndexWhere(quote.matches);
      if (id.isNotEmpty) {
        final byId = list.indexWhere((item) => item.id == id);
        if (byId >= 0) return byId;
      }
      if (excerpt.isNotEmpty) {
        final needle = excerpt.length > 80 ? excerpt.substring(0, 80) : excerpt;
        final byText = list.indexWhere((item) => item.text.contains(needle));
        if (byText >= 0) return byText;
      }
      return -1;
    }

    var index = findIndex(page);
    if (index < 0 && (pageCursor != null || ordinal != null)) {
      try {
        final result = await widget.client
            .loadOlder(_activeHostId, _threadId, pageCursor ?? (ordinal! + 1));
        page = ((result['items'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => ChatItem.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        more = result['more'] == true;
        before = (result['before'] as num?)?.toInt();
        index = findIndex(page);
      } catch (_) {}
    }
    // Page backwards a bounded number of times if the message is older and ordinal is absent.
    var attempts = 0;
    while (index < 0 && more && before != null && attempts < 5 && mounted) {
      attempts++;
      try {
        final result =
            await widget.client.loadOlder(_activeHostId, _threadId, before);
        final older = ((result['items'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => ChatItem.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        if (older.isEmpty) break;
        final seen = page.map((e) => e.id).toSet();
        page = [...older.where((e) => !seen.contains(e.id)), ...page];
        more = result['more'] == true;
        final nextBefore = (result['before'] as num?)?.toInt();
        if (nextBefore == before) break;
        before = nextBefore;
        index = findIndex(page);
      } catch (_) {
        break;
      }
    }
    if (!mounted) return false;
    if (index < 0 && fromQuote) return false;
    if (index < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未找到引用消息，已显示最新位置')),
      );
      return false;
    }
    final matchedItem = page[index];
    final merged = mergeAnchorPage(_items, page);
    final token = ++_scrollToHighlightToken;
    if (merged.contiguous) {
      // Never truncate newer or ongoing live items when jumping to a quote/anchor!
      setState(() {
        _referenceMode = false;
        _highlightedItemId = matchedItem.id;
        _sourceResource = resource;
        _sourceFlashId++;
        if (resource != null) _expandedTools.add(matchedItem.id);
        _highlightedExcerpt = excerpt.isEmpty ? null : excerpt;
        if (merged.items.length > _items.length) {
          _items
            ..clear()
            ..addAll(merged.items);
          _hasMore = more;
          _beforeOrdinal = before;
          _paged = true;
        }
        _reading = null;
        _showScrollDown = true;
      });
      _scheduleScrollToHighlighted(token, attemptsLeft: 8);
    } else {
      // Truly disconnected older window: still show the full fetched page
      // instead of slicing off messages after the matched item.
      setState(() {
        _referenceMode = true;
        _highlightedItemId = matchedItem.id;
        _sourceResource = resource;
        _sourceFlashId++;
        if (resource != null) _expandedTools.add(matchedItem.id);
        _highlightedExcerpt = excerpt.isEmpty ? null : excerpt;
        _reading = merged.items;
        _hasMore = more;
        _beforeOrdinal = before;
        _paged = true;
        _showScrollDown = true;
      });
      _scheduleScrollToHighlighted(token, attemptsLeft: 8);
    }
    return true;
  }

  void _scheduleScrollToHighlighted(int token, {int attemptsLeft = 8}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || token != _scrollToHighlightToken || !_scrollCtrl.hasClients) {
        return;
      }
      final ctx = _highlightedItemKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.35,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
        return;
      }
      if (attemptsLeft <= 0) return;
      final totalRows = _lastRenderedRowCount;
      final targetRow = _lastHighlightedRowIndex;
      if (totalRows <= 1 || targetRow < 0) return;
      final maxExtent = _scrollCtrl.position.maxScrollExtent;
      if (maxExtent <= 0) return;
      // reverse: true -> row 0 (oldest) is near maxScrollExtent, last row (newest) is 0.
      final ratio = ((totalRows - 1 - targetRow) / (totalRows - 1)).clamp(0.0, 1.0);
      final targetOffset = (maxExtent * ratio).clamp(0.0, maxExtent);
      if ((targetOffset - _scrollCtrl.position.pixels).abs() > 1.0) {
        _scrollCtrl.jumpTo(targetOffset);
      }
      _scheduleScrollToHighlighted(token, attemptsLeft: attemptsLeft - 1);
    });
  }

  Future<void> _loadOlder() async {
    if (_loadingOlder || !_hasMore || _beforeOrdinal == null || _threadId.isEmpty) return;
    setState(() {
      _loadingOlder = true;
      _olderLoadFailed = false;
    });
    try {
      final res = await widget.client
          .loadOlder(_activeHostId, _threadId, _beforeOrdinal!);
      if (!mounted) return;
      final older = ((res['items'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => ChatItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      final existingIds = (_referenceMode ? _reading! : _items).map((e) => e.id).toSet();
      final uniqueOlder = older.where((e) => !existingIds.contains(e.id));
      _lastOlderErrorAt = null;
      setState(() {
        if(!_referenceMode)_items.insertAll(0, uniqueOlder);
        _reading?.insertAll(0, uniqueOlder);
        _paged = true;
        _hasMore = res['more'] == true;
        _beforeOrdinal =
            (res['before'] is num) ? (res['before'] as num).toInt() : null;
        _loadingOlder = false;
        _olderLoadFailed = false;
      });
    } catch (e) {
      _lastOlderErrorAt = DateTime.now();
      if (mounted) {
        setState(() {
          _loadingOlder = false;
          _olderLoadFailed = true;
          _error = '加载历史消息失败，请重试: $e';
        });
      }
    }
  }

  void _onGeminiDelta(
      String hostId, String messageId, Map<String, dynamic> delta) {
    if (!mounted ||
        hostId != _activeHostId ||
        _activeGeminiMessageId == null ||
        messageId != _activeGeminiMessageId) {
      return;
    }
    final reply = (delta['reply'] ?? '').toString();
    final thoughts = (delta['thoughts'] ?? '').toString();
    if (reply.isEmpty && thoughts.isEmpty) return;
    final streamId = 'gem-stream-$messageId';
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    setState(() {
      final idx = _items.indexWhere((e) => e.id == streamId);
      final prevTs = idx >= 0 ? _items[idx].createdAt : 0;
      final updated = ChatItem(
        id: streamId,
        kind: 'assistant',
        text: reply,
        detail: thoughts.isNotEmpty ? thoughts : null,
        status: 'streaming',
        createdAt: prevTs > 0 ? prevTs : nowSec,
      );
      if (idx >= 0) {
        _items[idx] = updated;
      } else {
        _items.add(updated);
      }
    });
    _scrollToLatest();
  }

  void _beginGeminiTurn(String messageId) {
    if (!mounted) return;
    setState(() {
      _activeGeminiMessageId = messageId;
      _status = 'active';
      _activeSince = DateTime.now();
    });
  }

  void _applyGeminiResult(
      Map<String, dynamic> response, String messageId, String prompt) {
    if (!mounted) return;
    final streamId = 'gem-stream-$messageId';
    final status = response['status'];
    final interrupted = status == 'paused' || status == 'stopped';
    final conversationId = (response['conversationId'] ?? '').toString();
    final reply = (response['reply'] ?? '').toString();
    final thoughts = (response['thoughts'] ?? '').toString();
    if (!interrupted && _geminiConvId == null &&
        conversationId.isEmpty && reply.isEmpty) {
      throw Exception('未收到 Gemini 网页版回复，请检查登录状态');
    }
    setState(() {
      if (conversationId.isNotEmpty) {
        _geminiConvId = conversationId;
      }
      if (response['responseId']?.toString().isNotEmpty == true) {
        _geminiResponseId = response['responseId'].toString();
      }
      if (response['choiceId']?.toString().isNotEmpty == true) {
        _geminiChoiceId = response['choiceId'].toString();
      }
      _status = interrupted ? status as String : 'idle';
      _activeSince = null;
      if ((_title.isEmpty || _title == '新对话' || _title == '新 Gemini 对话') &&
          prompt.isNotEmpty) {
        _title = prompt.runes.length > 36
            ? '${String.fromCharCodes(prompt.runes.take(36))}…'
            : prompt;
      }
      final index = _items.indexWhere((item) => item.id == streamId);
      if (reply.isNotEmpty || thoughts.isNotEmpty || !interrupted) {
        final item = ChatItem(
          id: streamId,
          kind: 'assistant',
          text: reply.isEmpty && !interrupted ? '（Gemini 未返回文本内容）' : reply,
          detail: thoughts.isEmpty ? null : thoughts,
          status: interrupted ? 'interrupted' : 'completed',
          createdAt: index >= 0 ? _items[index].createdAt : 0,
        );
        if (index < 0) {
          _items.add(item);
        } else {
          _items[index] = item;
        }
      } else if (index >= 0) {
        _items[index] = _items[index].copyWith(status: 'interrupted');
      }
    });
    if (_geminiConvId != null) _flushDraftHideNonText();
    _scrollToLatest();
  }

  void _onThreadEvent(
      String hostId, String threadId, Map<String, dynamic> event) {
    if (!mounted || hostId != _activeHostId || _threadId.isEmpty || threadId != _threadId) return;
    _lastEventAt = DateTime.now();
    final kind = event['kind'];

    if (kind == 'queue.changed') {
      unawaited(_refreshQueue(force: true));
      return;
    }

    if (kind == 'resync' && event['thread'] is Map) {
      if (!mounted) return;
      final t = Map<String, dynamic>.from(event['thread'] as Map);
      final items = ((t['items'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => ChatItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      final prompts = ((t['prompts'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => PromptRequest.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      final scheduledTasks = ((t['scheduledTasks'] as List?) ?? const [])
          .map(ScheduledTaskData.fromJson)
          .whereType<ScheduledTaskData>()
          .toList();
      _applyResyncSnapshot(ThreadSnapshotData(
        hostId: hostId,
        threadId: (t['id'] ?? _threadId).toString(),
        cwd: (t['cwd'] ?? _codexThread.cwd).toString(),
        projectId: t['projectId']?.toString() ?? _codexThread.projectId,
        title: (t['title'] ?? _title).toString(),
        status: (t['status'] ?? _status).toString(),
        activeSince: (t['activeSince'] is num) ? (t['activeSince'] as num).toInt() : null,
        provider: t['provider']?.toString(),
        model: t['model']?.toString(),
        reasoningEffort: t['reasoningEffort']?.toString(),
        autoApproveCommands: t['autoApproveCommands'] == true,
        items: items,
        prompts: prompts,
        scheduledTasks: scheduledTasks,
        more: t['more'] == true,
        before: (t['before'] is num) ? (t['before'] as num).toInt() : null,
      ));
      return;
    }

    if (kind == 'commandApproval') {
      if (mounted) setState(() => _autoApproveCommands = event['enabled'] == true);
      return;
    }

    if (kind == 'status') {
      final next = (event['status'] ?? 'idle').toString();
      if (mounted && next != _status) {
        setState(() {
          _status = next;
          if (next == 'active') {
            final rawSince = event['activeSince'];
            final serverSince = rawSince is num ? _epochToDateTime(rawSince.toInt()) : null;
            _activeSince = serverSince ?? _activeSince;
          } else {
            _activeSince = null;
          }
        });
      }
      return;
    }

    if (kind == 'prompt' && event['prompt'] is Map) {
      final p =
          PromptRequest.fromJson(Map<String, dynamic>.from(event['prompt'] as Map));
      if (mounted) {
        setState(() {
          _prompts.removeWhere((e) => e.id == p.id);
          _prompts.add(p);
        });
      }
      return;
    }

    if (kind == 'prompt.resolved') {
      final pid = event['promptId']?.toString();
      if (mounted && pid != null) {
        setState(() => _prompts.removeWhere((e) => e.id == pid));
      }
      return;
    }

    if (kind == 'item' && event['item'] is Map) {
      final incoming =
          ChatItem.fromJson(Map<String, dynamic>.from(event['item'] as Map));
      if (!mounted) return;
      setState(() {
        mergeItems(_items, [incoming]);
        _queuedItems = pendingQueueItems(_items, _queuedItems);
      });
      _archiveHistory([incoming]);
      return;
    }

    if (kind == 'delta') {
      final itemId = (event['itemId'] ?? '').toString();
      final delta = (event['delta'] ?? '').toString();
      final itemKind = (event['itemKind'] ?? 'assistant').toString();
      if (itemId.isEmpty || delta.isEmpty || !mounted) return;
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      setState(() {
        final idx = _items.indexWhere((e) => e.id == itemId);
        if (idx >= 0) {
          _items[idx] = _items[idx].copyWith(
            text: _items[idx].text + delta,
            status: 'streaming',
            createdAt: _items[idx].createdAt > 0 ? _items[idx].createdAt : nowSec,
          );
        } else {
          _items.add(ChatItem(
            id: itemId,
            kind: itemKind,
            text: delta,
            status: 'streaming',
            createdAt: nowSec,
          ));
        }
      });
    }
  }

  String _guessMime(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.pdf')) return 'application/pdf';
    return 'application/octet-stream';
  }

  Future<void> _pickFromGallery() async {
    Navigator.pop(context);
    try {
      final remaining = 10 - _pendingAttachments.length;
      if (remaining <= 0) {
        if (mounted) setState(() => _error = '最多添加 10 个附件');
        return;
      }
      final files = await _imagePicker.pickMultiImage(imageQuality: 88);
      if (files.isEmpty || !mounted) return;
      final added = <PendingAttachment>[];
      int skipped = 0;
      for (final f in files.take(remaining)) {
        final len = await f.length();
        if (len <= 0 || len > 15 * 1024 * 1024) {
          skipped++;
          continue;
        }
        final bytes = await f.readAsBytes();
        added.add(PendingAttachment(
          kind: 'image',
          name: f.name,
          mime: _guessMime(f.name),
          bytes: bytes,
        ));
      }
      if (added.isNotEmpty) _addFiles(added);
      if (mounted && (skipped > 0 || files.length > remaining)) {
        setState(() => _error = '已添加 ${added.length} 张图片，其余超过数量或 15MB 限制');
      }
    } catch (e) {
      if (mounted) setState(() => _error = '选择图片失败: $e');
    }
  }

  Future<void> _takePhoto() async {
    Navigator.pop(context);
    try {
      if (_pendingAttachments.length >= 10) {
        if (mounted) setState(() => _error = '最多添加 10 个附件');
        return;
      }
      final f = await _imagePicker.pickImage(
          source: ImageSource.camera, imageQuality: 88);
      if (f == null || !mounted) return;
      final len = await f.length();
      if (len <= 0 || len > 15 * 1024 * 1024) {
        if (mounted) setState(() => _error = '照片为空或超过 15MB 限制');
        return;
      }
      final bytes = await f.readAsBytes();
      _addFiles([PendingAttachment(kind: 'image', name: f.name,
          mime: _guessMime(f.name), bytes: bytes)]);
    } catch (e) {
      if (mounted) setState(() => _error = '拍照失败: $e');
    }
  }

  Future<void> _pickFiles() async {
    Navigator.pop(context);
    try {
      final remaining = 10 - _pendingAttachments.length;
      if (remaining <= 0) {
        if (mounted) setState(() => _error = '最多添加 10 个附件');
        return;
      }
      final res = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: false,
      );
      if (res == null || res.files.isEmpty || !mounted) return;
      final added = <PendingAttachment>[];
      for (final f in res.files.take(remaining)) {
        if (f.size > 15 * 1024 * 1024) {
          if (mounted) setState(() => _error = '文件 ${f.name} 超过 15MB 限制');
          continue;
        }
        List<int>? bytes = f.bytes;
        if (bytes == null && f.path != null) {
          final file = File(f.path!);
          if (await file.length() > 15 * 1024 * 1024) {
            if (mounted) setState(() => _error = '文件 ${f.name} 超过 15MB 限制');
            continue;
          }
          bytes = await file.readAsBytes();
        }
        if (bytes == null || bytes.isEmpty) continue;
        if (bytes.length > 15 * 1024 * 1024) {
          if (mounted) setState(() => _error = '文件 ${f.name} 超过 15MB 限制');
          continue;
        }
        final mime = _guessMime(f.name);
        final isImg = mime.startsWith('image/');
        added.add(PendingAttachment(
          kind: isImg ? 'image' : 'file',
          name: f.name,
          mime: mime,
          bytes: bytes,
        ));
      }
      if (added.isNotEmpty) _addFiles(added);
      if (mounted && added.length < res.files.length) setState(() => _error = '已添加 ${added.length} 个附件，其余超过数量或大小限制，或无法读取');
    } catch (e) {
      if (mounted) setState(() => _error = '选择文件失败: $e');
    }
  }

  void _unfocus() => FocusManager.instance.primaryFocus?.unfocus();

  void _openAttachmentMenu() {
    _unfocus();
    HapticFeedback.lightImpact();
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF141416),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFF3A3A3C),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  _attachAction(
                    icon: Icons.photo_library_outlined,
                    label: '相册图片',
                    onTap: _pickFromGallery,
                  ),
                  const SizedBox(width: 12),
                  _attachAction(
                    icon: Icons.camera_alt_outlined,
                    label: '拍照',
                    onTap: _takePhoto,
                  ),
                  const SizedBox(width: 12),
                  _attachAction(
                    icon: Icons.attach_file_rounded,
                    label: '选择文件',
                    onTap: _pickFiles,
                  ),
                ],
              ),
              if (Platform.isAndroid) ...[
                const SizedBox(height: 12),
                Row(children: [
                  _attachAction(icon: Icons.collections_outlined, label: '最近图片', onTap: () => _recent()),
                  const SizedBox(width: 12),
                  _attachAction(icon: Icons.videocam_outlined, label: '录像', onTap: () => _capture('video')),
                  const SizedBox(width: 12),
                  _attachAction(icon: Icons.mic_none, label: '录音', onTap: () => _capture('audio')),
                ]),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _attachAction({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16),
          decoration: BoxDecoration(
            color: const Color(0xFF1F1F23),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            children: [
              Icon(icon, color: Colors.white, size: 24),
              const SizedBox(height: 8),
              Text(
                label,
                style: const TextStyle(color: Color(0xFFE4E4E7), fontSize: 13),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openMentionPicker({bool stripTrailingAt = false}) {
    if (_isReadOnlyDuplicate) return;
    if (stripTrailingAt && _inputCtrl.text.endsWith('@')) {
      _inputCtrl.text =
          _inputCtrl.text.substring(0, _inputCtrl.text.length - 1);
      _inputCtrl.selection = TextSelection.fromPosition(
          TextPosition(offset: _inputCtrl.text.length));
    }
    HapticFeedback.lightImpact();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => MentionPickerSheet(
        client: widget.client,
        currentHostId: _activeHostId,
        currentCwd: _codexThread.cwd,
        currentThreadId: _threadId,
        onSelect: (item) {
          final isSkill = item.kind == 'skill';
          final token = isSkill
              ? '\$${item.title}'
              : (item.kind == 'dir' && item.subtitle.isNotEmpty
                  ? '@${item.subtitle}'
                  : '@${item.title}');
          final text = _inputCtrl.text;
          final sel = _inputCtrl.selection;
          final start = (sel.isValid && sel.start >= 0) ? sel.start : text.length;
          final end = (sel.isValid && sel.end >= 0) ? sel.end : text.length;
          final before = text.substring(0, start);
          final after = text.substring(end);
          final leadingSpace =
              before.isNotEmpty && !RegExp(r'\s$').hasMatch(before) ? ' ' : '';
          final trailingSpace =
              after.isEmpty || !RegExp(r'^\s').hasMatch(after) ? ' ' : '';
          final insert = '$leadingSpace$token$trailingSpace';
          final nextText = '$before$insert$after';
          _inputCtrl.value = TextEditingValue(
            text: nextText,
            selection: TextSelection.collapsed(offset: start + insert.length),
          );
          if (!isSkill) {
            setState(() {
              if (!_pendingMentions.any((m) => m.uniqueKey == item.uniqueKey)) {
                _pendingMentions.add(item);
                _syncComposerMentionTokens();
              }
            });
          }
          _focusNode.requestFocus();
        },
      ),
    );
  }

  Future<void> _saveQuickCommand(String text) async {
    final cleaned = text.trim();
    if (cleaned.isEmpty) return;
    final saved = await showQuickCommandEditor(
      context,
      initialContent: cleaned,
    );
    if (mounted && saved != null) {
      HapticFeedback.lightImpact();
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('已存为快捷指令「${saved.title}」'),
            duration: const Duration(seconds: 1),
          ),
        );
    }
  }

  void _insertHandoffPrompt() {
    if (_isReadOnlyDuplicate) {
      _notifyReadOnly();
      return;
    }
    const prompt = QuickCommandsStore.defaultHandoffProContent;
    final cur = _inputCtrl.text.trim();
    final next = cur.isEmpty ? prompt : '$cur\n\n$prompt';
    _inputCtrl.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    HapticFeedback.lightImpact();
    _focusNode.requestFocus();
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('已填入 Handoff Pro 指令'),
            duration: Duration(seconds: 1),
          ),
        );
    }
  }

  void _notifyReadOnly() {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('此原生对话已由 T3 接管，请前往 T3 对话发送'),
          duration: Duration(seconds: 2),
        ),
      );
  }

  void _openOwningT3Thread(CodexThread target) {
    HapticFeedback.selectionClick();
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(client: widget.client, thread: target),
      ),
    );
  }

  void _openBranchOrigin(BranchOrigin origin) {
    HapticFeedback.selectionClick();
    final existing = widget.client.hosts[_activeHostId]?.threads[origin.threadId];
    final target = existing ??
        CodexThread(
          id: origin.threadId,
          hostId: _activeHostId,
          title: origin.title,
          preview: '',
          cwd: _codexThread.cwd,
          projectId: _codexThread.projectId,
          pinned: false,
          status: 'idle',
          updatedAt: 0,
          createdAt: 0,
        );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(client: widget.client, thread: target),
      ),
    );
  }

  Future<void> _send([String? overrideText]) async {
    if (_isReadOnlyDuplicate) {
      _notifyReadOnly();
      return;
    }
    if (_sending || _restoringDraft) return;
    final draftKey = _draftStorageKey;
    final rawText = (overrideText ?? _inputCtrl.text).trim();
    final cleanedUserText =
        overrideText == null ? stripPlaceholdersIfStandalone(rawText) : rawText;
    final atts = overrideText == null ? List.of(_pendingAttachments) : <PendingAttachment>[];
    final mentions = overrideText == null ? List.of(_pendingMentions) : <MentionItem>[];
    if (atts.length > 10 || atts.any((a) => a.bytes.isEmpty || a.bytes.length > 15 * 1024 * 1024)) {
      setState(() => _error = '最多 10 个附件，每个需非空且不超过 15MB');
      return;
    }
    final quotes = overrideText == null
        ? _pendingQuotes.map((quote) => quote.text).toList()
        : const <String>[];
    if (rawText.isEmpty && atts.isEmpty && mentions.isEmpty && quotes.isEmpty) return;
    if (overrideText == null) _focusNode.unfocus();
    HapticFeedback.lightImpact();
    _draftSaveTimer?.cancel();

    final rawLower = cleanedUserText.toLowerCase();
    final missingMentions = mentions
        .where((m) {
          final t = m.title.toLowerCase();
          final sub = m.subtitle.toLowerCase();
          if (m.kind == 'skill') {
            return !rawLower.contains('\$$t') && !rawLower.contains('@$t');
          }
          if (m.kind == 'dir' && sub.isNotEmpty && rawLower.contains('@$sub')) {
            return false;
          }
          return !rawLower.contains('@$t');
        })
        .map((m) => m.kind == 'skill'
            ? '\$${m.title}'
            : (m.kind == 'dir' && m.subtitle.isNotEmpty
                ? '@${m.subtitle}'
                : '@${m.title}'))
        .join(' ');
    final displayBubble = [
      if (missingMentions.isNotEmpty) missingMentions,
      cleanedUserText,
    ].where((s) => s.isNotEmpty).join('\n');

    final localId = 'local-${DateTime.now().microsecondsSinceEpoch}';
    final messageId = 'm-$localId';
    final effectivePrompt = [
      ...quotes.map(_quoteBlock),
      cleanedUserText,
    ].where((s) => s.isNotEmpty).join('\n\n');

    setState(() {
      _sending = true;
      _error = null;
      _items.add(ChatItem(
        id: localId,
        clientId: messageId,
        kind: 'user',
        text: displayBubble,
        status: 'completed',
        annotations: quotes,
        attachments: atts
            .map((a) => ChatAttachment(
                  kind: a.kind,
                  name: a.name,
                  mime: a.mime,
                  localBytes: a.isImage ? a.bytes : null,
                ))
            .toList(),
      ));
    });
    _scrollToLatest();

    try {
      if (overrideText == null) {
        await _writeTextDraft(draftKey, rawText);
        if (Platform.isAndroid && atts.isNotEmpty) {
          await AttachmentDrafts.shared.save(draftKey, atts);
        }
      }
      final finalText = mentions.isEmpty
          ? effectivePrompt
          : await widget.client.compileMentionsPrompt(
              targetHostId: _activeHostId,
              userText: effectivePrompt.isEmpty
                  ? '请结合以上引用内容继续处理。'
                  : effectivePrompt,
              mentions: mentions
                  .map((m) => {
                        'kind': m.kind,
                        'hostId': m.hostId,
                        'id': m.id,
                        'title': m.title,
                        'path': m.path ?? '',
                      })
                  .toList(),
            );
      unawaited(widget.client
          .recordModelUsage(_selectedProvider, _selectedModel, _selectedEffort));
      if (_geminiConvId != null) {
        _beginGeminiTurn(messageId);
        Map<String, dynamic> gRes;
        try {
          gRes = await widget.client.sendGeminiDirect(
            _activeHostId,
            finalText,
            conversationId: _geminiConvId,
            responseId: _geminiResponseId,
            choiceId: _geminiChoiceId,
            model: _selectedModel,
            messageId: messageId,
          );
        } finally {
          _activeGeminiMessageId = null;
        }
        _applyGeminiResult(gRes, messageId, rawText);
      } else if (_isDraft) {
        if (_isGeminiDraft) _beginGeminiTurn(messageId);
        Map<String, dynamic> res;
        try {
          res = _isChatGptDraft
              ? await widget.client.startChatGptThread(
                  _activeHostId,
                  finalText,
                  attachments: atts,
                  messageId: messageId,
                  model: _selectedModel,
                  reasoningEffort: _selectedEffort,
                )
              : _isGeminiDraft
                  ? await widget.client.startGeminiChatThread(
                      _activeHostId,
                      finalText,
                      attachments: atts,
                      messageId: messageId,
                      model: _selectedModel,
                      reasoningEffort: _selectedEffort,
                    )
                  : await widget.client.startThread(
                      _activeHostId,
                      _codexThread.cwd,
                      finalText,
                      attachments: atts,
                      messageId: messageId,
                      provider: _selectedProvider,
                      modelProvider:
                          _isDraft && _selectedProvider == 't3' ? _t3DraftModelProvider : null,
                      model: _selectedModel,
                      reasoningEffort: _selectedEffort,
                      autoApproveCommands: _draftAutoApproveCommands,
                    );
        } finally {
          if (_isGeminiDraft) _activeGeminiMessageId = null;
        }
        if (_isGeminiDraft) {
          _applyGeminiResult(res, messageId, rawText);
        } else {
        final newId = (res['threadId'] ?? '').toString();
        final targetHost = _activeHostId;
        if (newId.isEmpty) throw Exception('未收到新会话 ID，请检查连接');
        var snapshotApplied = false;
        if (newId.isNotEmpty) {
          _threadId = newId;
          _flushDraftHideNonText();
          if (newId.startsWith('t3:')) {
            _selectedProvider = (res['provider'] as String?) ?? 'antigravity';
          }
          if (!_isChatGptDraft) {
            _codexThread = _codexThread.copyWith(id: newId);
          }
          try {
            final snap = await widget.client.subscribeThread(targetHost, newId);
            if (mounted) {
              _applyResyncSnapshot(snap);
              snapshotApplied = snap.status.isNotEmpty;
            }
          } catch (_) {}
        }
        if (mounted) {
          setState(() {
            if (!snapshotApplied) _status = 'active';
            if ((_title.isEmpty ||
                    _title == '新对话' ||
                    _title == '新 ChatGPT 对话' ||
                    _title == '新 Gemini 对话') &&
                rawText.isNotEmpty) {
              _title = rawText.runes.length > 36
                  ? '${String.fromCharCodes(rawText.runes.take(36))}…'
                  : rawText;
            }
          });
        }
        }
      } else {
        final receipt = await widget.client.sendMessage(
          _activeHostId,
          _threadId,
          finalText,
          attachments: atts,
          messageId: messageId,
          provider: _selectedProvider,
          model: _selectedModel,
          effort: _selectedEffort,
        );
        final redirectedFrom = (receipt['redirectedFrom'] ?? '').toString().trim();
        final redirectedTo = (receipt['threadId'] ?? '').toString().trim();
        final didRedirect = redirectedFrom.isNotEmpty && redirectedTo.isNotEmpty && redirectedTo != _threadId;
        if (mounted) {
          if (didRedirect) {
            final wasActive = receipt['wasActive'] == true;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  receipt['metadataCopyIncomplete'] == true
                      ? '已切到解锁副本并发送，部分笔记或附件未能复制'
                      : wasActive
                      ? '原对话仍在运行，已自动分叉到解锁副本并发送'
                      : '原对话被其他客户端占用，已自动切到解锁副本并发送',
                ),
                duration: const Duration(seconds: 3),
              ),
            );
            final target = widget.client.hosts[_activeHostId]?.threads[redirectedTo] ??
                CodexThread(
                  id: redirectedTo,
                  hostId: _activeHostId,
                  title: _title,
                  preview: 'T3 · codex',
                  cwd: _codexThread.cwd,
                  projectId: _codexThread.projectId,
                  pinned: false,
                  status: 'active',
                  updatedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
                  createdAt: _codexThread.createdAt,
                  provider: 'codex',
                  nativeThreadIds: [_threadId],
                );
            _openOwningT3Thread(target);
          }
          setState(() {
            if (receipt['delivery'] == 'answered') {
              _items.removeWhere((e) => e.id == localId);
            }
            if (receipt['delivery'] == 'queued') {
              _queueRevision++;
              final qId = (receipt['queueId'] ?? '').toString().trim();
              final index = _items.indexWhere((e) => e.id == localId);
              if (index >= 0) {
                final item = _items.removeAt(index);
                _queuedItems = pendingQueueItems(_items, [
                  ..._queuedItems,
                  item.copyWith(
                    id: qId.isNotEmpty ? 'queue-$qId' : item.id,
                    status: 'queued',
                  ),
                ]);
              }
            } else {
              _status = 'active';
              _activeSince ??= DateTime.now();
            }
          });
        }
      }
      if (overrideText == null) {
        await _writeTextDraft(draftKey, '');
        await _writeQuoteDraft(draftKey, const []);
        if (atts.isNotEmpty) _saveAttachments(clearKey: draftKey);
        if (mounted) {
          _inputCtrl.removeListener(_onDraftChanged);
          _inputCtrl.clear();
          _inputCtrl.addListener(_onDraftChanged);
          setState(() {
            _pendingAttachments.clear();
            _pendingMentions.clear();
            _syncComposerMentionTokens();
            _pendingQuotes.clear();
          });
        }
      }
      if (mounted) {
        setState(() => _sending = false);
        if (_geminiConvId == null) {
          unawaited(_refreshQueue(force: true));
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        if (_isGeminiDraft && _isRunning) {
          _status = 'idle';
          _activeSince = null;
        }
        _items.removeWhere((item) => item.id == localId || item.id == 'gem-stream-$messageId');
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _interrupt({bool terminate = false}) async {
    final wasPaused = _isPaused;
    if (_interrupting || !(_isRunning || terminate && wasPaused) || _isReadOnlyDuplicate) return;
    final host = _activeHostId;
    final thread = _threadId;
    final webMessage = _activeGeminiMessageId;
    final pausedWeb = wasPaused && _isGeminiDraft && webMessage == null;
    if (thread.isEmpty && webMessage == null && !pausedWeb) return;
    if (terminate) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('终止本轮？'),
          content: const Text('已收到的回复和草稿会保留。之后可以在原会话发起新一轮。'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('终止本轮')),
          ],
        ),
      );
      if (!mounted || confirmed != true || _interrupting ||
          (wasPaused ? !_isPaused : !_isRunning) ||
          host != _activeHostId || thread != _threadId ||
          webMessage != _activeGeminiMessageId) return;
    }
    HapticFeedback.mediumImpact();
    if (pausedWeb) {
      setState(() => _status = 'stopped');
      return;
    }
    setState(() => _interrupting = true);
    try {
      final result = await widget.client.interruptThread(
        host, thread, terminate: terminate, webMessageId: webMessage,
      );
      if (!mounted || host != _activeHostId || thread != _threadId) return;
      final status = result['status'];
      if (status == 'paused' || status == 'stopped') {
        setState(() {
          _status = status as String;
          _activeSince = null;
          for (var i = 0; i < _items.length; i++) {
            if (_items[i].isRunning) {
              _items[i] = _items[i].copyWith(status: 'interrupted');
            }
          }
        });
      } else if (thread.isNotEmpty) {
        await _silentResync();
      }
    } catch (error) {
      if (mounted) {
        final action = terminate ? '终止' : '暂停';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${action}失败（${error.toString().replaceFirst('Exception: ', '')}）'),
        ));
      }
    } finally {
      if (mounted) setState(() => _interrupting = false);
    }
  }

  Future<void> _continuePaused() async {
    if (!_isPaused || _interrupting || _sending || _startingQueuedItem) return;
    if (_hasComposerContent) {
      await _send();
    } else if (_queueCanStart && _queuedItems.isNotEmpty) {
      await _continueQueue(_queuedItems.first);
    } else {
      await _send('继续');
    }
  }

  /// Detects either a live RPC prompt OR a recent Codex choice question in the latest assistant message.
  QuickQuestionData? _detectActiveQuestion() {
    // 1. Live RPC prompt from Codex app-server
    for (final p in _prompts) {
      if (_dismissedQuestionIds.contains(p.id)) continue;
      if (p.method == 'item/tool/requestUserInput') {
        final qs = (p.params['questions'] as List?) ?? const [];
        if (qs.isNotEmpty && qs.first is Map) {
          final index = _answers[p.id]?.length ?? 0;
          if (index < qs.length && qs[index] is Map) {
            final q0 = Map<String, dynamic>.from(qs[index] as Map);
            final qText = (q0['question'] ?? q0['prompt'] ?? '请选择或回复').toString();
            final opts = ((q0['options'] as List?) ?? const [])
                .map((o) => o is Map ? (o['label'] ?? o['text'] ?? '').toString() : o.toString())
                .where((s) => s.isNotEmpty)
                .toList();
            return QuickQuestionData(
              id: p.id,
              question: qText,
              options: opts,
              rpcPrompt: p,
            );
          }
        }
      } else if (p.method == 'item/commandExecution/requestApproval' ||
          p.method == 'item/fileChange/requestApproval') {
        final cmd = p.params['command']?.toString() ?? '执行操作';
        final decisions = p.params['availableDecisions'];
        final canAccept = decisions == null ||
            (decisions is List && decisions.contains('accept'));
        final provLabel = switch (_selectedProvider.toLowerCase()) {
          'antigravity' => 'Antigravity',
          't3' => 'T3',
          'gemini' => 'Gemini',
          _ => 'Codex',
        };
        return QuickQuestionData(
          id: p.id,
          question: '$provLabel 请求授权：$cmd',
          options: [
            if (canAccept) '允许本次操作',
            if (canAccept && p.method == 'item/commandExecution/requestApproval')
              '此对话自动批准命令',
            '拒绝',
          ],
          rpcPrompt: p,
        );
      }
    }

    // 2. Structured Markdown choice question in the last assistant message (if user hasn't replied after it)
    ChatItem? lastAssistant;
    for (var i = _items.length - 1; i >= 0; i--) {
      if (_items[i].kind == 'user') return null; // User already replied
      if (_items[i].kind == 'assistant' && _items[i].text.trim().isNotEmpty) {
        lastAssistant = _items[i];
        break;
      }
    }
    if (lastAssistant == null || _dismissedQuestionIds.contains(lastAssistant.id)) {
      return null;
    }

    final lines = lastAssistant.text
        .trim()
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.length < 3) return null;

    final options = <String>[];
    var splitIdx = lines.length - 1;
    final optRegex = RegExp(r'^(?:[-*•·]|\d+[.)、])\s+(.+)$');
    while (splitIdx >= 0) {
      final m = optRegex.firstMatch(lines[splitIdx]);
      if (m != null && m.group(1)!.length <= 80) {
        options.insert(0, m.group(1)!.trim());
        splitIdx--;
      } else {
        break;
      }
    }
    if (options.length < 2 || options.length > 5 || splitIdx < 0) return null;

    final questionLine = lines[splitIdx];
    if (!questionLine.contains('?') && !questionLine.contains('？')) return null;

    return QuickQuestionData(
      id: lastAssistant.id,
      question: questionLine,
      options: options,
    );
  }

  Future<void> _skipPrompt(PromptRequest prompt) async {
    try {
      await widget.client.respondPrompt(_activeHostId, prompt.id,
          prompt.method == 'item/tool/requestUserInput'
              ? {'answers': <String, dynamic>{}}
              : {'decision': 'decline'});
      _answers.remove(prompt.id);
      if (mounted) setState(() => _prompts.removeWhere((e) => e.id == prompt.id));
    } catch (e) {
      if (mounted) setState(() => _error = '跳过失败: $e');
    }
  }

  Future<void> _handleQuestionSubmit(QuickQuestionData q, String answer) async {
    setState(() => _dismissedQuestionIds.add(q.id));
    if (q.rpcPrompt != null) {
      final p = q.rpcPrompt!;
      Map<String, dynamic> result;
      if (p.method == 'item/tool/requestUserInput') {
        final qs = (p.params['questions'] as List?) ?? const [];
        final responses = _answers.putIfAbsent(p.id, () => {});
        if (responses.length >= qs.length || qs[responses.length] is! Map) {
          if (mounted) {
            setState(() {
              _dismissedQuestionIds.remove(q.id);
              _error = '问题索引无效，请刷新会话后重试';
            });
          }
          return;
        }
        final qid = (qs[responses.length] as Map)['id']?.toString() ?? '';
        if (qid.isEmpty) {
          if (mounted) {
            setState(() {
              _dismissedQuestionIds.remove(q.id);
              _error = '问题缺少标识，请刷新会话后重试';
            });
          }
          return;
        }
        if (responses.length + 1 < qs.length) {
          setState(() {
            responses[qid] = answer;
            _dismissedQuestionIds.remove(q.id);
          });
          return;
        }
        result = {
          'answers': {
            for (final e in {...responses, qid: answer}.entries)
              e.key: {'answers': [e.value]}
          }
        };
      } else {
        final autoApprove = answer == '此对话自动批准命令';
        result = {
          'decision': answer == '允许本次操作' || autoApprove ? 'accept' : 'decline',
          if (autoApprove) 'autoApproveCommands': true,
        };
      }
      try {
        await widget.client.respondPrompt(_activeHostId, p.id, result);
        if (mounted) {
          _answers.remove(p.id);
          setState(() => _prompts.removeWhere((e) => e.id == p.id));
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            _dismissedQuestionIds.remove(q.id);
            _error = '提交选择失败: $e';
          });
        }
      }
    } else {
      await _send(answer);
    }
  }

  Future<void> _setCommandAutoApproval(bool enabled) async {
    if (_isDraft) {
      setState(() => _draftAutoApproveCommands = enabled);
      return;
    }
    setState(() => _changingCommandApproval = true);
    try {
      await widget.client.request(_activeHostId,
          'thread.setCommandAutoApproval', {'threadId': _threadId, 'enabled': enabled});
      if (mounted) setState(() => _autoApproveCommands = enabled);
    } catch (e) {
      if (mounted) setState(() => _error = '更新命令授权失败: $e');
    } finally {
      if (mounted) setState(() => _changingCommandApproval = false);
    }
  }

  List<FileDiffEntry> _collectAllChangedFiles() {
    final map = <String, FileDiffEntry>{};
    for (final item in _items) {
      for (final ch in item.changes) {
        final key = ch.path.toLowerCase();
        final prev = map[key];
        if (prev == null) {
          map[key] = ch;
        } else {
          map[key] = FileDiffEntry(
            path: ch.path,
            name: ch.name,
            additions: prev.additions + ch.additions,
            deletions: prev.deletions + ch.deletions,
            diff: ch.diff.isNotEmpty ? ch.diff : prev.diff,
          );
        }
      }
    }
    return map.values.toList();
  }

  @override
  Widget build(BuildContext context) {
    final isCurrent = ModalRoute.isCurrentOf(context) == true;
    _isRouteCurrent = isCurrent;
    if (isCurrent) {
      final fb = FloatingBallService.of(widget.client);
      final key = _isDraft || _threadId.isEmpty
          ? null
          : FloatingBallService.threadKey(_activeHostId, _threadId);
      if (fb.activeChatKey != key) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _isRouteCurrent) {
            fb.activeChatKey = key;
          }
        });
      }
    }
    final project = widget.client.hosts[_activeHostId]?.projects.where((p) =>
        _codexThread.projectId == null ? p.path == _codexThread.cwd : p.id == _codexThread.projectId).firstOrNull;
    final subtitle = project?.name ??
        _codexThread.cwd
            .split(RegExp(r'[\\/]'))
            .where((s) => s.isNotEmpty)
            .lastOrNull ??
        '';
    final activeQuestion = _detectActiveQuestion();
    final changedFiles = _collectAllChangedFiles();

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            _buildTopBar(subtitle),
            if (_error != null)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFF2A1417),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _error!,
                        style: const TextStyle(
                            color: Color(0xFFFCA5A5), fontSize: 12),
                      ),
                    ),
                    GestureDetector(
                      onTap: () => setState(() => _error = null),
                      child: const Icon(Icons.close_rounded,
                          size: 16, color: Color(0xFFFCA5A5)),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: Stack(
                children: [
                  EinkPageHost(
                    controller: _scrollCtrl,
                    reverse: true,
                    child: _buildTimeline(),
                  ),
                  if (Platform.isAndroid && !_sending)
                    Positioned(
                      left: 0,
                      bottom: 0,
                      child: ScreenshotSuggestion(
                        onSelect: _recent,
                        remainingSlots: (10 - _pendingAttachments.length).clamp(0, 10),
                      ),
                    ),
                  if (widget.client.einkMode)
                    Positioned(
                      right: _showScrollDown ? 62 : 12,
                      bottom: _showScrollDown ? 15 : 6,
                      child: EinkPageButtons(
                        controller: _scrollCtrl,
                        reverse: true,
                      ),
                    ),
                  if (_showScrollDown)
                    Positioned(
                      right: 16,
                      bottom: 12,
                      child: GestureDetector(
                        onTap: () => _scrollToLatest(),
                        child: Container(
                          height: 38,
                          padding: EdgeInsets.symmetric(
                            horizontal: (_referenceMode || _isRunning) ? 11 : 0,
                          ),
                          width: (_referenceMode || _isRunning) ? null : 38,
                          decoration: BoxDecoration(
                            color: const Color(0xFF1F1F23),
                            borderRadius: BorderRadius.circular(19),
                            border: Border.all(
                              color: _isRunning
                                  ? const Color(0xFF4ADE80).withValues(alpha: 0.72)
                                  : const Color(0xFF3A3A3C),
                              width: 1,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_referenceMode || _isRunning) ...[
                                if (_isRunning)
                                  Container(
                                    width: 6,
                                    height: 6,
                                    margin: const EdgeInsets.only(right: 5),
                                    decoration: const BoxDecoration(
                                      color: Color(0xFF4ADE80),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                Text(
                                  _isRunning ? '回到最新·进行中' : '回到最新',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(width: 4),
                              ],
                              const Icon(Icons.arrow_downward_rounded,
                                  color: Colors.white, size: 19),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (activeQuestion != null)
              InteractiveQuestionCard(
                key: ValueKey('${activeQuestion.id}:${_answers[activeQuestion.id]?.length}'),
                data: activeQuestion,
                onSubmit: (ans) => _handleQuestionSubmit(activeQuestion, ans),
                onSkip: () {
                  HapticFeedback.selectionClick();
                  final prompt = activeQuestion.rpcPrompt;
                  if (prompt == null) {
                    setState(() => _dismissedQuestionIds.add(activeQuestion.id));
                  } else {
                    unawaited(_skipPrompt(prompt));
                  }
                },
              ),
            if (changedFiles.isNotEmpty)
              ChangedFilesSummaryPill(
                files: changedFiles,
                onTap: () => showChangedFilesSheet(context, changedFiles),
              ),
            _buildComposer(),
          ],
        ),
      ),
    );
  }

  void _openQuickThreadSwitch() {
    _unfocus();
    final c = widget.client;
    final recent = c.allThreads
        .where((t) =>
            !t.isArchived &&
            t.id != _threadId &&
            !c.getThreadMeta(t.hostId, t.id).hidden)
        .toList();
    // Put active threads first, then most recent
    recent.sort((a, b) {
      if (a.isActive != b.isActive) return a.isActive ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    final top = recent.take(12).toList();
    if (top.isEmpty) return;

    HapticFeedback.lightImpact();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141417),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.72,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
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
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 14, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '快速切换会话',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: top.length,
                itemBuilder: (_, idx) {
                  final t = top[idx];
                  final hColor = c.hostColor(t.hostId);
                  final hLabel = c.hostShortLabel(t.hostId);
                  final p = c.findProjectForHost(t.hostId, t.projectId);
                  return ListTile(
                    dense: true,
                    leading: Container(
                      width: 8,
                      height: 8,
                      decoration:
                          BoxDecoration(color: hColor, shape: BoxShape.circle),
                    ),
                    title: Text(
                      c.getThreadMeta(t.hostId, t.id).alias ?? t.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          const TextStyle(color: Colors.white, fontSize: 14.5),
                    ),
                    subtitle: Text(
                      '${p?.name ?? "未分组"} · $hLabel',
                      style: const TextStyle(
                          color: Color(0xFF8E8E93), fontSize: 12),
                    ),
                    trailing: t.isActive
                        ? const CodexArcSpinner(size: 16, strokeWidth: 1.8)
                        : null,
                    onTap: () {
                      Navigator.pop(context);
                      c.markThreadRead(t);
                      Navigator.of(context).pushReplacement(
                        MaterialPageRoute(
                          builder: (_) => ChatScreen(client: c, thread: t),
                        ),
                      );
                    },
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

  Future<void> _chooseDraftTarget() async {
    if (!_isDraft || _isChatGptDraft || _sending || _restoringDraft) return;
    _unfocus();
    final client = widget.client;
    final target = await showBranchTargetSheet(
      context, client, _activeHostId, _codexThread, forDraft: true,
    );
    final project = target?.project;
    if (!mounted || target == null || project == null) return;
    final next = _codexThread.copyWith(
      hostId: target.hostId, cwd: project.path, projectId: project.id,
    );
    final oldKey = _draftStorageKey;
    final nextKey = ChatScreen.draftKey(next.hostId, '', next.cwd);
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || !_isDraft || _isChatGptDraft || _sending || _restoringDraft ||
        oldKey != _draftStorageKey) {
      return;
    }
    void select() {
      if (_activeHostId != next.hostId) {
        _selectedModel = null;
        _selectedEffort = null;
      }
      _activeHostId = next.hostId;
      _codexThread = next;
      _error = null;
    }

    if (oldKey == nextKey) {
      setState(select);
    } else if (prefs.containsKey(nextKey) ||
        (prefs.getStringList('attachments:$nextKey')?.isNotEmpty ?? false) ||
        (prefs.getStringList('quotes:$nextKey')?.isNotEmpty ?? false)) {
      _switchDraft(select);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已恢复目标项目的草稿，原草稿仍保留在原项目')),
      );
    } else {
      // Move the current composer only when the destination has no saved draft.
      setState(select);
      _flushDraft();
      unawaited(_writeTextDraft(oldKey, ''));
      unawaited(_writeQuoteDraft(oldKey, const []));
      if (_pendingAttachments.isNotEmpty && Platform.isAndroid) {
        unawaited(AttachmentDrafts.shared.move(oldKey, nextKey).catchError((Object e) {
          if (mounted) setState(() => _error = '移动附件草稿失败: $e');
        }));
      }
    }
    unawaited(client.recordProjectUsage(next.hostId, next.projectId));
  }

  Widget _draftBackendChip(String id, String label, Color activeColor) {
    final selected = _isChatGptDraft
        ? id == 'chatgpt'
        : _isGeminiDraft
            ? id == 'gemini'
            : id == _selectedProvider;
    return Padding(
      padding: const EdgeInsets.only(right: 5),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: selected || _sending || _restoringDraft ? null : () {
          HapticFeedback.selectionClick();
          _switchDraft(() {
            _isChatGptDraft = id == 'chatgpt';
            _isGeminiDraft = id == 'gemini';
            _activeHostId = _isChatGptDraft
                ? widget.client.preferredChatGptHostId(currentHostId: _activeHostId) ?? _activeHostId
                : _isGeminiDraft
                    ? widget.client.preferredGeminiHostId(currentHostId: _activeHostId) ?? _activeHostId
                    : _codexThread.hostId;
            _selectedProvider = _isChatGptDraft ? 'codex' : id;
            _t3DraftModelProvider = null;
            _selectedModel = null;
            _selectedEffort = null;
            _contextUsage = null;
          });
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: selected ? activeColor : const Color(0xFF1C1C1F),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(label, style: TextStyle(
            color: selected ? Colors.white : const Color(0xFF8E8E93),
            fontSize: 11.5, fontWeight: FontWeight.w600,
          )),
        ),
      ),
    );
  }

  Widget _buildTopBar(String subtitle) {
    final c = widget.client;
    final hostId = _activeHostId;
    final hostColor = c.hostColor(hostId);
    final hostLabel = c.hostShortLabel(hostId);
    final hostTransport = c.transportForHost(hostId);
    final hostRtt = c.rttForHost(hostId);
    final tMeta = c.getThreadMeta(hostId, _threadId);
    final displayTitle = tMeta.alias ?? _title;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      child: Row(
        children: [
          if (!widget.embedded) ...[
            GestureDetector(
              onTap: () => Navigator.pop(context),
              child: Container(
                width: 40,
                height: 40,
                decoration: const BoxDecoration(
                  color: Color(0xFF1C1C1E),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.arrow_back_rounded,
                    color: Colors.white, size: 20),
              ),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _openQuickThreadSwitch,
              onLongPress: () {
                HapticFeedback.mediumImpact();
                showModalBottomSheet(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) =>
                      ThreadActionSheet(client: c, thread: c.hosts[hostId]?.threads[_threadId] ?? _codexThread),
                );
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      const Icon(Icons.keyboard_arrow_down_rounded,
                          size: 16, color: Color(0xFF8E8E93)),
                    ],
                  ),
                  if (_isDraft)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        runSpacing: 4,
                        children: [
                          for (final spec in HarnessRegistry.draftPills)
                            _draftBackendChip(spec.id, spec.label, spec.accent),
                          if (_isGeminiDraft) ...[
                            const SizedBox(width: 6),
                            Builder(builder: (_) {
                              final h = c.hosts[_activeHostId];
                              final ok = h?.geminiConfigured == true;
                              return GestureDetector(
                                onTap: _openGeminiAuthDialog,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: ok
                                        ? const Color(0xFF172554)
                                        : const Color(0xFF3F2A0D),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    '${c.hostShortLabel(_activeHostId)} · ${ok ? "网页已配置" : "配置凭据"} ▾',
                                    style: TextStyle(
                                      color: ok
                                          ? const Color(0xFF60A5FA)
                                          : const Color(0xFFFBBF24),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              );
                            }),
                          ],
                          if (_isChatGptDraft) ...[
                            const SizedBox(width: 6),
                            Builder(builder: (_) {
                              final h = c.hosts[_activeHostId];
                              final online = h?.online == true;
                              final loggedIn = online && h?.chatgptLoggedIn == true;
                              final statusText = !online
                                  ? '离线'
                                  : (loggedIn ? '已登录' : '未登录');
                              return GestureDetector(
                                onTap: _openChatGptHostPicker,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: loggedIn
                                        ? const Color(0xFF064E3B)
                                        : const Color(0xFF3F2A0D),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    '${c.hostShortLabel(_activeHostId)} · $statusText ▾',
                                    style: TextStyle(
                                      color: loggedIn
                                          ? const Color(0xFF34D399)
                                          : const Color(0xFFFBBF24),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              );
                            }),
                          ],
                        ],
                      ),
                    ),
                  if ((!_isChatGptDraft && !_isGeminiDraft) || !_isDraft)
                    InkWell(
                      onTap: _isDraft && !_sending && !_restoringDraft ? _chooseDraftTarget : null,
                      child: Padding(
                        padding: EdgeInsets.only(top: _isDraft ? 6 : 2, bottom: _isDraft ? 6 : 0),
                        child: Row(
                          children: [
                            Flexible(
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: hostColor.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(hostLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: hostColor, fontSize: 11, fontWeight: FontWeight.w600)),
                              ),
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              flex: 3,
                              child: Text(
                                subtitle.isEmpty && _isDraft ? '选择项目' : subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 12),
                              ),
                            ),
                            if (_isDraft)
                              const Icon(Icons.unfold_more_rounded, size: 16, color: Color(0xFFA1A1AA)),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (!_isDraft && _threadId.isNotEmpty)
            IconButton(
              tooltip: '军团战场',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.fort_rounded, color: Color(0xFFF6C94E), size: 20),
              onPressed: () {
                HapticFeedback.lightImpact();
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => BattlefieldScreen(
                      client: c,
                      initialFocusThreadKey: '$hostId::$_threadId',
                    ),
                  ),
                );
              },
            ),
          if (!_isDraft && _threadId.isNotEmpty)
            IconButton(
              tooltip: '会话详情',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.dashboard_outlined, color: Color(0xFFA1A1AA), size: 20),
              onPressed: _openThreadDetailSheet,
            ),
          if (!_isDraft && !_threadId.startsWith('t3:') && _selectedProvider == 'codex')
            IconButton(
              tooltip: '交还桌面',
              icon: const Icon(Icons.desktop_windows_outlined, color: Color(0xFFA1A1AA), size: 20),
              onPressed: _sending || _releasingWriter ? null : () async {
                final threadId = _threadId;
                final confirmed = await showDialog<bool>(
                  context: context,
                  builder: (dialogContext) => AlertDialog(
                    title: const Text('交还会话给电脑？'),
                    content: Text(
                      '交还后，你可以在电脑端继续这条会话。聊天记录会保留。\n\n'
                      '${_status == 'active' ? '当前任务正在运行，完成后会自动交还。' : '如果电脑端提示会话已在其他应用中打开，稍等片刻后点击「重试」。'}',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext, false),
                        child: const Text('取消'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(dialogContext, true),
                        child: const Text('交还电脑'),
                      ),
                    ],
                  ),
                );
                if (confirmed != true || !mounted || threadId != _threadId || _sending) return;
                setState(() => _releasingWriter = true);
                try {
                  final result = await c.request(hostId, 'thread.releaseWriter', {'threadId': threadId});
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
                    result['deferred'] == true
                      ? '任务结束后自动交还桌面'
                      : '已请求释放会话，约 2 秒后在电脑端点击重试',
                  )));
                } catch (e) {
                  if (mounted) setState(() => _error = '交还桌面失败: $e');
                } finally {
                  if (mounted) setState(() => _releasingWriter = false);
                }
              },
            ),
          _buildTaskStatusButton(hostTransport, hostRtt),
        ],
      ),
    );
  }

  Widget _buildTimeline() {
    if (_loading) {
      return const Center(
        child: CodexArcSpinner(size: 26, strokeWidth: 2.4),
      );
    }
    final visible = _reading ?? [..._items, ..._queuedItems];
    final latest = visible.lastOrNull;
    final baseTimeline = <ChatItem>[];
    for (final item in visible) {
      final thinking = identical(item, latest) && _status == 'active' && _prompts.isEmpty;
      if (item.kind == 'reasoning' && !thinking) {
        if (item.text.trim().isEmpty) continue;
        baseTimeline.add(item.isRunning ? item.copyWith(status: 'completed') : item);
      } else {
        baseTimeline.add(item);
      }
    }
    bool isNonText(ChatItem it) =>
        it.kind != 'user' && it.kind != 'assistant' && it.kind != 'error';
    final rows = <({
      String key,
      ChatItem? item,
      String? foldBlockKey,
      int hiddenCount,
      int durationSec,
      String latestLabel,
      bool isActive,
      bool isExpandedHeader,
    })>[];
    var i = 0;
    while (i < baseTimeline.length) {
      final it = baseTimeline[i];
      if (!isNonText(it)) {
        rows.add((
          key: it.id,
          item: it,
          foldBlockKey: null,
          hiddenCount: 0,
          durationSec: 0,
          latestLabel: '',
          isActive: false,
          isExpandedHeader: false,
        ));
        i++;
        continue;
      }
      final start = i;
      while (i < baseTimeline.length && isNonText(baseTimeline[i])) {
        i++;
      }
      final block = baseTimeline.sublist(start, i);
      final blockKey = block.first.id;
      final hasHighlighted = _highlightedItemId != null &&
          block.any((b) => b.id == _highlightedItemId);
      final isCollapsed = !hasHighlighted &&
          (_hideNonTextItems
              ? !_expandedFoldBlocks.contains(blockKey)
              : _collapsedFoldBlocks.contains(blockKey));
      final lastBlockItem = block.last;
      final isBlockActive = block.any((b) => b.isRunning) ||
          (identical(lastBlockItem, latest) && _status == 'active');
      var minTs = 0;
      var maxTs = 0;
      for (final b in block) {
        if (b.createdAt > 0) {
          if (minTs == 0 || b.createdAt < minTs) minTs = b.createdAt;
          if (b.createdAt > maxTs) maxTs = b.createdAt;
        }
      }
      final spanSec = (minTs > 0 && maxTs >= minTs) ? (maxTs - minTs) : 0;
      final durationSec = spanSec <= 86400 ? spanSec : 0;
      final rawLatest = (lastBlockItem.title ?? lastBlockItem.text)
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      final latestLabel = rawLatest.isEmpty
          ? (lastBlockItem.kind == 'reasoning' ? '思考过程' : '过程记录')
          : _compactCommandLabel(rawLatest);

      if (isCollapsed) {
        rows.add((
          key: 'fold:$blockKey',
          item: null,
          foldBlockKey: blockKey,
          hiddenCount: block.length,
          durationSec: durationSec,
          latestLabel: latestLabel,
          isActive: isBlockActive,
          isExpandedHeader: false,
        ));
      } else {
        if (_expandedFoldBlocks.contains(blockKey) && block.isNotEmpty) {
          rows.add((
            key: 'fold-open:$blockKey',
            item: null,
            foldBlockKey: blockKey,
            hiddenCount: block.length,
            durationSec: durationSec,
            latestLabel: latestLabel,
            isActive: isBlockActive,
            isExpandedHeader: true,
          ));
        }
        for (final b in block) {
          rows.add((
            key: b.id,
            item: b,
            foldBlockKey: null,
            hiddenCount: 0,
            durationSec: 0,
            latestLabel: '',
            isActive: false,
            isExpandedHeader: false,
          ));
        }
      }
    }
    final branchOrigin = _branchOrigin;
    final hasTopHeader = _hasMore || branchOrigin != null;
    if (rows.isEmpty && !hasTopHeader) {
      return const Center(
        child: Text(
          '暂无消息，发一条消息继续会话',
          style: TextStyle(color: Color(0xFF8E8E93), fontSize: 14),
        ),
      );
    }

    // Align(topCenter) + shrinkWrap: true + reverse: true:
    // Short threads stack naturally top-down like ChatGPT, while long threads still land at offset 0 (latest) in 0ms!
    final total = rows.length + (hasTopHeader ? 1 : 0);
    final indexById = <String, int>{
      for (var idx = 0; idx < rows.length; idx++) rows[idx].key: idx,
    };
    _lastRenderedRowCount = rows.length;
    _lastHighlightedRowIndex = _highlightedItemId == null
        ? -1
        : rows.indexWhere((r) => r.item?.id == _highlightedItemId);
    final chatScale = widget.client.chatScale.clamp(0.5, 1.5);
    final sysScale = MediaQuery.textScalerOf(context).scale(1);
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(sysScale * chatScale),
      ),
      child: Align(
      alignment: Alignment.topCenter,
      child: ListView.builder(
        controller: _scrollCtrl,
        reverse: true,
        shrinkWrap: true,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        physics: widget.client.einkMode
            ? const ClampingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics())
            : const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics()),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        itemCount: total,
        findChildIndexCallback: (key) {
          if (key is! ValueKey<String>) return null;
          final index = indexById[key.value];
          return index == null ? null : rows.length - 1 - index;
        },
        itemBuilder: (context, revIndex) {
        if (hasTopHeader && revIndex == total - 1) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (branchOrigin != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 10),
                  child: Center(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(99),
                      onTap: () => _openBranchOrigin(branchOrigin),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 11, vertical: 4.5),
                        decoration: BoxDecoration(
                          color: const Color(0xFF18181D),
                          borderRadius: BorderRadius.circular(99),
                          border: Border.all(
                            color: const Color(0xFF2B2B34),
                            width: 0.7,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.call_split_rounded,
                              size: 12,
                              color: Color(0xFF93C5FD),
                            ),
                            const SizedBox(width: 5),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 230),
                              child: Text(
                                '分支自「${branchOrigin.title}」',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFFA1A1AA),
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                            const SizedBox(width: 2),
                            const Icon(
                              Icons.chevron_right_rounded,
                              size: 13,
                              color: Color(0xFF71717A),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (_hasMore)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 14, top: 6),
                    child: _loadingOlder
                        ? const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox.square(
                                dimension: 12,
                                child: EinkCircularIndicator(
                                  strokeWidth: 1.5,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    Color(0xFFA1A1AA),
                                  ),
                                ),
                              ),
                              SizedBox(width: 8),
                              Text(
                                '正在加载更早消息…',
                                style: TextStyle(
                                  color: Color(0xFF94A3B8),
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          )
                        : GestureDetector(
                            onTap: _loadOlder,
                            child: Text(
                              _olderLoadFailed
                                  ? '加载失败，继续下拉或点此重试'
                                  : '继续下拉加载更早消息',
                              style: TextStyle(
                                color: _olderLoadFailed
                                    ? const Color(0xFFFCA5A5)
                                    : const Color(0xFF71717A),
                                fontSize: 12,
                              ),
                            ),
                          ),
                  ),
                ),
            ],
          );
        }
        final row = rows[rows.length - 1 - revIndex];
        if (row.foldBlockKey != null) {
          if (row.isExpandedHeader) {
            return KeyedSubtree(
              key: ValueKey(row.key),
              child: _buildExpandedBlockHeader(
                blockKey: row.foldBlockKey!,
                count: row.hiddenCount,
              ),
            );
          }
          return KeyedSubtree(
            key: ValueKey(row.key),
            child: _buildCollapsedActivityRow(
              blockKey: row.foldBlockKey!,
              hiddenCount: row.hiddenCount,
              durationSec: row.durationSec,
              latestLabel: row.latestLabel,
              isActive: row.isActive,
            ),
          );
        }
        final item = row.item!;
        final rowChild = _buildItem(item);
        if (item.id == _highlightedItemId) {
          return KeyedSubtree(
            key: ValueKey(row.key),
            child: KeyedSubtree(
              key: _highlightedItemKey,
              child: ResourceSourceFlash(
                key: ValueKey(_sourceFlashId),
                resource: _sourceResource,
                excerpt: _highlightedExcerpt,
                child: rowChild,
              ),
            ),
          );
        }
        return KeyedSubtree(key: ValueKey(row.key), child: rowChild);
      },
      ),
    ),
    );
  }

  bool _isHandoffReasoning(ChatItem item) {
    if (item.kind != 'reasoning') return false;
    return item.id.startsWith('handoff-') ||
        item.text.trimLeft().startsWith('<context_handoff');
  }

  String _formatHandoffDivider(ChatItem item) {
    final title = (item.title ?? '').trim();
    if (title.isNotEmpty) {
      final clean = title.replaceFirst(RegExp(r'^Context Handoff\s*·\s*', caseSensitive: false), '');
      return '↻ 已切换 · $clean';
    }
    final m = RegExp(r'<context_handoff\s+from="([^"]+)"\s+to="([^"]+)"', caseSensitive: false)
        .firstMatch(item.text);
    if (m != null) {
      return '↻ 已切换 · ${m.group(1)} → ${m.group(2)}';
    }
    return '↻ 已切换 · 跨引擎上下文交接';
  }

  Widget _buildExpandedBlockHeader({
    required String blockKey,
    required int count,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: Align(
        alignment: Alignment.centerLeft,
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () {
            HapticFeedback.selectionClick();
            _toggleFoldBlock(blockKey, expand: false);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '收起这 $count 条',
                  style: const TextStyle(
                    color: Color(0xFF71717A),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(
                  Icons.keyboard_arrow_up_rounded,
                  size: 14,
                  color: Color(0xFF71717A),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCollapsedActivityRow({
    required String blockKey,
    required int hiddenCount,
    required int durationSec,
    required String latestLabel,
    required bool isActive,
  }) {
    final summaryText = durationSec >= 1
        ? '${isActive ? '处理中' : '处理了'} ${_formatCompactBlockDuration(durationSec)} · 已折叠 $hiddenCount 条'
        : '已折叠 $hiddenCount 条';
    final trimmedLatest = latestLabel.trim();
    final showDetailLine =
        (isActive || durationSec < 1) && trimmedLatest.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: () {
          HapticFeedback.selectionClick();
          _toggleFoldBlock(blockKey, expand: true);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isActive) ...[
                          const CodexArcSpinner(size: 11, strokeWidth: 1.5),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
                          child: Text(
                            summaryText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: isActive
                                  ? const Color(0xFF7DD3FC)
                                  : const Color(0xFF8E8E93),
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (showDetailLine) ...[
                      const SizedBox(height: 2),
                      Text(
                        trimmedLatest,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF71717A),
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              const Icon(
                Icons.chevron_right_rounded,
                size: 15,
                color: Color(0xFF71717A),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildItem(ChatItem item) {
    if (item.kind == 'user') {
      final annotations = item.annotations;
      final hasQueueMarker = item.status == 'queued' ||
          item.id.startsWith('agy-u-') || item.id.startsWith('gcli-u-');
      final quoteCount = hasQueueMarker &&
              annotations.isNotEmpty &&
              annotations.last == '已排队：当前任务完成后自动发送'
          ? annotations.length - 1
          : annotations.length;
      final refLinkRe = RegExp(r'\[([^\]]+)\]\(((?:thread|chatgpt|file)://[^)]+)\)');
      final refChips = <({String label, String url})>[];
      var displayText = bubbleText(item);
      for (final m in refLinkRe.allMatches(displayText)) {
        final label = (m.group(1) ?? '').trim();
        final url = (m.group(2) ?? '').trim();
        if (label.isNotEmpty && url.isNotEmpty) {
          refChips.add((label: label, url: url));
        }
      }
      if (refChips.isNotEmpty) {
        displayText = displayText
            .replaceAll(refLinkRe, '')
            .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
            .replaceAll(RegExp(r'^\s+|\s+$'), '');
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (refChips.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 6,
                  runSpacing: 6,
                  children: refChips.map((ref) {
                    final isThread = ref.url.startsWith('thread://');
                    final isGpt = ref.url.startsWith('chatgpt://');
                    return GestureDetector(
                      onTap: () => _handleMarkdownLink(ref.label, ref.url),
                      child: Container(
                        constraints: BoxConstraints(
                          maxWidth: MediaQuery.of(context).size.width * 0.78,
                        ),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1A2233),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: isGpt
                                ? const Color(0x5510B981)
                                : const Color(0x5560A5FA),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isThread
                                  ? Icons.forum_outlined
                                  : isGpt
                                      ? Icons.auto_awesome
                                      : Icons.description_outlined,
                              size: 14,
                              color: isGpt
                                  ? const Color(0xFF34D399)
                                  : const Color(0xFF93C5FD),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                ref.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFFE4E4E7),
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            if (item.attachments.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: item.attachments.map((att) {
                    Widget attachment;
                    if (att.isImage) {
                      attachment = RemoteImageThumb(
                        key: ValueKey(att.path ?? att.url ?? att),
                        client: widget.client,
                        hostId: _activeHostId,
                        attachment: att,
                      );
                    } else {
                      attachment = FileAttachmentChip(attachment: att);
                    }
                    return item.id == _highlightedItemId &&
                            _sourceResource?.isSourceAttachment(att) == true
                        ? ResourceSourceMarker(child: attachment)
                        : attachment;
                  }).toList(),
                ),
              ),
            if (displayText.isNotEmpty || quoteCount > 0)
              Builder(builder: (_) {
                final itemAnns = _annotationsByItem[item.id] ?? const <ChatInlineAnnotation>[];
                final matchedIds = itemAnns.isEmpty
                    ? const <String>{}
                    : matchedPlainAnnotationIds(displayText, itemAnns);
                final unmatched = itemAnns.isEmpty
                    ? const <ChatInlineAnnotation>[]
                    : itemAnns.where((a) => !matchedIds.contains(a.id)).toList();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    GestureDetector(
                      onLongPress: () => _openUserMessageMenu(item),
                      child: Container(
                        constraints: BoxConstraints(
                          maxWidth: MediaQuery.of(context).size.width * 0.82,
                        ),
                        padding:
                            const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
                        decoration: BoxDecoration(
                          color: const Color(0xFF262629),
                          borderRadius: BorderRadius.circular(17),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (displayText.isNotEmpty)
                              AnnotatedPlainText(
                                text: displayText,
                                annotations: itemAnns,
                                onTapAnnotation: _openAnnotationDetail,
                                highlightComposerTokens: true,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14.5,
                                  height: 1.42,
                                ),
                              ),
                            if (displayText.isNotEmpty && quoteCount > 0)
                              const SizedBox(height: 4),
                            for (var i = 0; i < quoteCount; i++)
                              SentQuotePlaceholder(
                                number: i + 1,
                                text: annotations[i],
                                onTap: () => _locateQuote(annotations[i], reply: item, number: i + 1),
                                onLongPress: () => _showTextSelectionSheet(
                                  annotations[i],
                                  title: '引用 ${i + 1}',
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (unmatched.isNotEmpty)
                      AnnotationFallbackPills(
                        annotations: unmatched,
                        onTapAnnotation: _openAnnotationDetail,
                      ),
                  ],
                );
              }),
            if (item.status == 'queued')
              Padding(
                padding: const EdgeInsets.only(top: 3, right: 6),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  children: [
                    const Text('已排队', style: TextStyle(color: Color(0xFFFBBF24), fontSize: 10.5)),
                    if ((_queueCanSteer || _queueCanStart || _queueCanWait || _queueCanCancel) &&
                        item.id.startsWith('queue-'))
                      _queueAction(item),
                  ],
                ),
              ),
            if (item.createdAt > 0)
              Padding(
                padding: const EdgeInsets.only(top: 3, right: 6),
                child: Text(
                  _formatItemTime(item.createdAt),
                  style: const TextStyle(
                    color: Color(0xFF71717A),
                    fontSize: 10.5,
                  ),
                ),
              ),
          ],
        ),
      );
    }

    if (item.kind == 'error') {
      final errTitle = (item.title?.trim().isNotEmpty ?? false)
          ? item.title!.trim()
          : '运行失败';
      final errBody = item.text.trim();
      final errDetail = item.detail?.trim() ?? '';
      final copyText = [
        errTitle,
        if (errBody.isNotEmpty && errBody != errTitle) errBody,
        if (errDetail.isNotEmpty) errDetail,
      ].join('\n');
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFF2B1215),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: const Color(0xFFEF4444).withValues(alpha: 0.45),
              width: 0.9,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    size: 15,
                    color: Color(0xFFF87171),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      errTitle,
                      style: const TextStyle(
                        color: Color(0xFFFCA5A5),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (item.createdAt > 0)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Text(
                        _formatItemTime(item.createdAt),
                        style: const TextStyle(
                          color: Color(0xFFF87171),
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: copyText));
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('已复制错误信息'),
                            duration: Duration(seconds: 1),
                          ),
                        );
                      }
                    },
                    child: const Padding(
                      padding: EdgeInsets.all(2),
                      child: Icon(
                        Icons.copy_rounded,
                        size: 13.5,
                        color: Color(0xFFFCA5A5),
                      ),
                    ),
                  ),
                ],
              ),
              if (errBody.isNotEmpty && errBody != errTitle) ...[
                const SizedBox(height: 5),
                SelectableText(
                  errBody,
                  style: const TextStyle(
                    color: Color(0xFFFEE2E2),
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ],
              if (errDetail.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  errDetail,
                  style: const TextStyle(
                    color: Color(0xFFFCA5A5),
                    fontSize: 10.5,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (item.kind == 'system' || _isHandoffReasoning(item)) {
      final dividerText = _isHandoffReasoning(item)
          ? _formatHandoffDivider(item)
          : item.text;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Center(
          child: Text(
            dividerText,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Color(0xFF71717A), fontSize: 11),
          ),
        ),
      );
    }

    if (item.kind == 'tool' || item.kind == 'reasoning') {
      final expanded = _expandedTools.contains(item.id);
      final isResourceSource = item.id == _highlightedItemId && _sourceResource != null;
      final isReasoning = item.kind == 'reasoning';
      final hasBody = (isReasoning && item.text.trim().isNotEmpty) ||
          (item.detail?.isNotEmpty ?? false) || item.changes.isNotEmpty;
      final customTitle = item.title?.trim() ?? '';
      final header = isReasoning
          ? (item.isRunning
              ? '正在思考…'
              : (customTitle.isNotEmpty ? customTitle : '思考过程'))
          : (customTitle.isNotEmpty ? customTitle : item.text);
      final compact = !isReasoning && !expanded;
      final preview = compact ? _compactCommandLabel(header) : header;

      return Padding(
        padding: EdgeInsets.symmetric(vertical: compact ? 2 : 3),
        child: GestureDetector(
          onTap: () {
            if (item.changes.isNotEmpty || (isReasoning && item.text.trim().isNotEmpty)) {
              setState(() {
                if (expanded) {
                  _expandedTools.remove(item.id);
                } else {
                  _expandedTools.add(item.id);
                }
              });
            } else {
              _openToolDetailSheet(item, header);
            }
          },
          onLongPress: () => _openToolContextMenu(item, header),
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: compact ? 9 : 10, vertical: compact ? 4 : 6),
            decoration: BoxDecoration(
              color: const Color(0xFF121214),
              borderRadius: BorderRadius.circular(compact ? 8 : 10),
              border: Border.all(
                color: isReasoning && item.isRunning
                    ? const Color(0xFF3B82F6).withValues(alpha: 0.45)
                    : const Color(0xFF232327),
                width: 0.8,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (item.isRunning)
                      const CodexArcSpinner(size: 11.5, strokeWidth: 1.5)
                    else
                      Icon(
                        isReasoning
                            ? Icons.auto_awesome_rounded
                            : Icons.terminal_rounded,
                        size: compact ? 11.5 : 13,
                        color: item.status == 'failed'
                            ? const Color(0xFFF87171)
                            : isReasoning
                                ? const Color(0xFFA5B4FC)
                                : const Color(0xFF71717A),
                      ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        preview,
                        maxLines: expanded ? 6 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: const Color(0xFFA1A1AA),
                          fontSize: compact ? 11 : 12.5,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                    if (isReasoning && item.text.trim().isNotEmpty)
                      ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 32, minHeight: 28),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () => _openToolDetailSheet(item, header),
                          child: const Center(
                            child: Icon(Icons.open_in_full_rounded,
                                size: 12, color: Color(0xFF71717A)),
                          ),
                        ),
                      ),
                    if (hasBody)
                      Icon(
                        expanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: compact ? 13 : 15,
                        color: const Color(0xFF71717A),
                      ),
                  ],
                ),
                // Keep the collapsed preview compact while streaming and expanded text remain readable.
                if (isReasoning && item.text.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    item.text.trim(),
                    maxLines: (expanded || item.isRunning) ? null : 2,
                    overflow: (expanded || item.isRunning)
                        ? TextOverflow.visible
                        : TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFA1A1AA),
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                ],
                if (expanded && item.changes.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ...List.generate(item.changes.length, (ci) {
                    final ch = item.changes[ci];
                    return InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => DiffDetailScreen(
                              files: item.changes,
                              initialIndex: ci,
                            ),
                          ),
                        );
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            vertical: 6, horizontal: 4),
                        child: Row(
                          children: [
                            const Icon(Icons.description_outlined,
                                size: 14, color: Color(0xFFA5B4FC)),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                ch.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFFE4E4E7),
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            if (ch.additions > 0)
                              Text('+${ch.additions}',
                                  style: const TextStyle(
                                      color: Color(0xFF4ADE80),
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600)),
                            if (ch.deletions > 0) ...[
                              const SizedBox(width: 5),
                              Text('-${ch.deletions}',
                                  style: const TextStyle(
                                      color: Color(0xFFF87171),
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600)),
                            ],
                            const SizedBox(width: 4),
                            const Icon(Icons.chevron_right_rounded,
                                size: 15, color: Color(0xFF9CA3AF)),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
                if (expanded && (item.changes.isEmpty || isResourceSource) &&
                    (hasBody || isResourceSource)) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    isReasoning ? item.text : (item.detail?.isNotEmpty == true ? item.detail! : item.text),
                    style: const TextStyle(
                      color: Color(0xFF8E8E93),
                      fontSize: 12.5,
                      height: 1.45,
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    // Assistant / Plan message with rich Markdown (native long-press free text selection)
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            RichMarkdownView(
              data: item.text.isEmpty ? '…' : item.text,
              sourceResource: item.id == _highlightedItemId ? _sourceResource : null,
              sourceImageBuilder: item.id == _highlightedItemId && _sourceResource != null
                  ? (label, source) => GestureDetector(
                        onTap: () => _handleMarkdownLink(label, source),
                        child: ThreadResourceThumbnail(
                          client: widget.client,
                          hostId: _activeHostId,
                          resource: _sourceResource!,
                        ),
                      )
                  : null,
              fontSize: 15.5,
              selectable: true,
              onTapLink: (text, href, title) => _handleMarkdownLink(text, href),
              onQuoteSelection: (picked) {
                if (_isReadOnlyDuplicate) {
                  _notifyReadOnly();
                  return;
                }
                _addQuote(picked, '引用片段');
              },
              onAddNoteSelection: (picked) =>
                  _addThreadNote(picked, item: item, excerpt: picked),
              onAddNoteSelectionWithContext: (picked, srcCtx) =>
                  _addThreadNote(picked, item: item, excerpt: picked, sourceContext: srcCtx),
              onAddFavoriteSelection: (picked) =>
                  _addThreadFavorite(picked, item: item, excerpt: picked),
              onAddFavoriteSelectionWithContext: (picked, srcCtx) =>
                  _addThreadFavorite(picked, item: item, excerpt: picked, sourceContext: srcCtx),
              annotations: _annotationsByItem[item.id] ?? const [],
              onTapAnnotation: _openAnnotationDetail,
              onAddQuickCommandSelection: (picked) => _saveQuickCommand(picked),
              onInsertCodeToInput: (code) {
                if (_isReadOnlyDuplicate) {
                  _notifyReadOnly();
                  return;
                }
                final cur = _inputCtrl.text.trim();
                final next = cur.isEmpty ? code : '$cur\n\n$code';
                _inputCtrl.value = TextEditingValue(
                  text: next,
                  selection: TextSelection.collapsed(offset: next.length),
                );
                _focusNode.requestFocus();
              },
              onStartNewChatWithCode: (code) {
                HapticFeedback.lightImpact();
                final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
                final draft = CodexThread(
                  id: '',
                  hostId: _activeHostId,
                  title: '新对话',
                  preview: '',
                  cwd: _codexThread.cwd,
                  projectId: _codexThread.projectId,
                  pinned: false,
                  status: 'idle',
                  updatedAt: now,
                  createdAt: now,
                );
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => ChatScreen(
                      client: widget.client,
                      thread: draft,
                      initialAction: 'focus',
                      initialClip: DraftClip(
                        source: _title,
                        text: code,
                        attachments: const [],
                      ),
                    ),
                  ),
                );
              },
            ),
            if (item.isStreaming)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: CodexArcSpinner(size: 12.5, strokeWidth: 1.6),
              )
            else if (item.text.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _msgMicroBtn(
                      icon: Icons.copy_rounded,
                      tooltip: '复制',
                      onTap: () => _copyText(item.text),
                    ),
                    const SizedBox(width: 4),
                    _msgMicroBtn(
                      icon: Icons.format_quote_rounded,
                      tooltip: '引用回复',
                      onTap: () {
                        _addQuote(item.text, '助手');
                      },
                    ),
                    const SizedBox(width: 4),
                    _msgMicroBtn(
                      icon: Icons.refresh_rounded,
                      tooltip: '重试上一条提问',
                      onTap: () {
                        if (_isReadOnlyDuplicate) {
                          _notifyReadOnly();
                          return;
                        }
                        final source = _reading ?? _items;
                        final idx = source.indexWhere((e) => e.id == item.id);
                        String? lastPrompt;
                        for (var i = idx - 1; i >= 0; i--) {
                          if (source[i].kind == 'user' &&
                              source[i].text.trim().isNotEmpty) {
                            lastPrompt = source[i].text.trim();
                            break;
                          }
                        }
                        if (lastPrompt != null && !_sending) {
                          HapticFeedback.lightImpact();
                          _send(lastPrompt);
                        }
                      },
                    ),
                    const SizedBox(width: 4),
                    _msgMicroBtn(
                      icon: Icons.more_horiz_rounded,
                      tooltip: '更多',
                      onTap: () => _openAssistantMoreMenu(item),
                    ),
                    if (item.createdAt > 0) ...[
                      const Spacer(),
                      Text(
                        _formatItemTime(item.createdAt),
                        style: const TextStyle(
                          color: Color(0xFF71717A),
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
    );
  }

  String _formatItemTime(int unixTs) {
    final ms = unixTs > 1000000000000 ? unixTs : unixTs * 1000;
    final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    final now = DateTime.now();
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    final timePart = widget.client.exactTime ? '$hh:$mm:$ss' : '$hh:$mm';
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      return timePart;
    }
    final mo = dt.month.toString().padLeft(2, '0');
    final dd = dt.day.toString().padLeft(2, '0');
    return '$mo-$dd $timePart';
  }

  Widget _msgMicroBtn({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 26, minHeight: 22),
          child: Center(
            child: Icon(icon, size: 12.5, color: const Color(0xFF71717A)),
          ),
        ),
      ),
    );
  }

  void _showTextSelectionSheet(
    String text, {
    bool allowQuote = false,
    ChatItem? item,
    String? title,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141417),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sctx).height * 0.78,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
            child: ListBody(children: [
              if (title != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(title, style: const TextStyle(
                    color: Color(0xFF8BC5FF),
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  )),
                ),
              SelectableText(
                text,
                contextMenuBuilder: (tctx, editableState) {
                  final value = editableState.textEditingValue;
                  final selected = value.selection.isCollapsed
                      ? ''
                      : value.selection.textInside(value.text).trim();
                  final buttons = List<ContextMenuButtonItem>.from(
                      editableState.contextMenuButtonItems);
                  if (selected.isNotEmpty) {
                    buttons.insert(
                      0,
                      ContextMenuButtonItem(
                        label: '存为快捷指令',
                        onPressed: () {
                          ContextMenuController.removeAny();
                          _saveQuickCommand(selected);
                        },
                      ),
                    );
                    buttons.insert(
                      0,
                      ContextMenuButtonItem(
                        label: '加入收藏',
                        onPressed: () {
                          final selIdx = value.text.indexOf(selected);
                          final srcCtx = selIdx >= 0
                              ? value.text.substring(
                                  (selIdx - 24).clamp(0, value.text.length),
                                  (selIdx + selected.length + 24)
                                      .clamp(0, value.text.length),
                                ).trim()
                              : null;
                          ContextMenuController.removeAny();
                          _addThreadFavorite(
                            selected,
                            item: item,
                            excerpt: selected,
                            sourceContext: srcCtx,
                          );
                        },
                      ),
                    );
                    buttons.insert(
                      0,
                      ContextMenuButtonItem(
                        label: '加入笔记本',
                        onPressed: () {
                          final selIdx = value.text.indexOf(selected);
                          final srcCtx = selIdx >= 0
                              ? value.text.substring(
                                  (selIdx - 24).clamp(0, value.text.length),
                                  (selIdx + selected.length + 24)
                                      .clamp(0, value.text.length),
                                ).trim()
                              : null;
                          ContextMenuController.removeAny();
                          _addThreadNote(
                            selected,
                            item: item,
                            excerpt: selected,
                            sourceContext: srcCtx,
                          );
                        },
                      ),
                    );
                    if (allowQuote) {
                      buttons.insert(
                        0,
                        ContextMenuButtonItem(
                          label: '引用',
                          onPressed: () {
                            ContextMenuController.removeAny();
                            Navigator.pop(sctx);
                            if (_isReadOnlyDuplicate) {
                              _notifyReadOnly();
                              return;
                            }
                            _addQuote(selected, '引用片段');
                          },
                        ),
                      );
                    }
                  }
                  return AdaptiveTextSelectionToolbar.buttonItems(
                    anchors: editableState.contextMenuAnchors,
                    buttonItems: buttons,
                  );
                },
                style: const TextStyle(
                  color: Color(0xFFF4F4F5),
                  fontSize: 15,
                  height: 1.55,
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  void _openUserMessageMenu(ChatItem item) {
    _unfocus();
    HapticFeedback.mediumImpact();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1C1C1F),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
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
            const SizedBox(height: 8),
            ListTile(
              leading: const Icon(Icons.copy_rounded,
                  color: Colors.white, size: 20),
              title: const Text('复制',
                  style: TextStyle(color: Colors.white, fontSize: 15)),
              onTap: () {
                Navigator.pop(ctx);
                _copyText(item.text);
              },
            ),
            ListTile(
              leading: const Icon(Icons.text_fields_rounded,
                  color: Colors.white, size: 20),
              title: const Text('选择文本',
                  style: TextStyle(color: Colors.white, fontSize: 15)),
              onTap: () {
                Navigator.pop(ctx);
                _showTextSelectionSheet(item.text, item: item);
              },
            ),
            if (!_isReadOnlyDuplicate &&
                !_sending &&
                !_threadId.startsWith('t3:'))
              ListTile(
                leading: const Icon(Icons.edit_outlined,
                    color: Colors.white, size: 20),
                title: const Text('从此处编辑回退',
                    style: TextStyle(color: Colors.white, fontSize: 15)),
                onTap: () {
                  Navigator.pop(ctx);
                  _confirmEditRollback(item);
                },
              ),
            ListTile(
              leading: const Icon(Icons.bookmark_add_outlined,
                  color: Color(0xFF60A5FA), size: 20),
              title: const Text('加入笔记本',
                  style: TextStyle(color: Colors.white, fontSize: 15)),
              onTap: () {
                Navigator.pop(ctx);
                _addThreadNote(item.text, item: item, excerpt: item.text.trim());
              },
            ),
            ListTile(
              leading: const Icon(Icons.star_outline_rounded,
                  color: Color(0xFFFBBF24), size: 20),
              title: const Text('加入收藏',
                  style: TextStyle(color: Colors.white, fontSize: 15)),
              onTap: () {
                Navigator.pop(ctx);
                _addThreadFavorite(item.text, item: item, excerpt: item.text.trim());
              },
            ),
            ListTile(
              leading: const Icon(Icons.bolt_rounded,
                  color: Color(0xFFFBBF24), size: 20),
              title: const Text('存为快捷指令',
                  style: TextStyle(color: Colors.white, fontSize: 15)),
              onTap: () {
                Navigator.pop(ctx);
                _saveQuickCommand(item.text);
              },
            ),
            ListTile(
              leading: const Icon(Icons.format_quote_rounded,
                  color: Colors.white, size: 20),
              title: const Text('引用回复',
                  style: TextStyle(color: Colors.white, fontSize: 15)),
              onTap: () {
                Navigator.pop(ctx);
                _addQuote(item.text, '自己');
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmEditRollback(ChatItem item) async {
    final source = _reading ?? _items;
    final idx = source.indexWhere((e) => e.id == item.id);
    if (idx < 0) return;
    // Count how many user turns from this item to the end of the chat
    int numTurns = 0;
    for (var i = idx; i < source.length; i++) {
      if (source[i].kind == 'user') numTurns++;
    }
    if (numTurns <= 0) numTurns = 1;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        backgroundColor: const Color(0xFF141417),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: Color(0xFF2C2C30)),
        ),
        title: const Text(
          '从此处编辑回退？',
          style: TextStyle(
              color: Colors.white, fontSize: 17, fontWeight: FontWeight.w600),
        ),
        content: Text(
          '将对话回退到此消息之前（撤销最近 $numTurns 轮对话），原消息文本会回到输入框中，已修改的本地文件保持不变。',
          style: const TextStyle(
              color: Color(0xFFA1A1AA), fontSize: 13.5, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: const Text('取消',
                style: TextStyle(color: Color(0xFF8E8E93))),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF2563EB),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('回退并编辑'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    HapticFeedback.mediumImpact();
    try {
      if (_threadId.isNotEmpty) {
        await widget.client.rollbackThread(
          _activeHostId,
          _threadId,
          numTurns: numTurns,
          itemId: item.id,
        );
      }
      if (!mounted) return;
      setState(() {
        final curIdx = _items.indexWhere((e) => e.id == item.id);
        if (curIdx >= 0) {
          _items.removeRange(curIdx, _items.length);
        }
        _reading = null;
        _status = 'idle';
      });
      _inputCtrl.text = item.text;
      _inputCtrl.selection =
          TextSelection.collapsed(offset: _inputCtrl.text.length);
      _focusNode.requestFocus();
    } catch (e) {
      if (mounted) {
        setState(() => _error =
            '回退失败: ${e.toString().replaceFirst("Exception: ", "")}');
      }
    }
  }

  bool _forking = false;

  Future<void> _forkFromReply(ChatItem item) async {
    if (_threadId.isEmpty || _forking) return;
    final sourceId = _activeHostId;
    final threadId = _threadId;
    final source = widget.client.hosts[sourceId]?.threads[threadId] ?? _codexThread;
    final target = await showBranchTargetSheet(context, widget.client, sourceId, source);
    if (!mounted || target == null || _forking ||
        _threadId != threadId || _activeHostId != sourceId) {
      return;
    }
    final items = _reading ?? _items;
    final idx = items.indexWhere((m) => m.id == item.id);
    if (idx < 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('原回复已更新，请重新选择')));
      return;
    }
    _forking = true;
    HapticFeedback.mediumImpact();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('正在创建对话分支…', style: TextStyle(color: Colors.white)),
        backgroundColor: Color(0xFF27272E),
        duration: Duration(seconds: 2),
      ),
    );
    try {
      final res = target.hostId == sourceId
          ? await widget.client.forkThread(
              sourceId, threadId, project: target.project, itemId: item.id,
              trailingTurns: items.skip(idx + 1).where((m) => m.kind == 'user').length,
            )
          : await widget.client.importBranch(
              sourceId: sourceId, threadId: threadId, hostId: target.hostId,
              project: target.project!, title: _title,
              history: items.sublist(0, idx + 1), more: _hasMore, before: _beforeOrdinal,
            );
      if (!mounted) return;
      final newId = (res['threadId'] ?? '').toString();
      if (newId.isEmpty) throw Exception('未返回新分支 ID');
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final branchedThread = CodexThread(
        id: newId,
        hostId: target.hostId,
        title: (res['title'] ?? '[分支] $_title').toString(),
        preview: item.text.trim(),
        cwd: (res['cwd'] ?? target.project?.path ?? source.cwd).toString(),
        projectId: res['projectId']?.toString() ?? target.project?.id ?? source.projectId,
        pinned: false,
        status: 'idle',
        updatedAt: nowSec,
        createdAt: nowSec,
      );
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              res['metadataCopyIncomplete'] == true
                  ? '已创建分支，部分笔记或附件未能复制'
                  : '已创建对话分支，正在进入新分支…',
              style: const TextStyle(color: Colors.white),
            ),
            backgroundColor: const Color(0xFF1E293B),
            duration: const Duration(seconds: 2),
          ),
        );
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ChatScreen(
            client: widget.client,
            thread: branchedThread,
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(e.toString().contains('操作不受支持')
                  ? '目标机器的 Bridge 需要更新才能创建此分支'
                  : '创建分支失败: ${e.toString().replaceFirst("Exception: ", "")}',
                  style: const TextStyle(color: Color(0xFFFEE2E2))),
              backgroundColor: const Color(0xFF3B1A1F),
            ),
          );
      }
    } finally {
      _forking = false;
    }
  }

  String _buildTranscriptText({int maxChars = 12000}) {
    final items = (_reading ?? _items)
        .where((m) => (m.kind == 'user' || m.kind == 'assistant') && m.text.trim().isNotEmpty)
        .toList();
    if (items.isEmpty) return '';
    final blocks = <String>[];
    for (final m in items) {
      final role = m.kind == 'user' ? '用户' : '助手';
      blocks.add('### $role\n${m.text.trim()}');
    }
    var body = blocks.join('\n\n---\n\n');
    if (body.length > maxChars) {
      body = '...(已截取最近部分)\n\n${body.substring(body.length - maxChars)}';
    }
    return body;
  }

  void _openDraftWithText(String text, {String? titleHint}) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final draft = CodexThread(
      id: '',
      hostId: _activeHostId,
      title: titleHint ?? '新对话',
      preview: '',
      cwd: _codexThread.cwd,
      projectId: _codexThread.projectId,
      pinned: false,
      status: 'idle',
      updatedAt: now,
      createdAt: now,
    );
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          client: widget.client,
          thread: draft,
          initialAction: 'focus',
          initialClip: DraftClip(
            source: _title,
            text: text,
            attachments: const [],
          ),
        ),
      ),
    );
  }

  bool _convertingToT3 = false;

  bool _takingOverToT3 = false;

  bool get _canTakeOver => !_takingOverToT3 && !_isDraft && _threadId.isNotEmpty &&
      !_threadId.startsWith('t3:') && _geminiConvId == null && _chatGptConvId == null &&
      !_isReadOnlyDuplicate;

  Future<void> _takeoverByT3() async {
    if (!_canTakeOver) return;
    final target = (_activeHostId, _threadId);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1F),
        title: const Text('由 T3 接管对话', style: TextStyle(color: Colors.white, fontSize: 16)),
        content: Text(
          _status == 'active'
              ? '当前 Codex 会话正在运行。接管会通过 T3 原生导入绑定真实会话 ID（不是静态复制），建议先等本轮结束或在桌面端停止后再接管。'
              : '将通过 T3 原生 agentSessions.import 绑定此 Codex 会话的真实 ID（不是静态复制文本）。接管后 T3 会直接 thread/resume 续跑，并支持直插、取消队列和切换模型。',
          style: const TextStyle(color: Color(0xFFD4D4D8), fontSize: 13.5, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消', style: TextStyle(color: Color(0xFFA1A1AA))),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF7C3AED)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('接管并跳转'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || target != (_activeHostId, _threadId)) return;
    await _runTakeover();
  }

  Future<String> _runTakeover() async {
    if (!_canTakeOver) return '这个会话现在不能接管。';
    final targetKey = (_activeHostId, _threadId);
    setState(() => _takingOverToT3 = true);
    HapticFeedback.mediumImpact();
    try {
      final res = await widget.client.request(
        _activeHostId,
        'thread.takeoverT3',
        {'threadId': _threadId},
        timeout: const Duration(seconds: 55),
      );
      final t3Id = (res['threadId'] ?? '').toString().trim();
      if (t3Id.isEmpty) throw Exception('未返回 T3 会话 ID');
      if (!mounted || targetKey != (_activeHostId, _threadId) || !_panelVisible) {
        return 'T3已经接管，当前窗口没有切换。';
      }
      final already = res['alreadyTakenOver'] == true;
      final forked = res['forked'] == true;
      final wasActive = res['wasActive'] == true;
      final releasedLock = res['releasedLock'] == true;
      final takeoverMsg = res['metadataCopyIncomplete'] == true
          ? 'T3 已接管，部分笔记或附件未能复制'
          : already
          ? (releasedLock ? '已自动释放写入锁并切到 T3 会话' : '此会话已在 T3 中，已为你切换过去')
          : forked
              ? (wasActive ? '原对话运行中，已基于最近完成回合自动分叉到 T3' : '原对话被桌面端占用，已自动创建解锁副本并由 T3 接管')
              : '已由 T3 接管，可直接续跑和插话';
      final target = widget.client.hosts[_activeHostId]?.threads[t3Id] ??
          CodexThread(
            id: t3Id,
            hostId: _activeHostId,
            title: (res['title'] ?? _title).toString(),
            preview: 'T3 · codex',
            cwd: _codexThread.cwd,
            projectId: _codexThread.projectId,
            pinned: false,
            status: 'idle',
            updatedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
            createdAt: _codexThread.createdAt,
            provider: 'codex',
            nativeThreadIds: [_threadId],
          );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(takeoverMsg),
          duration: const Duration(seconds: 3),
        ),
      );
      _openOwningT3Thread(target);
      return already
          ? '已经切到原来的T3会话。'
          : (forked ? '已自动分叉解锁并由T3接管。' : 'T3已接管，可以接着说了。');
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: const Color(0xFF7F1D1D),
        ),
      );
      return '没能确认接管结果，先别重复操作。';
    } finally {
      if (mounted) setState(() => _takingOverToT3 = false);
    }
  }

  Future<void> _convertToT3Conversation() async {
    if (_convertingToT3) return;
    final draftText = _inputCtrl.text.trim();
    final transcript = _buildTranscriptText();
    final fallbackContent = transcript.isNotEmpty
        ? '以下是原对话「$_title」的完整内容，请在 T3 中基于此继续：\n\n$transcript'
            '${draftText.isNotEmpty ? '\n\n---\n### 继续补充\n$draftText' : ''}'
        : draftText;
    if (fallbackContent.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前没有可转换的对话内容')),
      );
      return;
    }
    if (_codexThread.cwd.isEmpty) {
      _openDraftWithText(fallbackContent, titleHint: '[T3] $_title');
      return;
    }
    _convertingToT3 = true;
    HapticFeedback.mediumImpact();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('正在保存上下文并创建 T3 对话…', style: TextStyle(color: Colors.white)),
        backgroundColor: Color(0xFF27272E),
        duration: Duration(seconds: 2),
      ),
    );
    var content = fallbackContent;
    try {
      if (transcript.isNotEmpty) {
        try {
          final bundle = await widget.client.request(
            _activeHostId,
            'context.bundle',
            {
              'title': _title.isEmpty ? '原对话' : _title,
              'text': transcript,
              'forceFile': true,
            },
            timeout: const Duration(seconds: 15),
          );
          final transcriptPath = (bundle['transcriptPath'] ?? '').toString().trim();
          if (transcriptPath.isNotEmpty) {
            final safeTitle = _title.isEmpty ? '原对话' : _title;
            content = '继续「$safeTitle」\n\n'
                '原对话上下文已保存到本地文件：$transcriptPath\n'
                '请先阅读该文件，再接着往下处理。'
                '${draftText.isNotEmpty ? '\n\n$draftText' : ''}';
          }
        } catch (_) {
          // Graceful fallback to inline transcript when host does not support forceFile bundling.
        }
      }
      final res = await widget.client.startThread(
        _activeHostId,
        _codexThread.cwd,
        content,
        provider: 't3',
      );
      if (!mounted) return;
      final newId = (res['threadId'] ?? '').toString();
      if (newId.isEmpty) throw Exception('未返回新 T3 对话 ID');
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final t3Thread = CodexThread(
        id: newId,
        hostId: _activeHostId,
        title: '[T3] ${_title.isEmpty ? "新对话" : _title}',
        preview: draftText.isNotEmpty
            ? draftText
            : (content.runes.length > 120
                ? String.fromCharCodes(content.runes.take(120))
                : content),
        cwd: _codexThread.cwd,
        projectId: _codexThread.projectId,
        pinned: false,
        status: 'active',
        updatedAt: nowSec,
        createdAt: nowSec,
      );
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('已创建 T3 对话，正在跳转…', style: TextStyle(color: Colors.white)),
            backgroundColor: Color(0xFF1E293B),
            duration: Duration(seconds: 2),
          ),
        );
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ChatScreen(client: widget.client, thread: t3Thread),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('直接创建 T3 失败，已打开预填草稿：${e.toString().replaceFirst("Exception: ", "")}'),
          ),
        );
      _openDraftWithText(content, titleHint: '[T3] $_title');
    } finally {
      _convertingToT3 = false;
    }
  }

  void _openComposerToolsSheet() {
    _unfocus();
    HapticFeedback.selectionClick();
    final items = _reading ?? _items;
    ChatItem? latestBranchTarget;
    for (final m in items.reversed) {
      if (m.kind == 'assistant' && m.text.trim().isNotEmpty) {
        latestBranchTarget = m;
        break;
      }
    }
    latestBranchTarget ??= items.isNotEmpty ? items.last : null;
    final hasThread = _threadId.isNotEmpty && !_isDraft;
    final hasTranscript = items.any(
      (m) => (m.kind == 'user' || m.kind == 'assistant') && m.text.trim().isNotEmpty,
    );
    final hasComposerContent = _inputCtrl.text.trim().isNotEmpty ||
        _pendingAttachments.isNotEmpty ||
        _pendingMentions.isNotEmpty ||
        _pendingQuotes.isNotEmpty;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: const Color(0xFF1C1C1F),
      builder: (ctx) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.72),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(18, 0, 18, 8),
                child: Text(
                  '快捷功能',
                  style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
              if (hasThread)
                ListTile(
                  leading: const Icon(Icons.dashboard_outlined, color: Color(0xFF60A5FA)),
                  title: const Text('会话详情', style: TextStyle(color: Colors.white)),
                  subtitle: const Text('查看 Git 仓库改动、谱系、子代理、额度与统计',
                      style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _openThreadDetailSheet();
                  },
                ),
              if (hasThread && latestBranchTarget != null)
                ListTile(
                  leading: const Icon(Icons.call_split_rounded, color: Color(0xFF93C5FD)),
                  title: const Text('创建新分支', style: TextStyle(color: Colors.white)),
                  subtitle: const Text('从当前最新回复分叉出新对话，可选原项目或跨机器',
                      style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _forkFromReply(latestBranchTarget!);
                  },
                ),
              if (_canTakeOver)
                ListTile(
                  leading: const Icon(Icons.swap_horiz_rounded, color: Color(0xFF34D399)),
                  title: const Text('由 T3 接管对话', style: TextStyle(color: Colors.white)),
                  subtitle: const Text('绑定原 Codex 会话 ID，在 T3 中真实续跑并支持直插/队列',
                      style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12)),
                  onTap: () {
                    Navigator.pop(ctx);
                    unawaited(_takeoverByT3());
                  },
                ),
              if (!_canTakeOver && !_isReadOnlyDuplicate && !_threadId.startsWith('t3:') && !_isDraft)
                ListTile(
                  leading: const Icon(Icons.bolt_rounded, color: Color(0xFFA78BFA)),
                  title: const Text('带上下文转 T3', style: TextStyle(color: Colors.white)),
                  subtitle: const Text('保存原文为本地文件，仅发送简短续接指令',
                      style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _convertToT3Conversation();
                  },
                ),
              ListTile(
                leading: const Icon(Icons.terminal_rounded, color: Color(0xFF6EE7B7)),
                title: const Text('插入快捷指令', style: TextStyle(color: Colors.white)),
                onTap: () async {
                  Navigator.pop(ctx);
                  if (_isReadOnlyDuplicate) {
                    _notifyReadOnly();
                    return;
                  }
                  final picked = await showQuickCommandPicker(context);
                  if (picked != null && mounted) {
                    _restoreNoteToInput(picked.content);
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.open_in_new_rounded, color: Color(0xFFFCD34D)),
                title: const Text('用当前内容新开对话', style: TextStyle(color: Colors.white)),
                onTap: () {
                  Navigator.pop(ctx);
                  final seed = _inputCtrl.text.trim().isNotEmpty
                      ? _inputCtrl.text.trim()
                      : (latestBranchTarget?.text.trim() ?? '');
                  _openDraftWithText(seed);
                },
              ),
              if (hasTranscript)
                ListTile(
                  leading: const Icon(Icons.copy_all_rounded, color: Color(0xFFE4E4E7)),
                  title: const Text('复制整段对话', style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(ctx);
                    Clipboard.setData(ClipboardData(text: _buildTranscriptText(maxChars: 100000)));
                    HapticFeedback.lightImpact();
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已复制整段对话'), duration: Duration(seconds: 2)),
                    );
                  },
                ),
              if (_contextUsage != null)
                ListTile(
                  leading: const Icon(Icons.data_usage_rounded, color: Color(0xFF67E8F9)),
                  title: Text('上下文详情（${_contextUsage!.percent}%）',
                      style: const TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _openContextUsageSheet(_contextUsage!);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.vertical_align_bottom_rounded, color: Color(0xFFA1A1AA)),
                title: const Text('滚动到最新消息', style: TextStyle(color: Colors.white)),
                onTap: () {
                  Navigator.pop(ctx);
                  _scrollToLatest();
                },
              ),
              if (hasComposerContent)
                ListTile(
                  leading: const Icon(Icons.cleaning_services_outlined, color: Color(0xFFF87171)),
                  title: const Text('清空输入框', style: TextStyle(color: Color(0xFFFCA5A5))),
                  onTap: () {
                    Navigator.pop(ctx);
                    _inputCtrl.clear();
                    setState(() {
                      _pendingAttachments.clear();
                      _pendingMentions.clear();
            _syncComposerMentionTokens();
                      _pendingQuotes.clear();
                    });
                    _saveAttachments();
                    _flushDraft();
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _openAssistantMoreMenu(ChatItem item) {
    _unfocus();
    HapticFeedback.selectionClick();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1C1C1F),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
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
            const SizedBox(height: 8),
            ListTile(
              leading: const Icon(Icons.refresh_rounded,
                  color: Color(0xFFD4D4D8), size: 20),
              title: const Text('重试',
                  style: TextStyle(color: Colors.white, fontSize: 15)),
              onTap: () {
                Navigator.pop(ctx);
                if (_isReadOnlyDuplicate) {
                  _notifyReadOnly();
                  return;
                }
                final source = _reading ?? _items;
                final idx = source.indexWhere((e) => e.id == item.id);
                String? lastPrompt;
                for (var i = idx - 1; i >= 0; i--) {
                  if (source[i].kind == 'user' &&
                      source[i].text.trim().isNotEmpty) {
                    lastPrompt = source[i].text.trim();
                    break;
                  }
                }
                if (lastPrompt != null && !_sending) {
                  _send(lastPrompt);
                }
              },
            ),
            if (_threadId.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.call_split_rounded,
                    color: Color(0xFF93C5FD), size: 20),
                title: const Text('创建对话分支',
                    style: TextStyle(color: Colors.white, fontSize: 15)),
                subtitle: const Text(
                  '从此条回复派生独立新对话，原对话不受影响',
                  style: TextStyle(color: Color(0xFF71717A), fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right_rounded,
                    color: Color(0xFF71717A), size: 20),
                onTap: () {
                  Navigator.pop(ctx);
                  _forkFromReply(item);
                },
              ),
            const Divider(color: Color(0xFF27272A), height: 1),
            ListTile(
              leading: const Icon(Icons.copy_rounded,
                  color: Color(0xFFD4D4D8), size: 20),
              title: const Text('复制全部内容',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              onTap: () {
                Navigator.pop(ctx);
                _copyText(item.text);
              },
            ),
            ListTile(
              leading: const Icon(Icons.bookmark_add_outlined,
                  color: Color(0xFF60A5FA), size: 20),
              title: const Text('加入笔记本',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              onTap: () {
                Navigator.pop(ctx);
                _addThreadNote(item.text, item: item, excerpt: item.text.trim());
              },
            ),
            ListTile(
              leading: const Icon(Icons.star_outline_rounded,
                  color: Color(0xFFFBBF24), size: 20),
              title: const Text('加入收藏',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              onTap: () {
                Navigator.pop(ctx);
                _addThreadFavorite(item.text, item: item, excerpt: item.text.trim());
              },
            ),
            ListTile(
              leading: const Icon(Icons.bolt_rounded,
                  color: Color(0xFFFBBF24), size: 20),
              title: const Text('存为快捷指令',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              onTap: () {
                Navigator.pop(ctx);
                _saveQuickCommand(item.text);
              },
            ),
            ListTile(
              leading: const Icon(Icons.text_fields_rounded,
                  color: Color(0xFFD4D4D8), size: 20),
              title: const Text('自由选择部分文本',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              onTap: () {
                Navigator.pop(ctx);
                _showTextSelectionSheet(item.text, allowQuote: true, item: item);
              },
            ),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
  }

  Future<void> _handleMarkdownLink(String label, String? href) async {
    if (href == null || href.trim().isEmpty) return;
    final link = href.trim();
    HapticFeedback.lightImpact();

    // 0. T3 interactive HTML render card -> open in-app Chrome Custom Tab
    if (link.startsWith('t3-html://')) {
      final attId = link.substring('t3-html://'.length).trim();
      final base = widget.client.directHttpBaseForHost(_activeHostId);
      if (attId.isEmpty || base == null || base.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('当前主机未建立直连，暂无法打开交互式 HTML 图表')),
          );
        }
        return;
      }
      final uri = Uri.parse(
        '$base/t3-html?id=${Uri.encodeQueryComponent(attId)}&token=${Uri.encodeQueryComponent(widget.client.token)}',
      );
      try {
        final launched = await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
        if (!launched && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('无法打开交互式 HTML 图表')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('打开 HTML 图表失败：$e')),
          );
        }
      }
      return;
    }

    // 1. Web URL -> open in system browser
    if (link.startsWith('http://') ||
        link.startsWith('https://') ||
        link.startsWith('mailto:')) {
      final uri = Uri.tryParse(link);
      if (uri != null) {
        try {
          final launched =
              await launchUrl(uri, mode: LaunchMode.externalApplication);
          if (!launched && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('无法打开链接，已复制到剪贴板')),
            );
            _copyText(link);
          }
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('打开链接失败，已复制到剪贴板')),
            );
            _copyText(link);
          }
        }
      }
      return;
    }

    // 2. Codex thread:// link -> jump directly to that thread
    if (link.startsWith('thread://')) {
      final uri = Uri.tryParse(link);
      final targetId = uri?.host.isNotEmpty == true
          ? uri!.host
          : link.replaceFirst('thread://', '').split('?').first;
      final hostMatches = widget.client.allThreads
          .where((t) => t.id == targetId && t.hostId == _activeHostId)
          .firstOrNull;
      final target = hostMatches ??
          widget.client.allThreads.where((t) => t.id == targetId).firstOrNull;
      if (target != null && mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => ChatScreen(client: widget.client, thread: target),
          ),
        );
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('未找到对应的引用会话', style: TextStyle(color: Colors.white)),
            backgroundColor: Color(0xFF27272E),
          ),
        );
      }
      return;
    }

    // 3. Local file path (file:///... or C:/... or /...) -> rich multi-type preview inside app!
    if (!mounted) return;
    _unfocus();
    await showFilePreviewSheet(
      context: context,
      client: widget.client,
      hostId: _activeHostId,
      path: link,
      label: label,
      onTapLink: (t, h) => _handleMarkdownLink(t, h),
    );
  }

  String? _extractFirstUrl(String text) {
    final m = RegExp(r'https?://[^\s\)\]>"]+').firstMatch(text);
    return m?.group(0);
  }

  void _openToolDetailSheet(ChatItem item, String header) {
    _unfocus();
    HapticFeedback.lightImpact();
    final body = item.kind == 'reasoning'
        ? item.text
        : (item.detail?.isNotEmpty == true ? item.detail! : item.text);
    final url = _extractFirstUrl('$header\n$body');

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF121215),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.68,
        minChildSize: 0.35,
        maxChildSize: 0.94,
        builder: (ctx, scrollCtrl) => Column(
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
              padding: const EdgeInsets.fromLTRB(18, 12, 10, 8),
              child: Row(
                children: [
                  Icon(
                    item.kind == 'reasoning'
                        ? Icons.auto_awesome_rounded
                        : header.startsWith('搜索')
                            ? Icons.search_rounded
                            : Icons.terminal_rounded,
                    size: 16,
                    color: const Color(0xFFA5B4FC),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      header,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (url != null)
                    IconButton(
                      tooltip: '浏览器打开',
                      icon: const Icon(Icons.open_in_new_rounded,
                          size: 16, color: Color(0xFF93C5FD)),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _handleMarkdownLink(url, url);
                      },
                    ),
                  IconButton(
                    tooltip: '复制全部',
                    icon: const Icon(Icons.copy_rounded,
                        size: 16, color: Color(0xFFA1A1AA)),
                    onPressed: () => _copyText(body),
                  ),
                ],
              ),
            ),
            const Divider(color: Color(0xFF232328), height: 1),
            Expanded(
              child: SingleChildScrollView(
                controller: scrollCtrl,
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  width: double.infinity,
                  child: SelectableText(
                    body.isEmpty ? '（无额外输出内容）' : body,
                    style: const TextStyle(
                      color: Color(0xFFE4E4E7),
                      fontFamily: 'monospace',
                      fontSize: 12,
                      height: 1.5,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openToolContextMenu(ChatItem item, String header) {
    _unfocus();
    HapticFeedback.mediumImpact();
    final body = item.kind == 'reasoning'
        ? item.text
        : (item.detail?.isNotEmpty == true ? item.detail! : item.text);
    final url = _extractFirstUrl('$header\n$body');

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF141417),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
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
            const SizedBox(height: 8),
            ListTile(
              leading: const Icon(Icons.article_outlined, color: Colors.white),
              title: const Text('查看完整详情（支持自由选区复制）',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              onTap: () {
                Navigator.pop(ctx);
                _openToolDetailSheet(item, header);
              },
            ),
            ListTile(
              leading:
                  const Icon(Icons.copy_rounded, color: Color(0xFFA5B4FC)),
              title: const Text('复制标题 / 命令摘要',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              onTap: () {
                Navigator.pop(ctx);
                _copyText(header);
              },
            ),
            ListTile(
              leading:
                  const Icon(Icons.content_copy_rounded, color: Color(0xFF34D399)),
              title: const Text('复制全部详情与输出',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              onTap: () {
                Navigator.pop(ctx);
                _copyText(body);
              },
            ),
            if (url != null)
              ListTile(
                leading: const Icon(Icons.open_in_new_rounded,
                    color: Color(0xFF93C5FD)),
                title: const Text('在浏览器中打开链接',
                    style: TextStyle(color: Colors.white, fontSize: 14.5)),
                subtitle: Text(url,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Color(0xFF71717A), fontSize: 12)),
                onTap: () {
                  Navigator.pop(ctx);
                  _handleMarkdownLink(url, url);
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _copyText(String text) {
    Clipboard.setData(ClipboardData(text: text));
    HapticFeedback.selectionClick();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('已复制内容', style: TextStyle(color: Colors.white)),
        duration: Duration(seconds: 1),
        backgroundColor: Color(0xFF27272E),
      ),
    );
  }

  final Map<String, int> _quotaBannerSnoozedByHost = {};

  Widget _buildQuotaLimitBanner() {
    final q = widget.client.getCachedHostQuota(_activeHostId);
    if (q == null) return const SizedBox.shrink();
    final provKey = _selectedProvider == 'antigravity'
        ? 'antigravity'
        : (_selectedProvider == 'gemini' ? 'gemini' : 'codex');
    final provQuota = q[provKey] ?? q['codex'];
    if (provQuota is! Map) return const SizedBox.shrink();
    Map? hit;
    for (final key in ['primary', 'secondary']) {
      final w = provQuota[key];
      if (w is Map) {
        final pct = (w['usedPercent'] is num)
            ? (w['usedPercent'] as num).toDouble()
            : double.tryParse('${w['usedPercent'] ?? 0}') ?? 0;
        if (pct >= 99) {
          hit = w;
          break;
        }
      }
    }
    if (hit == null) return const SizedBox.shrink();
    final rawReset = hit['resetsAt'];
    int resetMs = 0;
    if (rawReset is num) {
      resetMs = rawReset > 1e11 ? rawReset.toInt() : (rawReset * 1000).toInt();
    } else if (rawReset is String) {
      resetMs = DateTime.tryParse(rawReset)?.millisecondsSinceEpoch ?? 0;
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final snoozedUntil = _quotaBannerSnoozedByHost[_activeHostId] ?? 0;
    if (snoozedUntil > nowMs &&
        (resetMs == 0 || snoozedUntil >= resetMs - 60000)) {
      return const SizedBox.shrink();
    }
    String resetLabel = '即将重置';
    if (resetMs > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(resetMs).toLocal();
      final now = DateTime.now();
      final hhmm =
          '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
      final sameDay =
          dt.year == now.year && dt.month == now.month && dt.day == now.day;
      resetLabel = sameDay
          ? '$hhmm 重置'
          : '${dt.month}-${dt.day.toString().padLeft(2, '0')} $hhmm 重置';
    }
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 2),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: const Color(0xFF2B2112),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: const Color(0xFFF59E0B).withValues(alpha: 0.45),
          width: 0.8,
        ),
      ),
      child: Row(
        children: [
          const Icon(Icons.speed_rounded, size: 14, color: Color(0xFFFBBF24)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '额度已用尽 · $resetLabel',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Color(0xFFFDE68A),
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          GestureDetector(
            onTap: () => showAutomationRulesSheet(
              context: context,
              client: widget.client,
              hostId: _activeHostId,
              scope: _threadId.isEmpty ? 'global' : 'thread',
              threadId: _threadId,
              threadTitle: _codexThread.title,
              cwd: _codexThread.cwd,
              initialDraftText: _inputCtrl.text.trim(),
            ),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(
                '重置后继续',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          GestureDetector(
            onTap: () => setState(() {
              _quotaBannerSnoozedByHost[_activeHostId] =
                  resetMs > nowMs ? resetMs : nowMs + 3600000;
            }),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(
                '静音至重置',
                style: TextStyle(
                  color: Color(0xFFD6D3D1),
                  fontSize: 11.5,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPendingAttachmentsBar() {
    if (_pendingAttachments.isEmpty) return const SizedBox.shrink();
    return Container(
      height: 78,
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 6),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(top: 6, right: 6),
        itemCount: _pendingAttachments.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, idx) {
          final att = _pendingAttachments[idx];
          return Stack(
            key: ObjectKey(att),
            clipBehavior: Clip.none,
            children: [
              if (att.isImage)
                GestureDetector(
                  onTap: () => openImageLightbox(
                    context,
                    bytes: _thumbBytes[att] ??= Uint8List.fromList(att.bytes),
                    title: att.name,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: EinkPhotoGuard(
                      child: Image.memory(
                        _thumbBytes[att] ??= att.bytes is Uint8List
                            ? att.bytes as Uint8List
                            : Uint8List.fromList(att.bytes),
                        cacheWidth: 192,
                        gaplessPlayback: true,
                        errorBuilder: (_, __, ___) =>
                            const Icon(Icons.broken_image_outlined),
                        width: 64,
                        height: 64,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                )
              else
                Container(
                  height: 64,
                  constraints: const BoxConstraints(maxWidth: 160),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1C1C1F),
                    borderRadius: BorderRadius.circular(12),
                    border:
                        Border.all(color: const Color(0xFF323237), width: 0.8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.insert_drive_file_outlined,
                          size: 18, color: Color(0xFFA5B4FC)),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          att.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ),
              Positioned(
                top: -4,
                right: -4,
                child: GestureDetector(
                  onTap: () {
                    if (_sending || _restoringDraft) return;
                    final isImg = att.isImage;
                    var ordinal = 0;
                    for (final entry in _pendingAttachments) {
                      if (entry.isImage == isImg) ordinal += 1;
                      if (identical(entry, att)) break;
                    }
                    setState(() {
                      _pendingAttachments.remove(att);
                      if (ordinal > 0) {
                        _inputCtrl.value = removeAndRenumberAttachmentToken(
                          _inputCtrl.value,
                          isImage: isImg,
                          removedNumber: ordinal,
                        );
                      }
                    });
                    _flushDraft();
                    _saveAttachments();
                  },
                  child: Container(
                    width: 20,
                    height: 20,
                    decoration: const BoxDecoration(
                      color: Color(0xFF3F3F46),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.close_rounded,
                        size: 13, color: Colors.white),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildFoldNonTextButton() {
    final hidden = _hideNonTextItems;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.selectionClick();
        _foldActivity(!hidden);
      },
      child: Tooltip(
        message: hidden ? '展开全部过程记录' : '折叠非文字内容（仅保留最新动静）',
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: hidden
                ? const Color(0xFF38BDF8).withValues(alpha: 0.16)
                : const Color(0xFF1A1A1E),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: hidden
                  ? const Color(0xFF38BDF8).withValues(alpha: 0.55)
                  : const Color(0xFF2B2B32),
              width: 0.7,
            ),
          ),
          child: Icon(
            hidden ? Icons.unfold_more_rounded : Icons.unfold_less_rounded,
            size: 16,
            color: hidden ? const Color(0xFF38BDF8) : const Color(0xFFA1A1AA),
          ),
        ),
      ),
    );
  }

  Widget _buildRunningTaskStrip() {
    final activeThreadScheduled = _scheduledTasks
        .where((t) => t.enabled && t.isThreadScoped)
        .toList();
    final runningTools = <ChatItem>[];
    bool hasStreamingReasoning = false;
    bool hasStreamingAssistant = false;
    for (int i = _items.length - 1; i >= 0; i--) {
      final it = _items[i];
      if (!it.isRunning) continue;
      if (it.kind == 'tool' || it.kind == 'subagent') {
        runningTools.add(it);
      } else if (it.kind == 'reasoning') {
        hasStreamingReasoning = true;
      } else if (it.kind == 'assistant') {
        hasStreamingAssistant = true;
      }
    }
    if (_status != 'active' &&
        runningTools.isEmpty &&
        activeThreadScheduled.isEmpty) {
      return const SizedBox.shrink();
    }
    if (_status != 'active' && runningTools.isEmpty) {
      final first = activeThreadScheduled.first;
      final extra = activeThreadScheduled.length - 1;
      final now = DateTime.now();
      return GestureDetector(
        onTap: _openRunningTasksSheet,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: const Color(0xFF14181F),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: const Color(0xFFFBBF24).withValues(alpha: 0.30),
              width: 0.7,
            ),
          ),
          child: Row(
            children: [
              const Icon(Icons.schedule_rounded, size: 12.5, color: Color(0xFFFBBF24)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  "${first.title} · ${first.countdownLabel(now)}${extra > 0 ? ' · 另有 $extra 项' : ''}",
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFFE4E4E7), fontSize: 10.5, height: 1.15),
                ),
              ),
              const SizedBox(width: 4),
              const Icon(Icons.open_in_full_rounded, size: 12, color: Color(0xFF71717A)),
            ],
          ),
        ),
      );
    }

    String extractConcreteCommand(ChatItem it) {
      final rawDetail = it.detail?.trim() ?? '';
      if (rawDetail.isNotEmpty) {
        final firstLine = rawDetail
            .split(RegExp(r'\r?\n'))
            .map((s) => s.trim())
            .firstWhere((s) => s.isNotEmpty, orElse: () => '');
        if (firstLine.startsWith(r'$ ')) {
          return firstLine.substring(2).trim();
        }
      }
      final t = it.title?.trim() ?? '';
      if (t.isNotEmpty && t != 'command_execution' && t != 'dynamic_tool') {
        return t;
      }
      final tx = it.text.trim();
      if (tx.isNotEmpty) return tx.replaceAll(RegExp(r'\s+'), ' ');
      if (rawDetail.isNotEmpty) {
        return rawDetail.replaceAll(RegExp(r'\s+'), ' ');
      }
      return it.kind == 'subagent' ? '子代理执行中' : '执行工具任务';
    }

    int? startEpochMsFor(ChatItem? it) {
      if (it != null && it.createdAt > 0) {
        return it.createdAt > 1000000000000
            ? it.createdAt
            : it.createdAt * 1000;
      }
      return _activeSince?.millisecondsSinceEpoch;
    }

    final lines = <({
      String text,
      bool isCmd,
      bool isSubagent,
      int? startMs,
    })>[];
    for (final t in runningTools.take(2)) {
      final cmd = extractConcreteCommand(t);
      final isSub = t.kind == 'subagent';
      lines.add((
        text: isSub ? '子代理 · $cmd' : cmd,
        isCmd: !isSub,
        isSubagent: isSub,
        startMs: startEpochMsFor(t),
      ));
    }
    if (runningTools.length > 2) {
      lines.add((
        text: '另有 ${runningTools.length - 2} 项后台任务运行中…',
        isCmd: false,
        isSubagent: false,
        startMs: null,
      ));
    } else if (lines.isEmpty && hasStreamingReasoning) {
      lines.add((
        text: '正在思考中…',
        isCmd: false,
        isSubagent: false,
        startMs: null,
      ));
    } else if (lines.isEmpty && hasStreamingAssistant) {
      lines.add((
        text: '正在生成回复…',
        isCmd: false,
        isSubagent: false,
        startMs: null,
      ));
    } else if (lines.isEmpty) {
      lines.add((
        text: '等待后端响应…',
        isCmd: false,
        isSubagent: false,
        startMs: null,
      ));
    }

    final primary = lines.first;
    final hasCmd = primary.isCmd;

    return GestureDetector(
      onTap: _openRunningTasksSheet,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5.5),
        decoration: BoxDecoration(
          color: const Color(0xFF141720),
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: (primary.isSubagent
                    ? const Color(0xFF818CF8)
                    : const Color(0xFF2DD4BF))
                .withValues(alpha: 0.34),
            width: 0.75,
          ),
        ),
        child: Row(
          children: [
            if (hasCmd)
              const Padding(
                padding: EdgeInsets.only(right: 5),
                child: Text(
                  '>_',
                  style: TextStyle(
                    color: Color(0xFF2DD4BF),
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    fontFamily: 'monospace',
                  ),
                ),
              )
            else
              const Padding(
                padding: EdgeInsets.only(right: 6),
                child: CodexArcSpinner(size: 11, strokeWidth: 1.5),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (int i = 0; i < lines.length; i++) ...[
                    if (i > 0) const SizedBox(height: 1.5),
                    Text(
                      lines[i].text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: i == 0
                            ? const Color(0xFFE4E4E7)
                            : const Color(0xFFA1A1AA),
                        fontSize: i == 0 ? 10.6 : 9.8,
                        fontFamily: lines[i].isCmd ? 'monospace' : null,
                        height: 1.2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (primary.startMs != null) ...[
              const SizedBox(width: 6),
              _LiveElapsedBadge(startMs: primary.startMs!),
            ],
            const SizedBox(width: 5),
            const Icon(
              Icons.open_in_full_rounded,
              size: 12,
              color: Color(0xFF71717A),
            ),
          ],
        ),
      ),
    );
  }

  void _openRunningTasksSheet() {
    HapticFeedback.selectionClick();
    final ticks = Stream<int>.periodic(
      const Duration(seconds: 1),
      (tick) => tick,
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF14151A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StreamBuilder<int>(
        stream: ticks,
        builder: (context, snapshot) => _buildRunningTasksSheet(ctx),
      ),
    );
  }

  String? get _activeElapsed {
    final started = _activeSince;
    if (_status != 'active' || started == null) return null;
    final elapsed = DateTime.now().difference(started);
    if (elapsed.inSeconds <= 0) return '0s';
    if (elapsed.inDays > 0) return '${elapsed.inDays}d ${elapsed.inHours % 24}h';
    if (elapsed.inHours > 0) return '${elapsed.inHours}h ${elapsed.inMinutes % 60}m';
    if (elapsed.inMinutes > 0) return '${elapsed.inMinutes}m ${elapsed.inSeconds % 60}s';
    return '${elapsed.inSeconds}s';
  }

  String _connectionLabel(ActiveTransport transport, int? rtt) {
    if (transport == ActiveTransport.disconnected) return '离线';
    final route = transport == ActiveTransport.direct ? '直连' : '中转';
    return rtt == null ? route : '$route ${rtt}ms';
  }

  Widget _buildTaskStatusButton(ActiveTransport transport, int? rtt) {
    final running = _isRunning;
    final interrupted = _isPaused || _status == 'stopped';
    final online = transport != ActiveTransport.disconnected;
    final color = running
        ? const Color(0xFF5EEAD4)
        : _isPaused
            ? const Color(0xFFFBBF24)
            : online && !interrupted ? const Color(0xFF6EE7B7) : const Color(0xFFA1A1AA);
    final label = interrupted ? _taskStatusLabel : _connectionLabel(transport, rtt);
    return Tooltip(
      message: '任务信息 · $_taskStatusLabel',
      child: TextButton(
        onPressed: _openRunningTasksSheet,
        style: TextButton.styleFrom(
          foregroundColor: color,
          backgroundColor: const Color(0xFF171A1C),
          side: BorderSide(color: color.withValues(alpha: 0.18)),
          minimumSize: const Size(0, 32),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          shape: const StadiumBorder(),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (running)
              const CodexArcSpinner(size: 12, strokeWidth: 1.6)
            else if (interrupted)
              Icon(_isPaused ? Icons.pause_rounded : Icons.stop_rounded,
                  size: 13, color: color)
            else
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color.withValues(alpha: 0.12),
                  border: Border.all(color: color, width: 1.35),
                ),
              ),
            const SizedBox(width: 5),
            if (running)
              ValueListenableBuilder<int>(
                valueListenable: _elapsedTick,
                builder: (_, __, ___) => Text(
                  _activeElapsed ?? '运行中',
                  style: const TextStyle(
                    fontSize: 11, fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              )
            else
              Text(label, style: const TextStyle(
                fontSize: 11, fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              )),
          ],
        ),
      ),
    );
  }

  Widget _buildRunningTasksSheet(BuildContext ctx) {
    final isActive = _isRunning;
    final client = widget.client;
    final transport = client.transportForHost(_activeHostId);
    final connection = _connectionLabel(transport, client.rttForHost(_activeHostId));
    final runningTools = <ChatItem>[];
    String itemLabel(ChatItem it) {
      final t = it.title?.trim() ?? '';
      if (t.isNotEmpty) return t;
      final tx = it.text.trim();
      if (tx.isNotEmpty) return tx;
      return '执行工具任务';
    }

    ChatItem? latestReasoning;
    ChatItem? latestAssistant;
    for (int i = _items.length - 1; i >= 0; i--) {
      final it = _items[i];
      if (!it.isRunning) continue;
      if (it.kind == 'tool' || it.kind == 'subagent') runningTools.add(it);
      if (latestReasoning == null &&
          it.kind == 'reasoning' &&
          !_isHandoffReasoning(it)) {
        latestReasoning = it;
      }
      if (latestAssistant == null && it.kind == 'assistant') {
        latestAssistant = it;
      }
    }
    int completedTools = 0;
    int userMsgCnt = 0;
    int aiMsgCnt = 0;
    for (final it in _items) {
      if (it.kind == 'tool' && !it.isRunning) completedTools++;
      if (it.kind == 'user') userMsgCnt++;
      if (it.kind == 'assistant') aiMsgCnt++;
    }
    final startedAtStr = isActive && _activeSince != null
        ? '${_activeSince!.hour.toString().padLeft(2, '0')}:${_activeSince!.minute.toString().padLeft(2, '0')}:${_activeSince!.second.toString().padLeft(2, '0')}'
        : null;
    final modelStr =
        _selectedModel ?? _resolveDefaultModelName(_selectedProvider);
    final autoApproved = _isDraft
        ? _draftAutoApproveCommands
        : _autoApproveCommands;

    Widget statTile(String label, String val, Color accent) => Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF1A1C24),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: accent.withValues(alpha: 0.25), width: 0.7),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              val,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: accent,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 10),
            ),
          ],
        ),
      ),
    );

    Widget infoTag(String text, {Color color = const Color(0xFFA1A1AA)}) =>
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: const Color(0xFF1C1E26),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFF2B2E3A), width: 0.6),
          ),
          child: Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        );

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(ctx).size.height * 0.72,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFF3F3F46),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  if (isActive)
                    const CodexArcSpinner(size: 14, strokeWidth: 1.8)
                  else
                    const Icon(
                      Icons.history_rounded,
                      size: 16,
                      color: Color(0xFF9CA3AF),
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '任务信息 · $_taskStatusLabel',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (!_isDraft && _threadId.isNotEmpty)
                    IconButton(
                      tooltip: '会话详情',
                      onPressed: () {
                        Navigator.pop(ctx);
                        _openThreadDetailSheet();
                      },
                      icon: const Icon(Icons.dashboard_outlined, size: 18, color: Color(0xFF93C5FD)),
                    ),
                  IconButton(
                    tooltip: '连接详情 · $connection',
                    onPressed: () {
                      Navigator.pop(ctx);
                      showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        backgroundColor: Colors.transparent,
                        builder: (_) => ConnectionSheet(client: client),
                      );
                    },
                    icon: const Icon(Icons.wifi_rounded, size: 18, color: Color(0xFFA1A1AA)),
                  ),
                  IconButton(
                    tooltip: '刷新同步',
                    onPressed: () {
                      unawaited(_silentResync());
                    },
                    icon: const Icon(
                      Icons.refresh_rounded,
                      size: 18,
                      color: Color(0xFFA1A1AA),
                    ),
                  ),
                ],
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    if ((isActive || _isPaused) && !_isReadOnlyDuplicate)
                      Wrap(
                        spacing: 6,
                        children: [
                          if (isActive) ...[
                            TextButton.icon(
                              onPressed: _interrupting ? null : () {
                                Navigator.pop(ctx);
                                unawaited(_interrupt());
                              },
                              icon: const Icon(Icons.pause_rounded, size: 17),
                              label: const Text('暂停'),
                            ),
                            if (_hasComposerContent)
                              TextButton.icon(
                                onPressed: _sending || _interrupting ? null : () {
                                  Navigator.pop(ctx);
                                  unawaited(_send());
                                },
                                icon: const Icon(Icons.send_rounded, size: 17),
                                label: const Text('发送补充'),
                              ),
                          ] else
                            TextButton.icon(
                              onPressed: _sending || _interrupting || _startingQueuedItem ? null : () {
                                Navigator.pop(ctx);
                                unawaited(_continuePaused());
                              },
                              icon: const Icon(Icons.play_arrow_rounded, size: 17),
                              label: const Text('继续'),
                            ),
                          TextButton.icon(
                            onPressed: _interrupting ? null : () {
                              Navigator.pop(ctx);
                              unawaited(_interrupt(terminate: true));
                            },
                            icon: const Icon(Icons.stop_rounded, size: 17),
                            label: const Text('终止本轮'),
                          ),
                        ],
                      ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        statTile(
                          '运行中',
                          '${runningTools.length}',
                          const Color(0xFF2DD4BF),
                        ),
                        const SizedBox(width: 6),
                        statTile(
                          '历史工具',
                          '$completedTools',
                          const Color(0xFF60A5FA),
                        ),
                        const SizedBox(width: 6),
                        statTile(
                          '已载入 问/答',
                          '$userMsgCnt/$aiMsgCnt',
                          const Color(0xFFA5B4FC),
                        ),
                        const SizedBox(width: 6),
                        statTile(
                          '已耗时',
                          _activeElapsed ?? '—',
                          const Color(0xFFFBBF24),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 5,
                      children: [
                        infoTag(
                          '$_selectedProvider · $modelStr',
                          color: const Color(0xFF93C5FD),
                        ),
                        if (startedAtStr != null) infoTag('开始 $startedAtStr'),
                        infoTag('${client.hostShortLabel(_activeHostId)} · $connection'),
                        if (_selectedProvider == 'codex')
                          infoTag(
                            autoApproved ? '自动批准已开' : '自动批准已关',
                            color: autoApproved
                                ? const Color(0xFF6EE7B7)
                                : const Color(0xFFA1A1AA),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (runningTools.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '正在执行的工具 (${runningTools.length})',
                          style: const TextStyle(
                            color: Color(0xFFA1A1AA),
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                      for (final it in runningTools)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () {
                              Navigator.pop(ctx);
                              _openToolDetailSheet(it, itemLabel(it));
                            },
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: const Color(0xFF1C1E26),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: const Color(0xFF2E313D),
                                  width: 0.7,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      const CodexArcSpinner(
                                        size: 11,
                                        strokeWidth: 1.5,
                                      ),
                                      const SizedBox(width: 7),
                                      Expanded(
                                        child: Text(
                                          itemLabel(it),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 13,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                      const Icon(
                                        Icons.chevron_right_rounded,
                                        size: 16,
                                        color: Color(0xFF71717A),
                                      ),
                                    ],
                                  ),
                                  if (it.detail?.trim().isNotEmpty == true) ...[
                                    const SizedBox(height: 6),
                                    Text(
                                      it.detail!.trim(),
                                      maxLines: 4,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Color(0xFF9CA3AF),
                                        fontSize: 11.5,
                                        fontFamily: 'monospace',
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                    if (latestReasoning != null) ...[
                      const Padding(
                        padding: EdgeInsets.only(bottom: 6),
                        child: Text(
                          '当前思考过程',
                          style: TextStyle(
                            color: Color(0xFFA1A1AA),
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.all(12),
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: const Color(0xFF171B26),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: const Color(
                              0xFF3B82F6,
                            ).withValues(alpha: 0.35),
                            width: 0.7,
                          ),
                        ),
                        child: Text(
                          latestReasoning.text.trim().isNotEmpty
                              ? latestReasoning.text.trim()
                              : '正在思考中…',
                          maxLines: 6,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFCBD5E1),
                            fontSize: 12,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                    if (latestAssistant != null) ...[
                      const Padding(
                        padding: EdgeInsets.only(bottom: 6),
                        child: Text(
                          '正在生成的回复预览',
                          style: TextStyle(
                            color: Color(0xFFA1A1AA),
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1C1E26),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          latestAssistant.text.trim().isNotEmpty
                              ? latestAssistant.text.trim()
                              : '正在输出回复…',
                          maxLines: 6,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFE4E4E7),
                            fontSize: 12,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                    if (_scheduledTasks.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 6),
                        child: Text(
                          "定时 / 自动巡检任务 (${_scheduledTasks.length})",
                          style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 11.5),
                        ),
                      ),
                      for (final st in _scheduledTasks) _buildScheduledTaskCard(st),
                      const SizedBox(height: 4),
                    ],
                    if (runningTools.isEmpty &&
                        latestReasoning == null &&
                        latestAssistant == null &&
                        _scheduledTasks.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1C1E26),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          isActive ? '等待后端返回工具或回复' : '当前回合已停止运行，暂无定时巡检任务',
                          style: const TextStyle(
                            color: Color(0xFFA1A1AA),
                            fontSize: 12,
                            height: 1.45,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _fmtShortDateTime(int? epochSec) {
    if (epochSec == null || epochSec <= 0) return '—';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochSec * 1000);
    String two(int n) => n.toString().padLeft(2, '0');
    return "${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}";
  }

  Widget _buildScheduledTaskCard(ScheduledTaskData st) {
    final now = DateTime.now();
    final accent = !st.enabled
        ? const Color(0xFF71717A)
        : st.lastRunFailed
            ? const Color(0xFFF87171)
            : const Color(0xFFFBBF24);
    final statusBadge = !st.enabled
        ? '已暂停'
        : st.lastRunFailed
            ? '上次失败'
            : st.countdownLabel(now);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: const Color(0xFF1B1D26),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: accent.withValues(alpha: st.enabled ? 0.35 : 0.22),
          width: 0.7,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                st.enabled ? Icons.schedule_rounded : Icons.pause_circle_outline_rounded,
                size: 14,
                color: accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  st.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  statusBadge,
                  style: TextStyle(
                    color: accent,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF232634),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  st.isThreadScoped ? '本对话' : '项目级',
                  style: const TextStyle(color: Color(0xFF93C5FD), fontSize: 10),
                ),
              ),
              Text(st.scheduleLabel, style: const TextStyle(color: Color(0xFFD4D4D8), fontSize: 10.5)),
              if (st.nextRunAt != null && st.enabled)
                Text("下次 ${_fmtShortDateTime(st.nextRunAt)}", style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 10.5)),
              if (st.runCount > 0)
                Text("已跑 ${st.runCount} 次", style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 10.5)),
              if (st.lastRunAt != null)
                Text("上次 ${_fmtShortDateTime(st.lastRunAt)}", style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 10.5)),
            ],
          ),
          if (st.prompt.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              st.prompt,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 11, height: 1.35),
            ),
          ],
          if (st.lastRunError.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              "错误：${st.lastRunError}",
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 10.5, height: 1.3),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPendingMentionsBar() {
    if (_pendingMentions.isEmpty) return const SizedBox.shrink();
    return Container(
      height: 36,
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 6),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _pendingMentions.length,
        separatorBuilder: (_, __) => const SizedBox(width: 6),
        itemBuilder: (_, idx) {
          final m = _pendingMentions[idx];
          final isCross = m.kind == 'thread' && m.hostId != _activeHostId;
          final badgeColor = m.kind == 'thread'
              ? widget.client.hostColor(m.hostId)
              : const Color(0xFFA5B4FC);
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: const Color(0xFF1F1F28),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                  color: badgeColor.withValues(alpha: 0.45), width: 0.8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '@${m.title}${isCross ? " · ${widget.client.hostShortLabel(m.hostId)}" : ""}',
                  style: TextStyle(
                      color: badgeColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w500),
                ),
                const SizedBox(width: 5),
                GestureDetector(
                  onTap: () => setState(() {
                    final removed = _pendingMentions.removeAt(idx);
                    _syncComposerMentionTokens();
                    _inputCtrl.value = removeMentionTokenFromDraft(
                      _inputCtrl.value,
                      _mentionDisplayToken(removed),
                    );
                    _flushDraft();
                  }),
                  child: const Icon(Icons.close_rounded,
                      size: 14, color: Color(0xFFA1A1AA)),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _startVoiceInput() async {
    if (_isReadOnlyDuplicate) {
      _notifyReadOnly();
      return;
    }
    HapticFeedback.mediumImpact();
    try {
      final result =
          await _voiceChannel.invokeMethod<String>('startVoiceInput');
      if (!mounted || result == null || result.trim().isEmpty) return;
      final spoken = result.trim();
      final text = _inputCtrl.text;
      final sel = _inputCtrl.selection;
      final start = (sel.isValid && sel.start >= 0) ? sel.start : text.length;
      final end = (sel.isValid && sel.end >= 0) ? sel.end : text.length;
      final next = text.replaceRange(start, end, spoken);
      _inputCtrl.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: start + spoken.length),
      );
      setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('语音输入不可用：${e.toString().replaceFirst("PlatformException(", "").split(",").first}',
                style: const TextStyle(color: Color(0xFFFEE2E2))),
            backgroundColor: const Color(0xFF3B1A1F),
          ),
        );
      }
    }
  }

  Future<void> _openGeminiAuthDialog() async {
    final hostId = _activeHostId;
    final ctrl = TextEditingController();
    final current = await widget.client.getGeminiAuthStatus(hostId).catchError(
        (_) => <String, dynamic>{'configured': false});
    if (!mounted) {
      ctrl.dispose();
      return;
    }
    final masked = (current['psidMasked'] ?? '').toString();
    final connected = current['browserConnected'] == true;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF18181B),
        title: Text(
          'Gemini 网页版凭据 (${widget.client.hostShortLabel(hostId)})',
          style: const TextStyle(color: Colors.white, fontSize: 15.5),
        ),
        content: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              connected
                  ? '专用浏览器已连接。需要重新登录时，直接在主机的 Gemini 网页操作。'
                  : '在主机专用浏览器登录 Google。首次使用时，在主机 Bridge 管理页完成一次配对。',
              style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 12.5),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, 'browser'),
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: const Text('在主机打开 Gemini'),
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('手动凭据设置'),
              subtitle: masked.isEmpty ? null : const Text('已配置'),
              children: [
            TextField(
              controller: ctrl,
              maxLines: 3,
              style: const TextStyle(color: Colors.white, fontSize: 12.5),
              decoration: const InputDecoration(
                hintText: '__Secure-1PSID=...; __Secure-1PSIDTS=...',
                hintStyle: TextStyle(color: Color(0xFF52525B)),
                border: OutlineInputBorder(),
              ),
            ),
            OverflowBar(
              alignment: MainAxisAlignment.end,
              children: [
                if (masked.isNotEmpty)
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, 'clear'),
                    child: const Text('清除手动凭据'),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, 'save'),
                  child: const Text('保存'),
                ),
              ],
            ),
              ],
            ),
          ],
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    final raw = ctrl.text.trim();
    ctrl.dispose();
    if (!mounted || action == null) return;
    try {
      if (action == 'browser') {
        await widget.client.openGeminiBrowser(hostId);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已请求打开主机上的 Gemini 专用浏览器')),
          );
        }
      } else if (action == 'clear') {
        await widget.client.clearGeminiAuth(hostId);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已清除 Gemini 网页版凭据')),
          );
        }
      } else if (action == 'save' && raw.isNotEmpty) {
        await widget.client.saveGeminiAuth(hostId, cookieHeader: raw);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已保存 Gemini 网页版凭据')),
          );
        }
      }
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('操作失败：$e')),
        );
      }
    }
  }

  void _openChatGptHostPicker() {
    _unfocus();
    HapticFeedback.lightImpact();
    final hosts = widget.client.hostList;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141417),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.65,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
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
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 14, 20, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '选择 ChatGPT 账号主机',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: hosts.length,
                  itemBuilder: (_, i) {
                    final h = hosts[i];
                    final selected = h.id == _activeHostId;
                    return ListTile(
                      leading: Icon(
                        h.chatgptLoggedIn
                            ? Icons.check_circle_rounded
                            : Icons.error_outline_rounded,
                        color: h.chatgptLoggedIn
                            ? const Color(0xFF34D399)
                            : const Color(0xFFFBBF24),
                        size: 20,
                      ),
                      title: Text(
                        '${widget.client.hostShortLabel(h.id)} (${h.name})',
                        style: const TextStyle(color: Colors.white, fontSize: 14.5),
                      ),
                      subtitle: Text(
                        h.chatgptLoggedIn
                            ? '已登录 ChatGPT · 可直接发送'
                            : '未登录 ChatGPT（可在该主机运行 codex login）',
                        style: TextStyle(
                          color: h.chatgptLoggedIn
                              ? const Color(0xFF34D399)
                              : const Color(0xFFFBBF24),
                          fontSize: 12,
                        ),
                      ),
                      trailing: selected
                          ? const Icon(Icons.check_rounded,
                              color: Color(0xFF38BDF8), size: 18)
                          : null,
                      onTap: () {
                        _switchDraft(() {
                          _activeHostId = h.id;
                          _selectedModel = null;
                          _selectedEffort = null;
                        });
                        Navigator.pop(ctx);
                      },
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

  void _openModelEffortSheet() {
    final harnessId = _activeHarnessId;
    _unfocus();
    HapticFeedback.lightImpact();
    final hostId = _activeHostId;
    final hostLabel = widget.client.hostShortLabel(hostId);
    final allowedProviders = allowedProvidersForHarness(harnessId);
    final isMultiProvider = allowedProviders.length > 1;
    final isChatGptMode = harnessId == 'chatgpt';
    final isGeminiMode = harnessId == 'gemini';

    List<Map<String, dynamic>> providers = isChatGptMode
        ? [
            {
              'id': 'chatgpt',
              'name': 'ChatGPT',
              'loggedIn': widget.client.hosts[hostId]?.chatgptLoggedIn ?? true,
              'models': widget.client.getCachedChatGptModels(hostId) ?? const [],
            }
          ]
        : (widget.client.getCachedHostProviders(hostId) ?? []);
    bool loadingProviders = isChatGptMode
        ? (widget.client.getCachedChatGptModels(hostId) == null)
        : isGeminiMode || providers.isEmpty;

    // Immediately keep embedded-effort models synced when opening the sheet.
    final initEmbedded = extractEmbeddedEffort(_selectedModel);
    if (initEmbedded != null && _selectedEffort != initEmbedded) {
      setState(() => _selectedEffort = initEmbedded);
    }

    String effortLabel(String e) {
      switch (e) {
        case 'standard':
          return '标准思考';
        case 'extended':
          return '深度思考';
        case 'low':
          return '低';
        case 'medium':
          return '中';
        case 'high':
          return '高';
        case 'xhigh':
          return '超高';
        case 'max':
          return 'Max';
        case 'ultra':
          return 'Ultra';
        default:
          return e;
      }
    }

    bool showModelList = true;
    String activeTab = allowedProviders.contains(_selectedProvider)
        ? _selectedProvider
        : allowedProviders.first;
    String modelQuery = '';
    bool providersFailed = false;
    bool fetchingProviders = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1C1C1F),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => StatefulBuilder(
        builder: (ctx, setModalState) {
          void fetchNow({bool force = false}) {
            if (fetchingProviders) return;
            fetchingProviders = true;
            providersFailed = false;
            if (isGeminiMode) {
              widget.client.listGeminiModels(hostId, force: force).then((result) {
                if (ctx.mounted) {
                  setModalState(() => providers = [{'id': 'gemini', ...result}]);
                }
              }).catchError((_) {
                if (ctx.mounted) setModalState(() => providersFailed = true);
              }).whenComplete(() {
                if (ctx.mounted) setModalState(() => fetchingProviders = false);
              });
              return;
            }
            if (isChatGptMode) {
              widget.client.fetchChatGptModels(hostId, force: force).then((fetched) {
                fetchingProviders = false;
                if (ctx.mounted) {
                  setModalState(() {
                    providers = [
                      {
                        'id': 'chatgpt',
                        'name': 'ChatGPT',
                        'loggedIn': widget.client.hosts[hostId]?.chatgptLoggedIn ?? true,
                        'models': fetched,
                      }
                    ];
                  });
                }
              }).catchError((_) {
                fetchingProviders = false;
                if (ctx.mounted) {
                  setModalState(() => providersFailed = true);
                }
              });
              return;
            }
            widget.client.fetchHostProviders(hostId, force: force).then((fetched) {
              fetchingProviders = false;
              if (ctx.mounted) {
                setModalState(() => providers = fetched);
              }
            }).catchError((_) {
              fetchingProviders = false;
              if (ctx.mounted) {
                setModalState(() => providersFailed = true);
              }
            });
          }

          if (loadingProviders) {
            loadingProviders = false;
            fetchNow();
          }

          Map<String, dynamic>? findProvider(String id) =>
              providers.where((p) => p['id']?.toString() == id).firstOrNull;

          List<Map<String, dynamic>> modelsForProvider(String pid) {
            final p = findProvider(pid);
            final raw = ((p?['models'] as List?) ?? const [])
                .whereType<Map>()
                .map((e) => {...Map<String, dynamic>.from(e), '_provider': pid})
                .toList();
            return widget.client.sortModelsByUsage(pid, raw);
          }

          final effectiveProvider = isMultiProvider && _isDraft && _selectedProvider == 't3'
              ? (_t3DraftModelProvider ?? allowedProviders.first)
              : (allowedProviders.contains(_selectedProvider)
                  ? _selectedProvider
                  : allowedProviders.first);
          final currentProvModels = modelsForProvider(effectiveProvider);
          final pickerSlug = effectiveProvider == 'gemini'
              ? switch (_selectedModel) {
                  'gemini-web-flash' => 'gemini-web-helium',
                  'gemini-web-thinking' || 'gemini-web-pro' => 'gemini-web-neon',
                  _ => _selectedModel,
                }
              : _selectedModel;
          final currentModelObj = currentProvModels
              .where((m) => m['slug']?.toString() == pickerSlug)
              .firstOrNull;
          final currentEmbeddedEffort = extractEmbeddedEffort(_selectedModel);
          final currentBaseSlug = currentModelObj?['baseSlug']?.toString() ??
              (currentEmbeddedEffort != null && _selectedModel != null
                  ? stripEmbeddedEffortSuffix(_selectedModel!)
                  : null);
          final supportedEfforts = currentModelObj != null
              ? ((currentModelObj['efforts'] as List?) ?? const [])
                  .map((e) => e.toString())
                  .toList()
              : (harnessId == 'gemini'
                  ? const <String>[]
                  : (harnessId == 'chatgpt'
                      ? const ['standard', 'extended']
                      : const ['low', 'medium', 'high', 'xhigh', 'max']));
          final hasEmbeddedEffort =
              currentEmbeddedEffort != null && supportedEfforts.isNotEmpty;
          final sliderSteps = hasEmbeddedEffort
              ? supportedEfforts.cast<String?>()
              : <String?>[null, ...supportedEfforts];
          final syncedEffort = currentEmbeddedEffort ?? _selectedEffort;
          final currentIndex = sliderSteps.isEmpty
              ? 0
              : sliderSteps.indexOf(syncedEffort).clamp(0, sliderSteps.length - 1);
          final currentEffortText = syncedEffort == null
              ? '默认'
              : effortLabel(syncedEffort);
          final currentModelDisplay = currentModelObj?['name']?.toString() ??
              _selectedModel ?? _resolveDefaultModelName(effectiveProvider);
          final quotaProvider = activeTab == 'favorites' ? effectiveProvider : activeTab;
          final modelAccent = switch (effectiveProvider) {
            'antigravity' => const Color(0xFF93C5FD),
            'gemini-cli' => const Color(0xFF34A853),
            'gemini' => const Color(0xFF60A5FA),
            'chatgpt' => const Color(0xFF34D399),
            _ => const Color(0xFF6EE7B7),
          };

          // Build display list strictly scoped to allowedProviders for this harness
          List<Map<String, dynamic>> displayModels;
          if (activeTab == 'favorites' && isMultiProvider) {
            final all = <Map<String, dynamic>>[];
            for (final pid in allowedProviders) {
              for (final m in modelsForProvider(pid)) {
                final cnt = widget.client
                    .getModelUsageCount(pid, m['slug']?.toString() ?? '');
                if (cnt > 0) all.add(m);
              }
            }
            all.sort((a, b) {
              final ca = widget.client.getModelUsageCount(
                  a['_provider'].toString(), a['slug'].toString());
              final cb = widget.client.getModelUsageCount(
                  b['_provider'].toString(), b['slug'].toString());
              return cb.compareTo(ca);
            });
            displayModels = all;
          } else {
            final tabPid = allowedProviders.contains(activeTab)
                ? activeTab
                : allowedProviders.first;
            displayModels = modelsForProvider(tabPid);
          }

          if (modelQuery.isNotEmpty) {
            displayModels = displayModels.where((m) {
              final slug = m['slug'].toString().toLowerCase();
              final name = (m['name'] ?? slug).toString().toLowerCase();
              return slug.contains(modelQuery) || name.contains(modelQuery);
            }).toList();
          }

          final activeProvObj =
              activeTab == 'favorites' ? null : findProvider(activeTab);
          final activeProvNeedsLogin = activeProvObj != null &&
              activeProvObj['loggedIn'] == false;

          Widget providerTabChip(String id, String label, IconData icon,
              {Color? accent}) {
            final sel = activeTab == id;
            return GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                setModalState(() => activeTab = id);
              },
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                decoration: BoxDecoration(
                  color: sel
                      ? (accent ?? const Color(0xFF0A84FF)).withAlpha(46)
                      : const Color(0xFF141417),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: sel
                        ? (accent ?? const Color(0xFF38BDF8))
                        : const Color(0xFF2C2C30),
                    width: 0.9,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon,
                        size: 14,
                        color: sel
                            ? (accent ?? const Color(0xFF7DD3FC))
                            : const Color(0xFF8E8E93)),
                    const SizedBox(width: 5),
                    Text(
                      label,
                      style: TextStyle(
                        color: sel ? Colors.white : const Color(0xFFA1A1AA),
                        fontSize: 12.5,
                        fontWeight: sel ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.82,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 30,
                      height: 4,
                      decoration: BoxDecoration(
                        color: const Color(0xFF494A52),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: modelAccent.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(Icons.bolt_rounded, color: modelAccent, size: 18),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setModalState(() => showModelList = !showModelList);
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                children: [
                                  Flexible(child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(currentModelDisplay,
                                          style: const TextStyle(color: Colors.white, fontSize: 15,
                                              fontWeight: FontWeight.w700)),
                                      Text('主机 $hostLabel · ${_selectedModel == null ? '跟随主机' : '已选模型'}',
                                          style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 10.5)),
                                    ],
                                  )),
                                  const SizedBox(width: 4),
                                  Icon(showModelList ? Icons.expand_less : Icons.expand_more,
                                      color: const Color(0xFFA1A1AA), size: 17),
                                ],
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '恢复默认模型和档位',
                          iconSize: 18,
                          visualDensity: VisualDensity.compact,
                          color: const Color(0xFFA1A1AA),
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            setState(() {
                              _userOverrodeModel = false;
                              _selectedModel = null;
                              _selectedEffort = null;
                            });
                            setModalState(() => activeTab =
                                allowedProviders.contains(_selectedProvider)
                                    ? _selectedProvider
                                    : allowedProviders.first);
                          },
                          icon: const Icon(Icons.restart_alt_rounded),
                        ),
                      ],
                    ),
                    if (supportedEfforts.isNotEmpty) const SizedBox(height: 9),
                    if (supportedEfforts.isNotEmpty) Row(
                      children: [
                        const Text('思考档位', style: TextStyle(
                            color: Color(0xFFA1A1AA), fontSize: 11.5)),
                        const SizedBox(width: 7),
                        Text(currentEffortText, style: TextStyle(
                            color: modelAccent, fontSize: 11.5, fontWeight: FontWeight.w700)),
                        Expanded(
                          child: SliderTheme(
                            data: SliderTheme.of(ctx).copyWith(
                              trackHeight: 4,
                              activeTrackColor: modelAccent,
                              inactiveTrackColor: const Color(0xFF383B43),
                              thumbColor: modelAccent,
                              thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 7,
                                elevation: 1,
                              ),
                              overlayShape:
                                  const RoundSliderOverlayShape(overlayRadius: 14),
                              activeTickMarkColor: const Color(0xFF1A2E29),
                              inactiveTickMarkColor: const Color(0xFF848791),
                              tickMarkShape: const RoundSliderTickMarkShape(tickMarkRadius: 1.5),
                            ),
                            child: Slider(
                              value: currentIndex.toDouble(),
                              min: 0,
                              max: sliderSteps.length > 1 ? (sliderSteps.length - 1).toDouble() : 1,
                              divisions: sliderSteps.length > 1 ? sliderSteps.length - 1 : null,
                              label: currentEffortText,
                              semanticFormatterCallback: (value) {
                                final effort = sliderSteps[value.round().clamp(0, sliderSteps.length - 1)];
                                return effort == null ? '默认' : effortLabel(effort);
                              },
                              onChanged: sliderSteps.length <= 1 ? null : (value) {
                                final next = sliderSteps[value.round()];
                                if (next == syncedEffort) return;
                                HapticFeedback.selectionClick();
                                setState(() {
                                  _userOverrodeModel = true;
                                  _selectedEffort = next;
                                  // Keep embedded-effort model slugs (e.g. gemini-helium-xhigh) in sync with slider!
                                  if (next != null && currentBaseSlug != null) {
                                    final sibling = currentProvModels.where((m) {
                                      final ms = m['slug']?.toString() ?? '';
                                      final mb = m['baseSlug']?.toString() ??
                                          stripEmbeddedEffortSuffix(ms);
                                      final me = m['embeddedEffort']?.toString() ??
                                          extractEmbeddedEffort(ms);
                                      return mb == currentBaseSlug && me == next;
                                    }).firstOrNull;
                                    if (sibling != null) {
                                      _selectedModel = sibling['slug']?.toString();
                                    }
                                  }
                                });
                                setModalState(() {});
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (quotaProvider == 'codex' || quotaProvider == 'antigravity') ...[
                      const SizedBox(height: 5),
                      ModelPickerQuota(
                        key: ValueKey(hostId),
                        client: widget.client,
                        hostId: hostId,
                        provider: quotaProvider,
                      ),
                    ],
                    if (showModelList) ...[
                      if (isGeminiMode)
                        OverflowBar(
                          alignment: MainAxisAlignment.end,
                          children: [
                            TextButton.icon(
                              onPressed: () {
                                Navigator.pop(ctx);
                                _openGeminiAuthDialog();
                              },
                              icon: const Icon(Icons.login_rounded, size: 15),
                              label: const Text('网页登录'),
                            ),
                            TextButton.icon(
                              onPressed: fetchingProviders
                                  ? null
                                  : () => setModalState(() => fetchNow(force: true)),
                              icon: const Icon(Icons.refresh_rounded, size: 15),
                              label: const Text('刷新模型'),
                            ),
                          ],
                        ),
                      const SizedBox(height: 10),
                      // Filter tabs strictly by active harness: T3 allows multi-provider; others show only their own provider badge
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: isMultiProvider
                              ? [
                                  providerTabChip('favorites', '常用',
                                      Icons.star_rounded,
                                      accent: const Color(0xFFFBBF24)),
                                  const SizedBox(width: 8),
                                  providerTabChip(
                                      'codex', 'Codex', Icons.terminal_rounded,
                                      accent: const Color(0xFF34D399)),
                                  const SizedBox(width: 8),
                                  providerTabChip('antigravity', 'Antigravity',
                                      Icons.auto_awesome_rounded,
                                      accent: const Color(0xFF60A5FA)),
                                ]
                              : [
                                  providerTabChip(
                                    allowedProviders.first,
                                    switch (allowedProviders.first) {
                                      'gemini-cli' => 'Gemini CLI',
                                      'gemini' => 'Gemini 网页版',
                                      'chatgpt' => 'ChatGPT 网页版',
                                      'antigravity' => 'Antigravity',
                                      _ => 'Codex',
                                    },
                                    switch (allowedProviders.first) {
                                      'gemini-cli' => Icons.terminal_rounded,
                                      'gemini' => Icons.auto_awesome_rounded,
                                      'chatgpt' => Icons.chat_bubble_outline_rounded,
                                      'antigravity' => Icons.auto_awesome_rounded,
                                      _ => Icons.terminal_rounded,
                                    },
                                    accent: switch (allowedProviders.first) {
                                      'gemini-cli' => const Color(0xFF34A853),
                                      'gemini' => const Color(0xFF60A5FA),
                                      'chatgpt' => const Color(0xFF34D399),
                                      'antigravity' => const Color(0xFF60A5FA),
                                      _ => const Color(0xFF34D399),
                                    },
                                  ),
                                ],
                        ),
                      ),
                      if (activeProvNeedsLogin) ...[
                        const SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 7),
                          decoration: BoxDecoration(
                            color: const Color(0xFF3F2A0D),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            switch (activeTab) {
                              'gemini-cli' =>
                                '当前主机 (${widget.client.hostShortLabel(_activeHostId)}) Gemini CLI 尚未登录 OAuth，请在主机管理页点「登录 Gemini CLI」完成登录',
                              'gemini' =>
                                'Gemini 网页尚未连接，请使用上方「网页登录」',
                              'chatgpt' =>
                                '当前主机 (${widget.client.hostShortLabel(_activeHostId)}) 尚未登录 ChatGPT 网页版',
                              _ =>
                                '当前主机 (${widget.client.hostShortLabel(_activeHostId)}) Antigravity CLI 尚未登录，请在主机终端运行 agy 完成登录',
                            },
                            style: const TextStyle(
                              color: Color(0xFFFBBF24),
                              fontSize: 11.5,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      TextField(
                        onChanged: (v) =>
                            setModalState(() => modelQuery = v.trim().toLowerCase()),
                        style: const TextStyle(color: Colors.white, fontSize: 14),
                        decoration: InputDecoration(
                          isDense: true,
                          prefixIcon: const Icon(Icons.search_rounded,
                              color: Color(0xFF71717A), size: 18),
                          hintText:
                              '搜索模型',
                          hintStyle: const TextStyle(
                              color: Color(0xFF71717A), fontSize: 13.5),
                          filled: true,
                          fillColor: const Color(0xFF141417),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 10),
                        ),
                      ),
                      const SizedBox(height: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 270),
                        child: ListView(
                          shrinkWrap: true,
                          children: [
                            if (providersFailed && displayModels.isEmpty)
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 16),
                                child: Column(
                                  children: [
                                    const Text(
                                      '拉取主机模型列表失败',
                                      style: TextStyle(
                                          color: Color(0xFFFCA5A5),
                                          fontSize: 13),
                                    ),
                                    const SizedBox(height: 6),
                                    TextButton.icon(
                                      onPressed: () {
                                        setModalState(() => fetchNow(force: true));
                                      },
                                      icon: const Icon(Icons.refresh_rounded,
                                          size: 16),
                                      label: const Text('重试'),
                                    ),
                                  ],
                                ),
                              )
                            else if (fetchingProviders &&
                                displayModels.isEmpty)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 20),
                                child: Center(
                                  child: CodexArcSpinner(size: 20),
                                ),
                              ),
                            if (activeTab != 'gemini' &&
                                allowedProviders.contains(activeTab) &&
                                modelQuery.isEmpty)
                              ListTile(
                                dense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 0),
                                title: const Text(
                                  '默认（跟随主机）',
                                  style: TextStyle(
                                      color: Colors.white, fontSize: 14.5),
                                ),
                                trailing: effectiveProvider == activeTab &&
                                        _selectedModel == null
                                    ? const Icon(Icons.check_rounded,
                                        color: Color(0xFF38BDF8), size: 18)
                                    : null,
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  setState(() {
                                    _userOverrodeModel = false;
                                    if (_isDraft && _selectedProvider == 't3') {
                                      _t3DraftModelProvider = activeTab;
                                    } else if (isMultiProvider || activeTab != 'chatgpt') {
                                      _selectedProvider = activeTab;
                                    }
                                    _selectedModel = null;
                                    _selectedEffort = null;
                                  });
                                  Navigator.pop(ctx);
                                },
                              ),
                            if (displayModels.isEmpty)
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 24),
                                child: Center(
                                  child: Text(
                                    activeTab == 'favorites'
                                        ? '发送几次消息后，常用模型会自动排在这里'
                                        : '没有匹配的模型',
                                    style: const TextStyle(
                                        color: Color(0xFF71717A), fontSize: 13),
                                  ),
                                ),
                              ),
                            ...displayModels.map((m) {
                              final pid =
                                  (m['_provider'] ?? activeTab).toString();
                              final slug = m['slug'].toString();
                              final name = (m['name'] ?? slug).toString();
                              final available = m['available'] != false;
                              final description = m['description']?.toString();
                              final mEfforts = ((m['efforts'] as List?) ?? const [])
                                  .map((e) => e.toString())
                                  .toList();
                              final count =
                                  widget.client.getModelUsageCount(pid, slug);
                              final prefEffort =
                                  widget.client.getPreferredEffort(pid, slug);
                              final selected = ((_isDraft && _selectedProvider == 't3')
                                      ? (_t3DraftModelProvider == pid)
                                      : (_selectedProvider == pid)) &&
                                  (pickerSlug == slug ||
                                      (_selectedModel == null && slug == 'gemini-web-default'));
                              return ListTile(
                                dense: true,
                                enabled: available,
                                subtitle: description == null ? null : Text(description),
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 0),
                                title: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: selected
                                              ? Colors.white
                                              : const Color(0xFFD4D4D8),
                                          fontSize: 14.5,
                                          fontWeight: selected
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                        ),
                                      ),
                                    ),
                                    if (count > 0) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 6, vertical: 1.5),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF26262B),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          prefEffort != null
                                              ? '常用 ${effortLabel(prefEffort)}'
                                              : '×$count',
                                          style: const TextStyle(
                                            color: Color(0xFF9CA3AF),
                                            fontSize: 10.5,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                trailing: !available
                                    ? const Icon(Icons.lock_outline_rounded, size: 15)
                                    : selected
                                    ? const Icon(Icons.check_rounded,
                                        color: Color(0xFF38BDF8), size: 18)
                                    : null,
                                onTap: !available ? null : () {
                                  HapticFeedback.selectionClick();
                                  final embedded = extractEmbeddedEffort(slug);
                                  setState(() {
                                    _userOverrodeModel = true;
                                    if (_isDraft && _selectedProvider == 't3') {
                                      _t3DraftModelProvider = pid;
                                    } else if (isMultiProvider || pid != 'chatgpt') {
                                      _selectedProvider = pid;
                                    }
                                    _selectedModel = slug;
                                    // Embedded effort in model slug (e.g. gemini-helium-xhigh) ALWAYS wins!
                                    if (embedded != null) {
                                      _selectedEffort = embedded;
                                    } else if (prefEffort != null &&
                                        mEfforts.contains(prefEffort)) {
                                      _selectedEffort = prefEffort;
                                    } else if (_selectedEffort != null &&
                                        !mEfforts.contains(_selectedEffort)) {
                                      _selectedEffort = null;
                                    }
                                  });
                                  Navigator.pop(ctx);
                                },
                              );
                            }),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  String _resolveDefaultModelName(String provider) {
    if (provider == 'gemini') return 'Gemini 自动';
    if (provider == 'chatgpt') return 'ChatGPT 默认';
    final hostObj = widget.client.hosts[_activeHostId];
    if (provider == 'codex' &&
        hostObj != null &&
        hostObj.defaultModel.isNotEmpty) {
      return hostObj.defaultModel;
    }
    final cachedProvs = widget.client.getCachedHostProviders(_activeHostId);
    if (cachedProvs != null) {
      for (final p in cachedProvs) {
        if ((p['id'] ?? '').toString() == provider) {
          final dm = (p['defaultModel'] ?? '').toString();
          if (dm.isNotEmpty) return dm;
          final models = ((p['models'] as List?) ?? const []).whereType<Map>();
          if (models.isNotEmpty) {
            final first = models.first;
            final slug = (first['slug'] ?? first['name'] ?? '').toString();
            if (slug.isNotEmpty) return slug;
          }
        }
      }
    }
    if (provider == 'gemini-cli') return 'auto';
    return provider == 'antigravity' ? 'gemini-4-neon' : 'gpt-5.4';
  }

  Widget _composerControl({
    required String label,
    required VoidCallback? onTap,
    Color? accent,
    bool? toggled,
    int maxLines = 1,
  }) {
    final ink = accent ?? const Color(0xFFB4B4BD);
    final textColor = onTap == null ? ink.withValues(alpha: 0.55) : ink;
    Widget buildText(double fontSize) => Text(
          label,
          maxLines: maxLines,
          softWrap: maxLines > 1,
          overflow: maxLines > 1 ? TextOverflow.visible : TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: textColor,
            fontSize: fontSize,
            height: maxLines > 1 ? 1.1 : 1.15,
            fontWeight: FontWeight.w600,
          ),
        );

    return Semantics(
      button: true,
      enabled: onTap != null,
      toggled: toggled,
      child: Material(
        color: accent?.withValues(alpha: 0.09) ?? const Color(0xFF252528),
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 32),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Align(
                widthFactor: 1,
                heightFactor: 1,
                child: maxLines > 1
                    ? LayoutBuilder(
                        builder: (context, constraints) {
                          // LayoutBuilder is INSIDE Padding, so maxWidth is exact usable text width.
                          final maxW = constraints.maxWidth.isFinite
                              ? constraints.maxWidth
                              : 160.0;
                          final scaler = MediaQuery.textScalerOf(context);
                          final baseStyle = DefaultTextStyle.of(context).style;
                          final sepIdx = label.indexOf(' · ');

                          bool fitsOneLine(double fs) {
                            final tp = TextPainter(
                              text: TextSpan(
                                text: label,
                                style: baseStyle.copyWith(
                                  fontSize: fs,
                                  height: 1.08,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              maxLines: 1,
                              textDirection: TextDirection.ltr,
                              textScaler: scaler,
                            )..layout(maxWidth: double.infinity);
                            return tp.width <= maxW - 0.5;
                          }

                          // Prefer crisp single-line label when it fits comfortably (10pt -> 7.5pt).
                          for (double fs = 10.0; fs >= 7.5; fs -= 0.5) {
                            if (fitsOneLine(fs)) {
                              return Text(
                                label,
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.clip,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: textColor,
                                  fontSize: fs,
                                  height: 1.08,
                                  fontWeight: FontWeight.w600,
                                ),
                              );
                            }
                          }

                          // Split "model · tier" onto two dedicated centered lines so the tier
                          // suffix can NEVER wrap to a clipped 3rd line on narrow phones/CJK fonts.
                          if (sepIdx > 0 && sepIdx + 3 < label.length) {
                            final topText = label.substring(0, sepIdx).trim();
                            final subText = label.substring(sepIdx + 3).trim();
                            return ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: maxW),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.center,
                                    child: Text(
                                      topText,
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        color: textColor,
                                        fontSize: 9.0,
                                        height: 1.06,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 1),
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.center,
                                    child: Text(
                                      subText,
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        color: textColor.withValues(alpha: 0.92),
                                        fontSize: 8.2,
                                        height: 1.05,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }

                          return FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.center,
                            child: Text(
                              label,
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                color: textColor,
                                fontSize: 8.5,
                                height: 1.08,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          );
                        },
                      )
                    : buildText(10),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildComposer() {
    final canSend = _hasComposerContent;
    final hostObj = widget.client.hosts[_activeHostId];
    final hostDefaultEffort = hostObj?.defaultReasoningEffort ?? '';
    final hasCustomModel = _selectedModel != null ||
        _selectedEffort != null ||
        _selectedProvider != 'codex';

    String effortLabel(String raw) => switch (raw) {
          'low' => '低',
          'medium' => '中',
          'high' => '高',
          'xhigh' => '超高',
          'max' => 'Max',
          'standard' => '标准',
          'extended' => '深度',
          _ => raw,
        };

    final harnessId = _activeHarnessId;
    String selectedModelSubText() {
      if (_isDraft && harnessId == 't3' && (_selectedModel == null || _selectedModel!.isEmpty)) {
        return '项目默认 · 可选模型';
      }
      final effectiveProvider = switch (harnessId) {
        'gemini-cli' => 'gemini-cli',
        'gemini' => 'gemini',
        'chatgpt' => 'chatgpt',
        'antigravity' => 'antigravity',
        't3' => _t3DraftModelProvider ?? (_selectedProvider == 'antigravity' ? 'antigravity' : 'codex'),
        _ => _selectedProvider == 'antigravity' ? 'antigravity' : 'codex',
      };
      final rawModel = _selectedModel != null &&
              ((_isDraft && harnessId == 't3' && _t3DraftModelProvider != null) ||
                  allowedProvidersForHarness(harnessId).contains(_selectedProvider))
          ? _selectedModel!
          : (harnessId == 'gemini' && _selectedModel != null
              ? _selectedModel!
              : _resolveDefaultModelName(effectiveProvider));
      final embedded = extractEmbeddedEffort(rawModel);
      final base = embedded != null ? stripEmbeddedEffortSuffix(rawModel) : rawModel;
      final efRaw = embedded ??
          _selectedEffort ??
          (effectiveProvider == 'codex' && hostDefaultEffort.isNotEmpty
              ? hostDefaultEffort
              : null);
      final parts = <String>[base];
      if (efRaw != null && efRaw.isNotEmpty) {
        parts.add(effortLabel(efRaw));
      }
      return parts.join(' · ');
    }

    // Unified command auto-approval for all command-executing harnesses (Codex, Antigravity, Gemini CLI, T3)
    final showAutoApprove = harnessId == 'codex' ||
        harnessId == 'antigravity' ||
        harnessId == 'gemini-cli' ||
        harnessId == 't3';
    final approved = _isDraft ? _draftAutoApproveCommands : _autoApproveCommands;

    final owningT3 = _owningT3Thread;
    final readOnlyDup = owningT3 != null;
    final ctx = _contextUsage ??
        estimateClientContextUsage(
          _items,
          source: '$harnessId-estimate',
          limit: (harnessId == 'gemini' || harnessId == 'gemini-cli') ? 1000000 : 200000,
        );
    final showHandoffHint = !readOnlyDup &&
        ctx != null &&
        !_handoffBannerDismissed &&
        _isOverContextThreshold(ctx);
    final ctxColor = ctx != null ? _contextColorFor(ctx) : const Color(0xFF34D399);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (readOnlyDup)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
            child: Container(
              padding: const EdgeInsets.fromLTRB(11, 7, 8, 7),
              decoration: BoxDecoration(
                color: const Color(0xFF2B2111),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: const Color(0xFFF59E0B).withValues(alpha: 0.5),
                  width: 0.8,
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.lock_outline_rounded,
                    size: 15,
                    color: Color(0xFFFBBF24),
                  ),
                  const SizedBox(width: 7),
                  const Expanded(
                    child: Text(
                      '此原生对话已由 T3 接管，当前为只读模式',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Color(0xFFFDE68A),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: const Color(0xFFD97706),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    onPressed: () => _openOwningT3Thread(owningT3),
                    child: const Text(
                      '打开 T3',
                      style: TextStyle(
                          fontSize: 11, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (showHandoffHint)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 5),
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 5, 6, 5),
              decoration: BoxDecoration(
                color: ctxColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: ctxColor.withValues(alpha: 0.42),
                  width: 0.7,
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _insertHandoffPrompt,
                      child: Row(
                        children: [
                          Icon(
                            Icons.swap_horiz_rounded,
                            size: 13.5,
                            color: ctxColor,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '上下文 ${_formatShortTokens(ctx.used)}/${_formatShortTokens(ctx.limit)} (${ctx.percent}%) · Handoff Pro',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: ctxColor,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  GestureDetector(
                    onTap: () => _openContextUsageSheet(ctx),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      child: Text(
                        '详情',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  GestureDetector(
                    onTap: () => setState(() => _handoffBannerDismissed = true),
                    child: const Padding(
                      padding: EdgeInsets.all(2),
                      child: Icon(Icons.close_rounded,
                          size: 13, color: Color(0xFFA1A1AA)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (_pendingQuotes.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: DraftQuoteStack(
              quotes: _pendingQuotes,
              onLocate: (quote) => _locateQuote(quote.text),
              onEdit: _sending ? null : _editQuote,
              onRemove: _sending ? null : _removeQuote,
            ),
          ),
        if (_status == 'active' ||
            _items.any((it) =>
                it.isRunning && (it.kind == 'tool' || it.kind == 'subagent')) ||
            _scheduledTasks.any((t) => t.enabled && t.isThreadScoped) ||
            _items.any((it) => it.kind != 'user' && it.kind != 'assistant'))
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 5),
            child: Row(
              children: [
                if (_items.any((it) => it.kind != 'user' && it.kind != 'assistant'))
                  _buildFoldNonTextButton(),
                if (_status == 'active' ||
                    _items.any((it) =>
                        it.isRunning &&
                        (it.kind == 'tool' || it.kind == 'subagent')) ||
                    _scheduledTasks.any((t) => t.enabled && t.isThreadScoped)) ...[
                  if (_items.any((it) => it.kind != 'user' && it.kind != 'assistant'))
                    const SizedBox(width: 6),
                  Expanded(child: _buildRunningTaskStrip()),
                ],
              ],
            ),
          ),
        _buildPendingMentionsBar(),
        _buildPendingAttachmentsBar(),
        _buildQuotaLimitBanner(),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF1C1C1E),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: const Color(0xFF2F2F33), width: 0.9),
            ),
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: TextField(
                    controller: _inputCtrl,
                    readOnly: _sending || _restoringDraft || _releasingWriter || readOnlyDup,
                    focusNode: _focusNode,
                    minLines: 1,
                    maxLines: 6,
                    textInputAction: TextInputAction.newline,
                    style: const TextStyle(color: Colors.white, fontSize: 15.5),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: readOnlyDup
                          ? '已由 T3 接管，仅可查看'
                          : (_status == 'active'
                              ? '补充指令'
                              : _isGeminiDraft || _geminiConvId != null
                                  ? '回复 Gemini'
                                  : _isChatGptDraft || _chatGptConvId != null
                                      ? '回复 ChatGPT'
                                      : _threadId.startsWith('t3:') ||
                                              _selectedProvider == 't3'
                                          ? '回复 T3'
                                          : _selectedProvider == 'gemini-cli'
                                              ? '回复 Gemini CLI'
                                              : _selectedProvider == 'antigravity'
                                                  ? '回复 Antigravity'
                                                  : '回复 Codex'),
                      hintStyle: const TextStyle(
                        color: Color(0xFF8E8E93),
                        fontSize: 15,
                      ),
                      border: InputBorder.none,
                      contentPadding: const EdgeInsets.fromLTRB(0, 10, 0, 8),
                    ),
                    onChanged: (v) {
                      setState(() {});
                      if (!readOnlyDup && (v == '@' || v.endsWith(' @'))) {
                        _openMentionPicker(stripTrailingAt: true);
                      }
                    },
                  ),
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    GestureDetector(
                      onTap: _sending || _restoringDraft || readOnlyDup
                          ? null
                          : _openAttachmentMenu,
                      child: SizedBox(
                        width: 30,
                        height: 32,
                        child: Icon(Icons.add_rounded,
                            color: readOnlyDup
                                ? const Color(0xFF52525B)
                                : Colors.white,
                            size: 20),
                      ),
                    ),
                    GestureDetector(
                      onTap: _sending || _restoringDraft || readOnlyDup
                          ? null
                          : () => _openMentionPicker(),
                      child: SizedBox(
                        width: 25,
                        height: 32,
                        child: Center(
                          child: Text(
                            '@',
                            style: TextStyle(
                              color: readOnlyDup
                                  ? const Color(0xFF52525B)
                                  : const Color(0xFFA5B4FC),
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 24,
                      height: 32,
                      child: NotebookMenu(
                        client: widget.client,
                        scope: _noteScope,
                        projectScope: _codexThread.projectId == null
                            ? null
                            : NoteScope.project(
                                _activeHostId, _codexThread.projectId!),
                        onJump: (target) {
                          if (target.id == _threadId &&
                              target.hostId == _activeHostId) {
                            return;
                          }
                          Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) =>
                                ChatScreen(client: widget.client, thread: target),
                          ));
                        },
                        onJumpToAnchor: (target, note) {
                          if (target.id == _threadId &&
                              target.hostId == _activeHostId) {
                            unawaited(_jumpToNoteAnchor(note));
                            return;
                          }
                          Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => ChatScreen(
                              client: widget.client,
                              thread: target,
                              initialAnchorId: note.sourceItemId,
                              initialAnchorOrdinal: note.sourceOrdinal,
                              initialAnchorExcerpt: note.sourceExcerpt,
                            ),
                          ));
                        },
                        enabled: !_sending && !_restoringDraft,
                        readDraft: () => _inputCtrl.text,
                        onRestore: (text, thread) async {
                          if (readOnlyDup) {
                            _notifyReadOnly();
                            return;
                          }
                          _restoreNoteToInput(text);
                        },
                        onQuote: (text, thread) async {
                          _addQuote(text, '笔记');
                        },
                        canClip: () => !_currentClip().isEmpty,
                        onClip: _clipboardAction,
                        readDesktopDraft: _threadId.isNotEmpty &&
                                _chatGptConvId == null &&
                                !_isChatGptDraft
                            ? _readDesktopDraft
                            : null,
                      ),
                    ),
                    SizedBox(
                      width: 24,
                      height: 32,
                      child: NotebookMenu(
                        client: widget.client,
                        scope: _favScope,
                        projectScope: _codexThread.projectId == null
                            ? null
                            : NoteScope.project(
                                _activeHostId,
                                _codexThread.projectId!,
                                kind: NoteKind.favorite,
                              ),
                        onJump: (target) {
                          if (target.id == _threadId &&
                              target.hostId == _activeHostId) {
                            return;
                          }
                          Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) =>
                                ChatScreen(client: widget.client, thread: target),
                          ));
                        },
                        onJumpToAnchor: (target, note) {
                          if (target.id == _threadId &&
                              target.hostId == _activeHostId) {
                            unawaited(_jumpToNoteAnchor(note));
                            return;
                          }
                          Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => ChatScreen(
                              client: widget.client,
                              thread: target,
                              initialAnchorId: note.sourceItemId,
                              initialAnchorOrdinal: note.sourceOrdinal,
                              initialAnchorExcerpt: note.sourceExcerpt,
                            ),
                          ));
                        },
                        enabled: !_sending && !_restoringDraft,
                        readDraft: () => _inputCtrl.text,
                        onRestore: (text, thread) async {
                          if (readOnlyDup) {
                            _notifyReadOnly();
                            return;
                          }
                          _restoreNoteToInput(text);
                        },
                        onQuote: (text, thread) async {
                          _addQuote(text, '收藏');
                        },
                      ),
                    ),
                    GestureDetector(
                      onTap: _sending || _restoringDraft
                          ? null
                          : () => showAutomationRulesSheet(
                                context: context,
                                client: widget.client,
                                hostId: _activeHostId,
                                scope: _threadId.isEmpty ? 'global' : 'thread',
                                threadId: _threadId,
                                threadTitle: _codexThread.title,
                                cwd: _codexThread.cwd,
                                initialDraftText: _inputCtrl.text,
                                initialAttachments: _pendingAttachments,
                              ),
                      child: const SizedBox(
                        width: 25,
                        height: 32,
                        child: Icon(
                          Icons.schedule_send_rounded,
                          size: 16.5,
                          color: Color(0xFF65DCBA),
                        ),
                      ),
                    ),
                    GestureDetector(
                      onTap: _sending || _restoringDraft
                          ? null
                          : _openComposerToolsSheet,
                      child: const SizedBox(
                        width: 25,
                        height: 32,
                        child: Tooltip(
                          message: '综合功能',
                          child: Icon(
                            Icons.apps_rounded,
                            size: 17,
                            color: Color(0xFFA1A1AA),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (ctx != null) ...[
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                _openContextUsageSheet(ctx);
                              },
                              child: Tooltip(
                                message:
                                    '上下文${ctx.estimated ? '（估算）' : ''} ${_formatShortTokens(ctx.used)} / ${_formatShortTokens(ctx.limit)} (${ctx.percent}%)',
                                child: _ContextUsageRing(
                                  ratio: ctx.ratio,
                                  percent: ctx.percent,
                                  color: _contextColorFor(ctx),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Flexible(
                            child: _composerControl(
                              label: selectedModelSubText(),
                              maxLines: 2,
                              accent: hasCustomModel
                                  ? (_selectedProvider == 'antigravity'
                                      ? const Color(0xFF93C5FD)
                                      : const Color(0xFF6EE7B7))
                                  : null,
                              onTap: _sending || readOnlyDup
                                  ? null
                                  : _openModelEffortSheet,
                            ),
                          ),
                          if (showAutoApprove && !readOnlyDup) ...[
                            const SizedBox(width: 5),
                            _composerControl(
                              label: '自动批准',
                              toggled: approved,
                              accent: approved ? const Color(0xFF6EE7B7) : null,
                              onTap: _changingCommandApproval || _sending
                                  ? null
                                  : () {
                                      HapticFeedback.selectionClick();
                                      _setCommandAutoApproval(!approved);
                                    },
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (readOnlyDup)
                      GestureDetector(
                        onTap: () => _openOwningT3Thread(owningT3),
                        child: Container(
                          width: 34,
                          height: 34,
                          decoration: const BoxDecoration(
                            color: Color(0xFF2B2B30),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.lock_outline_rounded,
                              color: Color(0xFFFBBF24), size: 17),
                        ),
                      )
                    else if ((_isRunning || _isPaused) && !canSend)
                      Tooltip(
                        message: _isPaused ? '继续' : '暂停 · 长按打开任务操作',
                        triggerMode: TooltipTriggerMode.manual,
                        child: Semantics(
                          button: true,
                          label: _isPaused ? '继续' : '暂停',
                          child: GestureDetector(
                            onTap: _interrupting ||
                                    (_isPaused && (_sending || _startingQueuedItem))
                                ? null
                                : _isPaused
                                    ? _continuePaused
                                    : () => _interrupt(),
                            onLongPress: _openRunningTasksSheet,
                            child: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: _isPaused
                                    ? const Color(0xFFFCD77A)
                                    : Colors.white,
                                shape: BoxShape.circle,
                              ),
                              child: _interrupting || (_isPaused && (_sending || _startingQueuedItem))
                                  ? const Padding(
                                      padding: EdgeInsets.all(9),
                                      child: EinkCircularIndicator(strokeWidth: 2, color: Colors.black),
                                    )
                                  : Icon(
                                      _isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                                      color: Colors.black,
                                      size: 20,
                                    ),
                            ),
                          ),
                        ),
                      )
                    else if (!canSend)
                      GestureDetector(
                        onTap: _startVoiceInput,
                        onLongPress: _startVoiceInput,
                        child: Container(
                          width: 34,
                          height: 34,
                          decoration: const BoxDecoration(
                            color: Color(0xFF2B2B30),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.mic_none_rounded,
                              color: Colors.white, size: 19),
                        ),
                      )
                    else
                      GestureDetector(
                        onTap: !_sending && !_restoringDraft
                            ? () => _send()
                            : null,
                        onLongPress: !_sending && !_restoringDraft
                            ? () {
                                HapticFeedback.mediumImpact();
                                showAutomationRulesSheet(
                                  context: context,
                                  client: widget.client,
                                  hostId: _activeHostId,
                                  scope: _threadId.isEmpty ? 'global' : 'thread',
                                  threadId: _threadId,
                                  threadTitle: _codexThread.title,
                                  cwd: _codexThread.cwd,
                                  initialDraftText: _inputCtrl.text,
                                  initialAttachments: _pendingAttachments,
                                );
                              }
                            : null,
                        child: Container(
                          width: 34,
                          height: 34,
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                          ),
                          child: _sending
                              ? const Padding(
                                  padding: EdgeInsets.all(8),
                                  child: EinkCircularIndicator(
                                    strokeWidth: 2,
                                    color: Colors.black,
                                  ),
                                )
                              : const Icon(
                                  Icons.arrow_upward_rounded,
                                  color: Colors.black,
                                  size: 19,
                                ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  String _formatShortTokens(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}k';
    return '$n';
  }

  int get _contextThresholdTokens => widget.client.contextThresholdTokens;
  int get _contextThresholdPercent => widget.client.contextThresholdPercent;

  bool _isOverContextThreshold(ContextUsageData ctx) {
    final overTokens = _contextThresholdTokens > 0 && ctx.used >= _contextThresholdTokens;
    final overPercent = _contextThresholdPercent > 0 && ctx.percent >= _contextThresholdPercent;
    return overTokens || overPercent;
  }

  Color _contextColorFor(ContextUsageData ctx) {
    if (ctx.percent >= 85 || (ctx.limit > 0 && ctx.used >= ctx.limit * 0.85)) {
      return const Color(0xFFF87171); // red: critical
    }
    if (_isOverContextThreshold(ctx)) {
      return const Color(0xFFF59E0B); // amber-orange: at/over threshold
    }
    final nearTokens = _contextThresholdTokens > 0 && ctx.used >= _contextThresholdTokens * 0.8;
    final nearPercent = _contextThresholdPercent > 0 && ctx.percent >= _contextThresholdPercent * 0.8;
    if (nearTokens || nearPercent) {
      return const Color(0xFFFBBF24); // yellow: approaching threshold
    }
    return const Color(0xFF34D399); // green: healthy
  }

  String _contextThresholdLabel() {
    final parts = <String>[
      if (_contextThresholdTokens > 0) '≥ ${_formatShortTokens(_contextThresholdTokens)}',
      if (_contextThresholdPercent > 0) '≥ $_contextThresholdPercent%',
    ];
    return parts.isEmpty ? '已关闭（可在设置中开启）' : parts.join(' 或 ');
  }

  String _compactCommandLabel(String raw) {
    final trimmed = raw.trim();
    final executable = RegExp(
      r'^(?:\\?"|")?([A-Za-z]:[\\/][^"\r\n\\]*?(?:[\\/]+[^"\r\n]+)*?[\\/]+(?:pwsh|powershell|cmd|bash|wsl)\.exe)(?:\\?"|")?(?=\s|$)',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (executable == null) {
      // Also shorten truncated quoted Windows PowerShell paths like `"C:\\Windows\\System32\\WindowsPowerShe...`
      final truncated = RegExp(
        r'^(?:\\?"|")?[A-Za-z]:[\\/]+Windows[\\/]+System32[\\/]+WindowsPowerSh\S*',
        caseSensitive: false,
      ).firstMatch(trimmed);
      if (truncated != null) {
        return 'powershell.exe${trimmed.substring(truncated.end)}';
      }
      return raw;
    }
    final base = executable.group(1)!.split(RegExp(r'[\\/]+')).last;
    return '$base${trimmed.substring(executable.end)}';
  }

  void _openThreadById(String targetThreadId, String? targetTitle) {
    if (targetThreadId.isEmpty || targetThreadId == _threadId) return;
    final match = widget.client.allThreads.where((t) => t.hostId == _activeHostId && t.id == targetThreadId).firstOrNull;
    final target = match ??
        CodexThread(
          id: targetThreadId,
          hostId: _activeHostId,
          title: (targetTitle?.trim().isNotEmpty == true) ? targetTitle!.trim() : '关联会话',
          preview: '',
          cwd: _codexThread.cwd,
          projectId: _codexThread.projectId,
          pinned: false,
          status: 'idle',
          updatedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        );
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => ChatScreen(client: widget.client, thread: target)),
    );
  }

  void _openThreadDetailSheet() {
    if (_isDraft || _threadId.isEmpty) return;
    _unfocus();
    unawaited(showThreadDetailSheet(
      context,
      client: widget.client,
      hostId: _activeHostId,
      threadId: _threadId,
      title: _codexThread.title,
      provider: _selectedProvider,
      model: _selectedModel,
      reasoningEffort: _selectedEffort,
      cwd: _codexThread.cwd,
      current: () {
        // Reference mode has its own pagination cursor. Start at the live tail.
        final tail = _referenceMode
            ? widget.client.getCachedSnapshot(_activeHostId, _threadId)
            : null;
        return (
          items: [...?_reading, ..._items],
          more: tail?.more ?? _hasMore,
          before: tail == null ? _beforeOrdinal : tail.before,
        );
      },
      open: _handleMarkdownLink,
      locate: (r) => _openAnchor(_items.any((i) => i.id == r.itemId) ? _items : (_reading ?? _items),
          anchorId: r.itemId, anchorExcerpt: '', pageCursor: r.before, resource: r),
      fallbackContextUsage: _contextUsage,
      onOpenContextSheet: _contextUsage == null ? null : () => _openContextUsageSheet(_contextUsage!),
      onOpenThread: _openThreadById,
    ));
  }

  void _openContextUsageSheet(ContextUsageData ctx) {
    _unfocus();
    final color = _contextColorFor(ctx);
    Widget row(String label, String value, {bool sub = false, Color? valueColor}) => Padding(
          padding: EdgeInsets.symmetric(vertical: sub ? 3 : 4.5),
          child: Row(
            children: [
              Text(
                sub ? '  └ $label' : label,
                style: TextStyle(
                  color: sub ? const Color(0xFF71717A) : const Color(0xFF94A3B8),
                  fontSize: sub ? 11.5 : 12.5,
                ),
              ),
              const Spacer(),
              Text(
                value,
                style: TextStyle(
                  color: valueColor ?? (sub ? const Color(0xFFD4D4D8) : Colors.white),
                  fontSize: sub ? 11.5 : 12.5,
                  fontFamily: 'monospace',
                  fontWeight: sub ? FontWeight.w400 : FontWeight.w500,
                ),
              ),
            ],
          ),
        );
    final sectionTitle = ctx.isTurnScope
        ? '上一轮累计（含多步工具调用）'
        : ctx.estimated
            ? '当前对话估算构成'
            : '最近一次调用构成';
    final cachePct = ctx.cacheHitRate;
    final sessionCachePct = ctx.sessionCacheHitRate;
    final sourceLabel = ctx.estimated
        ? '估算'
        : ctx.source == 't3-native'
            ? 'T3 实测'
            : ctx.source == 'codex-rollout'
                ? 'Codex 实测'
                : '实测';
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF18181B),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 34,
                  height: 3.5,
                  decoration: BoxDecoration(
                    color: const Color(0xFF3F3F46),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  _ContextUsageRing(
                    ratio: ctx.ratio,
                    percent: ctx.percent,
                    color: color,
                    size: 28,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ctx.estimated
                              ? '上下文窗口使用情况（估算）'
                              : '上下文窗口使用情况',
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w600),
                        ),
                        Text(
                          '${_formatShortTokens(ctx.used)} / ${_formatShortTokens(ctx.limit)} tokens (${ctx.percent}%) · $sourceLabel',
                          style: TextStyle(color: color, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: ctx.ratio,
                  minHeight: 6,
                  backgroundColor: const Color(0xFF27272A),
                  valueColor: AlwaysStoppedAnimation<Color>(color),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                sectionTitle,
                style: const TextStyle(
                  color: Color(0xFFE4E4E7),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (ctx.isTurnScope) ...[
                const SizedBox(height: 2),
                const Text(
                  '一轮内会多次调用模型处理工具结果，以下为整轮累加用量，可大于上方当前窗口。',
                  style: TextStyle(color: Color(0xFF71717A), fontSize: 11, height: 1.35),
                ),
              ],
              const SizedBox(height: 4),
              row('输入 (Input)', _formatShortTokens(ctx.input)),
              if (ctx.cachedInput > 0) ...[
                row(
                  '缓存命中 (Cached)',
                  cachePct != null
                      ? '${_formatShortTokens(ctx.cachedInput)} (${cachePct.toStringAsFixed(1)}%)'
                      : _formatShortTokens(ctx.cachedInput),
                  sub: true,
                ),
                row('新增输入 (Uncached)', _formatShortTokens(ctx.uncachedInput), sub: true),
              ],
              if (ctx.cacheWrite > 0)
                row('缓存写入 (Write)', _formatShortTokens(ctx.cacheWrite), sub: true),
              row('输出 (Output)', _formatShortTokens(ctx.output)),
              if (ctx.reasoning > 0)
                row('含推理 (Reasoning)', _formatShortTokens(ctx.reasoning), sub: true),
              if (ctx.sessionTotal > 0) ...[
                const Divider(color: Color(0xFF27272A), height: 18),
                row(
                  ctx.turnCount > 0 ? '会话累计总消耗（${ctx.turnCount} 轮）' : '会话累计总消耗',
                  _formatShortTokens(ctx.sessionTotal),
                ),
                if (ctx.hasSessionBreakdown) ...[
                  row(
                    '累计输入',
                    sessionCachePct != null && ctx.sessionCachedInput > 0
                        ? '${_formatShortTokens(ctx.sessionInput)} (缓存 ${sessionCachePct.toStringAsFixed(1)}%)'
                        : _formatShortTokens(ctx.sessionInput),
                    sub: true,
                  ),
                  if (ctx.sessionOutput > 0)
                    row(
                      '累计输出',
                      ctx.sessionReasoning > 0
                          ? '${_formatShortTokens(ctx.sessionOutput)} (含推理 ${_formatShortTokens(ctx.sessionReasoning)})'
                          : _formatShortTokens(ctx.sessionOutput),
                      sub: true,
                    ),
                ],
              ],
              const Divider(color: Color(0xFF27272A), height: 20),
              Text(
                '规则引擎触发器「上下文达到 Token 阈值」(context.token_threshold) 已就绪，当前提醒阈值：${_contextThresholdLabel()}（可在设置中调整 Token 数或百分比，任一设为关闭即可单条件判断）。',
                style: const TextStyle(color: Color(0xFF71717A), fontSize: 11.5, height: 1.4),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Color(0xFF3F3F46)),
                      ),
                      onPressed: () {
                        Navigator.pop(sheetCtx);
                        _insertHandoffPrompt();
                      },
                      icon: const Icon(Icons.description_outlined, size: 16),
                      label: const Text('Handoff Pro', style: TextStyle(fontSize: 12.5)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFA1A1AA),
                      side: const BorderSide(color: Color(0xFF3F3F46)),
                    ),
                    onPressed: () {
                      setState(() => _handoffBannerDismissed = true);
                      Navigator.pop(sheetCtx);
                    },
                    child: const Text('忽略提醒', style: TextStyle(fontSize: 12.5)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContextUsageRing extends StatelessWidget {
  final double ratio;
  final int percent;
  final Color color;
  final double size;

  const _ContextUsageRing({
    required this.ratio,
    required this.percent,
    required this.color,
    this.size = 18,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _ContextRingPainter(ratio: ratio, color: color),
        child: Center(
          child: size >= 24
              ? Text(
                  '$percent',
                  style: TextStyle(
                    color: color,
                    fontSize: 8.5,
                    fontWeight: FontWeight.w700,
                  ),
                )
              : null,
        ),
      ),
    );
  }
}

class _ContextRingPainter extends CustomPainter {
  final double ratio;
  final Color color;

  const _ContextRingPainter({required this.ratio, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width >= 24 ? 2.6 : 2.1;
    final rect = Offset.zero & size;
    final inset = rect.deflate(stroke / 2);
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = const Color(0xFF3F3F46);
    canvas.drawArc(inset, 0, 6.2831853, false, track);
    if (ratio > 0) {
      final fill = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..color = color;
      canvas.drawArc(inset, -1.5707963, 6.2831853 * ratio.clamp(0.03, 1.0), false, fill);
    }
  }

  @override
  bool shouldRepaint(covariant _ContextRingPainter oldDelegate) =>
      oldDelegate.ratio != ratio || oldDelegate.color != color;
}

class _LiveElapsedBadge extends StatefulWidget {
  const _LiveElapsedBadge({required this.startMs});
  final int startMs;

  @override
  State<_LiveElapsedBadge> createState() => _LiveElapsedBadgeState();
}

class _LiveElapsedBadgeState extends State<_LiveElapsedBadge> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _format() {
    final sec = ((DateTime.now().millisecondsSinceEpoch - widget.startMs) / 1000)
        .floor()
        .clamp(0, 86400 * 30);
    if (sec >= 3600) {
      return '${sec ~/ 3600}h ${(sec % 3600) ~/ 60}m';
    }
    if (sec >= 60) {
      return '${sec ~/ 60}m ${sec % 60}s';
    }
    return '${sec}s';
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      _format(),
      style: const TextStyle(
        color: Color(0xFF94A3B8),
        fontSize: 10,
        fontWeight: FontWeight.w600,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    );
  }
}
