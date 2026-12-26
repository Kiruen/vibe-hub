import 'dart:async';
import 'package:flutter/material.dart';
import '../jarvis/screen.dart';
import '../jarvis/session.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/codex_models.dart';
import '../services/codex_client.dart';
import '../services/thread_notes.dart';
import '../widgets/codex_spinner.dart';
import '../widgets/connection_sheet.dart';
import '../widgets/meta_sheets.dart';
import '../widgets/rich_markdown.dart';
import 'chat_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  final CodexClient client;

  const HomeScreen({super.key, required this.client});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const MethodChannel _appChannel =
      MethodChannel('com.capable.vibe_hub/app');
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  DateTime? _lastBackPressAt;
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _quickAskCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  bool _searchMode = false;
  String _searchQuery = '';
  final Set<String> _selectedHostIds = {}; // empty = all hosts
  String? _selectedProjectKey; // hostId::projectId
  String? _selectedTag;
  bool _onlyUnread = false;
  bool _onlyActive = false;
  bool _showHidden = false;
  bool _groupByProject = false;
  bool _onlyChatGpt = false;
  List<Map<String, dynamic>> _cloudChatGptList = [];
  bool _loadingChatGpt = false;
  final Set<String> _collapsedSections = {};

  String? _newThreadHostId;
  String? _newThreadProjectPath;
  bool _creatingThread = false;
  CodexThread? _desktopSelectedThread;

  static const _kHomeDraftKey = 'vibe_draft_home_quick_ask';
  Timer? _quickDraftTimer;
  Set<String> _draftThreadKeys = const {};
  Set<String> _noteThreadKeys = const {};

  @override
  void initState() {
    super.initState();
    JarvisSession.of(widget.client).openScreen = _openJarvis;
    _quickAskCtrl.addListener(_onQuickDraftChanged);
    _restoreQuickDraft();
    _refreshDraftKeys();
  }

  Future<void> _refreshDraftKeys() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final nextDrafts = <String>{};
      final nextNotes = <String>{};
      for (final key in prefs.getKeys()) {
        if (key.startsWith('vibe_draft_')) {
          final v = prefs.getString(key);
          if (v != null && v.trim().isNotEmpty) {
            nextDrafts.add(key.substring('vibe_draft_'.length));
          }
        } else if (key.startsWith('attachments:vibe_draft_')) {
          final list = prefs.getStringList(key);
          if (list != null && list.isNotEmpty) {
            nextDrafts.add(key.substring('attachments:vibe_draft_'.length));
          }
        } else if (key.startsWith('vibe_notes_') && key != ThreadNotesStore.globalKey) {
          final list = prefs.getStringList(key);
          if (list != null && list.isNotEmpty) {
            nextNotes.add(key.substring('vibe_notes_'.length));
          }
        }
      }
      if (!mounted) return;
      final draftsChanged = nextDrafts.length != _draftThreadKeys.length ||
          !nextDrafts.containsAll(_draftThreadKeys);
      final notesChanged = nextNotes.length != _noteThreadKeys.length ||
          !nextNotes.containsAll(_noteThreadKeys);
      if (draftsChanged || notesChanged) {
        setState(() {
          _draftThreadKeys = nextDrafts;
          _noteThreadKeys = nextNotes;
        });
      }
    } catch (_) {}
  }

  Future<void> _restoreQuickDraft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_kHomeDraftKey);
      if (saved != null && saved.isNotEmpty && mounted && _quickAskCtrl.text.isEmpty) {
        _quickAskCtrl.text = saved;
        _quickAskCtrl.selection = TextSelection.collapsed(offset: saved.length);
      }
    } catch (_) {}
  }

  void _onQuickDraftChanged() {
    _quickDraftTimer?.cancel();
    _quickDraftTimer = Timer(const Duration(milliseconds: 250), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final txt = _quickAskCtrl.text;
        if (txt.trim().isEmpty) {
          await prefs.remove(_kHomeDraftKey);
        } else {
          await prefs.setString(_kHomeDraftKey, txt);
        }
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    JarvisSession.of(widget.client).openScreen = null;
    _quickDraftTimer?.cancel();
    _quickAskCtrl.removeListener(_onQuickDraftChanged);
    _searchCtrl.dispose();
    _quickAskCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<bool> _openHomeNoteEditor({
    required String storageKey,
    ThreadNote? existing,
    String initialText = '',
  }) async {
    final ctrl = TextEditingController(text: existing?.text ?? initialText);
    final isGlobal = storageKey == ThreadNotesStore.globalKey;
    final saved = await showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1F),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(
          existing == null ? (isGlobal ? '加全局笔记' : '加笔记') : '编辑笔记',
          style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w600),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: TextField(
            controller: ctrl,
            autofocus: true,
            maxLines: 8,
            minLines: 4,
            style: const TextStyle(color: Colors.white, fontSize: 14.5, height: 1.5),
            decoration: InputDecoration(
              hintText: isGlobal ? '记录随时冒出的想法、灵感或待办…' : '编辑这条对话笔记…',
              hintStyle: const TextStyle(color: Color(0xFF71717A), fontSize: 13.5),
              border: const OutlineInputBorder(borderSide: BorderSide(color: Color(0xFF3F3F46))),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('取消', style: TextStyle(color: Color(0xFFA1A1AA))),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dctx, ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (saved == null || saved.isEmpty) return false;
    if (existing == null) {
      await ThreadNotesStore.shared.add(storageKey, saved);
    } else {
      await ThreadNotesStore.shared.update(storageKey, existing.id, saved);
    }
    if (mounted) await _refreshDraftKeys();
    return true;
  }

  CodexThread? _threadForNoteKey(String storageKey) {
    for (final t in widget.client.allThreads) {
      if (ThreadNotesStore.storageKey(t.hostId, t.id) == storageKey) return t;
    }
    return null;
  }

  Future<void> _openHomeNoteContextMenu({
    required BuildContext hostCtx,
    required String storageKey,
    required ThreadNote note,
    required VoidCallback onChanged,
  }) async {
    HapticFeedback.mediumImpact();
    final targetThread = storageKey == ThreadNotesStore.globalKey ? null : _threadForNoteKey(storageKey);
    await showModalBottomSheet(
      context: hostCtx,
      backgroundColor: const Color(0xFF1C1C1F),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (mctx) => SafeArea(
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
            ListTile(
              leading: const Icon(Icons.restore_rounded, color: Color(0xFF34D399), size: 20),
              title: Text(
                targetThread != null ? '恢复到该对话输入框' : '恢复到大厅输入框',
                style: const TextStyle(color: Colors.white, fontSize: 15),
              ),
              onTap: () async {
                Navigator.pop(mctx);
                Navigator.pop(hostCtx);
                if (targetThread != null) {
                  final prefs = await SharedPreferences.getInstance();
                  final draftKey = 'vibe_draft_${targetThread.hostId}_${targetThread.id}';
                  final prev = prefs.getString(draftKey) ?? '';
                  final next = [prev, note.text].where((p) => p.trim().isNotEmpty).join('\n');
                  await prefs.setString(draftKey, next);
                  if (!mounted) return;
                  await _refreshDraftKeys();
                  _openThread(targetThread);
                } else {
                  final cur = _quickAskCtrl.text;
                  final next = [cur, note.text].where((p) => p.trim().isNotEmpty).join('\n');
                  setState(() {
                    _quickAskCtrl.value = TextEditingValue(
                      text: next,
                      selection: TextSelection.collapsed(offset: next.length),
                    );
                  });
                  _onQuickDraftChanged();
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined, color: Colors.white, size: 20),
              title: const Text('编辑', style: TextStyle(color: Colors.white, fontSize: 15)),
              onTap: () async {
                Navigator.pop(mctx);
                if (await _openHomeNoteEditor(storageKey: storageKey, existing: note)) {
                  onChanged();
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy_rounded, color: Colors.white, size: 20),
              title: const Text('复制', style: TextStyle(color: Colors.white, fontSize: 15)),
              onTap: () async {
                Navigator.pop(mctx);
                await Clipboard.setData(ClipboardData(text: note.text));
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('已复制笔记'), duration: Duration(seconds: 1)),
                  );
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded, color: Color(0xFFF87171), size: 20),
              title: const Text('删除', style: TextStyle(color: Color(0xFFF87171), fontSize: 15)),
              onTap: () async {
                Navigator.pop(mctx);
                await ThreadNotesStore.shared.remove(storageKey, note.id);
                if (mounted) await _refreshDraftKeys();
                onChanged();
              },
            ),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
  }

  Widget _buildNoteCard({
    required BuildContext sheetCtx,
    required String storageKey,
    required ThreadNote note,
    required VoidCallback onChanged,
  }) {
    return Material(
      color: const Color(0xFF1F1F23),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () async {
          if (await _openHomeNoteEditor(storageKey: storageKey, existing: note)) {
            onChanged();
          }
        },
        onLongPress: () => _openHomeNoteContextMenu(
          hostCtx: sheetCtx,
          storageKey: storageKey,
          note: note,
          onChanged: onChanged,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  note.text,
                  maxLines: 5,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFFF4F4F5), fontSize: 13.5, height: 1.45),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.more_vert_rounded, color: Color(0xFF8E8E93), size: 17),
                onPressed: () => _openHomeNoteContextMenu(
                  hostCtx: sheetCtx,
                  storageKey: storageKey,
                  note: note,
                  onChanged: onChanged,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openAllNotesSheet() async {
    FocusManager.instance.primaryFocus?.unfocus();
    Map<String, List<ThreadNote>> allBuckets = await ThreadNotesStore.shared.listAll();
    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141417),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sctx) => StatefulBuilder(
        builder: (sctx, setSheetState) {
          Future<void> reload() async {
            final fresh = await ThreadNotesStore.shared.listAll();
            setSheetState(() => allBuckets = fresh);
          }

          final globalNotes = allBuckets[ThreadNotesStore.globalKey] ?? const [];
          final threadKeys = allBuckets.keys
              .where((k) => k != ThreadNotesStore.globalKey)
              .toList()
            ..sort((a, b) {
              final ta = (allBuckets[a]?.first.updatedAt ?? 0);
              final tb = (allBuckets[b]?.first.updatedAt ?? 0);
              return tb.compareTo(ta);
            });
          final totalCount = globalNotes.length +
              threadKeys.fold<int>(0, (sum, k) => sum + (allBuckets[k]?.length ?? 0));

          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(sctx).size.height * 0.84),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
                    child: Row(
                      children: [
                        const Icon(Icons.menu_book_rounded, color: Color(0xFFF59E0B), size: 20),
                        const SizedBox(width: 8),
                        Text(
                          '全部笔记本 ($totalCount)',
                          style: const TextStyle(color: Colors.white, fontSize: 16.5, fontWeight: FontWeight.w600),
                        ),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: () async {
                            if (await _openHomeNoteEditor(
                              storageKey: ThreadNotesStore.globalKey,
                              initialText: _quickAskCtrl.text.trim(),
                            )) {
                              await reload();
                            }
                          },
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('加全局笔记'),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1, color: Color(0xFF27272A)),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                      children: [
                        // Global notebook ALWAYS pinned at top & expanded by default.
                        Row(
                          children: [
                            const Icon(Icons.public_rounded, color: Color(0xFFF59E0B), size: 16),
                            const SizedBox(width: 6),
                            Text(
                              '全局笔记本 (${globalNotes.length})',
                              style: const TextStyle(
                                color: Color(0xFFFDE68A),
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (globalNotes.isEmpty)
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: const Color(0xFF1A1A1E),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Text(
                              '记录无处安放的点子、跨对话灵感或待办。点右上角「加全局笔记」开始。',
                              style: TextStyle(color: Color(0xFF71717A), fontSize: 12.5, height: 1.45),
                            ),
                          )
                        else
                          for (final note in globalNotes) ...[
                            _buildNoteCard(
                              sheetCtx: sctx,
                              storageKey: ThreadNotesStore.globalKey,
                              note: note,
                              onChanged: reload,
                            ),
                            const SizedBox(height: 8),
                          ],
                        if (threadKeys.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          const Divider(height: 1, color: Color(0xFF27272A)),
                          const SizedBox(height: 8),
                          const Text(
                            '对话私有笔记（默认折叠）',
                            style: TextStyle(color: Color(0xFF71717A), fontSize: 12),
                          ),
                          const SizedBox(height: 6),
                          for (final key in threadKeys)
                            Builder(builder: (_) {
                              final t = _threadForNoteKey(key);
                              final items = allBuckets[key] ?? const [];
                              final label = t?.title ?? key.replaceFirst('vibe_notes_', '');
                              final hostTag = t != null ? widget.client.hostShortLabel(t.hostId) : null;
                              return Theme(
                                data: Theme.of(sctx).copyWith(dividerColor: Colors.transparent),
                                child: ExpansionTile(
                                  initiallyExpanded: false,
                                  tilePadding: const EdgeInsets.symmetric(horizontal: 4),
                                  childrenPadding: const EdgeInsets.only(bottom: 10),
                                  iconColor: const Color(0xFFA1A1AA),
                                  collapsedIconColor: const Color(0xFF71717A),
                                  title: Row(
                                    children: [
                                      if (hostTag != null) ...[
                                        _microHostBadge(hostTag, widget.client.hostColor(t!.hostId)),
                                        const SizedBox(width: 6),
                                      ],
                                      Expanded(
                                        child: Text(
                                          label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(color: Color(0xFFE4E4E7), fontSize: 13.5),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        '${items.length}',
                                        style: const TextStyle(color: Color(0xFF71717A), fontSize: 12),
                                      ),
                                    ],
                                  ),
                                  children: [
                                    for (final note in items) ...[
                                      _buildNoteCard(
                                        sheetCtx: sctx,
                                        storageKey: key,
                                        note: note,
                                        onChanged: reload,
                                      ),
                                      const SizedBox(height: 8),
                                    ],
                                  ],
                                ),
                              );
                            }),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _homeNotebookAction(String action) async {
    if (action == 'all_notes') {
      await _openAllNotesSheet();
    } else if (action == 'add_global') {
      await _openHomeNoteEditor(
        storageKey: ThreadNotesStore.globalKey,
        initialText: _quickAskCtrl.text.trim(),
      );
    } else if (action == 'input_to_note') {
      final text = _quickAskCtrl.text.trim();
      if (text.isEmpty) return;
      await ThreadNotesStore.shared.add(ThreadNotesStore.globalKey, text);
      if (!mounted) return;
      HapticFeedback.lightImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已将对话框内容加入全局笔记'), duration: Duration(seconds: 1)),
      );
    }
  }

  void _openConnectionSheet() {
    FocusManager.instance.primaryFocus?.unfocus();
    HapticFeedback.lightImpact();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ConnectionSheet(client: widget.client),
    );
  }

  void _openJarvis() {
    final session = JarvisSession.of(widget.client);
    if (!mounted || session.screenOpen) return;
    session.screenOpen = true;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => JarvisScreen(widget.client),
    )).whenComplete(() => session.screenOpen = false);
  }

  void _openThread(CodexThread thread) {
    HapticFeedback.selectionClick();
    widget.client.markThreadRead(thread);
    widget.client.recordProjectUsage(thread.hostId, thread.projectId);
    if (MediaQuery.of(context).size.width >= 860) {
      setState(() => _desktopSelectedThread = thread);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(client: widget.client, thread: thread),
      ),
    ).then((_) {
      if (mounted) _refreshDraftKeys();
    });
  }

  void _openThreadActions(CodexThread thread) {
    FocusManager.instance.primaryFocus?.unfocus();
    HapticFeedback.mediumImpact();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ThreadActionSheet(client: widget.client, thread: thread),
    );
  }

  void _openNewThreadForProject(HostProjectRef ref, {String? initialAction}) {
    FocusManager.instance.primaryFocus?.unfocus();
    HapticFeedback.lightImpact();
    widget.client.recordProjectUsage(ref.hostId, ref.project.id);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final draft = CodexThread(
      id: '',
      hostId: ref.hostId,
      title: '新对话',
      preview: '',
      cwd: ref.project.path,
      projectId: ref.project.id,
      pinned: false,
      status: 'idle',
      updatedAt: now,
      createdAt: now,
    );
    if (MediaQuery.of(context).size.width >= 860) {
      setState(() => _desktopSelectedThread = draft);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          client: widget.client,
          thread: draft,
          initialAction: initialAction ?? 'focus',
        ),
      ),
    );
  }

  void _openDraftChat({String? initialAction}) {
    final refs = widget.client.allHostProjects;
    HostProjectRef? target = refs
        .where((r) =>
            r.hostId == _newThreadHostId &&
            r.project.path == _newThreadProjectPath)
        .firstOrNull;
    target ??= refs.isNotEmpty ? refs.first : null;
    if (target == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('请先等待主机连接完成'),
          backgroundColor: Color(0xFF262628),
        ),
      );
      return;
    }
    _openNewThreadForProject(target, initialAction: initialAction);
  }

  void _openProjectActions(HostProjectRef ref) {
    FocusManager.instance.primaryFocus?.unfocus();
    HapticFeedback.mediumImpact();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ProjectActionSheet(client: widget.client, projectRef: ref),
    );
  }

  Future<void> _startNewThread() async {
    final text = _quickAskCtrl.text.trim();
    if (text.isEmpty || _creatingThread) return;

    String? hostId = _newThreadHostId;
    if (hostId == null && _selectedHostIds.length == 1) {
      hostId = _selectedHostIds.first;
    }
    hostId ??= widget.client.defaultHostId;
    if (hostId == null) {
      _openConnectionSheet();
      return;
    }
    final hostProjects =
        widget.client.hosts[hostId]?.projects ?? widget.client.allProjects;
    final cwd = _newThreadProjectPath ??
        (hostProjects.isNotEmpty ? hostProjects.first.path : null);
    if (cwd == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('请先连接主机并选择项目'),
          backgroundColor: Color(0xFF262628),
        ),
      );
      return;
    }

    HapticFeedback.mediumImpact();
    setState(() => _creatingThread = true);
    try {
      final res = await widget.client.startThread(hostId, cwd, text);
      _quickAskCtrl.clear();
      if (!mounted) return;
      final newId = res['threadId']?.toString();
      setState(() => _creatingThread = false);
      if (newId != null && newId.isNotEmpty) {
        final tempThread = CodexThread(
          id: newId,
          hostId: hostId,
          title: text.length > 60 ? text.substring(0, 60) : text,
          preview: text,
          cwd: cwd,
          projectId: hostProjects
              .where((p) => p.path == cwd)
              .map((p) => p.id)
              .firstOrNull,
          pinned: false,
          status: 'active',
          updatedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        );
        _openThread(tempThread);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _creatingThread = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content:
              Text('创建会话失败: ${e.toString().replaceFirst("Exception: ", "")}'),
          backgroundColor: const Color(0xFF2A1417),
        ),
      );
    }
  }

  void _pickProjectForNewThread() {
    final refs = widget.client.allHostProjects;
    if (refs.isEmpty) return;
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
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 16, 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '选择新会话项目与主机',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (_newThreadProjectPath != null)
                      TextButton(
                        onPressed: () {
                          setState(() {
                            _newThreadHostId = null;
                            _newThreadProjectPath = null;
                          });
                          Navigator.pop(ctx);
                        },
                        child: const Text(
                          '取消选中',
                          style: TextStyle(
                            color: Color(0xFF9CA3AF),
                            fontSize: 13,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.builder(
                  itemCount: refs.length,
                itemBuilder: (_, idx) {
                  final ref = refs[idx];
                  final p = ref.project;
                  final pMeta = widget.client.getProjectMeta(ref.hostId, p.id);
                  final hostColor = widget.client.hostColor(ref.hostId);
                  final hostLabel = widget.client.hostShortLabel(ref.hostId);
                  final selected = _newThreadHostId == ref.hostId &&
                      _newThreadProjectPath == p.path;
                  return ListTile(
                    leading: Icon(
                      Icons.folder_outlined,
                      color: selected ? Colors.white : const Color(0xFF8E8E93),
                      size: 20,
                    ),
                    title: Row(
                      children: [
                        Flexible(
                          child: Text(
                            pMeta.alias ?? p.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: selected
                                  ? Colors.white
                                  : const Color(0xFFD4D4D8),
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _microHostBadge(hostLabel, hostColor),
                      ],
                    ),
                    subtitle: Text(
                      p.path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Color(0xFF71717A), fontSize: 12),
                    ),
                    trailing: selected
                        ? const Icon(Icons.check_rounded,
                            color: Color(0xFFA5B4FC), size: 18)
                        : null,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        if (selected) {
                          _newThreadHostId = null;
                          _newThreadProjectPath = null;
                        } else {
                          _newThreadHostId = ref.hostId;
                          _newThreadProjectPath = p.path;
                          widget.client.recordProjectUsage(ref.hostId, p.id);
                        }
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

  Future<void> _loadCloudChatGpt({bool force = false}) async {
    if (_loadingChatGpt) return;
    setState(() => _loadingChatGpt = true);
    final merged = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final h in widget.client.hostList.where((h) => h.online)) {
      try {
        final list = await widget.client
            .listChatGptConversations(h.id, force: force);
        for (final item in list) {
          final id = item['id']?.toString() ?? '';
          if (id.isEmpty || !seen.add(id)) continue;
          merged.add({...item, 'hostId': h.id});
        }
      } catch (_) {}
    }
    merged.sort((a, b) =>
        ((b['updatedAt'] as num?) ?? 0).compareTo((a['updatedAt'] as num?) ?? 0));
    if (mounted) {
      setState(() {
        _cloudChatGptList = merged;
        _loadingChatGpt = false;
      });
    }
  }

  Future<void> _openCloudChatGptReader(Map<String, dynamic> conv) async {
    FocusManager.instance.primaryFocus?.unfocus();
    HapticFeedback.lightImpact();
    final hostId = conv['hostId']?.toString() ?? '';
    final convId = conv['id']?.toString() ?? '';
    final title = conv['title']?.toString() ?? 'ChatGPT 对话';
    if (hostId.isEmpty || convId.isEmpty) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF121215),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.84,
          ),
          child: FutureBuilder<Map<String, dynamic>>(
            future: widget.client.readChatGptConversation(hostId, convId),
            builder: (ctx, snap) {
              final msgs = ((snap.data?['messages'] as List?) ?? const [])
                  .whereType<Map>()
                  .toList();
              return Column(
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
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFF064E3B),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text(
                            'ChatGPT',
                            style: TextStyle(
                              color: Color(0xFF34D399),
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () {
                            launchUrl(
                              Uri.parse('https://chatgpt.com/c/$convId'),
                              mode: LaunchMode.inAppBrowserView,
                            );
                          },
                          icon: const Icon(Icons.open_in_browser_rounded,
                              size: 16, color: Color(0xFF34D399)),
                          label: const Text(
                            '网页继续',
                            style: TextStyle(
                                color: Color(0xFF34D399), fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(color: Color(0xFF232328), height: 1),
                  if (snap.connectionState == ConnectionState.waiting)
                    const Padding(
                      padding: EdgeInsets.all(40),
                      child: CodexArcSpinner(size: 26),
                    )
                  else if (snap.hasError)
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        '读取失败: ${snap.error}',
                        style: const TextStyle(color: Color(0xFFFCA5A5)),
                      ),
                    )
                  else
                    Flexible(
                      child: Builder(builder: (bctx) {
                        final scrollCtrl = ScrollController();
                        return Stack(
                          children: [
                            ListView.separated(
                              controller: scrollCtrl,
                              padding:
                                  const EdgeInsets.fromLTRB(18, 12, 18, 64),
                              itemCount: msgs.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 12),
                              itemBuilder: (_, i) {
                                final m = msgs[i];
                                final isUser = m['role'] == 'user';
                                final text = m['text']?.toString() ?? '';
                                return Align(
                                  alignment: isUser
                                      ? Alignment.centerRight
                                      : Alignment.centerLeft,
                                  child: Container(
                                    constraints:
                                        const BoxConstraints(maxWidth: 320),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 13, vertical: 10),
                                    decoration: BoxDecoration(
                                      color: isUser
                                          ? const Color(0xFF26262A)
                                          : const Color(0xFF1A1A1E),
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    child: isUser
                                        ? SelectableText(
                                            text,
                                            style: const TextStyle(
                                              color: Color(0xFFE5E5EA),
                                              fontSize: 14,
                                              height: 1.48,
                                            ),
                                          )
                                        : RichMarkdownView(
                                            data: text,
                                            fontSize: 14.2,
                                            selectable: true,
                                            onOpenWeb: () {
                                              launchUrl(
                                                Uri.parse(
                                                    'https://chatgpt.com/c/$convId'),
                                                mode: LaunchMode.inAppBrowserView,
                                              );
                                            },
                                            onTapLink: (label, href, _) {
                                              if (href != null &&
                                                  href.startsWith('http')) {
                                                launchUrl(Uri.parse(href),
                                                    mode: LaunchMode
                                                        .externalApplication);
                                              }
                                            },
                                          ),
                                  ),
                                );
                              },
                            ),
                            Positioned(
                              right: 16,
                              bottom: 14,
                              child: FloatingActionButton.small(
                                heroTag: 'cg_jump_bottom',
                                backgroundColor: const Color(0xFF26262B),
                                foregroundColor: Colors.white,
                                tooltip: '跳到最新位置',
                                onPressed: () {
                                  if (!scrollCtrl.hasClients) return;
                                  HapticFeedback.selectionClick();
                                  scrollCtrl.animateTo(
                                    scrollCtrl.position.maxScrollExtent,
                                    duration: const Duration(milliseconds: 280),
                                    curve: Curves.easeOutCubic,
                                  );
                                },
                                child: const Icon(
                                    Icons.arrow_downward_rounded,
                                    size: 18),
                              ),
                            ),
                          ],
                        );
                      }),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  List<CodexThread> _filteredThreads() {
    final c = widget.client;
    var list = c.allThreads.where((t) {
      if (t.isArchived) return false;
      final meta = c.getThreadMeta(t.hostId, t.id);
      if (_showHidden) {
        if (!meta.hidden) return false;
      } else {
        if (meta.hidden) return false;
      }
      if (_selectedHostIds.isNotEmpty && !_selectedHostIds.contains(t.hostId)) {
        return false;
      }
      if (_selectedProjectKey != null) {
        final key = '${t.hostId}::${t.projectId ?? ""}';
        if (key != _selectedProjectKey) return false;
      }
      if (_onlyActive && (!t.isActive || c.transportForHost(t.hostId) == ActiveTransport.disconnected)) return false;
      if (_onlyChatGpt &&
          !t.cwd.toLowerCase().contains('chatgpt-chats')) {
        return false;
      }
      if (_onlyUnread && !c.isThreadUnread(t)) return false;
      if (_selectedTag != null && !meta.tags.contains(_selectedTag)) {
        return false;
      }
      return true;
    }).toList();

    if (_searchQuery.trim().isNotEmpty) {
      final q = _searchQuery.trim().toLowerCase();
      list = list.where((t) {
        final meta = c.getThreadMeta(t.hostId, t.id);
        final proj = c.findProjectForHost(t.hostId, t.projectId)?.name ?? '';
        final hostLabel = c.hostShortLabel(t.hostId);
        return t.title.toLowerCase().contains(q) ||
            t.preview.toLowerCase().contains(q) ||
            (meta.alias?.toLowerCase().contains(q) ?? false) ||
            (meta.note?.toLowerCase().contains(q) ?? false) ||
            meta.tags.any((tag) => tag.toLowerCase().contains(q)) ||
            proj.toLowerCase().contains(q) ||
            hostLabel.toLowerCase().contains(q) ||
            t.cwd.toLowerCase().contains(q);
      }).toList();
    }
    return list;
  }

  List<_ThreadSection> _buildSections(List<CodexThread> threads) {
    final c = widget.client;
    final sections = <_ThreadSection>[];

    bool isPinned(CodexThread t) =>
        c.getThreadMeta(t.hostId, t.id).pinned ?? t.pinned;

    final pinned = threads.where(isPinned).toList();
    final rest = threads.where((t) => !isPinned(t)).toList();

    if (pinned.isNotEmpty && !_groupByProject) {
      sections.add(_ThreadSection(
        key: 'pinned',
        title: '置顶',
        threads: pinned,
      ));
    }

    if (_groupByProject) {
      // Group by (hostId::projectId) so same-name projects on 126 & 168 stay cleanly separated!
      final allToGroup = [...pinned, ...rest];
      final byKey = <String, List<CodexThread>>{};
      for (final t in allToGroup) {
        final k = t.projectId != null
            ? '${t.hostId}::${t.projectId}'
            : '${t.hostId}::__none__';
        byKey.putIfAbsent(k, () => []).add(t);
      }
      for (final ref in c.allHostProjects) {
        final items = byKey.remove(ref.key);
        if (items != null && items.isNotEmpty) {
          final pMeta = c.getProjectMeta(ref.hostId, ref.project.id);
          sections.add(_ThreadSection(
            key: 'proj:${ref.key}',
            title: pMeta.alias ?? ref.project.name,
            subtitle: pMeta.note,
            hostId: ref.hostId,
            projectRef: ref,
            threads: items,
          ));
        }
      }
      for (final entry in byKey.entries) {
        if (entry.value.isEmpty) continue;
        final hid = entry.key.split('::').first;
        sections.add(_ThreadSection(
          key: 'proj:${entry.key}',
          title: '其他会话',
          hostId: hid,
          threads: entry.value,
        ));
      }
      return sections;
    }

    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final yesterdayStart = todayStart.subtract(const Duration(days: 1));
    final weekStart = todayStart.subtract(const Duration(days: 7));
    final monthStart = todayStart.subtract(const Duration(days: 30));

    final today = <CodexThread>[];
    final yesterday = <CodexThread>[];
    final week = <CodexThread>[];
    final month = <CodexThread>[];
    final earlier = <CodexThread>[];

    for (final t in rest) {
      final dt = t.updatedDateTime;
      if (!dt.isBefore(todayStart)) {
        today.add(t);
      } else if (!dt.isBefore(yesterdayStart)) {
        yesterday.add(t);
      } else if (!dt.isBefore(weekStart)) {
        week.add(t);
      } else if (!dt.isBefore(monthStart)) {
        month.add(t);
      } else {
        earlier.add(t);
      }
    }

    if (today.isNotEmpty) {
      sections.add(_ThreadSection(key: 'today', title: '今天', threads: today));
    }
    if (yesterday.isNotEmpty) {
      sections.add(
          _ThreadSection(key: 'yesterday', title: '昨天', threads: yesterday));
    }
    if (week.isNotEmpty) {
      sections.add(_ThreadSection(key: 'week', title: '过去 7 天', threads: week));
    }
    if (month.isNotEmpty) {
      sections
          .add(_ThreadSection(key: 'month', title: '过去 30 天', threads: month));
    }
    if (earlier.isNotEmpty) {
      sections
          .add(_ThreadSection(key: 'earlier', title: '更早', threads: earlier));
    }
    return sections;
  }

  String _formatTime(int unixTs) {
    if (unixTs <= 0) return '';
    final ms = unixTs > 1000000000000 ? unixTs : unixTs * 1000;
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    if (widget.client.exactTime) {
      String two(int n) => n.toString().padLeft(2, '0');
      return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
    }
    final diff = DateTime.now().difference(dt);
    if (diff.inSeconds < 60) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    if (diff.inDays == 1) return '昨天';
    if (diff.inDays < 30) return '${diff.inDays}d';
    return '${dt.month}/${dt.day}';
  }

  Color _transportDotColor() {
    switch (widget.client.transport) {
      case ActiveTransport.direct:
        return const Color(0xFF34D399);
      case ActiveTransport.relay:
        return const Color(0xFF60A5FA);
      case ActiveTransport.connecting:
        return const Color(0xFFFBBF24);
      case ActiveTransport.disconnected:
        return const Color(0xFF636366);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.client,
      builder: (context, _) {
        final threads = _filteredThreads();
        final sections = _buildSections(threads);
        final activeThreads = widget.client.allThreads
            .where((t) =>
                t.isActive &&
                widget.client.transportForHost(t.hostId) != ActiveTransport.disconnected &&
                !t.isArchived &&
                !widget.client.getThreadMeta(t.hostId, t.id).hidden)
            .toList();

        final isDesktop = MediaQuery.of(context).size.width >= 860;
        final leftPane = Stack(
          children: [
            Column(
              children: [
                _buildHeader(),
                _buildFilterPills(),
                if (activeThreads.isNotEmpty && !_onlyActive && !_searchMode)
                  _buildLiveActiveBanner(activeThreads),
                if (_showHidden) _buildHiddenBanner(),
                Expanded(
                  child: RefreshIndicator(
                    color: const Color(0xFFA5B4FC),
                    backgroundColor: const Color(0xFF1C1C1E),
                    onRefresh: () => widget.client.reconnectNow(),
                    child: _buildThreadList(sections),
                  ),
                ),
              ],
            ),
            Positioned(
              left: 14,
              right: 14,
              bottom: 12,
              child: _buildFloatingAskBar(),
            ),
          ],
        );

        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) async {
            if (didPop) return;
            if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
              Navigator.of(context).pop();
              return;
            }
            if (_searchMode) {
              setState(() {
                _searchMode = false;
                _searchQuery = '';
                _searchCtrl.clear();
              });
              return;
            }
            final now = DateTime.now();
            if (_lastBackPressAt != null &&
                now.difference(_lastBackPressAt!) < const Duration(seconds: 2)) {
              _lastBackPressAt = null;
              ScaffoldMessenger.of(context).hideCurrentSnackBar();
              try {
                await _appChannel.invokeMethod('moveToBackground');
              } catch (_) {}
              return;
            }
            _lastBackPressAt = now;
            HapticFeedback.lightImpact();
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: const Text(
                    '再按一次返回桌面（后台保活）',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white, fontSize: 13.5),
                  ),
                  behavior: SnackBarBehavior.floating,
                  margin: const EdgeInsets.fromLTRB(60, 0, 60, 76),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                  backgroundColor: const Color(0xE6222228),
                  duration: const Duration(seconds: 2),
                ),
              );
          },
          child: Scaffold(
          key: _scaffoldKey,
          backgroundColor: Colors.black,
          drawer: _buildDrawer(),
          body: SafeArea(
            child: isDesktop
                ? Row(
                    children: [
                      SizedBox(width: 390, child: leftPane),
                      const VerticalDivider(
                          width: 1, thickness: 1, color: Color(0xFF1E1E24)),
                      Expanded(
                        child: _desktopSelectedThread != null
                            ? ChatScreen(
                                key: ValueKey(
                                    '${_desktopSelectedThread!.hostId}::${_desktopSelectedThread!.id}'),
                                client: widget.client,
                                thread: _desktopSelectedThread!,
                                embedded: true,
                              )
                            : const Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.hub_outlined,
                                        size: 42, color: Color(0xFF3F3F46)),
                                    SizedBox(height: 12),
                                    Text(
                                      'VibeHub',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 18,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Text(
                                      '在左侧选择任意主机的对话开始协作',
                                      style: TextStyle(
                                        color: Color(0xFF71717A),
                                        fontSize: 13.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                      ),
                    ],
                  )
                : leftPane,
          ),
        ),
        );
      },
    );
  }

  Widget _buildLiveActiveBanner(List<CodexThread> activeThreads) {
    final first = activeThreads.first;
    final hostLabel = widget.client.hostShortLabel(first.hostId);
    final hostColor = widget.client.hostColor(first.hostId);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
      child: GestureDetector(
        onTap: () => _openThread(first),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xFF13131A),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: const Color(0xFF312E81).withValues(alpha: 0.7),
                width: 0.8),
          ),
          child: Row(
            children: [
              _microHostBadge('运行中', const Color(0xFFFBBF24)),
              const SizedBox(width: 9),
              _microHostBadge(hostLabel, hostColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  activeThreads.length == 1
                      ? first.title
                      : '${first.title} 等 ${activeThreads.length} 个任务运行中',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFFE0E7FF),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const Icon(Icons.chevron_right_rounded,
                  size: 16, color: Color(0xFF818CF8)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHiddenBanner() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: const Color(0xFF1C1C20),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            const Icon(Icons.visibility_off_outlined,
                size: 15, color: Color(0xFFA1A1AA)),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                '正在查看本地隐藏的对话（长按可恢复显示）',
                style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12),
              ),
            ),
            GestureDetector(
              onTap: () => setState(() => _showHidden = false),
              child: const Text(
                '退出',
                style: TextStyle(
                    color: Color(0xFFA5B4FC),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    if (_searchMode) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
        child: Row(
          children: [
            Expanded(
              child: Container(
                height: 44,
                decoration: BoxDecoration(
                  color: const Color(0xFF1C1C1E),
                  borderRadius: BorderRadius.circular(22),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    const Icon(Icons.search_rounded,
                        color: Color(0xFF8E8E93), size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _searchCtrl,
                        focusNode: _searchFocus,
                        autofocus: true,
                        style:
                            const TextStyle(color: Colors.white, fontSize: 15),
                        decoration: const InputDecoration(
                          hintText: '搜索对话、备注、标签、项目或机器…',
                          hintStyle: TextStyle(color: Color(0xFF8E8E93)),
                          border: InputBorder.none,
                          isDense: true,
                        ),
                        onChanged: (v) => setState(() => _searchQuery = v),
                      ),
                    ),
                    if (_searchQuery.isNotEmpty)
                      GestureDetector(
                        onTap: () {
                          _searchCtrl.clear();
                          setState(() => _searchQuery = '');
                        },
                        child: const Icon(Icons.close_rounded,
                            color: Color(0xFF8E8E93), size: 18),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 10),
            GestureDetector(
              onTap: () {
                _searchCtrl.clear();
                setState(() {
                  _searchMode = false;
                  _searchQuery = '';
                });
              },
              child: const Text(
                '取消',
                style: TextStyle(color: Color(0xFFD4D4D8), fontSize: 15),
              ),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: Row(
        children: [
          GestureDetector(
            onTap: () {
              HapticFeedback.lightImpact();
              _scaffoldKey.currentState?.openDrawer();
            },
            child: Container(
              width: 44,
              height: 44,
              decoration: const BoxDecoration(
                color: Color(0xFF1C1C1E),
                shape: BoxShape.circle,
              ),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 18,
                      height: 2,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(height: 5),
                    Container(
                      width: 12,
                      height: 2,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const Spacer(),
          GestureDetector(
            onTap: _openConnectionSheet,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'VibeHub',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 19,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.keyboard_arrow_down_rounded,
                      color: Color(0xFFA1A1AA), size: 18),
                ],
              ),
            ),
          ),
          const Spacer(),
          IconButton(
            tooltip: 'Jarvis',
            onPressed: _openJarvis,
            icon: const Icon(Icons.graphic_eq_rounded, color: Color(0xFF65DCBA)),
          ),
          GestureDetector(
            onTap: () {
              HapticFeedback.lightImpact();
              setState(() => _searchMode = true);
            },
            child: Container(
              width: 44,
              height: 44,
              decoration: const BoxDecoration(
                color: Color(0xFF1C1C1E),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.search_rounded,
                  color: Colors.white, size: 22),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterPills() {
    final c = widget.client;
    final hosts = c.hostList;
    final unreadCount = c.allThreads
        .where((t) => !t.isArchived && c.isThreadUnread(t))
        .length;
    final activeCount = c.allThreads
        .where((t) =>
            t.isActive &&
            c.transportForHost(t.hostId) != ActiveTransport.disconnected &&
            !t.isArchived &&
            !c.getThreadMeta(t.hostId, t.id).hidden)
        .length;
    final userTags = c.allUserTags.toList()..sort();

    final isAllSelected = _selectedHostIds.isEmpty &&
        _selectedProjectKey == null &&
        _selectedTag == null &&
        !_onlyUnread &&
        !_onlyActive;

    HostProjectRef? activeProjRef;
    if (_selectedProjectKey != null) {
      activeProjRef = c.allHostProjects
          .where((r) => r.key == _selectedProjectKey)
          .firstOrNull;
    }

    return SizedBox(
      height: 42,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          _pill(
            selected: isAllSelected,
            onTap: () => setState(() {
              _selectedHostIds.clear();
              _selectedProjectKey = null;
              _selectedTag = null;
              _onlyUnread = false;
              _onlyActive = false;
            }),
            child: const Text('全部'),
          ),
          const SizedBox(width: 6),
          if (activeProjRef != null) ...[
            _pill(
              selected: true,
              accentColor: c.hostColor(activeProjRef.hostId),
              onTap: () => setState(() => _selectedProjectKey = null),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.folder_outlined,
                      size: 14, color: Colors.white),
                  const SizedBox(width: 5),
                  Text(c
                          .getProjectMeta(
                              activeProjRef.hostId, activeProjRef.project.id)
                          .alias ??
                      activeProjRef.project.name),
                  const SizedBox(width: 5),
                  _microHostBadge(c.hostShortLabel(activeProjRef.hostId),
                      c.hostColor(activeProjRef.hostId)),
                  const SizedBox(width: 4),
                  const Icon(Icons.close_rounded,
                      size: 14, color: Color(0xFFA1A1AA)),
                ],
              ),
            ),
            const SizedBox(width: 6),
          ],
          // Multi-select Host Pills (tap to toggle each machine in/out!)
          ...hosts.map((h) {
            final selected = _selectedHostIds.contains(h.id);
            final hostTransport = c.transportForHost(h.id);
            final rtt = c.rttForHost(h.id);
            final hColor = c.hostColor(h.id);
            final hShort = c.hostShortLabel(h.id);
            final modeTag = hostTransport == ActiveTransport.direct
                ? (rtt != null ? '直连 ${rtt}ms' : '直连')
                : hostTransport == ActiveTransport.relay
                    ? (rtt != null ? '中转 ${rtt}ms' : '中转')
                    : '离线';
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: GestureDetector(
                onLongPress: _openConnectionSheet,
                child: _pill(
                  selected: selected,
                  accentColor: selected ? hColor : null,
                  onTap: () {
                    setState(() {
                      if (selected) {
                        _selectedHostIds.remove(h.id);
                      } else {
                        _selectedHostIds.add(h.id);
                      }
                    });
                  },
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _microHostBadge(hShort, hColor, fontSize: 13),
                      const SizedBox(width: 5),
                      Text(
                        modeTag,
                        style: TextStyle(
                          color: hostTransport == ActiveTransport.direct
                              ? const Color(0xFF34D399)
                              : hostTransport == ActiveTransport.relay
                                  ? const Color(0xFF60A5FA)
                                  : const Color(0xFF71717A),
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
          if (unreadCount > 0 || _onlyUnread) ...[
            _pill(
              selected: _onlyUnread,
              accentColor: const Color(0xFF818CF8),
              onTap: () => setState(() => _onlyUnread = !_onlyUnread),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: const BoxDecoration(
                      color: Color(0xFF818CF8),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text('未读 $unreadCount'),
                ],
              ),
            ),
            const SizedBox(width: 6),
          ],
          _pill(
            selected: _onlyActive,
            onTap: () => setState(() => _onlyActive = !_onlyActive),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (activeCount > 0)
                  _microHostBadge('进行中 $activeCount', const Color(0xFFFBBF24), fontSize: 12)
                else
                  const Text('进行中'),
              ],
            ),
          ),
          const SizedBox(width: 6),
          _pill(
            selected: _onlyChatGpt,
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _onlyChatGpt = !_onlyChatGpt);
              if (_onlyChatGpt) _loadCloudChatGpt();
            },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.chat_bubble_outline_rounded,
                  size: 13.5,
                  color: _onlyChatGpt
                      ? const Color(0xFF34D399)
                      : const Color(0xFFA1A1AA),
                ),
                const SizedBox(width: 5),
                const Text('ChatGPT'),
              ],
            ),
          ),
          const SizedBox(width: 6),
          _pill(
            selected: _groupByProject,
            onTap: () => setState(() => _groupByProject = !_groupByProject),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _groupByProject
                      ? Icons.folder_rounded
                      : Icons.folder_outlined,
                  size: 14,
                  color: _groupByProject
                      ? Colors.white
                      : const Color(0xFFA1A1AA),
                ),
                const SizedBox(width: 5),
                const Text('按项目'),
              ],
            ),
          ),
          ...userTags.map((tag) {
            final sel = _selectedTag == tag;
            return Padding(
              padding: const EdgeInsets.only(left: 6),
              child: _pill(
                selected: sel,
                accentColor: const Color(0xFFA5B4FC),
                onTap: () =>
                    setState(() => _selectedTag = sel ? null : tag),
                child: Text('#$tag'),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _pill({
    required bool selected,
    Color? accentColor,
    required VoidCallback onTap,
    required Widget child,
  }) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF28282D) : const Color(0xFF141417),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected
                ? (accentColor ?? const Color(0xFF52525B)).withValues(alpha: 0.7)
                : const Color(0xFF222227),
            width: 0.9,
          ),
        ),
        alignment: Alignment.center,
        child: DefaultTextStyle(
          style: TextStyle(
            color: selected ? Colors.white : const Color(0xFFD4D4D8),
            fontSize: 13.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
          child: child,
        ),
      ),
    );
  }

  Widget _buildThreadList(List<_ThreadSection> sections) {
    if (!widget.client.initialized) {
      return const Center(child: CodexArcSpinner(size: 26, strokeWidth: 2.4));
    }

    if (_onlyChatGpt) {
      final filteredCloud = _searchQuery.isEmpty
          ? _cloudChatGptList
          : _cloudChatGptList
              .where((c) => (c['title']?.toString() ?? '')
                  .toLowerCase()
                  .contains(_searchQuery.toLowerCase()))
              .toList();
      final onlineHost =
          widget.client.hostList.where((h) => h.online).firstOrNull;
      return ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics()),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 98),
        children: [
          Row(
            children: [
              const Text(
                'ChatGPT 对话',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: () {
                  launchUrl(
                    Uri.parse('https://chatgpt.com'),
                    mode: LaunchMode.inAppBrowserView,
                  );
                },
                icon: const Icon(Icons.open_in_browser_rounded,
                    size: 15, color: Color(0xFF60A5FA)),
                label: const Text(
                  '纯 ChatGPT 网页',
                  style: TextStyle(color: Color(0xFF60A5FA), fontSize: 12.5),
                ),
              ),
              if (onlineHost != null)
                TextButton.icon(
                  onPressed: () {
                    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
                    final draft = CodexThread(
                      id: '',
                      hostId: onlineHost.id,
                      title: '新 ChatGPT 对话',
                      preview: '',
                      cwd: '',
                      projectId: null,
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
                          initialChatGptMode: true,
                        ),
                      ),
                    );
                  },
                  icon: const Icon(Icons.add_rounded,
                      size: 16, color: Color(0xFF34D399)),
                  label: const Text(
                    '新建 ChatGPT',
                    style: TextStyle(color: Color(0xFF34D399), fontSize: 13),
                  ),
                ),
            ],
          ),
          ...sections.expand((s) => s.threads).map(_buildThreadRow),
          if (_loadingChatGpt && filteredCloud.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CodexArcSpinner(size: 24)),
            )
          else if (filteredCloud.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(2, 16, 2, 8),
              child: Text(
                'ChatGPT 云端历史',
                style: TextStyle(
                  color: Color(0xFF8E8E93),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ...filteredCloud.map((conv) {
              final title = conv['title']?.toString() ?? '未命名 ChatGPT 对话';
              final hid = conv['hostId']?.toString() ?? '';
              final ts = (conv['updatedAt'] as num?)?.toInt() ?? 0;
              final timeStr = ts > 0 ? _formatTime(ts) : '';
              return InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _openCloudChatGptReader(conv),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                  child: Row(
                    children: [
                      const Icon(Icons.chat_bubble_outline_rounded,
                          color: Color(0xFF34D399), size: 17),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFFF4F4F5),
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Row(
                              children: [
                                const Text(
                                  'ChatGPT 云端',
                                  style: TextStyle(
                                    color: Color(0xFF34D399),
                                    fontSize: 11.5,
                                  ),
                                ),
                                if (hid.isNotEmpty) ...[
                                  const Text(' · ',
                                      style: TextStyle(
                                          color: Color(0xFF52525B),
                                          fontSize: 11.5)),
                                  Text(
                                    widget.client.hostShortLabel(hid),
                                    style: const TextStyle(
                                      color: Color(0xFF71717A),
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ],
                                if (timeStr.isNotEmpty) ...[
                                  const SizedBox(width: 8),
                                  Text(
                                    timeStr,
                                    style: const TextStyle(
                                      color: Color(0xFF636366),
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ] else if (sections.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 60),
              child: Center(
                child: Text(
                  '暂无 ChatGPT 对话，点右上角新建一个吧',
                  style: TextStyle(color: Color(0xFF8E8E93), fontSize: 14),
                ),
              ),
            ),
        ],
      );
    }

    if (sections.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 120),
          Center(
            child: Column(
              children: [
                if (widget.client.transport == ActiveTransport.connecting)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 14),
                    child: CodexArcSpinner(size: 24, strokeWidth: 2.2),
                  ),
                Text(
                  widget.client.transport == ActiveTransport.connecting
                      ? '正在连接主机…'
                      : (_searchQuery.isNotEmpty
                          ? '没有匹配的对话'
                          : '当前筛选下暂无对话'),
                  style: const TextStyle(
                    color: Color(0xFF8E8E93),
                    fontSize: 14.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return ListView.builder(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics()),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 98),
      itemCount: sections.length,
      itemBuilder: (context, idx) {
        final section = sections[idx];
        final collapsed = _collapsedSections.contains(section.key);
        final unreadInSection = section.threads
            .where((t) => widget.client.isThreadUnread(t))
            .length;
        final activeInSection =
            section.threads.where((t) => t.isActive &&
              widget.client.transportForHost(t.hostId) != ActiveTransport.disconnected).length;

        return Column(
          key: ValueKey(section.key),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                HapticFeedback.selectionClick();
                setState(() {
                  if (collapsed) {
                    _collapsedSections.remove(section.key);
                  } else {
                    _collapsedSections.add(section.key);
                  }
                });
              },
              onLongPress: section.projectRef != null
                  ? () => _openProjectActions(section.projectRef!)
                  : null,
              child: Padding(
                padding: EdgeInsets.fromLTRB(2, idx == 0 ? 10 : 20, 2, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              section.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (section.hostId != null) ...[
                            const SizedBox(width: 7),
                            _microHostBadge(
                              widget.client.hostShortLabel(section.hostId!),
                              widget.client.hostColor(section.hostId!),
                            ),
                          ],
                          if (unreadInSection > 0) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: const Color(0xFF312E81),
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Text(
                                '$unreadInSection',
                                style: const TextStyle(
                                  color: Color(0xFFC7D2FE),
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                          if (activeInSection > 0) ...[
                            const SizedBox(width: 7),
                            _microHostBadge('运行中 $activeInSection', const Color(0xFFFBBF24)),
                          ],
                          const SizedBox(width: 4),
                          AnimatedRotation(
                            turns: collapsed ? -0.25 : 0,
                            duration: const Duration(milliseconds: 160),
                            child: const Icon(
                              Icons.keyboard_arrow_down_rounded,
                              color: Color(0xFFA1A1AA),
                              size: 18,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (section.projectRef != null) ...[
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: () =>
                            _openNewThreadForProject(section.projectRef!),
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: const Color(0xFF1C1C20),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(Icons.add_rounded,
                              color: Color(0xFFD4D4D8), size: 17),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (section.subtitle != null &&
                section.subtitle!.isNotEmpty &&
                !collapsed)
              Padding(
                padding: const EdgeInsets.only(left: 2, bottom: 4),
                child: Text(
                  section.subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: Color(0xFF71717A), fontSize: 11.5),
                ),
              ),
            if (!collapsed) ...section.threads.map((t) => _buildThreadRow(t)),
          ],
        );
      },
    );
  }

  Widget _buildThreadRow(CodexThread thread) {
    final c = widget.client;
    final meta = c.getThreadMeta(thread.hostId, thread.id);
    final isUnread = c.isThreadUnread(thread);
    final isPinned = meta.pinned ?? thread.pinned;
    final rawTitle = meta.alias ?? thread.title;
    final displayTitle = rawTitle;
    final proj = c.findProjectForHost(thread.hostId, thread.projectId);
    final projName = proj != null
        ? (c.getProjectMeta(thread.hostId, proj.id).alias ?? proj.name)
        : null;
    final hostLabel = c.hostShortLabel(thread.hostId);
    final hostColor = c.hostColor(thread.hostId);
    final relTime = _formatTime(thread.updatedAt);
    final isActive = thread.isActive &&
        c.transportForHost(thread.hostId) != ActiveTransport.disconnected;

    return InkWell(
      borderRadius: BorderRadius.circular(14),
      splashColor: const Color(0x18FFFFFF),
      highlightColor: const Color(0x12FFFFFF),
      onTap: () => _openThread(thread),
      onLongPress: () => _openThreadActions(thread),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Unread dot slot
            Padding(
              padding: const EdgeInsets.only(top: 8, right: 8),
              child: Container(
                width: 6.5,
                height: 6.5,
                decoration: BoxDecoration(
                  color: isUnread
                      ? const Color(0xFF818CF8)
                      : Colors.transparent,
                  shape: BoxShape.circle,
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Builder(builder: (_) {
                        final isT3 = thread.id.startsWith('t3:');
                        final isCg = !isT3 &&
                            thread.cwd.toLowerCase().contains('chatgpt-chats');
                        final label = isT3
                            ? 'T3'
                            : (isCg ? 'GPT' : 'Codex');
                        final bg = isT3
                            ? const Color(0xFF1E293B)
                            : isCg
                                ? const Color(0xFF064E3B)
                                : const Color(0xFF1C1C21);
                        final border = isT3
                            ? const Color(0xFF38BDF8)
                            : isCg
                                ? const Color(0xFF34D399)
                                : const Color(0xFF3F3F46);
                        final fg = isT3
                            ? const Color(0xFF7DD3FC)
                            : isCg
                                ? const Color(0xFF6EE7B7)
                                : const Color(0xFFA1A1AA);
                        return Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 1),
                          margin: const EdgeInsets.only(right: 6),
                          decoration: BoxDecoration(
                            color: bg,
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(color: border, width: 0.6),
                          ),
                          child: Text(
                            label,
                            style: TextStyle(
                              color: fg,
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        );
                      }),
                      if (isPinned) ...[
                        _microHostBadge('置顶', const Color(0xFFB5B5BD)),
                        const SizedBox(width: 5),
                      ],
                      Expanded(
                        child: Text(
                          displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: isUnread
                                ? Colors.white
                                : const Color(0xFFE4E4E7),
                            fontSize: 16,
                            fontWeight:
                                isUnread ? FontWeight.w600 : FontWeight.w400,
                            height: 1.3,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      if (_draftThreadKeys.contains('${thread.hostId}_${thread.id}')) ...[
                        _microHostBadge('草稿', const Color(0xFFF59E0B)),
                        const SizedBox(width: 5),
                      ],
                      if (_noteThreadKeys.contains('${thread.hostId}_${thread.id}')) ...[
                        _microHostBadge('笔记', const Color(0xFF60A5FA)),
                        const SizedBox(width: 5),
                      ],
                      _microHostBadge(hostLabel, hostColor),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          projName ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                      if (meta.tags.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        ...meta.tags.take(2).map((tag) => Container(
                              margin: const EdgeInsets.only(right: 4),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5.5, vertical: 1),
                              decoration: BoxDecoration(
                                color: const Color(0xFF232234),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                '#$tag',
                                style: const TextStyle(
                                  color: Color(0xFFA5B4FC),
                                  fontSize: 10.5,
                                ),
                              ),
                            )),
                      ],
                      if (c.exactTime && relTime.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          relTime,
                          style: const TextStyle(
                            color: Color(0xFF636366),
                            fontSize: 10.5,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (meta.note != null && meta.note!.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      meta.note!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF9CA3AF),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (isActive || !c.exactTime) ...[
              const SizedBox(width: 10),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: isActive
                    ? _microHostBadge('运行中', const Color(0xFFFBBF24))
                    : Text(
                        relTime,
                        style: const TextStyle(
                          color: Color(0xFF636366),
                          fontSize: 11.5,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFloatingAskBar() {
    final refs = widget.client.allHostProjects;
    final selectedRef = refs
        .where((r) =>
            r.hostId == _newThreadHostId &&
            r.project.path == _newThreadProjectPath)
        .firstOrNull;

    final hint = selectedRef != null
        ? '在 ${selectedRef.project.name} 问问 Codex'
        : '问问 Codex';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (selectedRef != null)
          Padding(
            padding: const EdgeInsets.only(left: 10, bottom: 6),
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 4, 6, 4),
              decoration: BoxDecoration(
                color: const Color(0xEB222226),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFF3A3A40), width: 0.7),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GestureDetector(
                    onTap: _pickProjectForNewThread,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.folder_outlined,
                            color: Color(0xFFA1A1AA), size: 13),
                        const SizedBox(width: 5),
                        Text(
                          '${selectedRef.project.name} · ${widget.client.hostShortLabel(selectedRef.hostId)}',
                          style: const TextStyle(
                            color: Color(0xFFE4E4E7),
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        _newThreadHostId = null;
                        _newThreadProjectPath = null;
                      });
                    },
                    child: const Padding(
                      padding: EdgeInsets.all(2),
                      child: Icon(Icons.close_rounded,
                          color: Color(0xFF8E8E93), size: 14),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Container(
          decoration: BoxDecoration(
            color: const Color(0xEB1C1C1E),
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: const Color(0xFF323236), width: 0.9),
            boxShadow: const [
              BoxShadow(
                color: Color(0x99000000),
                blurRadius: 20,
                offset: Offset(0, 6),
              ),
            ],
          ),
          padding: const EdgeInsets.fromLTRB(6, 4, 8, 4),
          child: Row(
            children: [
              GestureDetector(
                onTap: () => _openDraftChat(initialAction: 'attach'),
                child: const SizedBox(
                  width: 34,
                  height: 38,
                  child: Icon(Icons.add_rounded, color: Colors.white, size: 22),
                ),
              ),
              GestureDetector(
                onTap: () => _openDraftChat(initialAction: 'mention'),
                child: const SizedBox(
                  width: 32,
                  height: 38,
                  child: Icon(Icons.alternate_email_rounded,
                      color: Color(0xFFD4D4D8), size: 19),
                ),
              ),
              SizedBox(
                width: 32,
                height: 38,
                child: PopupMenuButton<String>(
                  tooltip: '全部笔记本',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 168),
                  icon: const Icon(Icons.menu_book_rounded,
                      size: 18, color: Color(0xFFD4D4D8)),
                  onSelected: _homeNotebookAction,
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'all_notes', child: Text('全部笔记本')),
                    const PopupMenuItem(value: 'add_global', child: Text('加全局笔记')),
                    PopupMenuItem(
                      value: 'input_to_note',
                      enabled: _quickAskCtrl.text.trim().isNotEmpty,
                      child: const Text('对话框加入到笔记'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _openDraftChat(initialAction: 'focus'),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 10),
                    child: Text(
                      hint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFFA1A1AA),
                        fontSize: 15,
                      ),
                    ),
                  ),
                ),
              ),
              GestureDetector(
                onTap: _pickProjectForNewThread,
                child: SizedBox(
                  width: 32,
                  height: 38,
                  child: Icon(
                    Icons.folder_outlined,
                    color: selectedRef != null
                        ? const Color(0xFF60A5FA)
                        : const Color(0xFFA1A1AA),
                    size: 18,
                  ),
                ),
              ),
              GestureDetector(
                onTap: () => _openDraftChat(initialAction: 'model'),
                child: const SizedBox(
                  width: 32,
                  height: 38,
                  child: Icon(Icons.tune_rounded,
                      color: Color(0xFFA1A1AA), size: 18),
                ),
              ),
              GestureDetector(
                onTap: () => _openDraftChat(initialAction: 'voice'),
                child: const SizedBox(
                  width: 32,
                  height: 38,
                  child: Icon(Icons.mic_none_rounded,
                      color: Color(0xFFA1A1AA), size: 19),
                ),
              ),
              GestureDetector(
                onTap: _openConnectionSheet,
                child: SizedBox(
                  width: 32,
                  height: 38,
                  child: Icon(
                    widget.client.transport == ActiveTransport.direct
                        ? Icons.bolt_rounded
                        : Icons.cloud_outlined,
                    color: _transportDotColor(),
                    size: 19,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDrawer() {
    final c = widget.client;
    final refs = c.allHostProjects;
    final hiddenCount = c.threadMeta.values.where((m) => m.hidden).length;

    return Drawer(
      backgroundColor: const Color(0xFF0E0E10),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 10),
              child: Row(
                children: [
                  const Text(
                    'Codex 项目',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${refs.length}',
                    style: const TextStyle(
                      color: Color(0xFF8E8E93),
                      fontSize: 13,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '全部标为已读',
                    icon: const Icon(Icons.done_all_rounded,
                        color: Color(0xFFA1A1AA), size: 20),
                    onPressed: () {
                      HapticFeedback.lightImpact();
                      c.markAllRead();
                      Navigator.pop(context);
                    },
                  ),
                ],
              ),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.chat_bubble_outline_rounded,
                  color: Colors.white, size: 19),
              title: const Text('全部对话',
                  style: TextStyle(color: Colors.white, fontSize: 14.5)),
              selected: _selectedProjectKey == null && !_showHidden,
              selectedTileColor: const Color(0xFF1C1C1E),
              onTap: () {
                setState(() {
                  _selectedProjectKey = null;
                  _showHidden = false;
                });
                Navigator.pop(context);
              },
            ),
            const Divider(color: Color(0xFF222226), height: 1),
            Expanded(
              child: ListView.builder(
                itemCount: refs.length,
                itemBuilder: (_, idx) {
                  final ref = refs[idx];
                  final p = ref.project;
                  final pMeta = c.getProjectMeta(ref.hostId, p.id);
                  final selected = _selectedProjectKey == ref.key;
                  final hostColor = c.hostColor(ref.hostId);
                  final hostLabel = c.hostShortLabel(ref.hostId);
                  final isPinned = pMeta.pinned ?? p.pinned;
                  final unreadCnt = (c.hosts[ref.hostId]?.threads.values ?? const [])
                      .where((t) =>
                          t.projectId == p.id &&
                          !t.isArchived &&
                          c.isThreadUnread(t))
                      .length;

                  return ListTile(
                    dense: true,
                    leading: Icon(
                      isPinned
                          ? Icons.push_pin_rounded
                          : Icons.folder_outlined,
                      color: selected
                          ? const Color(0xFFA5B4FC)
                          : const Color(0xFF8E8E93),
                      size: 18,
                    ),
                    title: Row(
                      children: [
                        Flexible(
                          child: Text(
                            pMeta.alias ?? p.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: selected
                                  ? Colors.white
                                  : const Color(0xFFD4D4D8),
                              fontSize: 14,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        _microHostBadge(hostLabel, hostColor),
                      ],
                    ),
                    subtitle: pMeta.note != null && pMeta.note!.isNotEmpty
                        ? Text(
                            pMeta.note!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Color(0xFF71717A), fontSize: 11.5),
                          )
                        : null,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (unreadCnt > 0) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFF312E81),
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: Text(
                              '$unreadCnt',
                              style: const TextStyle(
                                color: Color(0xFFC7D2FE),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        GestureDetector(
                          onTap: () {
                            Navigator.pop(context);
                            _openNewThreadForProject(ref);
                          },
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: const Color(0xFF1E1E24),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(Icons.add_rounded,
                                color: Color(0xFFD4D4D8), size: 17),
                          ),
                        ),
                      ],
                    ),
                    selected: selected,
                    selectedTileColor: const Color(0xFF1C1C1E),
                    onTap: () {
                      setState(() {
                        _selectedProjectKey = ref.key;
                        _showHidden = false;
                        _newThreadHostId = ref.hostId;
                        _newThreadProjectPath = p.path;
                      });
                      Navigator.pop(context);
                    },
                    onLongPress: () {
                      Navigator.pop(context);
                      _openProjectActions(ref);
                    },
                  );
                },
              ),
            ),
            const Divider(color: Color(0xFF222226), height: 1),
            if (hiddenCount > 0)
              ListTile(
                dense: true,
                leading: const Icon(Icons.visibility_off_outlined,
                    color: Color(0xFF8E8E93), size: 18),
                title: Text(
                  '已隐藏对话 ($hiddenCount)',
                  style: const TextStyle(
                      color: Color(0xFFA1A1AA), fontSize: 13.5),
                ),
                onTap: () {
                  setState(() => _showHidden = !_showHidden);
                  Navigator.pop(context);
                },
              ),
            ListTile(
              leading: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: _transportDotColor(),
                  shape: BoxShape.circle,
                ),
              ),
              title: Text(
                '${c.hostList.where((h) => h.online).length}/${c.hostList.length} 台主机在线',
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
              subtitle: Text(
                '模式: ${c.mode.label}${c.rttMs != null ? " · ${c.rttMs}ms" : ""}',
                style: const TextStyle(color: Color(0xFF8E8E93), fontSize: 12),
              ),
              trailing: IconButton(
                icon: const Icon(Icons.settings_outlined,
                    color: Color(0xFFA1A1AA), size: 20),
                onPressed: () {
                  Navigator.pop(context);
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => SettingsScreen(client: c),
                    ),
                  );
                },
              ),
              onTap: () {
                Navigator.pop(context);
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => SettingsScreen(client: c),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

Widget _microHostBadge(String label, Color color, {double fontSize = 10}) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(5),
      border: Border.all(color: color.withValues(alpha: 0.35), width: 0.6),
    ),
    child: Text(
      label,
      style: TextStyle(
        color: color,
        fontSize: fontSize,
        fontWeight: FontWeight.w600,
        height: 1.1,
      ),
    ),
  );
}

class _ThreadSection {
  final String key;
  final String title;
  final String? subtitle;
  final String? hostId;
  final HostProjectRef? projectRef;
  final List<CodexThread> threads;

  _ThreadSection({
    required this.key,
    required this.title,
    this.subtitle,
    this.hostId,
    this.projectRef,
    required this.threads,
  });
}
