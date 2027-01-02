import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import '../models/codex_models.dart';
import '../screens/chat_screen.dart';
import '../services/codex_client.dart';
import 'battlefield_arena_sheet.dart';
import 'battlefield_artifacts.dart';
import 'battlefield_audio.dart';
import 'battlefield_camera.dart';
import 'battlefield_mapper.dart';
import 'battlefield_models.dart';
import 'battlefield_painter.dart';
import 'battlefield_settings.dart';
import 'battlefield_settings_sheet.dart';
import 'battlefield_simulation.dart';
import 'battlefield_widgets.dart';
import 'pixel_atlas.dart';
import 'terrain_cache.dart';

/// Modern Warfare 2D pixel battlefield visualizing every VibeHub conversation,
/// project, host, AI category, harness, tag, operation (READ/WRITE/CMD/THINK),
/// and intermediate vs. final artifact.
///
/// Zero-dependency Flutter micro-engine:
/// - Procedural Modern Warfare `PixelAtlas` (`ui.Image`) + single-batch `drawAtlas`.
/// - Pre-baked tactical topo `TerrainCache` (`ui.Image`).
/// - Strict canonical deduplication (bound T3 ↔ native Codex threads count as ONE).
/// - Two seamless views: `全局战区` (spacious grid bays + anti-overlap labels) and
///   `单场激战` (dedicated spacious Battle Arena Diorama per conversation).
/// - Adaptive FPS throttling + complete `Ticker` stop when backgrounded.
class BattlefieldScreen extends StatefulWidget {
  const BattlefieldScreen({
    super.key,
    required this.client,
    this.favoriteKeys = const {},
    this.draftKeys = const {},
    this.noteKeys = const {},
    this.initialFocusThreadKey,
  });

  final CodexClient client;
  final Set<String> favoriteKeys;
  final Set<String> draftKeys;
  final Set<String> noteKeys;

  /// Optional `hostId::threadId` when opened from a conversation screen.
  /// Opens directly into that conversation's spacious `单场激战` Battle Arena,
  /// with one-tap zoom out to `全局战区`.
  final String? initialFocusThreadKey;

  @override
  State<BattlefieldScreen> createState() => _BattlefieldScreenState();
}

