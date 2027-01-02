import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../jarvis/screen.dart';
import '../jarvis/controls.dart';
import '../jarvis/session.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/codex_models.dart';
import '../services/codex_client.dart';
import '../services/app_updater.dart';
import '../services/eink_mode.dart';
import 'eink_desk_dashboard.dart';
import '../services/floating_ball_service.dart';
import '../services/thread_notes.dart';
import '../services/thread_ai_categories.dart';
import '../widgets/notebook_menu.dart';
import '../widgets/ai_classification_dialog.dart';
import '../widgets/automation_rules_sheet.dart';
import '../widgets/codex_spinner.dart';
import '../widgets/connection_sheet.dart';
import '../widgets/meta_sheets.dart';
import '../widgets/rich_markdown.dart';
import '../widgets/update_dialog.dart';
import '../battlefield/battlefield_screen.dart';
import 'chat_screen.dart';
import 'home_thread_groups.dart';
import '../services/active_thread_runs.dart';
import 'settings_screen.dart';
import 'stats_screen.dart';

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
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _homeScrollCtrl = ScrollController();

  bool _searchMode = false;
  String _searchQuery = '';
  final Set<String> _selectedHostIds = {}; // empty = all hosts
  String? _selectedProjectKey; // hostId::projectId
  String? _selectedTag;
  bool _onlyUnread = false;
  bool _onlyActive = false;
  bool _showHidden = false;
  HomeDimension _dimension = HomeDimension.time;
  bool? _horizontalGroups;
  final Map<HomeDimension, String> _selectedGroups = {};
  AiClassificationRun? _classification;
  bool _groupPreferencesChanged = false;
  bool _onlyChatGpt = false;
  bool _onlyGemini = false;
  List<Map<String, dynamic>> _cloudChatGptList = [];
  bool _loadingChatGpt = false;
  String? _cloudChatGptError;
  static const _collapsedSectionsPrefsKey = 'home_collapsed_sections_v1';
  static const _horizontalGroupsPrefsKey = 'home_horizontal_groups_v1';
  static const _groupViewPrefsKey = 'home_group_view_v2';
  final Set<String> _collapsedSections = {};
  final Map<String, bool> _bucketVisibility = {};
  List<String> _aiDrillPath = const [];
  final Map<HomeDimension, GlobalKey> _dimensionTabKeys = {
    for (final dimension in HomeDimension.values) dimension: GlobalKey(),
  };

  String? _newThreadHostId;
  String? _newThreadProjectPath;
  CodexThread? _desktopSelectedThread;
  ThreadNote? _desktopSelectedAnchor;
  bool _openingFloatingThread = false;

  Timer? _updateCheckTimer;
  bool _checkingUpdate = false;
  Set<String> _draftThreadKeys = const {};
  Set<String> _noteThreadKeys = const {};
  Set<String> _favThreadKeys = const {};
  SharedPreferences? _draftPrefs;
  UpdateReleaseInfo? _availableUpdate;
  bool _updateBannerDismissed = false;
  String _appVersion = '';

  @override
  void initState() {
    super.initState();
    JarvisSession.of(widget.client).openScreen = _openJarvis;
    JarvisControls.of(widget.client).attach(_handlePanel, actions: _pageActions);
    final fb = FloatingBallService.of(widget.client);
    fb.onOpenJarvis = _openJarvis;
    fb.onOpenThread = (hostId, threadId) {
      if (!mounted || _openingFloatingThread || fb.isCurrentThread(hostId, threadId)) return;
      final target = widget.client.allThreads
          .where((t) => t.hostId == hostId && t.id == threadId)
          .firstOrNull;
      if (target != null) {
        _openingFloatingThread = true;
        try {
          _openThread(target);
        } finally {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _openingFloatingThread = false;
          });
        }
      }
    };
    fb.attach();
    _updateCheckTimer = Timer(const Duration(seconds: 3), () async {
      if (!mounted) return;
      try {
        final info = await AppUpdater.checkForUpdate();
        if (info != null && mounted) {
          setState(() {
            _availableUpdate = info;
            _updateBannerDismissed = false;
          });
        }
      } catch (_) {}
    });
    _refreshDraftKeys();
    _loadGroupView();
    _loadAppVersion();
  }

  Future<void> _loadGroupView() async {
    try {
      final prefs = _draftPrefs ?? await SharedPreferences.getInstance();
      if (!mounted || _groupPreferencesChanged) return;
      final raw = prefs.getString(_groupViewPrefsKey);
      final state = raw == null ? null : jsonDecode(raw);
      setState(() {
        if (state is! Map) {
          _horizontalGroups = prefs.getBool(_horizontalGroupsPrefsKey) ?? true;
          _collapsedSections.addAll(prefs.getStringList(_collapsedSectionsPrefsKey) ?? []);
          return;
        }
        _dimension = HomeDimension.values
            .where((dimension) => dimension.name == state['dimension'])
            .firstOrNull ?? HomeDimension.time;
        _horizontalGroups = state['horizontal'] != false;
        final selected = state['selected'];
        if (selected is Map) {
          for (final dimension in HomeDimension.values) {
            final key = selected[dimension.name];
            if (key is String) _selectedGroups[dimension] = key;
          }
        }
        final collapsed = state['collapsed'];
        if (collapsed is List) _collapsedSections.addAll(collapsed.whereType<String>());
        final buckets = state['bucketVisibility'];
        if (buckets is Map) {
          for (final entry in buckets.entries) {
            final key = entry.key;
            final visible = entry.value;
            if (key is String && visible is bool) _bucketVisibility[key] = visible;
          }
        }
        final drill = state['aiDrillPath'];
        if (drill is List) {
          _aiDrillPath = drill.whereType<String>().where((s) => s.isNotEmpty).toList();
        }
      });
      _scrollDimensionIntoView(_dimension);
    } catch (_) {}
  }

  void _saveGroupView() {
    _groupPreferencesChanged = true;
    final snapshot = jsonEncode({
      'dimension': _dimension.name,
      'horizontal': _horizontalGroups ?? true,
      'selected': {for (final entry in _selectedGroups.entries) entry.key.name: entry.value},
      'collapsed': _collapsedSections.toList()..sort(),
      'bucketVisibility': _bucketVisibility,
      'aiDrillPath': _aiDrillPath,
    });
    unawaited(() async {
      try {
        final prefs = _draftPrefs ?? await SharedPreferences.getInstance();
        await prefs.setString(_groupViewPrefsKey, snapshot);
      } catch (_) {}
    }());
  }

  void _toggleGroupLayout() {
    HapticFeedback.selectionClick();
    setState(() => _horizontalGroups = !(_horizontalGroups ?? true));
    _saveGroupView();
    _resetThreadScroll();
  }

  void _toggleAllGroups(List<HomeThreadSection> sections, bool expand) {
    HapticFeedback.selectionClick();
    final keys = sections.map((section) => section.key);
    setState(() {
      if (expand) {
        _collapsedSections.removeAll(keys);
      } else {
        _collapsedSections.addAll(keys);
      }
    });
    _saveGroupView();
    _resetThreadScroll();
  }

  bool _isSectionCollapsed(HomeThreadSection section) =>
      _collapsedSections.contains(section.key);

  String _bucketKey(HomeThreadSection section, HomeThreadBucket bucket) =>
      '${section.key}::${bucket.name}';

  bool _isBucketVisible(HomeThreadSection section, HomeThreadBucket bucket) =>
      _bucketVisibility[_bucketKey(section, bucket)] ??
      (bucket != HomeThreadBucket.pinned);

  void _resetThreadScroll() {
    if (_homeScrollCtrl.hasClients) _homeScrollCtrl.jumpTo(0);
  }

  void _scrollDimensionIntoView(HomeDimension dimension) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _dimensionTabKeys[dimension]?.currentContext;
      if (ctx == null) return;
      unawaited(Scrollable.ensureVisible(
        ctx,
        alignment: 0.3,
        duration: EinkTheme.animDurationFor(
          context,
          const Duration(milliseconds: 180),
        ),
      ));
    });
  }

  void _selectDimension(HomeDimension dimension) {
    if (_dimension == dimension) {
      _scrollDimensionIntoView(dimension);
      return;
    }
    setState(() => _dimension = dimension);
    _saveGroupView();
    _resetThreadScroll();
    _scrollDimensionIntoView(dimension);
  }

  Future<void> _loadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted || info.version.isEmpty) return;
      setState(() => _appVersion = 'v${info.version}');
    } catch (_) {}
  }

  Future<void> _refreshDraftKeys() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _draftPrefs = prefs;
      final nextDrafts = <String>{};
      final nextNotes = <String>{};
      final nextFavs = <String>{};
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
        } else if (key.startsWith('vibe_notes_') &&
            key != ThreadNotesStore.globalKey &&
            !key.startsWith(NoteKind.note.scopePrefix)) {
          final list = prefs.getStringList(key);
          if (list != null && list.isNotEmpty) {
            nextNotes.add(key.substring('vibe_notes_'.length));
          }
        } else if (key.startsWith(ThreadNotesStore.favPrefix) &&
            key != ThreadNotesStore.favGlobalKey &&
            !key.startsWith(NoteKind.favorite.scopePrefix)) {
          final list = prefs.getStringList(key);
          if (list != null && list.isNotEmpty) {
            nextFavs.add(key.substring(ThreadNotesStore.favPrefix.length));
          }
        }
      }
      if (!mounted) return;
      final draftsChanged = nextDrafts.length != _draftThreadKeys.length ||
          !nextDrafts.containsAll(_draftThreadKeys);
      final notesChanged = nextNotes.length != _noteThreadKeys.length ||
          !nextNotes.containsAll(_noteThreadKeys);
      final favsChanged = nextFavs.length != _favThreadKeys.length ||
          !nextFavs.containsAll(_favThreadKeys);
      if (draftsChanged || notesChanged || favsChanged) {
        setState(() {
          _draftThreadKeys = nextDrafts;
          _noteThreadKeys = nextNotes;
          _favThreadKeys = nextFavs;
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    JarvisSession.of(widget.client).openScreen = null;
    JarvisControls.of(widget.client).detach(_handlePanel);
    final fb = FloatingBallService.of(widget.client);
    fb.onOpenJarvis = null;
    fb.onOpenThread = null;
    _updateCheckTimer?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _classification?.dispose();
    _homeScrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _launchExternal(
    String url, {
    LaunchMode mode = LaunchMode.inAppBrowserView,
  }) async {
    try {
      final ok = await launchUrl(Uri.parse(url), mode: mode);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('无法打开链接', style: TextStyle(color: Colors.white)),
            backgroundColor: Color(0xFF3B1A1F),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('打开链接失败：$e', style: const TextStyle(color: Color(0xFFFEE2E2))),
            backgroundColor: const Color(0xFF3B1A1F),
          ),
        );
      }
    }
  }

  String _notebookDraft() {
    final project = _draftTarget;
    if (project == null) return '';
    final key = ChatScreen.draftKey(project.hostId, '', project.project.path);
    return _draftPrefs?.getString(key) ?? '';
  }

  Future<void> _restoreNotebookQuote(
    String text,
    CodexThread? thread,
    NoteKind kind,
  ) async {
    final project = _draftTarget;
    if (thread == null && project == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('请先等待主机连接并选择项目后再加入引用'),
            backgroundColor: Color(0xFF27272E),
          ),
        );
      }
      return;
    }
    final clean = text.trim();
    if (clean.isEmpty) return;
    final key = ChatScreen.draftKey(
      thread?.hostId ?? project!.hostId,
      thread?.id ?? '',
      thread?.cwd ?? project!.project.path,
    );
    final author = kind.isFavorite ? '收藏' : '笔记';
    try {
      final prefs = await SharedPreferences.getInstance();
      final quoteKey = 'quotes:$key';
      final list = List<String>.from(prefs.getStringList(quoteKey) ?? const []);
      var exists = false;
      for (var i = 0; i + 1 < list.length; i += 2) {
        if (list[i] == author && list[i + 1] == clean) {
          exists = true;
          break;
        }
      }
      if (!exists) {
        list
          ..add(author)
          ..add(clean);
        if (!await prefs.setStringList(quoteKey, list)) {
          throw StateError('写入引用失败');
        }
      }
      if (!mounted) return;
      await _refreshDraftKeys();
      if (!mounted) return;
      if (thread != null) {
        _openThread(thread);
      } else {
        _openNewThreadForProject(project!);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('加入引用失败，请重试')),
        );
      }
    }
  }

  Future<void> _restoreNotebookDraft(String text, CodexThread? thread) async {
    final project = _draftTarget;
    if (thread == null && project == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('请先等待主机连接并选择项目后再恢复草稿'),
            backgroundColor: Color(0xFF27272E),
          ),
        );
      }
      return;
    }
    final key = ChatScreen.draftKey(
      thread?.hostId ?? project!.hostId,
      thread?.id ?? '',
      thread?.cwd ?? project!.project.path,
    );
    try {
      final prefs = await SharedPreferences.getInstance();
      final previous = prefs.getString(key) ?? '';
      final next = [previous, text].where((part) => part.trim().isNotEmpty).join('\n');
      if (!await prefs.setString(key, next)) throw StateError('写入草稿失败');
      if (!mounted) return;
      await _refreshDraftKeys();
      if (!mounted) return;
      if (thread != null) {
        _openThread(thread);
      } else {
        _openNewThreadForProject(project!);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('恢复草稿失败，笔记已保留')),
        );
      }
    }
  }

  Iterable<PageAction> _pageActions() sync* {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true ||
        (_scaffoldKey.currentState?.isDrawerOpen ?? false) || _desktopSelectedThread != null) return;
    yield* StatsScreen.navigation(context, widget.client);
  }

  Future<String?> _handlePanel(PanelCommand cmd) async {
    if (!mounted) return null;
    final nav = Navigator.of(context);
    final route = ModalRoute.of(context);
    final drawer = _scaffoldKey.currentState?.isDrawerOpen ?? false;
    switch (cmd.action) {
      case PanelAction.back:
        if (!nav.canPop()) return '已经在首页。';
        return await nav.maybePop() ? '已请求返回。' : '无法返回。';
      case PanelAction.home:
        // Respect PopScope and never discard an editor that vetoes back.
        for (var i = 0; i < 12 && mounted && route?.isCurrent != true; i++) {
          if (!await nav.maybePop()) break;
        }
        if (!mounted || route?.isCurrent != true) return '当前页面未关闭。';
        if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
          _scaffoldKey.currentState?.closeDrawer();
        }
        setState(() => _desktopSelectedThread = null);
        return '已返回首页。';
      case PanelAction.settings:
        nav.push(MaterialPageRoute(builder: (_) => SettingsScreen(client: widget.client)));
        return '已打开设置。';
      case PanelAction.connections:
        _openConnectionSheet();
        return '已打开连接管理。';
      case PanelAction.jarvis:
        _openJarvis();
        return '语音面板已打开。';
      case PanelAction.openThread:
        final thread = cmd.thread!;
        if (MediaQuery.sizeOf(context).width >= 860 && route?.isCurrent != true) {
          return '请先返回首页。';
        }
        _openThread(thread);
        return '已打开${thread.title}。';
      default:
        if (route?.isCurrent != true || drawer) return null;
    }
    switch (cmd.action) {
      case PanelAction.location:
        return '首页，当前列表有${_filteredThreads().length}个会话。';
      case PanelAction.drawer:
        _scaffoldKey.currentState?.openDrawer();
        return '已展开侧栏。';
      case PanelAction.group:
      case PanelAction.ungroup:
        final byProject = cmd.action == PanelAction.group;
        _selectDimension(byProject ? HomeDimension.project : HomeDimension.time);
        return byProject ? '已按项目分组。' : '已按时间分组。';
      case PanelAction.search:
      case PanelAction.clearFilters:
      case PanelAction.unread:
      case PanelAction.active:
        _searchFocus.unfocus();
        setState(() {
          _searchMode = cmd.action == PanelAction.search;
          _searchCtrl.text = _searchQuery = cmd.text;
          _onlyActive = cmd.action == PanelAction.active;
          _onlyUnread = cmd.action == PanelAction.unread;
          _onlyChatGpt = _onlyGemini = _showHidden = false;
          _selectedTag = _selectedProjectKey = null;
          _selectedHostIds.clear();
          _collapsedSections.clear();
        });
        _saveGroupView();
        return '首页已更新，显示${_filteredThreads().length}个会话。';
      default:
        return null;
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

  void _openBattlefield() {
    HapticFeedback.lightImpact();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => BattlefieldScreen(
          client: widget.client,
          favoriteKeys: _favThreadKeys,
          draftKeys: _draftThreadKeys,
          noteKeys: _noteThreadKeys,
        ),
      ),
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
      setState(() {
        _desktopSelectedThread = thread;
        _desktopSelectedAnchor = null;
      });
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

  void _openThreadAtAnchor(CodexThread thread, ThreadNote note) {
    HapticFeedback.selectionClick();
    widget.client.markThreadRead(thread);
    widget.client.recordProjectUsage(thread.hostId, thread.projectId);
    if (MediaQuery.of(context).size.width >= 860) {
      setState(() {
        _desktopSelectedThread = thread;
        _desktopSelectedAnchor = note;
      });
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          client: widget.client,
          thread: thread,
          initialAnchorId: note.sourceItemId,
          initialAnchorOrdinal: note.sourceOrdinal,
          initialAnchorExcerpt: note.sourceExcerpt,
        ),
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
    ).then((_) {
      if (mounted) _refreshDraftKeys();
    });
  }

  HostProjectRef? get _draftTarget {
    final refs = widget.client.allHostProjects;
    return refs.where((r) =>
        r.hostId == _newThreadHostId &&
        r.project.path == _newThreadProjectPath).firstOrNull ?? refs.firstOrNull;
  }

  void _openDraftChat({String? initialAction}) {
    final target = _draftTarget;
    if (target == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('请先等待主机连接完成', style: TextStyle(color: Colors.white)),
          backgroundColor: Color(0xFF27272E),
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
    setState(() {
      _loadingChatGpt = true;
      _cloudChatGptError = null;
    });
    final merged = <Map<String, dynamic>>[];
    final seen = <String>{};
    Object? lastError;
    int succeeded = 0;
    for (final h in widget.client.hostList.where((h) => h.online)) {
      try {
        final list = await widget.client
            .listChatGptConversations(h.id, force: force);
        succeeded++;
        for (final item in list) {
          final id = item['id']?.toString() ?? '';
          if (id.isEmpty || !seen.add(id)) continue;
          merged.add({...item, 'hostId': h.id});
        }
      } catch (e) {
        lastError = e;
      }
    }
    merged.sort((a, b) =>
        ((b['updatedAt'] as num?) ?? 0).compareTo((a['updatedAt'] as num?) ?? 0));
    if (mounted) {
      setState(() {
        _cloudChatGptList = merged;
        _loadingChatGpt = false;
        _cloudChatGptError = (succeeded == 0 && lastError != null)
            ? lastError.toString().replaceFirst('Exception: ', '')
            : null;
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

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF121215),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => _CloudChatGptReaderSheet(
        client: widget.client,
        hostId: hostId,
        convId: convId,
        title: title,
        onLaunchUrl: _launchExternal,
      ),
    );
  }

  List<CodexThread> _filteredThreads({
    List<CodexThread>? source,
    ActiveThreadRuns? activeRuns,
  }) {
    final c = widget.client;
    final all = source ?? c.allThreads;
    final active = _onlyActive
        ? activeRuns ?? ActiveThreadRuns(all, isHostAvailable: (hostId) =>
            c.transportForHost(hostId) != ActiveTransport.disconnected)
        : null;
    var list = all.where((t) {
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
      if (active != null && !active.isRunning(t)) return false;
      if (_onlyChatGpt &&
          !t.cwd.toLowerCase().contains('chatgpt-chats')) {
        return false;
      }
      if (_onlyGemini &&
          !t.cwd.toLowerCase().contains('gemini-chats')) {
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
        final client = widget.client;
        final all = client.allThreads;
        final activeRuns = ActiveThreadRuns(all, isHostAvailable: (hostId) =>
            client.transportForHost(hostId) != ActiveTransport.disconnected);
        final threads = _filteredThreads(source: all, activeRuns: activeRuns);
        final grouped = !_onlyChatGpt && !_onlyGemini;
        final horizontal = _horizontalGroups ?? true;
        final activeAiPath = (_dimension == HomeDimension.ai && horizontal)
            ? _aiDrillPath
            : const <String>[];
        var sections = grouped
            ? buildHomeThreadSections(
                threads,
                dimension: _dimension,
                client: widget.client,
                now: DateTime.now(),
                shortcut: horizontal ? HomeGroupShortcut.overview : HomeGroupShortcut.pinned,
                activeRuns: activeRuns,
                aiPath: activeAiPath,
                favoriteKeys: _favThreadKeys,
                draftKeys: _draftThreadKeys,
                noteKeys: _noteThreadKeys,
              )
            : const <HomeThreadSection>[];
        // If a drilled AI folder has no matching threads, fall back to root.
        if (activeAiPath.isNotEmpty && sections.isEmpty) {
          sections = buildHomeThreadSections(
            threads,
            dimension: _dimension,
            client: widget.client,
            now: DateTime.now(),
            shortcut: HomeGroupShortcut.overview,
            activeRuns: activeRuns,
            favoriteKeys: _favThreadKeys,
            draftKeys: _draftThreadKeys,
            noteKeys: _noteThreadKeys,
          );
        }
        final selected = sections
                .where((section) => section.key == _selectedGroups[_dimension])
                .firstOrNull ??
            sections.firstOrNull;
        final visibleRunning = all.where((thread) =>
            activeRuns.isRunning(thread) &&
            !client.getThreadMeta(thread.hostId, thread.id).hidden).toList()
          ..sort(compareHomeThreadRecency);
        final activeThreads = activeRuns.representatives(visibleRunning);

        final isDesktop = MediaQuery.of(context).size.width >= 860;
        final leftPane = Stack(
          children: [
            Column(
              children: [
                _buildHeader(),
                _buildFilterPills(activeThreads.length),
                if (_availableUpdate != null && !_updateBannerDismissed)
                  _buildUpdateAvailableBanner(_availableUpdate!),
                if (activeThreads.isNotEmpty && !_onlyActive && !_searchMode)
                  _buildLiveActiveBanner(activeThreads),
                if (_showHidden) _buildHiddenBanner(),
                if (grouped) ...[
                  _buildDimensionBar(sections),
                  if (horizontal && selected != null)
                    _buildGroupTabs(sections, selected),
                ],
                Expanded(
                  child: RefreshIndicator(
                    color: const Color(0xFFA5B4FC),
                    backgroundColor: const Color(0xFF1C1C1E),
                    onRefresh: () => _onlyChatGpt
                        ? _loadCloudChatGpt(force: true)
                        : widget.client.reconnectNow(),
                    child: _buildThreadList(
                      horizontal && selected != null ? [selected] : sections,
                      threads: threads,
                      activeRuns: activeRuns,
                      horizontal: horizontal,
                      bottomPadding: isDesktop ? 16 : 98,
                    ),
                  ),
                ),
              ],
            ),
            if (!isDesktop)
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
                  backgroundColor: widget.client.einkMode
                      ? const Color(0xFF141416)
                      : const Color(0xE6222228),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: widget.client.einkMode
                        ? const BorderSide(color: Colors.white, width: 1.0)
                        : BorderSide.none,
                  ),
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
                                    '${_desktopSelectedThread!.hostId}::${_desktopSelectedThread!.id}::${_desktopSelectedAnchor?.id ?? ''}'),
                                client: widget.client,
                                thread: _desktopSelectedThread!,
                                embedded: true,
                                initialAnchorId: _desktopSelectedAnchor?.sourceItemId,
                                initialAnchorOrdinal: _desktopSelectedAnchor?.sourceOrdinal,
                                initialAnchorExcerpt: _desktopSelectedAnchor?.sourceExcerpt,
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

  Widget _buildUpdateAvailableBanner(UpdateReleaseInfo info) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: const Color(0xFF0F1F21),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: const Color(0xFF2DD4BF).withValues(alpha: 0.45),
            width: 0.8,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                color: Color(0xFF2DD4BF),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                '发现新版本 v${info.version}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Color(0xFFCCFBF1),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            GestureDetector(
              onTap: () => showUpdateDialog(context, info),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3.5),
                decoration: BoxDecoration(
                  color: const Color(0xFF2DD4BF),
                  borderRadius: BorderRadius.circular(99),
                ),
                child: const Text(
                  '更新',
                  style: TextStyle(
                    color: Color(0xFF0A1414),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 2),
            IconButton(
              tooltip: '忽略',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() => _updateBannerDismissed = true),
              icon: const Icon(Icons.close_rounded, size: 15, color: Color(0xFF9CA3AF)),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openRunningThreads(List<CodexThread> threads) async {
    if (threads.length == 1) {
      _openThread(threads.single);
      return;
    }
    final client = widget.client;
    final selected = await showModalBottomSheet<CodexThread>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SizedBox(
          height: math.min(460, MediaQuery.sizeOf(context).height * .6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('运行中的会话 · ${threads.length}',
                    style: Theme.of(context).textTheme.titleMedium),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: threads.length,
                  itemBuilder: (context, index) {
                    final thread = threads[index];
                    final title = client.getThreadMeta(thread.hostId, thread.id).alias ?? thread.title;
                    final project = client.findProjectForHost(thread.hostId, thread.projectId);
                    return ListTile(
                      key: ValueKey(('running-thread', thread.hostId, thread.id)),
                      title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        [client.hostShortLabel(thread.hostId), if (project != null) project.name].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.pop(context, thread),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted && selected != null) _openThread(selected);
  }

  Widget _buildLiveActiveBanner(List<CodexThread> activeThreads) {
    final first = activeThreads.first;
    final title = widget.client.getThreadMeta(first.hostId, first.id).alias ??
        first.title;
    final hostLabel = widget.client.hostShortLabel(first.hostId);
    final hostColor = widget.client.hostColor(first.hostId);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 2),
      child: GestureDetector(
        onTap: () => _openRunningThreads(activeThreads),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: const Color(0xFF13131A),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: const Color(0xFF312E81).withValues(alpha: 0.7),
                width: 0.8),
          ),
          child: Row(
            children: [
              _microHostBadge(
                activeThreads.length == 1 ? '运行中' : '运行中 ${activeThreads.length}',
                const Color(0xFFFBBF24),
              ),
              const SizedBox(width: 6),
              _microHostBadge(hostLabel, hostColor),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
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
                  size: 14, color: Color(0xFF818CF8)),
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
      child: SizedBox(
        height: 44,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: GestureDetector(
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
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                GestureDetector(
                  onTap: _openConnectionSheet,
                  behavior: HitTestBehavior.opaque,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        SizedBox(width: 4),
                        Text(
                          'VibeHub',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 18.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.3,
                            height: 1.05,
                          ),
                        ),
                        SizedBox(width: 2),
                        Icon(Icons.keyboard_arrow_down_rounded,
                            color: Color(0xFFA1A1AA), size: 17),
                      ],
                    ),
                  ),
                ),
                if (_appVersion.isNotEmpty) ...[
                  const SizedBox(height: 2.5),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () async {
                      if (_checkingUpdate) return;
                      HapticFeedback.selectionClick();
                      if (_availableUpdate != null) {
                        await showUpdateDialog(context, _availableUpdate!);
                        return;
                      }
                      setState(() => _checkingUpdate = true);
                      try {
                        final info = await AppUpdater.checkForUpdate(manual: true);
                        if (!mounted) return;
                        if (info != null) {
                          setState(() {
                            _availableUpdate = info;
                            _updateBannerDismissed = false;
                          });
                          await showUpdateDialog(context, info);
                        } else {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('当前已是最新版本', style: TextStyle(color: Colors.white)),
                              backgroundColor: Color(0xFF27272E),
                              duration: Duration(seconds: 2),
                            ),
                          );
                        }
                      } catch (e) {
                        if (!mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('检查更新失败：$e', style: const TextStyle(color: Color(0xFFFEE2E2))),
                            backgroundColor: const Color(0xFF3B1A1F),
                          ),
                        );
                      } finally {
                        if (mounted) setState(() => _checkingUpdate = false);
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_availableUpdate != null) ...[
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: const Color(0xFF2DD4BF),
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: const Color(0xFF2DD4BF).withValues(alpha: 0.75),
                                    blurRadius: 6,
                                    spreadRadius: 1,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            _checkingUpdate
                                ? '检查中…'
                                : (_availableUpdate != null
                                    ? '$_appVersion · 新版'
                                    : _appVersion),
                            style: TextStyle(
                              color: _availableUpdate != null
                                  ? const Color(0xFF5EEAD4)
                                  : const Color(0xFF8B8B94),
                              fontSize: 10.5,
                              fontWeight: _availableUpdate != null
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              letterSpacing: 0.35,
                              height: 1.0,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: '像素战场 · 全局',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                    visualDensity: VisualDensity.compact,
                    onPressed: _openBattlefield,
                    icon: const Icon(Icons.fort_rounded,
                        color: Color(0xFFF6C94E), size: 22),
                  ),
                  IconButton(
                    tooltip: 'Jarvis',
                    onPressed: _openJarvis,
                    icon: const Icon(Icons.graphic_eq_rounded,
                        color: Color(0xFF65DCBA)),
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
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterPills(int activeCount) {
    final c = widget.client;
    final hosts = c.hostList;
    final unreadCount = c.allThreads
        .where((t) =>
            !t.isArchived &&
            c.isThreadUnread(t) &&
            (_showHidden || !c.getThreadMeta(t.hostId, t.id).hidden))
        .length;
    final userTags = c.allUserTags.toList()..sort();

    final isAllSelected = _selectedHostIds.isEmpty &&
        _selectedProjectKey == null &&
        _selectedTag == null &&
        !_onlyUnread &&
        !_onlyActive &&
        !_onlyChatGpt &&
        !_onlyGemini &&
        !_showHidden;

    HostProjectRef? activeProjRef;
    if (_selectedProjectKey != null) {
      activeProjRef = c.allHostProjects
          .where((r) => r.key == _selectedProjectKey)
          .firstOrNull;
    }

    return SizedBox(
      height: _compactStripHeight,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        children: [
          _pill(
            selected: isAllSelected,
            onTap: () => setState(() {
              _selectedHostIds.clear();
              _selectedProjectKey = null;
              _selectedTag = null;
              _onlyUnread = false;
              _onlyActive = false;
              _onlyChatGpt = false;
              _onlyGemini = false;
              _showHidden = false;
            }),
            child: const Text('全部'),
          ),
          const SizedBox(width: 4),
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
            const SizedBox(width: 4),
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
              padding: const EdgeInsets.only(right: 4),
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
                      _microHostBadge(hShort, hColor, fontSize: 10.5),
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
                  const SizedBox(width: 4),
                  Text('未读 $unreadCount'),
                ],
              ),
            ),
            const SizedBox(width: 4),
          ],
          _pill(
            selected: _onlyActive,
            onTap: () => setState(() => _onlyActive = !_onlyActive),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (activeCount > 0)
                  _microHostBadge('进行中 $activeCount', const Color(0xFFFBBF24), fontSize: 10)
                else
                  const Text('进行中'),
              ],
            ),
          ),
          const SizedBox(width: 4),
          _pill(
            selected: _onlyChatGpt,
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() {
                _onlyChatGpt = !_onlyChatGpt;
                if (_onlyChatGpt) _onlyGemini = false;
              });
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
          const SizedBox(width: 4),
          _pill(
            selected: _onlyGemini,
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() {
                _onlyGemini = !_onlyGemini;
                if (_onlyGemini) _onlyChatGpt = false;
              });
            },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.auto_awesome_rounded,
                  size: 13.5,
                  color: _onlyGemini
                      ? const Color(0xFF818CF8)
                      : const Color(0xFFA1A1AA),
                ),
                const SizedBox(width: 5),
                const Text('Gemini'),
              ],
            ),
          ),
          const SizedBox(width: 4),
          ...userTags.map((tag) {
            final sel = _selectedTag == tag;
            final icon = reviewTagIcon(tag);
            final accent = icon != null
                ? reviewTagColor(tag)
                : const Color(0xFFA5B4FC);
            return Padding(
              padding: const EdgeInsets.only(left: 4),
              child: _pill(
                selected: sel,
                accentColor: accent,
                onTap: () =>
                    setState(() => _selectedTag = sel ? null : tag),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[
                      Icon(icon, size: 12, color: accent),
                      const SizedBox(width: 3),
                    ],
                    Text(formatTagLabel(tag)),
                  ],
                ),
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
    double minWidth = 40,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
      horizontal: 6,
      vertical: 2,
    ),
    required VoidCallback onTap,
    required Widget child,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: _pillSurface(
          selected: selected,
          accentColor: accentColor,
          minWidth: minWidth,
          padding: padding,
          child: child,
        ),
      ),
    );
  }

  double get _compactStripHeight =>
      math.max(29, MediaQuery.textScalerOf(context).scale(13) * 1.2 + 10);

  Widget _pillSurface({
    required bool selected,
    Color? accentColor,
    double minWidth = 40,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
      horizontal: 6,
      vertical: 2,
    ),
    required Widget child,
  }) {
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth),
      child: Center(child: AnimatedContainer(
        duration: EinkTheme.animDurationFor(
          context,
          const Duration(milliseconds: 140),
        ),
        padding: padding,
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF28282D) : const Color(0xFF141417),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? (accentColor ?? const Color(0xFF52525B)).withValues(alpha: 0.7)
                : const Color(0xFF222227),
            width: 0.9,
          ),
        ),
        child: DefaultTextStyle(
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: selected ? Colors.white : const Color(0xFFD4D4D8),
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
          child: child,
        ),
      )),
    );
  }

  void _showClassificationDetails(AiClassificationRun run) {
    unawaited(showDialog<void>(
      context: context,
      builder: (_) => AiClassificationDialog(
        run: run,
        restart: _startClassification,
        openSettings: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => SettingsScreen(client: widget.client, openAi: true),
        )),
      ),
    ));
  }

  Future<void> _startClassification() async {
    if (_classification?.busy == true) return;
    final client = widget.client;
    final threads = client.allThreads..sort(compareHomeThreadRecency);
    final pending = threads.where((thread) {
      final meta = client.getThreadMeta(thread.hostId, thread.id);
      return meta.aiCategory == null && !meta.aiCategoryManual;
    }).toList();
    final autoCount = threads.where((thread) {
      final meta = client.getThreadMeta(thread.hostId, thread.id);
      return !meta.aiCategoryManual;
    }).length;
    if (pending.isEmpty && autoCount == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('全部已同步会话均为手动分类')),
      );
      return;
    }
    final alreadyClassified = threads.length - pending.length;
    final mode = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('智能分类'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('全部 ${threads.length} 个会话 · 待分类 ${pending.length} 个'),
            const SizedBox(height: 8),
            const Text(
              '采用树形结构（项目/子项目/细分类），超大节点自动递归拆分。'
              '「重分自动类目」会重新拆分旧的粗分类，同时保留全部手动分类。',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          if (autoCount > 0 && pending.length < autoCount)
            TextButton(
              onPressed: () => Navigator.pop(context, 'reclassify'),
              child: const Text('重分自动类目'),
            ),
          if (pending.isNotEmpty)
            FilledButton(
              onPressed: () => Navigator.pop(context, 'pending'),
              child: const Text('开始分类'),
            ),
        ],
      ),
    );
    if (!mounted || mode == null || _classification?.busy == true) return;
    final reclassifyAuto = mode == 'reclassify';
    final targets = reclassifyAuto
        ? threads
            .where((t) => !client.getThreadMeta(t.hostId, t.id).aiCategoryManual)
            .toList()
        : pending;
    final run = AiClassificationRun(
      total: threads.length,
      alreadyClassified: reclassifyAuto
          ? threads.length - targets.length
          : alreadyClassified,
    );
    final previous = _classification;
    setState(() {
      _classification = run;
      if (reclassifyAuto) _aiDrillPath = const [];
    });
    previous?.dispose();
    run.addListener(() {
      if (mounted) setState(() {});
    });
    _showClassificationDetails(run);
    await run.start(
      client: client,
      threads: targets,
      reclassifyAuto: reclassifyAuto,
      openGateway: () async {
        final session = JarvisSession.of(client);
        await session.loadGatewaySettings();
        await session.configureGateway();
        return session.d.ai.copy();
      },
    );
  }

  static final _tabScrollBehavior = const MaterialScrollBehavior().copyWith(
    dragDevices: const {
      PointerDeviceKind.touch,
      PointerDeviceKind.mouse,
      PointerDeviceKind.trackpad,
      PointerDeviceKind.stylus,
    },
  );

  Widget _buildDimensionBar(List<HomeThreadSection> sections) {
    final horizontal = _horizontalGroups ?? true;
    final showAiAction =
        _dimension == HomeDimension.ai || _classification?.busy == true;
    final showFoldAll = !horizontal && sections.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: SizedBox(
        height: _compactStripHeight,
        child: Row(
          children: [
            Expanded(
              child: ClipRect(
                child: ScrollConfiguration(
                  behavior: _tabScrollBehavior,
                  child: SingleChildScrollView(
                    key: const ValueKey('dimension-tabs-scroll'),
                    scrollDirection: Axis.horizontal,
                    physics: EinkTheme.scrollPhysicsFor(
                      context,
                      alwaysScrollable: true,
                    ),
                    child: Row(
                      children: [
                        for (final dimension in HomeDimension.values)
                          Padding(
                            key: _dimensionTabKeys[dimension],
                            padding: const EdgeInsets.only(right: 4),
                            child: _pill(
                              selected: dimension == _dimension,
                              accentColor: const Color(0xFF818CF8),
                              minWidth: 0,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              onTap: () => _selectDimension(dimension),
                              child: Text(dimension.label),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            PopupMenuButton<HomeDimension>(
              tooltip: '更多分类维度',
              onSelected: _selectDimension,
              initialValue: _dimension,
              itemBuilder: (_) => [
                for (final dimension in HomeDimension.values)
                  PopupMenuItem(
                    value: dimension,
                    child: Row(
                      children: [
                        Expanded(child: Text(dimension.label)),
                        if (dimension == _dimension)
                          const Icon(
                            Icons.check_rounded,
                            size: 16,
                            color: Color(0xFF818CF8),
                          ),
                      ],
                    ),
                  ),
              ],
              child: _pillSurface(
                selected: false,
                accentColor: const Color(0xFF818CF8),
                minWidth: 0,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('更多'),
                    Icon(Icons.expand_more_rounded,
                        size: 13, color: Color(0xFFA1A1AA)),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 3),
            if (showAiAction) ...[
              _groupIconButton(
                _classification == null ? '智能分类' : 'AI 分类详情',
                _classification?.busy == true
                    ? Icons.timelapse_rounded
                    : Icons.auto_awesome_outlined,
                () {
                  final run = _classification;
                  if (run == null) {
                    _startClassification();
                  } else {
                    _showClassificationDetails(run);
                  }
                },
              ),
              const SizedBox(width: 2),
            ],
            if (showFoldAll) ...[
              _groupIconButton(
                sections.every(_isSectionCollapsed)
                    ? '全部展开' : '全部折叠',
                sections.every(_isSectionCollapsed)
                    ? Icons.unfold_more_rounded : Icons.unfold_less_rounded,
                () => _toggleAllGroups(
                  sections,
                  sections.every(_isSectionCollapsed),
                ),
              ),
              const SizedBox(width: 2),
            ],
            _groupIconButton(
              horizontal ? '切换为竖排分组' : '切换为横排分组',
              horizontal ? Icons.view_agenda_outlined : Icons.view_week_outlined,
              _toggleGroupLayout,
            ),
          ],
        ),
      ),
    );
  }

  Widget _groupIconButton(String label, IconData icon, VoidCallback onTap) {
    return Tooltip(
      message: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          onTap: onTap,
          child: SizedBox(
            width: 26,
            height: _compactStripHeight,
            child: Center(
              child: Icon(icon, size: 16, color: const Color(0xFFA5B4FC)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGroupTabs(
    List<HomeThreadSection> sections,
    HomeThreadSection selected,
  ) {
    final project = selected.projectRef;
    final showAiBack = _dimension == HomeDimension.ai && _aiDrillPath.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: SizedBox(
        height: _compactStripHeight,
        child: Row(
          children: [
            if (showAiBack) ...[
              _pill(
                selected: false,
                accentColor: const Color(0xFF818CF8),
                minWidth: 0,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() {
                    _aiDrillPath = _aiDrillPath.sublist(0, _aiDrillPath.length - 1);
                    _selectedGroups.remove(HomeDimension.ai);
                  });
                  _saveGroupView();
                  _resetThreadScroll();
                },
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.chevron_left_rounded,
                      size: 14,
                      color: Color(0xFFA5B4FC),
                    ),
                    Text(_aiDrillPath.length > 1
                        ? _aiDrillPath[_aiDrillPath.length - 2]
                        : '上级'),
                  ],
                ),
              ),
              const SizedBox(width: 4),
            ],
            KeyedSubtree(
              key: const ValueKey('all-subgroup-tab'),
              child: _buildGroupTab(sections.first, selected),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: ScrollConfiguration(
                behavior: _tabScrollBehavior,
                child: ListView.separated(
                  key: PageStorageKey(
                    'home-group-tabs-${_dimension.name}-${_aiDrillPath.join('/')}',
                  ),
                  scrollDirection: Axis.horizontal,
                  physics: EinkTheme.scrollPhysicsFor(
                    context,
                    alwaysScrollable: true,
                  ),
                  itemCount: sections.length - 1,
                  separatorBuilder: (_, __) => const SizedBox(width: 4),
                  itemBuilder: (_, index) =>
                      _buildGroupTab(sections[index + 1], selected),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Tooltip(
              message: '更多分组',
              child: KeyedSubtree(
                key: const ValueKey('group-tabs-more-button'),
                child: _pill(
                  selected: false,
                  accentColor: const Color(0xFF818CF8),
                  minWidth: 0,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  onTap: () => _showMoreGroupsSheet(sections, selected),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('更多'),
                      Icon(
                        Icons.expand_more_rounded,
                        size: 13,
                        color: Color(0xFFA1A1AA),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (project != null) ...[
              const SizedBox(width: 2),
              _groupIconButton('在此项目新建对话', Icons.add_rounded,
                  () => _openNewThreadForProject(project)),
            ],
          ],
        ),
      ),
    );
  }

  void _selectGroupSection(
    HomeThreadSection section,
    HomeThreadSection selected,
  ) {
    final canDrillAi =
        _dimension == HomeDimension.ai &&
        section.hasAiChildren &&
        section.aiPath.length > _aiDrillPath.length;
    if (canDrillAi) {
      HapticFeedback.selectionClick();
      setState(() {
        _aiDrillPath = section.aiPath;
        _selectedGroups.remove(HomeDimension.ai);
      });
      _saveGroupView();
      _resetThreadScroll();
      return;
    }
    if (section.key == selected.key) return;
    setState(() => _selectedGroups[_dimension] = section.key);
    _saveGroupView();
    _resetThreadScroll();
  }

  void _showMoreGroupsSheet(
    List<HomeThreadSection> sections,
    HomeThreadSection selected,
  ) {
    final searchCtrl = TextEditingController();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141417),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final q = searchCtrl.text.trim().toLowerCase();
          final filtered = q.isEmpty
              ? sections
              : sections
                  .where((s) => s.title.toLowerCase().contains(q))
                  .toList();
          return DraggableScrollableSheet(
            initialChildSize: sections.length > 10 ? 0.68 : 0.48,
            minChildSize: 0.35,
            maxChildSize: 0.9,
            expand: false,
            builder: (ctx, scrollCtrl) => SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF3F3F46),
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                    ),
                    Text(
                      '全部分组 (${sections.length})',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (sections.length > 8) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 36,
                        child: TextField(
                          controller: searchCtrl,
                          onChanged: (_) => setSheetState(() {}),
                          style: const TextStyle(
                              color: Colors.white, fontSize: 12.5),
                          decoration: InputDecoration(
                            hintText: '搜索分组名称…',
                            hintStyle: const TextStyle(
                                color: Color(0xFF71717A), fontSize: 12),
                            prefixIcon: const Icon(Icons.search_rounded,
                                size: 16, color: Color(0xFF71717A)),
                            filled: true,
                            fillColor: const Color(0xFF1F1F23),
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 10),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide:
                                  const BorderSide(color: Color(0xFF2E2E33)),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide:
                                  const BorderSide(color: Color(0xFF2E2E33)),
                            ),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Expanded(
                      child: ListView.separated(
                        controller: scrollCtrl,
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) =>
                            const Divider(height: 1, color: Color(0xFF242429)),
                        itemBuilder: (_, index) {
                          final section = filtered[index];
                          final isSelected = section.key == selected.key;
                          final hostId = section.hostId;
                          final canDrillAi =
                              _dimension == HomeDimension.ai &&
                              section.hasAiChildren &&
                              section.aiPath.length > _aiDrillPath.length;
                          return ListTile(
                            dense: true,
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 6),
                            title: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    section.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: isSelected
                                          ? const Color(0xFFC7D2FE)
                                          : Colors.white,
                                      fontSize: 13.5,
                                      fontWeight: isSelected
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                                if (hostId != null) ...[
                                  const SizedBox(width: 6),
                                  _microHostBadge(
                                    widget.client.hostShortLabel(hostId),
                                    widget.client.hostColor(hostId),
                                    fontSize: 9,
                                  ),
                                ],
                              ],
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '${section.threads.length}',
                                  style: TextStyle(
                                    color: section.unreadCount > 0
                                        ? const Color(0xFFC7D2FE)
                                        : const Color(0xFFA1A1AA),
                                    fontSize: 12,
                                  ),
                                ),
                                if (isSelected) ...[
                                  const SizedBox(width: 6),
                                  const Icon(Icons.check_rounded,
                                      size: 16, color: Color(0xFF818CF8)),
                                ],
                                if (canDrillAi) ...[
                                  const SizedBox(width: 2),
                                  const Icon(Icons.chevron_right_rounded,
                                      size: 16, color: Color(0xFFA5B4FC)),
                                ],
                              ],
                            ),
                            onTap: () {
                              Navigator.of(ctx).pop();
                              _selectGroupSection(section, selected);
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
        },
      ),
    ).whenComplete(searchCtrl.dispose);
  }

  Widget _buildGroupTab(HomeThreadSection section, HomeThreadSection selected) {
    final hostId = section.hostId;
    final canDrillAi =
        _dimension == HomeDimension.ai &&
        section.hasAiChildren &&
        section.aiPath.length > _aiDrillPath.length;
    return GestureDetector(
      onLongPress: section.projectRef == null
          ? null
          : () => _openProjectActions(section.projectRef!),
      child: _pill(
        selected: section.key == selected.key,
        accentColor: const Color(0xFF818CF8),
        onTap: () => _selectGroupSection(section, selected),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text(section.title),
            ),
            if (hostId != null) ...[
              const SizedBox(width: 4),
              _microHostBadge(
                widget.client.hostShortLabel(hostId),
                widget.client.hostColor(hostId),
                fontSize: 9,
              ),
            ],
            const SizedBox(width: 5),
            Text(
              '${section.threads.length}',
              style: TextStyle(
                color: section.unreadCount > 0
                    ? const Color(0xFFC7D2FE)
                    : const Color(0xFFA1A1AA),
                fontSize: 10,
              ),
            ),
            if (canDrillAi) ...[
              const SizedBox(width: 1),
              const Icon(
                Icons.chevron_right_rounded,
                size: 13,
                color: Color(0xFFA5B4FC),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildThreadList(
    List<HomeThreadSection> sections, {
    required List<CodexThread> threads,
    required ActiveThreadRuns activeRuns,
    required bool horizontal,
    required double bottomPadding,
  }) {
    if (!widget.client.initialized) {
      return const Center(child: CodexArcSpinner(size: 26, strokeWidth: 2.4));
    }

    if (_onlyGemini) {
      final onlineHost =
          widget.client.hostList.where((h) => h.online).firstOrNull;
      final items = threads;
      final isDesktop = MediaQuery.of(context).size.width >= 860;
      return ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        physics: EinkTheme.scrollPhysicsFor(context, alwaysScrollable: true),
        padding: EdgeInsets.fromLTRB(16, 10, 16, bottomPadding),
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              const Text(
                'Gemini 对话',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Wrap(
                spacing: 2,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton.icon(
                    onPressed: () => _launchExternal('https://gemini.google.com'),
                    icon: const Icon(Icons.open_in_browser_rounded,
                        size: 15, color: Color(0xFF60A5FA)),
                    label: const Text(
                      'Gemini 网页',
                      style: TextStyle(color: Color(0xFF60A5FA), fontSize: 12.5),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: onlineHost == null
                        ? null
                        : () {
                            final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
                            final draft = CodexThread(
                              id: '',
                              hostId: onlineHost.id,
                              title: '新 Gemini 对话',
                              preview: '',
                              cwd: '',
                              projectId: null,
                              pinned: false,
                              status: 'idle',
                              updatedAt: now,
                              createdAt: now,
                              provider: 'gemini',
                            );
                            if (isDesktop) {
                              setState(() => _desktopSelectedThread = draft);
                              return;
                            }
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => ChatScreen(
                                  client: widget.client,
                                  thread: draft,
                                  initialAction: 'focus',
                                  initialGeminiMode: true,
                                ),
                              ),
                            ).then((_) {
                              if (mounted) _refreshDraftKeys();
                            });
                          },
                    icon: Icon(
                      Icons.add_rounded,
                      size: 16,
                      color: onlineHost == null
                          ? const Color(0xFF52525B)
                          : const Color(0xFF818CF8),
                    ),
                    label: Text(
                      onlineHost == null ? '离线' : '新建 Gemini',
                      style: TextStyle(
                        color: onlineHost == null
                            ? const Color(0xFF52525B)
                            : const Color(0xFF818CF8),
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(
                child: Text(
                  '还没有 Gemini 对话，点右上角「新建 Gemini」开始纯聊天',
                  style: TextStyle(color: Color(0xFF71717A), fontSize: 13),
                ),
              ),
            )
          else
            ...items.map(
              (thread) =>
                  _buildThreadRow(thread, running: activeRuns.isRunning(thread)),
            ),
        ],
      );
    }

    if (_onlyChatGpt) {
      final isDesktop = MediaQuery.of(context).size.width >= 860;
      final q = _searchQuery.toLowerCase();
      final filteredCloud = _cloudChatGptList.where((c) {
        if (_selectedHostIds.isNotEmpty) {
          final hid = c['hostId']?.toString() ?? '';
          if (!_selectedHostIds.contains(hid)) return false;
        }
        if (q.isEmpty) return true;
        return (c['title']?.toString() ?? '').toLowerCase().contains(q);
      }).toList();
      final onlineHost =
          widget.client.hostList.where((h) => h.online).firstOrNull;
      return ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        physics: EinkTheme.scrollPhysicsFor(context, alwaysScrollable: true),
        padding: EdgeInsets.fromLTRB(16, 10, 16, bottomPadding),
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              const Text(
                'ChatGPT 对话',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Wrap(
                spacing: 2,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton.icon(
                    onPressed: () => _launchExternal('https://chatgpt.com'),
                    icon: const Icon(Icons.open_in_browser_rounded,
                        size: 15, color: Color(0xFF60A5FA)),
                    label: const Text(
                      '网页版',
                      style: TextStyle(color: Color(0xFF60A5FA), fontSize: 12.5),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: onlineHost == null
                        ? null
                        : () {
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
                            if (isDesktop) {
                              setState(() => _desktopSelectedThread = draft);
                              return;
                            }
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => ChatScreen(
                                  client: widget.client,
                                  thread: draft,
                                  initialAction: 'focus',
                                  initialChatGptMode: true,
                                ),
                              ),
                            ).then((_) {
                              if (mounted) _refreshDraftKeys();
                            });
                          },
                    icon: Icon(
                      Icons.add_rounded,
                      size: 16,
                      color: onlineHost == null
                          ? const Color(0xFF52525B)
                          : const Color(0xFF34D399),
                    ),
                    label: Text(
                      onlineHost == null ? '离线' : '新建 ChatGPT',
                      style: TextStyle(
                        color: onlineHost == null
                            ? const Color(0xFF52525B)
                            : const Color(0xFF34D399),
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          ...threads.map(
            (thread) =>
                _buildThreadRow(thread, running: activeRuns.isRunning(thread)),
          ),
          if (_cloudChatGptError != null)
            Container(
              margin: const EdgeInsets.only(top: 10),
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              decoration: BoxDecoration(
                color: const Color(0xFF3B1A1F),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '拉取 ChatGPT 云端历史失败：$_cloudChatGptError',
                      style: const TextStyle(color: Color(0xFFFEE2E2), fontSize: 12),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _loadCloudChatGpt(force: true),
                    child: const Text('重试', style: TextStyle(color: Color(0xFFFCA5A5), fontSize: 12)),
                  ),
                ],
              ),
            ),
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
                                          color: Color(0xFF8E8E93),
                                          fontSize: 11.5)),
                                  Text(
                                    widget.client.hostShortLabel(hid),
                                    style: const TextStyle(
                                      color: Color(0xFF9CA3AF),
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ],
                                if (timeStr.isNotEmpty) ...[
                                  const SizedBox(width: 8),
                                  Text(
                                    timeStr,
                                    style: const TextStyle(
                                      color: Color(0xFF9CA3AF),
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
          ] else if (threads.isEmpty)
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

    // The same lazy list renders both layouts without eagerly building every conversation.
    final rows = <(HomeThreadSection, HomeThreadBucket?, CodexThread?)>[
      for (final section in sections) ...[
        if (!horizontal || (section.subtitle?.isNotEmpty ?? false))
          (section, null, null),
        if (horizontal)
          for (final bucket in HomeThreadBucket.values)
            if (section.buckets[bucket] case final threads?) ...[
              (section, bucket, null),
              if (_isBucketVisible(section, bucket))
                for (final thread in threads) (section, bucket, thread),
            ],
        if (!horizontal && !_isSectionCollapsed(section))
          for (final thread in section.threads) (section, null, thread),
      ],
    ];
    final listScale = widget.client.listScale.clamp(0.5, 1.5);
    final sysScale = MediaQuery.textScalerOf(context).scale(1);
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(sysScale * listScale),
      ),
      child: Stack(
        children: [
          EinkPageHost(
            controller: _homeScrollCtrl,
            child: ListView.builder(
              controller: _homeScrollCtrl,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              physics: widget.client.einkMode
                  ? const ClampingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics())
                  : const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics()),
              padding: EdgeInsets.fromLTRB(16, (horizontal ? 4 : 8) * listScale, 16, bottomPadding),
              itemCount: rows.length,
              itemBuilder: (context, index) {
                final (section, bucket, thread) = rows[index];
                if (thread != null) {
                  return KeyedSubtree(
                    key: ValueKey((section.key, bucket?.name ?? '', thread.hostId, thread.id)),
                    child: _buildThreadRow(thread, running: activeRuns.isRunning(thread)),
                  );
                }
                if (bucket != null) return _buildBucketHeader(section, bucket);
                if (horizontal) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      section.subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 11.5),
                    ),
                  );
                }
                return _buildVerticalGroupHeader(section, listScale);
              },
            ),
          ),
          if (widget.client.einkMode)
            Positioned(
              right: 14,
              bottom: bottomPadding + 6,
              child: EinkPageButtons(
                controller: _homeScrollCtrl,
                onClearGhosting: () => EinkFlashOverlay.flash(context),
                onOpenDashboard: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => EinkDeskDashboardScreen(
                        client: widget.client,
                        onSelectHost: (hostId) {
                          setState(() {
                            _selectedHostIds
                              ..clear()
                              ..add(hostId);
                            _selectedProjectKey = null;
                            _selectedTag = null;
                            _onlyUnread = false;
                            _onlyActive = false;
                            _onlyChatGpt = false;
                            _onlyGemini = false;
                            _showHidden = false;
                          });
                          Navigator.of(context).pop();
                        },
                        onShowAllThreads: () {
                          setState(() {
                            _selectedHostIds.clear();
                            _selectedProjectKey = null;
                            _selectedTag = null;
                            _onlyUnread = false;
                            _onlyActive = false;
                            _onlyChatGpt = false;
                            _onlyGemini = false;
                            _showHidden = false;
                          });
                          Navigator.of(context).pop();
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBucketHeader(HomeThreadSection section, HomeThreadBucket bucket) {
    final expanded = _isBucketVisible(section, bucket);
    final key = _bucketKey(section, bucket);
    final count = bucket == HomeThreadBucket.running
        ? section.activeCount
        : section.buckets[bucket]!.length;
    final color = bucket == HomeThreadBucket.running
        ? const Color(0xFFFBBF24)
        : const Color(0xFFA1A1AA);
    return Semantics(
      expanded: expanded,
      child: InkWell(
        key: ValueKey(key),
        borderRadius: BorderRadius.circular(8),
        onTap: () {
          HapticFeedback.selectionClick();
          setState(() => _bucketVisibility[key] = !expanded);
          _saveGroupView();
        },
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 24),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Row(
              children: [
                Icon(
                  expanded ? Icons.expand_more_rounded : Icons.chevron_right_rounded,
                  size: 13,
                  color: color,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    '${bucket.label} · $count',
                    style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVerticalGroupHeader(HomeThreadSection section, double listScale) {
    final collapsed = _isSectionCollapsed(section);
    final totalInSection = section.threads.length;
    final unreadInSection = section.unreadCount;
    final activeInSection = section.activeCount;
    return Column(
      key: ValueKey(section.key),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() {
              _selectedGroups[_dimension] = section.key;
              if (collapsed) {
                _collapsedSections.remove(section.key);
              } else {
                _collapsedSections.add(section.key);
              }
            });
            _saveGroupView();
          },
          onLongPress: section.projectRef != null
              ? () => _openProjectActions(section.projectRef!)
              : null,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              6 + (section.depth * 10.0).clamp(0.0, 30.0),
              10 * listScale,
              6,
              9 * listScale,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        section.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (section.hostId != null)
                        _microHostBadge(
                          widget.client.hostShortLabel(section.hostId!),
                          widget.client.hostColor(section.hostId!),
                        ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFF232329),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          '$totalInSection',
                          style: const TextStyle(
                            color: Color(0xFFA1A1AA),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (unreadInSection > 0)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFF312E81),
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(
                            '未读 $unreadInSection',
                            style: const TextStyle(
                              color: Color(0xFFC7D2FE),
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      if (activeInSection > 0)
                        _microHostBadge('运行中 $activeInSection', const Color(0xFFFBBF24)),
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
      ],
    );
  }

  Widget _buildThreadRow(CodexThread thread, {required bool running}) {
    final c = widget.client;
    final listScale = c.listScale.clamp(0.5, 1.5);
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
    final owningT3 = c.findOwningT3Thread(thread.hostId, thread.id);
    final isShadowedNative = owningT3 != null;
    final isPaused = !isShadowedNative && thread.status == 'paused';
    final isStopped = !isShadowedNative && thread.status == 'stopped';

    return InkWell(
      borderRadius: BorderRadius.circular(14),
      splashColor: const Color(0x18FFFFFF),
      highlightColor: const Color(0x12FFFFFF),
      onTap: () => _openThread(thread),
      onLongPress: () => _openThreadActions(thread),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 2, vertical: 10 * listScale),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Unread dot slot
            Padding(
              padding: EdgeInsets.only(top: 8 * listScale, right: 8 * listScale),
              child: Container(
                width: 6.5 * listScale,
                height: 6.5 * listScale,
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
                        final prov = thread.provider.trim().toLowerCase();
                        final isT3 = thread.id.startsWith('t3:') || prov == 't3';
                        final cwdLower = thread.cwd.toLowerCase();
                        final isCg = !isT3 &&
                            (prov == 'chatgpt' || cwdLower.contains('chatgpt-chats'));
                        final isGem = !isT3 &&
                            !isCg &&
                            (prov == 'gemini' || cwdLower.contains('gemini-chats'));
                        final isAg = !isT3 && !isCg && !isGem && prov == 'antigravity';
                        final label = isT3
                            ? 'T3'
                            : (isCg
                                ? 'GPT'
                                : (isGem
                                    ? 'Gemini'
                                    : (isAg ? 'AG' : 'Codex')));
                        final bg = isT3
                            ? const Color(0xFF1E293B)
                            : isCg
                                ? const Color(0xFF064E3B)
                                : isGem
                                    ? const Color(0xFF1E1B4B)
                                    : isAg
                                        ? const Color(0xFF082F49)
                                        : const Color(0xFF1C1C21);
                        final border = isT3
                            ? const Color(0xFF38BDF8)
                            : isCg
                                ? const Color(0xFF34D399)
                                : isGem
                                    ? const Color(0xFF818CF8)
                                    : isAg
                                        ? const Color(0xFF0EA5E9)
                                        : const Color(0xFF3F3F46);
                        final fg = isT3
                            ? const Color(0xFF7DD3FC)
                            : isCg
                                ? const Color(0xFF6EE7B7)
                                : isGem
                                    ? const Color(0xFFA5B4FC)
                                    : isAg
                                        ? const Color(0xFF7DD3FC)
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
                      if (isShadowedNative) ...[
                        _microHostBadge('T3已接管·只读', const Color(0xFFF59E0B)),
                        const SizedBox(width: 5),
                      ],
                      if (thread.forkedFrom != null) ...[
                        _microHostBadge('分支', const Color(0xFF93C5FD)),
                        const SizedBox(width: 5),
                      ],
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
                            color: isShadowedNative
                                ? const Color(0xFF9CA3AF)
                                : (isUnread
                                    ? Colors.white
                                    : const Color(0xFFE4E4E7)),
                            fontSize: 16,
                            fontWeight: isUnread && !isShadowedNative
                                ? FontWeight.w600
                                : FontWeight.w400,
                            height: 1.3,
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: 4 * listScale),
                  Wrap(
                    spacing: 5,
                    runSpacing: 3,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (_draftThreadKeys.contains('${thread.hostId}_${thread.id}'))
                        _microHostBadge('草稿', const Color(0xFFF59E0B)),
                      if (_noteThreadKeys.contains('${thread.hostId}_${thread.id}'))
                        _microHostBadge('笔记', const Color(0xFF60A5FA)),
                      if (_favThreadKeys.contains('${thread.hostId}_${thread.id}'))
                        _microHostBadge('收藏', const Color(0xFFFBBF24)),
                      _microHostBadge(hostLabel, hostColor),
                      if (projName != null && projName.isNotEmpty)
                        Text(
                          projName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 11.5,
                          ),
                        ),
                      if (meta.tags.isNotEmpty)
                        ...meta.tags.take(3).map((tag) {
                          final icon = reviewTagIcon(tag);
                          final accent = icon != null
                              ? reviewTagColor(tag)
                              : const Color(0xFFA5B4FC);
                          return Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: icon != null
                                  ? accent.withValues(alpha: 0.14)
                                  : const Color(0xFF232234),
                              borderRadius: BorderRadius.circular(5),
                              border: icon != null
                                  ? Border.all(
                                      color: accent.withValues(alpha: 0.4),
                                      width: 0.6,
                                    )
                                  : null,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (icon != null) ...[
                                  Icon(icon, size: 10.5, color: accent),
                                  const SizedBox(width: 2.5),
                                ],
                                Text(
                                  formatTagLabel(tag),
                                  style: TextStyle(
                                    color: accent,
                                    fontSize: 10.5,
                                    fontWeight: icon != null
                                        ? FontWeight.w500
                                        : FontWeight.w400,
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                      if (c.exactTime && relTime.isNotEmpty)
                        Text(
                          relTime,
                          style: const TextStyle(
                            color: Color(0xFF9CA3AF),
                            fontSize: 10.5,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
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
            if (running || isPaused || isStopped || !c.exactTime) ...[
              const SizedBox(width: 10),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: running
                    ? _microHostBadge('运行中', const Color(0xFFFBBF24))
                    : isPaused
                    ? _microHostBadge('已暂停', const Color(0xFFFCD77A))
                    : isStopped
                    ? _microHostBadge('已终止', const Color(0xFFA1A1AA))
                    : Text(
                        relTime,
                        style: const TextStyle(
                          color: Color(0xFF9CA3AF),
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
        ? '在 ${selectedRef.project.name} 开始新对话'
        : '开始新对话';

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
                color: widget.client.einkMode
                    ? const Color(0xFF141416)
                    : const Color(0xEB222226),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: widget.client.einkMode
                      ? Colors.white
                      : const Color(0xFF3A3A40),
                  width: widget.client.einkMode ? 1.0 : 0.7,
                ),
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
            color: widget.client.einkMode
                ? const Color(0xFF141416)
                : const Color(0xEB1C1C1E),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: widget.client.einkMode
                  ? const Color(0xFF8E8E93)
                  : const Color(0xFF323236),
              width: widget.client.einkMode ? 1.0 : 0.9,
            ),
            boxShadow: widget.client.einkMode
                ? const []
                : const [
                    BoxShadow(
                      color: Color(0x99000000),
                      blurRadius: 20,
                      offset: Offset(0, 6),
                    ),
                  ],
          ),
          padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _openDraftChat(initialAction: 'focus'),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
                  child: Text(
                    hint,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFA1A1AA),
                      fontSize: 15,
                    ),
                  ),
                ),
              ),
              LayoutBuilder(
                builder: (context, constraints) {
                  // On narrow displays (e.g. 360dp / 720px phones where inner width
                  // is ~310dp), Material 3 IconButton defaults push the last icon
                  // past the border. Clamp button widths proportionally when tight.
                  final compact = constraints.maxWidth < 340;
                  final iconW = compact
                      ? (constraints.maxWidth / 9.4).clamp(28.0, 32.0)
                      : 36.0;
                  final leftW = compact ? iconW : 32.0;
                  final btnStyle = compact
                      ? IconButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: Size(iconW, 36),
                          maximumSize: Size(iconW, 36),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        )
                      : null;
                  final leftBtnStyle = compact
                      ? IconButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: Size(leftW, 36),
                          maximumSize: Size(leftW, 36),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        )
                      : null;
                  final iconBox = compact
                      ? BoxConstraints.tightFor(width: iconW, height: 36)
                      : const BoxConstraints(minWidth: 36, minHeight: 36);
                  final leftBox = compact
                      ? BoxConstraints.tightFor(width: leftW, height: 36)
                      : const BoxConstraints(minWidth: 32, minHeight: 36);

                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      IconButton(
                        tooltip: '添加附件',
                        style: leftBtnStyle,
                        padding: EdgeInsets.zero,
                        constraints: leftBox,
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _openDraftChat(initialAction: 'attach'),
                        icon: const Icon(Icons.add_rounded,
                            color: Colors.white, size: 20),
                      ),
                      IconButton(
                        tooltip: '引用 @',
                        style: leftBtnStyle,
                        padding: EdgeInsets.zero,
                        constraints: leftBox,
                        visualDensity: VisualDensity.compact,
                        onPressed: () =>
                            _openDraftChat(initialAction: 'mention'),
                        icon: const Icon(Icons.alternate_email_rounded,
                            color: Color(0xFFD4D4D8), size: 17),
                      ),
                      SizedBox(
                        width: leftW,
                        height: 36,
                        child: NotebookMenu(
                          client: widget.client,
                          scope: const NoteScope.global(),
                          readDraft: _notebookDraft,
                          onRestore: _restoreNotebookDraft,
                          onQuote: (text, thread) =>
                              _restoreNotebookQuote(text, thread, NoteKind.note),
                          onJump: _openThread,
                          onJumpToAnchor: _openThreadAtAnchor,
                          onChanged: _refreshDraftKeys,
                        ),
                      ),
                      SizedBox(
                        width: leftW,
                        height: 36,
                        child: NotebookMenu(
                          client: widget.client,
                          scope:
                              const NoteScope.global(kind: NoteKind.favorite),
                          readDraft: _notebookDraft,
                          onRestore: _restoreNotebookDraft,
                          onQuote: (text, thread) => _restoreNotebookQuote(
                            text,
                            thread,
                            NoteKind.favorite,
                          ),
                          onJump: _openThread,
                          onJumpToAnchor: _openThreadAtAnchor,
                          onChanged: _refreshDraftKeys,
                        ),
                      ),
                      IconButton(
                        tooltip: '定时任务',
                        style: btnStyle,
                        padding: EdgeInsets.zero,
                        constraints: iconBox,
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          final ref = _draftTarget;
                          final hostId =
                              ref?.hostId ?? widget.client.defaultHostId;
                          if (hostId == null) {
                            _openConnectionSheet();
                            return;
                          }
                          showAutomationRulesSheet(
                            context: context,
                            client: widget.client,
                            hostId: hostId,
                            scope: 'global',
                            cwd: ref?.project.path ?? '',
                            initialDraftText: '',
                          );
                        },
                        icon: const Icon(
                          Icons.schedule_send_rounded,
                          color: Color(0xFF65DCBA),
                          size: 16.5,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: '选择项目',
                        style: btnStyle,
                        padding: EdgeInsets.zero,
                        constraints: iconBox,
                        visualDensity: VisualDensity.compact,
                        onPressed: _pickProjectForNewThread,
                        icon: Icon(
                          Icons.folder_outlined,
                          color: selectedRef != null
                              ? const Color(0xFF60A5FA)
                              : const Color(0xFFA1A1AA),
                          size: 17,
                        ),
                      ),
                      IconButton(
                        tooltip: '模型与参数',
                        style: btnStyle,
                        padding: EdgeInsets.zero,
                        constraints: iconBox,
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _openDraftChat(initialAction: 'model'),
                        icon: const Icon(Icons.tune_rounded,
                            color: Color(0xFFA1A1AA), size: 17),
                      ),
                      IconButton(
                        tooltip: '语音输入',
                        style: btnStyle,
                        padding: EdgeInsets.zero,
                        constraints: iconBox,
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _openDraftChat(initialAction: 'voice'),
                        icon: const Icon(Icons.mic_none_rounded,
                            color: Color(0xFFA1A1AA), size: 18),
                      ),
                      IconButton(
                        tooltip: '连接状态',
                        style: btnStyle,
                        padding: EdgeInsets.zero,
                        constraints: iconBox,
                        visualDensity: VisualDensity.compact,
                        onPressed: _openConnectionSheet,
                        icon: Icon(
                          widget.client.transport == ActiveTransport.direct
                              ? Icons.bolt_rounded
                              : Icons.cloud_outlined,
                          color: _transportDotColor(),
                          size: 18,
                        ),
                      ),
                    ],
                  );
                },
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
    final hiddenCount = c.allThreads
        .where((t) => !t.isArchived && c.getThreadMeta(t.hostId, t.id).hidden)
        .length;
    final unreadByProject = <String, int>{};
    for (final t in c.allThreads) {
      if (t.isArchived || t.projectId == null) continue;
      if (!c.isThreadUnread(t)) continue;
      final k = '${t.hostId}::${t.projectId}';
      unreadByProject[k] = (unreadByProject[k] ?? 0) + 1;
    }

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
                    '项目',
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
                  final unreadCnt = unreadByProject[ref.key] ?? 0;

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

class _CloudChatGptReaderSheet extends StatefulWidget {
  final CodexClient client;
  final String hostId;
  final String convId;
  final String title;
  final Future<void> Function(String url, {LaunchMode mode}) onLaunchUrl;

  const _CloudChatGptReaderSheet({
    required this.client,
    required this.hostId,
    required this.convId,
    required this.title,
    required this.onLaunchUrl,
  });

  @override
  State<_CloudChatGptReaderSheet> createState() =>
      _CloudChatGptReaderSheetState();
}

class _CloudChatGptReaderSheetState extends State<_CloudChatGptReaderSheet> {
  late final Future<Map<String, dynamic>> _future =
      widget.client.readChatGptConversation(widget.hostId, widget.convId);
  final ScrollController _scrollCtrl = ScrollController();

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final maxBubbleWidth = MediaQuery.sizeOf(context).width * 0.82;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.84,
        ),
        child: FutureBuilder<Map<String, dynamic>>(
          future: _future,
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
                          widget.title,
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
                        onPressed: () => widget.onLaunchUrl(
                          'https://chatgpt.com/c/${widget.convId}',
                        ),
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
                    child: Stack(
                      children: [
                        ListView.separated(
                          controller: _scrollCtrl,
                          padding: const EdgeInsets.fromLTRB(18, 12, 18, 64),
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
                                    BoxConstraints(maxWidth: maxBubbleWidth),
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
                                        onOpenWeb: () => widget.onLaunchUrl(
                                          'https://chatgpt.com/c/${widget.convId}',
                                        ),
                                        onTapLink: (label, href, _) {
                                          if (href != null &&
                                              href.startsWith('http')) {
                                            widget.onLaunchUrl(
                                              href,
                                              mode: LaunchMode
                                                  .externalApplication,
                                            );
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
                              if (!_scrollCtrl.hasClients) return;
                              HapticFeedback.selectionClick();
                              _scrollCtrl.animateTo(
                                _scrollCtrl.position.maxScrollExtent,
                                duration: const Duration(milliseconds: 280),
                                curve: Curves.easeOutCubic,
                              );
                            },
                            child: const Icon(Icons.arrow_downward_rounded,
                                size: 18),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