class _BattlefieldScreenState extends State<BattlefieldScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final BattlefieldSettingsController _settingsCtrl =
      BattlefieldSettingsController();
  final BattlefieldCamera _camera = BattlefieldCamera();
  final BattlefieldCamera _arenaCamera = BattlefieldCamera();
  final BattlefieldSimulation _simulation = BattlefieldSimulation();
  final BattlefieldAudio _audio = BattlefieldAudio();
  final TerrainCache _terrain = TerrainCache();
  final Map<int, TextPainter> _labelCache = {};

  PixelAtlas? _atlas;
  late BattleWorldSnapshot _world;
  BattleArenaSnapshot? _arena;
  BattleViewMode _viewMode = BattleViewMode.globalTheater;
  BattleLayoutMode _layoutMode = BattleLayoutMode.project;
  BattleFilter _filter = const BattleFilter();
  String? _selectedArmyKey;
  String? _selectedTownId;
  bool _inspectorExpanded = false;
  int _worldVersion = 1;

  late final Ticker _ticker;
  final ValueNotifier<int> _paintTick = ValueNotifier<int>(0);
  Duration _lastElapsed = Duration.zero;
  double _frameAccum = 0;
  bool _cameraInteracting = false;
  bool _didInitialFit = false;
  bool _appVisible = true;
  bool _disposed = false;
  Size _viewportSize = const Size(400, 700);
  double _gestureStartZoom = 1.0;
  Offset _lastFocal = Offset.zero;
  Timer? _rebuildDebounce;
  final Set<String> _fetchingArenaKeys = {};
  final Set<String> _arenaFetchAttemptedKeys = {};

  BattlefieldSettings get _settings => _settingsCtrl.value;
  BattlefieldCamera get _activeCamera =>
      _viewMode == BattleViewMode.arenaDiorama ? _arenaCamera : _camera;
  Rect get _activeBounds =>
      _viewMode == BattleViewMode.arenaDiorama && _arena != null
          ? _arena!.bounds
          : _world.worldBounds;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _world = _compileWorld();
    _simulation.syncWorld(_world, snapInstant: true);

    final focusArmy = _world.armyByKey(widget.initialFocusThreadKey);
    if (focusArmy != null) {
      _selectedArmyKey = focusArmy.key;
      _enterArena(focusArmy, fitInstant: true, silent: true);
    }

    widget.client.addListener(_scheduleWorldRebuild);
    widget.client.addThreadEventListener(_onThreadEvent);
    _settingsCtrl.addListener(_onSettingsChanged);

    _ticker = createTicker(_onTick)..start();
    unawaited(_audio.preload());
    unawaited(_initAsync());
  }

  Future<void> _initAsync() async {
    await _settingsCtrl.load();
    if (_disposed) return;
    if (_settings.defaultLayout != _layoutMode &&
        widget.initialFocusThreadKey == null) {
      _layoutMode = _settings.defaultLayout;
      _world = _compileWorld();
      _simulation.syncWorld(_world, snapInstant: true);
      _didInitialFit = false;
    }
    try {
      final atlas = await PixelAtlas.build();
      if (_disposed) {
        atlas.dispose();
        return;
      }
      _atlas = atlas;
      await _ensureTerrainBaked();
    } catch (_) {}
    if (mounted) {
      setState(() {});
      _bumpPaint();
    }
  }

  BattleWorldSnapshot _compileWorld() {
    final input = BattlefieldInput.fromClient(
      widget.client,
      favoriteKeys: widget.favoriteKeys,
      draftKeys: widget.draftKeys,
      noteKeys: widget.noteKeys,
    );
    return BattlefieldMapper.build(
      input,
      layoutMode: _layoutMode,
      version: _worldVersion++,
      showHidden: _settings.showHiddenArmies,
      showArchived: _settings.showArchivedArmies,
      groupT3Satellites: _settings.groupT3Satellites,
    );
  }

  BattleArenaSnapshot _compileArena(BattleArmy army) {
    final snap = widget.client.getCachedSnapshot(army.hostId, army.threadId);
    final childSnaps = <({String label, ThreadSnapshotData snapshot})>[];
    for (final childKey in _world.boundChildKeysOf(army.key)) {
      final sep = childKey.indexOf('::');
      if (sep <= 0) continue;
      final chHost = childKey.substring(0, sep);
      final chId = childKey.substring(sep + 2);
      final cs = widget.client.getCachedSnapshot(chHost, chId);
      if (cs != null) {
        final label = cs.title.isNotEmpty ? cs.title : chId;
        childSnaps.add((label: label, snapshot: cs));
      }
    }
    return BattlefieldArtifacts.buildArena(
      army: army,
      snapshot: snap,
      childSnapshots: childSnaps,
    );
  }

  /// Lazily read full snapshot for the focused sub-legion ONLY when entering
  /// Arena mode without cached items (uses read-only `thread.read` RPC so it
  /// never hijacks an underlying ChatScreen subscription).
  Future<void> _ensureArenaLoaded(BattleArmy army) async {
    if (widget.client.demoMode) return;
    final key = army.key;
    if (_fetchingArenaKeys.contains(key) ||
        _arenaFetchAttemptedKeys.contains(key)) {
      return;
    }
    if (widget.client.transportForHost(army.hostId) ==
        ActiveTransport.disconnected) {
      return;
    }
    _fetchingArenaKeys.add(key);
    _arenaFetchAttemptedKeys.add(key);
    if (mounted) setState(() {});
    try {
      final res = await widget.client.request(
        army.hostId,
        'thread.read',
        {'threadId': army.threadId},
      );
      widget.client.decodeSnapshot(army.hostId, army.threadId, res);
    } catch (_) {
      // Keep graceful standby view if host is busy/offline.
    } finally {
      _fetchingArenaKeys.remove(key);
      if (!_disposed && mounted) {
        final sel = _world.armyByKey(_selectedArmyKey);
        if (_viewMode == BattleViewMode.arenaDiorama && sel?.key == key) {
          _arena = _compileArena(sel!);
        }
        setState(() {});
        _bumpPaint();
      }
    }
  }

  void _openArenaDetails({
    ArenaDetailTab initialTab = ArenaDetailTab.all,
    String? focusId,
  }) {
    final a = _arena;
    if (a == null) return;
    _audio.play(BattleSfxKind.tap, _settings);
    showBattlefieldArenaSheet(
      context: context,
      arena: a,
      initialTab: initialTab,
      focusId: focusId,
      loading: _fetchingArenaKeys.contains(a.army.key),
      onOpenChat: () => _openArmyChat(a.army),
    );
  }

  void _enterArena(
    BattleArmy army, {
    bool fitInstant = false,
    bool silent = false,
  }) {
    if (!silent) {
      HapticFeedback.selectionClick();
      _audio.play(BattleSfxKind.switchMode, _settings);
    }
    final nextArena = _compileArena(army);
    _selectedArmyKey = army.key;
    _arena = nextArena;
    _viewMode = BattleViewMode.arenaDiorama;
    _inspectorExpanded = false;
    if (_viewportSize.width > 0) {
      _arenaCamera.fitWorld(nextArena.bounds, _viewportSize,
          instant: fitInstant);
    }
    if (!nextArena.hasRealData) {
      unawaited(_ensureArenaLoaded(army));
    }
    if (mounted) setState(() {});
    _bumpPaint();
  }

  void _exitArenaToGlobal({bool focusSelected = true}) {
    HapticFeedback.selectionClick();
    _audio.play(BattleSfxKind.switchMode, _settings);
    final army = _world.armyByKey(_selectedArmyKey);
    setState(() {
      _viewMode = BattleViewMode.globalTheater;
      _inspectorExpanded = false;
    });
    if (focusSelected && army != null) {
      _camera.focusOn(army.x, army.y, targetZoom: 0.92);
    } else {
      _camera.fitWorld(_world.worldBounds, _viewportSize, instant: false);
    }
    _bumpPaint();
  }

  Future<void> _ensureTerrainBaked() async {
    final atlas = _atlas;
    if (atlas == null || _disposed) return;
    try {
      await _terrain.ensureBuilt(
        world: _world,
        atlas: atlas,
        quality: _settings.quality,
        einkFriendly: _settings.einkFriendly,
      );
      if (mounted) _bumpPaint();
    } catch (_) {}
  }

  void _scheduleWorldRebuild() {
    if (_disposed) return;
    _rebuildDebounce?.cancel();
    _rebuildDebounce = Timer(const Duration(milliseconds: 180), () {
      if (_disposed || !mounted) return;
      _rebuildWorld();
    });
  }

  void _rebuildWorld({bool snapInstant = false}) {
    final next = _compileWorld();
    _world = next;
    _simulation.syncWorld(next, snapInstant: snapInstant);
    final sel = next.armyByKey(_selectedArmyKey);
    if (sel == null) {
      _selectedArmyKey = null;
      if (_viewMode == BattleViewMode.arenaDiorama) {
        _viewMode = BattleViewMode.globalTheater;
        _arena = null;
      }
    } else if (_viewMode == BattleViewMode.arenaDiorama) {
      _arena = _compileArena(sel);
    }
    unawaited(_ensureTerrainBaked());
    if (mounted) setState(() {});
    _bumpPaint();
  }

  void _onSettingsChanged() {
    if (_disposed || !mounted) return;
    _labelCache.clear();
    _rebuildWorld();
  }

  void _onThreadEvent(
    String hostId,
    String threadId,
    Map<String, dynamic> ev,
  ) {
    if (_disposed || !mounted) return;
    final army = _world.armyByKey('$hostId::$threadId');
    if (army == null) return;
    final mapped = BattlefieldSimulation.classifyThreadEvent(ev);
    if (mapped == null) return;
    final sfx = _simulation.triggerEvent(
      army: army,
      kind: mapped.$1,
      labelOverride: mapped.$2,
      settings: _settings,
    );
    if (sfx != null) {
      _audio.play(sfx, _settings);
    }
    if (_viewMode == BattleViewMode.arenaDiorama &&
        army.key == _selectedArmyKey) {
      _arena = _compileArena(army);
    }
    _bumpPaint();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = state == AppLifecycleState.resumed;
    if (visible == _appVisible) return;
    _appVisible = visible;
    if (visible) {
      _lastElapsed = Duration.zero;
      if (!_ticker.isActive) _ticker.start();
    } else {
      if (_ticker.isActive) _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    if (!_appVisible || _disposed) return;
    final rawDt = _lastElapsed == Duration.zero
        ? 0.016
        : (elapsed - _lastElapsed).inMicroseconds / 1000000.0;
    _lastElapsed = elapsed;

    final isArena = _viewMode == BattleViewMode.arenaDiorama;
    final needsHighFps = isArena ||
        _cameraInteracting ||
        _activeCamera.isAnimating ||
        _simulation.hasLiveFx ||
        _world.stats.fighting > 0 ||
        !_settings.pauseWhenIdle;
    final targetFps = needsHighFps ? _settings.activeFps : _settings.idleFps;
    final minInterval = 1.0 / targetFps;

    _frameAccum += rawDt;
    if (_frameAccum < minInterval * 0.92) return;
    final dt = _frameAccum;
    _frameAccum = 0;

    final camMoved = _activeCamera.step(dt);
    _simulation.step(rawDt: dt, world: _world, settings: _settings);

    if (camMoved ||
        needsHighFps ||
        _settings.showAmbientLife ||
        _simulation.hasLiveFx) {
      _bumpPaint();
    }
  }

  void _bumpPaint() => _paintTick.value++;

  void _switchLayout(BattleLayoutMode mode) {
    if (_viewMode == BattleViewMode.arenaDiorama) {
      _viewMode = BattleViewMode.globalTheater;
    }
    if (_layoutMode == mode) {
      setState(() {});
      _camera.fitWorld(_world.worldBounds, _viewportSize, instant: false);
      _bumpPaint();
      return;
    }
    HapticFeedback.selectionClick();
    _audio.play(BattleSfxKind.switchMode, _settings);
    setState(() {
      _layoutMode = mode;
      _selectedTownId = null;
    });
    _rebuildWorld();
    _camera.fitWorld(_world.worldBounds, _viewportSize, instant: false);
  }

  void _handleCanvasTap(Offset localPos) {
    if (_viewMode == BattleViewMode.arenaDiorama) {
      final a = _arena;
      if (a == null) return;
      final wp = _arenaCamera.screenToWorld(localPos, _viewportSize);
      // Tapping an op unit or artifact depot opens the detailed combat sheet!
      for (final op in a.ops) {
        if ((Offset(op.x, op.y) - wp).distance <= 40) {
          HapticFeedback.lightImpact();
          final tab = switch (op.kind) {
            TacticalOpKind.read => ArenaDetailTab.read,
            TacticalOpKind.write || TacticalOpKind.edit => ArenaDetailTab.write,
            _ => ArenaDetailTab.cmd,
          };
          _openArenaDetails(initialTab: tab, focusId: op.id);
          return;
        }
      }
      for (final art in a.artifacts) {
        if ((Offset(art.x, art.y) - wp).distance <= 40) {
          HapticFeedback.lightImpact();
          final tab = art.node.tier == ArtifactTier.finalProduct
              ? ArenaDetailTab.finalProduct
              : ArenaDetailTab.intermediate;
          _openArenaDetails(initialTab: tab, focusId: art.node.id);
          return;
        }
      }
      return;
    }

    final worldPt = _camera.screenToWorld(localPos, _viewportSize);
    final hitRadius = (30.0 / _camera.zoom).clamp(24.0, 56.0);
    final hitIdx = _world.spatialGrid
        .hitTest(_world.armies, worldPt.dx, worldPt.dy, hitRadius);
    if (hitIdx != null) {
      final army = _world.armies[hitIdx];
      HapticFeedback.lightImpact();
      _audio.play(BattleSfxKind.tap, _settings);
      setState(() {
        _selectedArmyKey = army.key;
        _selectedTownId = null;
        _inspectorExpanded = true;
      });
      _bumpPaint();
      return;
    }

    for (final town in _world.towns) {
      final d = (Offset(town.x, town.y) - worldPt).distance;
      if (d <= 38) {
        HapticFeedback.selectionClick();
        _audio.play(BattleSfxKind.confirm, _settings);
        setState(() {
          _selectedArmyKey = null;
          _selectedTownId = town.id;
        });
        _camera.focusOn(town.bayRect.center.dx, town.bayRect.center.dy,
            targetZoom: _camera.zoom < 0.85 ? 0.96 : _camera.zoom);
        _bumpPaint();
        return;
      }
    }

    if (_selectedArmyKey != null || _selectedTownId != null) {
      setState(() {
        _selectedArmyKey = null;
        _selectedTownId = null;
      });
      _bumpPaint();
    }
  }

  void _openArmyChat(BattleArmy army) {
    final targetKey = widget.initialFocusThreadKey;
    if (targetKey != null && _world.armyByKey(targetKey)?.key == army.key) {
      Navigator.of(context).pop();
      return;
    }
    final host = widget.client.hosts[army.hostId];
    final CodexThread? thread = host?.threads[army.threadId];
    if (thread == null) return;
    _audio.play(BattleSfxKind.confirm, _settings);
    widget.client.markThreadRead(thread);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(client: widget.client, thread: thread),
      ),
    );
  }

  void _simulateSkirmish(BattleArmy army) {
    HapticFeedback.mediumImpact();
    const kinds = [
      BattleEventKind.userOrder,
      BattleEventKind.reasoning,
      BattleEventKind.toolStrike,
      BattleEventKind.fileDiff,
      BattleEventKind.turnComplete,
    ];
    final kind = kinds[_simulation.elapsedSec.floor() % kinds.length];
    final sfx = _simulation.triggerEvent(
      army: army,
      kind: kind,
      settings: _settings,
    );
    if (sfx != null) _audio.play(sfx, _settings);
    setState(() {});
    _bumpPaint();
  }

  void _cycleTimeOfDay() {
    HapticFeedback.selectionClick();
    _audio.play(BattleSfxKind.tap, _settings);
    const order = BattleTimeOfDay.values;
    final next = order[(order.indexOf(_settings.timeOfDay) + 1) % order.length];
    _settingsCtrl.update(_settings.copyWith(timeOfDay: next));
  }

  void _toggleSound() {
    HapticFeedback.selectionClick();
    final next = !_settings.sfxEnabled;
    _settingsCtrl.update(_settings.copyWith(sfxEnabled: next));
    if (next) _audio.play(BattleSfxKind.confirm, _settingsCtrl.value);
  }

  void _openFilterSheet() {
    _audio.play(BattleSfxKind.tap, _settings);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0F172A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          void update(BattleFilter next) {
            setState(() => _filter = next);
            setSheetState(() {});
            _bumpPaint();
          }

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        const Text(
                          '战备筛选',
                          style: TextStyle(
                            color: Color(0xFFF1F5F9),
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        if (_filter.isActive)
                          TextButton(
                            onPressed: () => update(const BattleFilter()),
                            child: const Text('清空筛选',
                                style: TextStyle(color: Color(0xFFFCA5A5))),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text('兵种 (Harness)',
                        style:
                            TextStyle(color: Color(0xFF94A3B8), fontSize: 12)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final cls in UnitClass.values)
                          FilterChip(
                            label: Text('${cls.className}·${cls.harnessLabel}',
                                style: const TextStyle(fontSize: 11.5)),
                            selected: _filter.unitClass == cls,
                            selectedColor: cls.color.withValues(alpha: 0.35),
                            onSelected: (sel) => update(_filter.copyWith(
                              unitClass: sel ? cls : null,
                              clearUnitClass: !sel,
                            )),
                          ),
                      ],
                    ),
                    if (_world.allHosts.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      const Text('战区 (主机)',
                          style: TextStyle(
                              color: Color(0xFF94A3B8), fontSize: 12)),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final h in _world.allHosts)
                            FilterChip(
                              label: Text(
                                '${h.online ? "●" : "○"} ${h.label}',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              selected: _filter.hostId == h.id,
                              selectedColor: h.color.withValues(alpha: 0.35),
                              onSelected: (sel) => update(_filter.copyWith(
                                hostId: sel ? h.id : null,
                                clearHost: !sel,
                              )),
                            ),
                        ],
                      ),
                    ],
                    if (_world.allTags.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      const Text('单位标签',
                          style: TextStyle(
                              color: Color(0xFF94A3B8), fontSize: 12)),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final tag in _world.allTags.take(24))
                            FilterChip(
                              label: Text('#$tag',
                                  style: const TextStyle(fontSize: 11.5)),
                              selected: _filter.tag == tag,
                              selectedColor:
                                  const Color(0xFFFACC15).withValues(alpha: 0.3),
                              onSelected: (sel) => update(_filter.copyWith(
                                tag: sel ? tag : null,
                                clearTag: !sel,
                              )),
                            ),
                        ],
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

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _rebuildDebounce?.cancel();
    widget.client.removeListener(_scheduleWorldRebuild);
    widget.client.removeThreadEventListener(_onThreadEvent);
    _settingsCtrl.removeListener(_onSettingsChanged);
    _settingsCtrl.dispose();
    _ticker.dispose();
    _paintTick.dispose();
    _audio.dispose();
    _terrain.dispose();
    _atlas?.dispose();
    _labelCache.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = _settings;
    final resolvedTime = s.timeOfDay.resolve(DateTime.now());
    final selectedArmy = _world.armyByKey(_selectedArmyKey);
    final stats = _world.stats;
    final isArena = _viewMode == BattleViewMode.arenaDiorama && _arena != null;
    // Generous bottom clearance to sit cleanly above Android 3-button nav + floating tool strip.
    const bottomDockClearance = 62.0;

    return Scaffold(
      backgroundColor: s.einkFriendly ? Colors.white : const Color(0xFF0E1722),
      body: LayoutBuilder(
        builder: (context, constraints) {
          _viewportSize = Size(constraints.maxWidth, constraints.maxHeight);
          if (!_didInitialFit && _viewportSize.width > 0) {
            _didInitialFit = true;
            _camera.fitWorld(_world.worldBounds, _viewportSize, instant: true);
            if (_arena != null) {
              _arenaCamera.fitWorld(_arena!.bounds, _viewportSize,
                  instant: true);
            }
          }

          return Stack(
            children: [
              // ---- Interactive 2D Pixel Canvas Layer ----
              Positioned.fill(
                child: RepaintBoundary(
                  child: Listener(
                    onPointerSignal: (event) {
                      if (event is PointerScrollEvent) {
                        final factor = event.scrollDelta.dy > 0 ? 0.88 : 1.13;
                        _activeCamera.zoomAround(
                            factor, event.localPosition, _viewportSize);
                        _activeCamera.clampTo(_activeBounds);
                        _bumpPaint();
                      }
                    },
                    child: GestureDetector(
                      onTapUp: (d) => _handleCanvasTap(d.localPosition),
                      onDoubleTapDown: (d) {
                        if (isArena) {
                          _arenaCamera.fitWorld(_arena!.bounds, _viewportSize,
                              instant: false);
                        } else {
                          final pt = _camera.screenToWorld(
                              d.localPosition, _viewportSize);
                          final nextZoom = _camera.zoom < 1.1 ? 1.35 : 0.65;
                          _camera.focusOn(pt.dx, pt.dy, targetZoom: nextZoom);
                        }
                        _bumpPaint();
                      },
                      onScaleStart: (d) {
                        _cameraInteracting = true;
                        _gestureStartZoom = _activeCamera.zoom;
                        _lastFocal = d.localFocalPoint;
                      },
                      onScaleUpdate: (d) {
                        final delta = d.localFocalPoint - _lastFocal;
                        _lastFocal = d.localFocalPoint;
                        if (d.scale != 1.0) {
                          final targetZoom = (_gestureStartZoom * d.scale)
                              .clamp(BattlefieldCamera.minZoom,
                                  BattlefieldCamera.maxZoom);
                          final factor = targetZoom / _activeCamera.zoom;
                          _activeCamera.zoomAround(
                              factor, d.localFocalPoint, _viewportSize);
                        }
                        if (delta != Offset.zero) {
                          _activeCamera.panByScreenDelta(delta);
                        }
                        _activeCamera.clampTo(_activeBounds);
                        _bumpPaint();
                      },
                      onScaleEnd: (_) {
                        _cameraInteracting = false;
                      },
                      child: AnimatedBuilder(
                        animation: _paintTick,
                        builder: (_, __) => CustomPaint(
                          size: _viewportSize,
                          painter: isArena
                              ? BattleArenaPainter(
                                  arena: _arena!,
                                  camera: _arenaCamera,
                                  simulation: _simulation,
                                  settings: s,
                                  atlas: _atlas,
                                  resolvedTime: resolvedTime,
                                  labelCache: _labelCache,
                                )
                              : BattlefieldPainter(
                                  world: _world,
                                  camera: _camera,
                                  simulation: _simulation,
                                  settings: s,
                                  filter: _filter,
                                  atlas: _atlas,
                                  terrain: _terrain,
                                  selectedArmyKey: _selectedArmyKey,
                                  selectedTownId: _selectedTownId,
                                  resolvedTime: resolvedTime,
                                  labelCache: _labelCache,
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // ---- Top Tactical Command Bar ----
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildTopHud(stats, resolvedTime, s, isArena),
                        const SizedBox(height: 6),
                        if (isArena)
                          _buildArenaStrip(_arena!, s)
                        else
                          _buildFormationStrip(s),
                      ],
                    ),
                  ),
                ),
              ),

              // ---- Corner Interactive Radar Minimap (Global Theater only) ----
              if (!isArena &&
                  s.showMinimap &&
                  (selectedArmy == null || !_inspectorExpanded))
                Positioned(
                  right: 12,
                  bottom: bottomDockClearance,
                  child: SafeArea(
                    top: false,
                    child: AnimatedBuilder(
                      animation: _paintTick,
                      builder: (_, __) => BattlefieldMinimap(
                        world: _world,
                        camera: _camera,
                        viewportSize: _viewportSize,
                        selectedArmyKey: _selectedArmyKey,
                        einkFriendly: s.einkFriendly,
                        onJumpWorld: (worldPt) {
                          _camera.focusOn(worldPt.dx, worldPt.dy);
                          _bumpPaint();
                        },
                      ),
                    ),
                  ),
                ),

              // ---- Arena Bottom Summary Strip ----
              if (isArena)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: bottomDockClearance,
                  child: SafeArea(
                    top: false,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xEE0F172A),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: const Color(0xFF38BDF8).withValues(alpha: 0.5),
                          width: 1.1,
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '单场激战 · ${_arena!.army.title}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Color(0xFFF1F5F9),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  _fetchingArenaKeys.contains(_arena!.army.key)
                                      ? '正在同步该下级军团的详细战况…'
                                      : '读${_arena!.summary.readOps} · 写${_arena!.summary.writeOps} · 令${_arena!.summary.cmdOps} · 中间${_arena!.summary.intermediateCount} · 最终${_arena!.summary.finalCount}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Color(0xFF94A3B8),
                                    fontSize: 10.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () => _openArenaDetails(),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 9, vertical: 5),
                              decoration: BoxDecoration(
                                color: const Color(0xFF38BDF8),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text(
                                '战况明细',
                                style: TextStyle(
                                  color: Color(0xFF082F49),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () => _exitArenaToGlobal(focusSelected: true),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFACC15),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text(
                                '全局战区',
                                style: TextStyle(
                                  color: Color(0xFF0F172A),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // ---- Compact Sub-Legion Focus Pill (Global mode) ----
              if (!isArena && selectedArmy != null && !_inspectorExpanded)
                Positioned(
                  left: 12,
                  bottom: bottomDockClearance,
                  right: s.showMinimap ? 138 : 12,
                  child: SafeArea(
                    top: false,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: const Color(0xEE0F172A),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: selectedArmy.unitClass.color
                              .withValues(alpha: 0.72),
                          width: 1.2,
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: GestureDetector(
                              onTap: () {
                                _audio.play(BattleSfxKind.tap, _settings);
                                setState(() => _inspectorExpanded = true);
                              },
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '下级军团 · ${selectedArmy.title}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFFF1F5F9),
                                      fontSize: 11.8,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    '隶属 ${selectedArmy.projectLabel}集团军 · 点此展开',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFF94A3B8),
                                      fontSize: 10.2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () => _enterArena(selectedArmy),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xFF38BDF8),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text(
                                '激战图',
                                style: TextStyle(
                                  color: Color(0xFF0B1520),
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // ---- Live Battle Ticker (bottom-left) ----
              if (!isArena &&
                  s.showBattleTicker &&
                  selectedArmy == null &&
                  _simulation.liveLogs.isNotEmpty)
                Positioned(
                  left: 12,
                  bottom: bottomDockClearance,
                  right: s.showMinimap ? 138 : 12,
                  child: SafeArea(
                    top: false,
                    child: GestureDetector(
                      onTap: () {
                        final log = _simulation.liveLogs.first;
                        final target = _world.armyByKey(log.armyKey);
                        if (target != null) {
                          setState(() => _selectedArmyKey = target.key);
                          _camera.focusOn(target.x, target.y, targetZoom: 1.25);
                          _bumpPaint();
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0xE00F172A),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: const Color(0xFF334155),
                            width: 1.1,
                          ),
                        ),
                        child: Text(
                          '战报 · ${_simulation.liveLogs.first.armyTitle}：${_simulation.liveLogs.first.label}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFFEF08A),
                            fontSize: 11.2,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

              // ---- Empty state hint ----
              if (_world.armies.isEmpty)
                const Center(
                  child: Card(
                    color: Color(0xEE0F172A),
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Text(
                        '当前战区暂无军团，请先连接主机同步会话',
                        style: TextStyle(color: Color(0xFFF1F5F9)),
                      ),
                    ),
                  ),
                ),

              // ---- Selected Army Inspector Card ----
              if (!isArena && selectedArmy != null && _inspectorExpanded)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: bottomDockClearance - 8,
                  child: SafeArea(
                    top: false,
                    child: BattlefieldArmyCard(
                      army: selectedArmy,
                      recentLogs: _simulation.liveLogs
                          .where((l) => l.armyKey == selectedArmy.key)
                          .toList(),
                      onClose: () {
                        setState(() => _inspectorExpanded = false);
                        _bumpPaint();
                      },
                      onOpenChat: () => _openArmyChat(selectedArmy),
                      onOpenArena: () => _enterArena(selectedArmy),
                      onFocusTown: () {
                        final town = _world.towns
                            .where((t) => t.id == selectedArmy.townId)
                            .firstOrNull;
                        if (town != null) {
                          _camera.focusOn(
                              town.bayRect.center.dx, town.bayRect.center.dy,
                              targetZoom: 0.92);
                          _bumpPaint();
                        }
                      },
                      onSimulateSkirmish: () => _simulateSkirmish(selectedArmy),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTopHud(
    BattleStats stats,
    BattleTimeOfDay resolvedTime,
    BattlefieldSettings s,
    bool isArena,
  ) {
    final timeIcon = switch (resolvedTime) {
      BattleTimeOfDay.morning => Icons.wb_sunny_rounded,
      BattleTimeOfDay.dusk => Icons.wb_twilight_rounded,
      _ => Icons.nights_stay_rounded,
    };
    final dedupSuffix =
        stats.deduplicatedCount > 0 ? ' · 去重${stats.deduplicatedCount}' : '';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: s.einkFriendly
            ? const Color(0xEEFFFFFF)
            : const Color(0xE60F172A),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: s.einkFriendly
              ? const Color(0xFF111827)
              : const Color(0xFF334155),
          width: 1.2,
        ),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: '返回主页',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            onPressed: () => Navigator.of(context).pop(),
            icon: Icon(
              Icons.arrow_back_rounded,
              size: 19,
              color: s.einkFriendly ? Colors.black : const Color(0xFFF1F5F9),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isArena ? '战术沙盘' : '现代战场',
                  style: TextStyle(
                    color: s.einkFriendly
                        ? Colors.black
                        : const Color(0xFF38BDF8),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    height: 1.1,
                  ),
                ),
                Text(
                  '⚔${stats.fighting}  ${stats.towns}群  ${stats.armies}团$dedupSuffix',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: s.einkFriendly
                        ? const Color(0xFF374151)
                        : const Color(0xFFCBD5E1),
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    height: 1.15,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: s.sfxEnabled ? '关闭声效' : '开启声效',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            onPressed: _toggleSound,
            icon: Icon(
              s.sfxEnabled ? Icons.volume_up_rounded : Icons.volume_off_rounded,
              size: 18,
              color: s.einkFriendly
                  ? Colors.black
                  : (s.sfxEnabled
                      ? const Color(0xFF4ADE80)
                      : const Color(0xFF94A3B8)),
            ),
          ),
          IconButton(
            tooltip: '切换光照 (${s.timeOfDay.label})',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            onPressed: _cycleTimeOfDay,
            icon: Icon(
              timeIcon,
              size: 18,
              color: s.einkFriendly ? Colors.black : const Color(0xFFFACC15),
            ),
          ),
          IconButton(
            tooltip: '复位视野',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            onPressed: () {
              _audio.play(BattleSfxKind.tap, _settings);
              _activeCamera.fitWorld(_activeBounds, _viewportSize,
                  instant: false);
              _bumpPaint();
            },
            icon: Icon(
              Icons.center_focus_strong_rounded,
              size: 18,
              color: s.einkFriendly ? Colors.black : const Color(0xFFE2E8F0),
            ),
          ),
          IconButton(
            tooltip: '战场设置',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            onPressed: () {
              _audio.play(BattleSfxKind.tap, _settings);
              showBattlefieldSettingsSheet(
                context: context,
                controller: _settingsCtrl,
                onPreviewSfx: (kind) => _audio.play(kind, _settingsCtrl.value),
              );
            },
            icon: Icon(
              Icons.settings_rounded,
              size: 18,
              color: s.einkFriendly ? Colors.black : const Color(0xFFFACC15),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildArenaStrip(BattleArenaSnapshot arena, BattlefieldSettings s) {
    return SizedBox(
      height: 28,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          _HudPill(
            label: '← 返回全局战区',
            active: true,
            accent: const Color(0xFFFACC15),
            eink: s.einkFriendly,
            onTap: () => _exitArenaToGlobal(focusSelected: true),
          ),
          const SizedBox(width: 6),
          _HudPill(
            label: 'READ 读·${arena.summary.readOps}',
            active: false,
            eink: s.einkFriendly,
            onTap: () => _openArenaDetails(initialTab: ArenaDetailTab.read),
          ),
          const SizedBox(width: 6),
          _HudPill(
            label: 'WRITE 写·${arena.summary.writeOps}',
            active: false,
            eink: s.einkFriendly,
            onTap: () => _openArenaDetails(initialTab: ArenaDetailTab.write),
          ),
          const SizedBox(width: 6),
          _HudPill(
            label: 'CMD 令·${arena.summary.cmdOps}',
            active: false,
            eink: s.einkFriendly,
            onTap: () => _openArenaDetails(initialTab: ArenaDetailTab.cmd),
          ),
          const SizedBox(width: 6),
          _HudPill(
            label: '中间产物·${arena.summary.intermediateCount}',
            active: false,
            eink: s.einkFriendly,
            onTap: () =>
                _openArenaDetails(initialTab: ArenaDetailTab.intermediate),
          ),
          const SizedBox(width: 6),
          _HudPill(
            label: '最终产物·${arena.summary.finalCount}',
            active: false,
            eink: s.einkFriendly,
            onTap: () =>
                _openArenaDetails(initialTab: ArenaDetailTab.finalProduct),
          ),
        ],
      ),
    );
  }

  Widget _buildFormationStrip(BattlefieldSettings s) {
    return SizedBox(
      height: 29,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final mode in BattleLayoutMode.values) ...[
            _HudPill(
              label: mode.label,
              active: _layoutMode == mode,
              eink: s.einkFriendly,
              onTap: () => _switchLayout(mode),
            ),
            const SizedBox(width: 6),
          ],
          const SizedBox(width: 4),
          _HudPill(
            label: '激战',
            active: _filter.onlyFighting,
            accent: const Color(0xFFEF4444),
            eink: s.einkFriendly,
            onTap: () {
              _audio.play(BattleSfxKind.tap, _settings);
              setState(() => _filter =
                  _filter.copyWith(onlyFighting: !_filter.onlyFighting));
              _bumpPaint();
            },
          ),
          const SizedBox(width: 6),
          _HudPill(
            label: '未读',
            active: _filter.onlyUnread,
            accent: const Color(0xFFF59E0B),
            eink: s.einkFriendly,
            onTap: () {
              _audio.play(BattleSfxKind.tap, _settings);
              setState(() =>
                  _filter = _filter.copyWith(onlyUnread: !_filter.onlyUnread));
              _bumpPaint();
            },
          ),
          const SizedBox(width: 6),
          _HudPill(
            label: '置顶',
            active: _filter.onlyPinned,
            accent: const Color(0xFFFACC15),
            eink: s.einkFriendly,
            onTap: () {
              _audio.play(BattleSfxKind.tap, _settings);
              setState(() =>
                  _filter = _filter.copyWith(onlyPinned: !_filter.onlyPinned));
              _bumpPaint();
            },
          ),
          const SizedBox(width: 6),
          _HudPill(
            label: _filter.isActive ? '筛选●' : '筛选',
            active: _filter.isActive,
            accent: const Color(0xFF38BDF8),
            eink: s.einkFriendly,
            onTap: _openFilterSheet,
          ),
        ],
      ),
    );
  }
}

class _HudPill extends StatelessWidget {
  const _HudPill({
    required this.label,
    required this.active,
    required this.eink,
    required this.onTap,
    this.accent,
  });

  final String label;
  final bool active;
  final bool eink;
  final VoidCallback onTap;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final activeBg =
        eink ? const Color(0xFF111827) : (accent ?? const Color(0xFF38BDF8));
    final idleBg =
        eink ? const Color(0xEEFFFFFF) : const Color(0xD80F172A);
    final fg = active
        ? (eink ? Colors.white : const Color(0xFF0B1520))
        : (eink ? Colors.black : const Color(0xFFE2E8F0));
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3.5),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? activeBg : idleBg,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: active
                ? activeBg
                : (eink
                    ? const Color(0xFF111827)
                    : const Color(0xFF334155)),
            width: 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: fg,
            fontSize: 11.2,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
