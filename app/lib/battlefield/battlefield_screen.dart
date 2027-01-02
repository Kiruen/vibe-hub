import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import '../jarvis/model_settings.dart';
import '../jarvis/session.dart';
import '../models/codex_models.dart';
import '../screens/chat_screen.dart';
import '../services/codex_client.dart';
import '../widgets/file_preview_sheet.dart';
import 'battlefield_arena_sheet.dart';
import 'battlefield_audio.dart';
import 'battlefield_camera.dart';
import 'battlefield_mapper.dart';
import 'battlefield_models.dart';
import 'battlefield_settings.dart';
import 'battlefield_settings_sheet.dart';
import 'rts_ai_director.dart';
import 'rts_ai_sheet.dart';
import 'rts_asset_index.dart';
import 'rts_asset_sheet.dart';
import 'rts_builder.dart';
import 'rts_command_api.dart';
import 'rts_models.dart';
import 'rts_painter.dart';
import 'rts_persistence.dart';
import 'rts_recorder.dart';
import 'rts_simulation.dart';
import 'rts_terrain.dart';
import 'rts_viewport_streamer.dart';
import 'rts_widgets.dart';

/// **Unified Single Mega-Map Red Alert 2D RTS Battlefield**.
///
/// Every Host continent, coastal ocean bay (`navalYard`, `destroyer`,
/// `submarine`), walled Project base complex, unique canonical conversation
/// unit (in wide non-overlapping exterior staging lanes!), and lazily deployed
/// conversation op/artifact/hostile-target cluster lives inside **ONE gigantic
/// continuous world** — zero two-layer map switching!
///
/// Every controllable RTS action is exposed via [RtsCommandApi] and powered by
/// [RtsAiDirector] (0-token local fast path first, permanent cache, compact
/// optional LLM fallback with hard 4s timeout).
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
  /// Smoothly flies & zooms the camera onto that project/unit inside the
  /// **same unified mega-map** and deploys its ops inline!
  final String? initialFocusThreadKey;

  @override
  State<BattlefieldScreen> createState() => _BattlefieldScreenState();
}

class _BattlefieldScreenState extends State<BattlefieldScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final BattlefieldSettingsController _settingsCtrl =
      BattlefieldSettingsController();
  final BattlefieldCamera _cam = BattlefieldCamera();
  final RtsSimulation _sim = RtsSimulation();
  final BattlefieldAudio _audio = BattlefieldAudio();
  final RtsTerrainCache _terrain = RtsTerrainCache();
  final RtsPersistence _persistence = RtsPersistence.shared;
  final RtsAssetIndex _assets = RtsAssetIndex.shared;
  final RtsAiDirector _ai = RtsAiDirector();
  late final JarvisSession _jarvis;
  final Map<int, TextPainter> _labelCache = {};

  late final RtsCommandApi _api;
  late BattleWorldSnapshot _snapshot;
  late RtsWorld _world;
  BattleLayoutMode _layoutMode = BattleLayoutMode.project;
  String? _selectedEntityId;
  Set<String> _multiSelectedIds = const <String>{};
  Offset? _boxSelectStartWorld;
  Offset? _boxSelectEndWorld;
  String? _followEntityId;
  int _hotspotCursor = 0;
  bool _commandMode = false;

  Rect? get _selectionBoxWorld =>
      (_boxSelectStartWorld != null && _boxSelectEndWorld != null)
          ? Rect.fromPoints(_boxSelectStartWorld!, _boxSelectEndWorld!)
          : null;

  bool _canSelectLeader(RtsEntity e) =>
      e.armyRef != null &&
      !e.id.startsWith('army:') &&
      _world.entityById('army:${e.armyRef!.key}') != null;

  void _selectLeaderFor(RtsEntity entity) {
    final army = entity.armyRef;
    if (army == null) return;
    final leader = _world.entityById('army:${army.key}');
    if (leader == null) return;
    HapticFeedback.selectionClick();
    _audio.play(BattleSfxKind.selectUnit, _settings);
    setState(() {
      _selectedEntityId = leader.id;
      _multiSelectedIds = {leader.id};
      _followEntityId = null;
      _commandMode = leader.isUnit && !leader.isEnemy && !leader.isDying;
    });
    _cam.focusOn(leader.x, leader.y, targetZoom: math.max(_cam.zoom, 0.78));
    _sim.spawnEffectRing(
      leader.x,
      leader.y,
      const Color(0xFFFEF08A),
      _settings,
      text: '已选中领队',
    );
    _api.recordEvent(
      verb: 'select_leader',
      summary: '从「${entity.label}」一键选中领队「${leader.label}」',
      entityId: leader.id,
      source: 'ui',
    );
    _bumpPaint();
  }

  static Offset _groupSlotOffset(int index) {
    if (index == 0) return Offset.zero;
    var remaining = index - 1;
    var ring = 0;
    while (true) {
      final cap = 6 * (ring + 1);
      if (remaining < cap) {
        final radius = 58.0 + ring * 42.0;
        final angleOffset = (ring.isOdd ? math.pi / cap : 0.0) - math.pi * 0.5;
        final angle = angleOffset + (remaining * 2 * math.pi) / cap;
        return Offset(math.cos(angle) * radius, math.sin(angle) * radius);
      }
      remaining -= cap;
      ring++;
    }
  }
  bool _arrangeMode = false;
  String? _draggingEntityId;
  int _worldVersion = 1;

  late final Ticker _ticker;
  final ValueNotifier<int> _paintTick = ValueNotifier<int>(0);
  Duration _lastElapsed = Duration.zero;
  double _frameAccum = 0;
  bool _didInitialFit = false;
  bool _appVisible = true;
  bool _disposed = false;
  Size _viewportSize = const Size(400, 700);
  double _gestureStartZoom = 1.0;
  Offset _lastFocal = Offset.zero;
  Offset _panVelPx = Offset.zero;
  int _lastPanMicros = 0;
  bool _didPinchZoom = false;
  int _lastGestureMs = 0;
  bool _lastRecorderEnabled = true;
  String _structuralSig = '';
  final Map<String, int> _deployedItemCounts = {};
  Timer? _rebuildDebounce;
  final Set<String> _fetchingArenaKeys = {};
  final Set<String> _arenaFetchAttemptedKeys = {};
  final RtsViewportStreamer _streamer = RtsViewportStreamer();
  final Set<String> _streamingInFlight = {};
  final Set<String> _streamedFullKeys = {};
  Timer? _viewportStreamDebounce;
  Timer? _idleWakeTimer;
  bool _tickerReady = false;
  bool _tickerSleeping = false;
  int _calmFrames = 0;
  double _lastStreamCamX = double.nan;
  double _lastStreamCamY = double.nan;
  double _lastStreamCamZoom = double.nan;
  static const int _maxConcurrentViewportFetches = 3;

  BattlefieldSettings get _settings => _settingsCtrl.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _jarvis = JarvisSession.of(widget.client);
    _ai.attachGateway(() => _jarvis.d.ai);
    _ai.onAutoEvent = (_) {
      if (!_disposed && mounted) {
        _bumpPaint();
        setState(() {});
      }
    };
    _ai.onVerifiedEnemiesExtracted = (armyKey, _) {
      if (_disposed || !mounted) return;
      final army = _snapshot.armyByKey(armyKey);
      if (army == null) return;
      final snap = widget.client.getCachedSnapshot(army.hostId, army.threadId);
      if (snap == null || snap.items.isEmpty) return;
      _deployConversation(
        army,
        snap,
        compactHistorical:
            army.key != _world.focusArmy?.key &&
            !_world.expandedArmyKeys.contains(army.key),
        updateFocus: army.key == _world.focusArmy?.key,
      );
      _bumpPaint();
      setState(() {});
    };

    _api = RtsCommandApi(
      getWorld: () => _world,
      sim: _sim,
      getSettings: () => _settings,
      persistence: _persistence,
      onFocusCamera: (x, y, {zoom}) {
        _cam.focusOn(x, y, targetZoom: zoom);
        _bumpPaint();
      },
      onSetSessionMode: _selectSessionMode,
      onResetLayout: () => _applyFormation(RtsFormationPreset.reset),
      onSfx: (k) => _audio.play(k, _settings),
      onEvent: (rec) {
        if (rec.source != 'live' || !RtsBlackboxRecorder.instance.isAttached) {
          RtsBlackboxRecorder.instance.record(
            source: rec.source,
            verb: rec.verb,
            summary: rec.summary,
            ok: rec.ok,
            entityId: rec.entityId,
            payload: rec.payload.isEmpty ? null : rec.payload,
          );
        }
        if (!_disposed && mounted) _wakeRenderLoop(bump: true);
      },
      onWorldMutated: () {
        if (!_disposed && mounted) {
          setState(() {});
          _wakeRenderLoop(bump: true);
        }
      },
    );

    _sim.onSfx = (kind) => _audio.play(kind, _settings);
    _sim.onReplayStepChanged = (_) {
      if (!_disposed && mounted) {
        setState(() {});
        _bumpPaint();
      }
    };
    _sim.onEntitySettled = (ent) {
      final scope = RtsPersistence.scopeForWorld(_world);
      _persistence.saveEntity(_world, scope, ent);
    };

    _snapshot = _compileSnapshot();
    _world = _buildUnified(focusedArmyKey: widget.initialFocusThreadKey);
    _persistence.applyToWorld(_world, RtsPersistence.scopeForWorld(_world));
    _structuralSig = _computeStructuralSig(_snapshot);
    _lastRecorderEnabled = RtsBlackboxRecorder.instance.enabled;
    _api.recordEvent(
      verb: 'init_world',
      summary: '已展开统一大地图：${_world.totalProjectCount} 个基地，${_world.units.length} 个独立单位',
      source: 'live',
    );

    widget.client.addListener(_scheduleWorldRebuild);
    widget.client.addThreadEventListener(_onThreadEvent);
    _settingsCtrl.addListener(_onSettingsChanged);
    RtsBlackboxRecorder.instance.addListener(_onRecorderChanged);
    RtsBlackboxRecorder.instance.attachToClient(widget.client);
    unawaited(RtsBlackboxRecorder.instance.init());
    _assets.attachBlackbox(RtsBlackboxRecorder.instance);

    _ticker = createTicker(_onTick)..start();
    _tickerReady = true;
    unawaited(_audio.preload());
    unawaited(_initAsync());
  }

  String _computeStructuralSig(BattleWorldSnapshot snap) {
    final buf = StringBuffer(_layoutMode.name)..write('|');
    for (final t in snap.towns) {
      buf
        ..write(t.id)
        ..write(',');
    }
    buf.write('|');
    for (final a in snap.armies) {
      buf
        ..write(a.key)
        ..write(',');
    }
    return buf.toString();
  }

  RtsWorld _buildUnified({
    String? focusedArmyKey,
    Set<String>? expandedArmyKeys,
  }) {
    final loaded = <String, ThreadSnapshotData>{};
    for (final army in _snapshot.armies) {
      final snap = widget.client.getCachedSnapshot(army.hostId, army.threadId);
      if (snap != null && snap.items.isNotEmpty) {
        loaded[army.key] = snap;
        _deployedItemCounts[army.key] = snap.items.length;
      }
    }
    return RtsBuilder.buildUnifiedWorld(
      _snapshot,
      loadedSnapshots: loaded,
      focusedArmyKey: focusedArmyKey,
      expandedArmyKeys: expandedArmyKeys,
    );
  }

  /// Single entry point for inline conversation deployment that also restores
  /// persisted unit/enemy/monument poses so exiting & re-entering the map
  /// never snaps active combatants back to spawn.
  Offset _deployConversation(
    BattleArmy army,
    ThreadSnapshotData snap, {
    bool compactHistorical = false,
    bool updateFocus = true,
  }) {
    final prefix = 'inl:${army.key}:';
    final preexistingIds = <String>{
      for (final e in _world.allEntities)
        if (e.id.startsWith(prefix)) e.id,
    };
    final focusPt = RtsBuilder.deployConversationOps(
      _world,
      army,
      snap,
      childSnapshots: _childSnapshotsFor(army),
      compactHistorical: compactHistorical,
      updateFocus: updateFocus,
      verifiedAiEnemies: _ai.getCachedVerifiedEnemiesForItems(snap.items),
    );
    _persistence.applyToArmyEntities(
      _world,
      RtsPersistence.scopeForWorld(_world),
      army.key,
      skipIds: preexistingIds,
    );
    _assets.syncConversation(
      army: army,
      snapshot: snap,
      verifiedAiEnemies: _ai.getCachedVerifiedEnemiesForItems(snap.items),
      world: _world,
      notify: false,
    );
    return focusPt;
  }

  /// Patches the live [RtsWorld] IN PLACE when town/army membership hasn't
  /// changed — ZERO teleportation, ZERO disappearing inline battles, and
  /// ZERO HP resets while watching live combat!
  void _patchWorldInPlace(BattleWorldSnapshot nextSnap) {
    for (final army in nextSnap.armies) {
      final snap = widget.client.getCachedSnapshot(army.hostId, army.threadId);
      _world.phaseByArmyKey[army.key] =
          RtsBuilder.inferConversationPhase(army, snap);
      final isLive = army.stance == ArmyStance.fighting;

      final anchor = _world.entityById('army:${army.key}');
      if (anchor != null) {
        anchor.isLiveActive = isLive;
        anchor.hasPendingPrompt = army.hasPendingPrompt;
        anchor.isCompleted = !isLive && !army.hasPendingPrompt;
      }
      final prevItems = _deployedItemCounts[army.key] ?? 0;
      if (snap != null &&
          snap.items.isNotEmpty &&
          snap.items.length != prevItems) {
        _deployedItemCounts[army.key] = snap.items.length;
        final isFocus = army.key == _world.focusArmy?.key;
        final keepFull =
            isFocus || _world.expandedArmyKeys.contains(army.key);
        _deployConversation(
          army,
          snap,
          compactHistorical: !keepFull,
          updateFocus: isFocus,
        );
      } else if (snap != null && !isLive && !army.hasPendingPrompt) {
        for (final u in _world.inlineEntitiesOf(army.key)) {
          if (!u.isUnit) continue;
          u.isLiveActive = false;
          u.isCompleted = true;
          if (RtsSimulation.isEscortEnemy(u)) {
            u.targetEntityId = null;
          }
        }
      }
    }
    if (_world.spatialDirty) {
      _world.rebuildSpatial();
    }
  }

  Future<void> _initAsync() async {
    await _settingsCtrl.load();
    await _ai.load();
    // Reuse the app's shared Jarvis LLM gateway (Bridge proxy / user model config).
    unawaited(
      _jarvis.init().then((_) => _jarvis.configureGateway()).catchError((_) {}),
    );
    if (_disposed) return;

    // Keep BattlefieldSettings and singleton recorder flag synchronized.
    if (RtsBlackboxRecorder.instance.enabled !=
        _settings.backgroundRecordingEnabled) {
      _settingsCtrl.update(
        _settings.copyWith(
          backgroundRecordingEnabled: RtsBlackboxRecorder.instance.enabled,
        ),
      );
    }

    await _ensureTerrainBaked();
    final scope = RtsPersistence.scopeForWorld(_world);
    await _persistence.loadScope(scope);
    if (_disposed) return;
    _persistence.applyToWorld(_world, scope);
    unawaited(
      _assets.loadFromDisk().then((_) {
        if (!_disposed) {
          _assets.syncWorld(_world, armies: _snapshot.armies, notify: false);
        }
      }),
    );

    // If opened from a conversation, fly smoothly onto it inside the SAME map!
    final focusArmy = _snapshot.armyByKey(widget.initialFocusThreadKey);
    if (focusArmy != null) {
      _focusAndDeployArmy(focusArmy, instant: true);
    }

    if (mounted) {
      setState(() {});
      _bumpPaint();
    }
    // Immediately hydrate & stream everything inside the active camera viewport first!
    _pumpViewportCachedDeploys(forceSyncSelected: true);
    _scheduleViewportPrefetch(immediate: true);
    // Then politely drain remaining distant historical conversations in background.
    unawaited(_hydrateHistoricalBattlefields());
  }

  /// Synchronously deploys already-cached squads inside the active camera
  /// viewport (0ms for selected/focused army, bounded ~4ms/frame budget so
  /// panning stays locked at 60 FPS).
  void _pumpViewportCachedDeploys({bool forceSyncSelected = false, int budgetMs = 4}) {
    if (_disposed || !mounted || _viewportSize.isEmpty) return;
    final visibleRect = _cam.visibleWorldRect(_viewportSize, margin: 0);
    final prefetchRect = RtsViewportStreamer.computePrefetchRect(visibleRect, _cam.zoom);
    final selectedArmyKey = _world.entityById(_selectedEntityId)?.armyRef?.key;
    final focusKey = _world.focusArmy?.key;

    final candidates = _streamer.collectPriorityArmies(
      world: _world,
      visibleRect: visibleRect,
      prefetchRect: prefetchRect,
      selectedArmyKey: selectedArmyKey,
      focusedArmyKey: focusKey,
      maxResults: 28,
    );
    if (candidates.isEmpty) return;

    final sw = Stopwatch()..start();
    var deployed = 0;
    for (final army in candidates) {
      _streamer.touchWarm(army.key);
      final snap = widget.client.getCachedSnapshot(army.hostId, army.threadId);
      if (snap == null || snap.items.isEmpty) continue;

      final anchor = _world.entityById('army:${army.key}');
      final inScreen = anchor != null && visibleRect.contains(anchor.position);
      final isKeyTarget = army.key == selectedArmyKey || army.key == focusKey;
      final wantFull = isKeyTarget || (_cam.zoom >= 0.55 && inScreen);

      final prevCount = _deployedItemCounts[army.key] ?? 0;
      final alreadyFull = _streamedFullKeys.contains(army.key) ||
          _world.expandedArmyKeys.contains(army.key);
      if (prevCount == snap.items.length && (!wantFull || alreadyFull)) {
        continue;
      }

      _deployedItemCounts[army.key] = snap.items.length;
      if (wantFull) _streamedFullKeys.add(army.key);
      _deployConversation(
        army,
        snap,
        compactHistorical: !wantFull,
        updateFocus: army.key == focusKey,
      );
      deployed++;
      final allowOverBudget = forceSyncSelected && isKeyTarget;
      if (!allowOverBudget && deployed >= 2 && sw.elapsedMilliseconds >= budgetMs) {
        break;
      }
      if (deployed >= 4 && sw.elapsedMilliseconds >= budgetMs) break;
    }

    if (deployed > 0) {
      _bumpPaint();
    }
  }

  /// Schedules viewport-priority RPC prefetching for un-cached armies around
  /// the camera center (concurrency-bounded to avoid network spikes).
  void _scheduleViewportPrefetch({bool immediate = false}) {
    if (_disposed || !mounted || widget.client.demoMode) return;
    _viewportStreamDebounce?.cancel();
    if (immediate) {
      _drainViewportPrefetch();
    } else {
      _viewportStreamDebounce = Timer(
        const Duration(milliseconds: 65),
        _drainViewportPrefetch,
      );
    }
  }

  void _drainViewportPrefetch() {
    if (_disposed || !mounted || widget.client.demoMode || _viewportSize.isEmpty) {
      return;
    }
    _pumpViewportCachedDeploys();
    if (_streamingInFlight.length >= _maxConcurrentViewportFetches) return;

    final visibleRect = _cam.visibleWorldRect(_viewportSize, margin: 0);
    final prefetchRect = RtsViewportStreamer.computePrefetchRect(visibleRect, _cam.zoom);
    final selectedArmyKey = _world.entityById(_selectedEntityId)?.armyRef?.key;
    final focusKey = _world.focusArmy?.key;
    final candidates = _streamer.collectPriorityArmies(
      world: _world,
      visibleRect: visibleRect,
      prefetchRect: prefetchRect,
      selectedArmyKey: selectedArmyKey,
      focusedArmyKey: focusKey,
      maxResults: 24,
    );

    for (final army in candidates) {
      if (_streamingInFlight.length >= _maxConcurrentViewportFetches) break;
      if (_streamingInFlight.contains(army.key) ||
          _arenaFetchAttemptedKeys.contains(army.key)) {
        continue;
      }
      if (widget.client.getCachedSnapshot(army.hostId, army.threadId) != null) {
        continue;
      }
      if (widget.client.transportForHost(army.hostId) ==
          ActiveTransport.disconnected) {
        continue;
      }
      final anchor = _world.entityById('army:${army.key}');
      final inScreen = anchor != null && visibleRect.contains(anchor.position);
      final wantFull = army.key == selectedArmyKey ||
          army.key == focusKey ||
          (_cam.zoom >= 0.55 && inScreen);
      unawaited(_fetchAndStreamArmy(army, wantFull: wantFull));
    }
  }

  Future<void> _fetchAndStreamArmy(BattleArmy army, {required bool wantFull}) async {
    _streamingInFlight.add(army.key);
    _arenaFetchAttemptedKeys.add(army.key);
    _fetchingArenaKeys.add(army.key);
    try {
      final res = await widget.client.request(
        army.hostId,
        'thread.read',
        {'threadId': army.threadId},
      );
      if (_disposed || !mounted) return;
      widget.client.decodeSnapshot(army.hostId, army.threadId, res);
      final snap = widget.client.getCachedSnapshot(army.hostId, army.threadId);
      if (snap != null && snap.items.isNotEmpty) {
        _deployedItemCounts[army.key] = snap.items.length;
        final isFocused = army.key == _world.focusArmy?.key;
        final selectedArmyKey = _world.entityById(_selectedEntityId)?.armyRef?.key;
        final full = wantFull ||
            isFocused ||
            army.key == selectedArmyKey ||
            _world.expandedArmyKeys.contains(army.key);
        if (full) _streamedFullKeys.add(army.key);
        _deployConversation(
          army,
          snap,
          compactHistorical: !full,
          updateFocus: isFocused,
        );
        _bumpPaint();
      }
    } catch (_) {
      // Keep streaming remaining visible sectors even if one thread fails.
    } finally {
      _streamingInFlight.remove(army.key);
      _fetchingArenaKeys.remove(army.key);
      if (!_disposed && mounted) {
        _drainViewportPrefetch();
      }
    }
  }

  void _onCameraMoved({bool immediatePrefetch = false}) {
    final dx = (_cam.x - _lastStreamCamX).abs();
    final dy = (_cam.y - _lastStreamCamY).abs();
    final dz = (_cam.zoom - _lastStreamCamZoom).abs();
    final worldStep = 36.0 / _cam.zoom.clamp(0.15, 2.0);
    final moved = _lastStreamCamX.isNaN || dx > worldStep || dy > worldStep || dz > 0.04;
    if (!moved) return;
    _lastStreamCamX = _cam.x;
    _lastStreamCamY = _cam.y;
    _lastStreamCamZoom = _cam.zoom;
    final gestureIdleMs = DateTime.now().millisecondsSinceEpoch - _lastGestureMs;
    if (immediatePrefetch || gestureIdleMs > 120) {
      _pumpViewportCachedDeploys(budgetMs: 2);
    }
    _scheduleViewportPrefetch(immediate: immediatePrefetch);
  }

  bool _hydratingHistory = false;

  /// Continuous, zero-jank async background loader that expands ALL online
  /// active & historical conversations into inline local battlefields one at
  /// a time with generous frame yields between parses so 60 FPS UI never drops.
  Future<void> _hydrateHistoricalBattlefields() async {
    if (_hydratingHistory || _disposed || widget.client.demoMode) return;
    _hydratingHistory = true;
    try {
      var lastPaintMs = DateTime.now().millisecondsSinceEpoch;
      var dirtySincePaint = false;

      // Keep draining until every online conversation is expanded (or disposed).
      while (!_disposed && mounted) {
        // Yield cleanly while the user is actively dragging/pinching/zooming OR viewport prefetching!
        final gestureIdleMs = DateTime.now().millisecondsSinceEpoch - _lastGestureMs;
        if (gestureIdleMs < 450 || _streamingInFlight.isNotEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          continue;
        }
        final queue = _snapshot.armies.where((a) {
          if (_arenaFetchAttemptedKeys.contains(a.key)) return false;
          if (widget.client.getCachedSnapshot(a.hostId, a.threadId) != null) {
            return false;
          }
          return widget.client.transportForHost(a.hostId) !=
              ActiveTransport.disconnected;
        }).toList();
        if (queue.isEmpty) break;

        queue.sort((a, b) {
          final pa = (a.stance == ArmyStance.fighting ? 1000 : 0) +
              (a.hasPendingPrompt ? 500 : 0) +
              (a.unread ? 200 : 0);
          final pb = (b.stance == ArmyStance.fighting ? 1000 : 0) +
              (b.hasPendingPrompt ? 500 : 0) +
              (b.unread ? 200 : 0);
          if (pa != pb) return pb.compareTo(pa);
          return b.updatedAtMs.compareTo(a.updatedAtMs);
        });

        final army = queue.first;
        _arenaFetchAttemptedKeys.add(army.key);
        try {
          final res = await widget.client.request(
            army.hostId,
            'thread.read',
            {'threadId': army.threadId},
          );
          if (_disposed || !mounted) break;
          // Yield a frame gap BEFORE decoding/building so RPC return spikes never stack!
          await Future<void>.delayed(const Duration(milliseconds: 24));
          if (_disposed || !mounted) break;

          widget.client.decodeSnapshot(army.hostId, army.threadId, res);
          final snap = widget.client.getCachedSnapshot(army.hostId, army.threadId);
          if (snap != null && snap.items.isNotEmpty) {
            // Yield another micro-gap before heavy entity/spatial deployment.
            await Future<void>.delayed(const Duration(milliseconds: 20));
            if (_disposed || !mounted) break;

            final isFocused = army.key == _world.focusArmy?.key;
            final keepFull =
                isFocused || _world.expandedArmyKeys.contains(army.key);
            _deployedItemCounts[army.key] = snap.items.length;
            _deployConversation(
              army,
              snap,
              compactHistorical: !keepFull,
              updateFocus: isFocused,
            );
            dirtySincePaint = true;
          }
        } catch (_) {
          // Skip transient offline/error thread and keep draining smoothly.
        }

        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (dirtySincePaint && nowMs - lastPaintMs >= 320 && !_disposed && mounted) {
          dirtySincePaint = false;
          lastPaintMs = nowMs;
          _bumpPaint();
        }
        // Polite cooldown between historical conversations to keep battery & FPS pristine.
        await Future<void>.delayed(const Duration(milliseconds: 90));
      }

      if (dirtySincePaint && !_disposed && mounted) {
        _bumpPaint();
      }
    } finally {
      _hydratingHistory = false;
    }
  }

  BattleWorldSnapshot _compileSnapshot() {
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

  Future<void> _ensureTerrainBaked() async {
    try {
      await _terrain.ensureBuilt(
        world: _world,
        quality: _settings.quality,
        einkFriendly: _settings.einkFriendly,
      );
      if (!_disposed && mounted) _bumpPaint();
    } catch (_) {}
  }

  List<({String label, ThreadSnapshotData snapshot})> _childSnapshotsFor(
    BattleArmy army,
  ) {
    final out = <({String label, ThreadSnapshotData snapshot})>[];
    for (final childKey in _snapshot.boundChildKeysOf(army.key)) {
      final sep = childKey.indexOf('::');
      if (sep <= 0) continue;
      final cs = widget.client.getCachedSnapshot(
        childKey.substring(0, sep),
        childKey.substring(sep + 2),
      );
      if (cs != null) {
        out.add((label: cs.title.isNotEmpty ? cs.title : childKey, snapshot: cs));
      }
    }
    return out;
  }

  /// Collect active local battle hotspots ordered by combat urgency so the
  /// player can snap straight into live firefights and cycle across all of them.
  List<BattleArmy> _collectHotspotArmies() {
    final liveEnemyKeys = <String>{};
    for (final u in _world.units) {
      if (u.isEnemy && !u.isDying && u.isLiveActive && u.armyRef != null) {
        liveEnemyKeys.add(u.armyRef!.key);
      }
    }

    int urgency(BattleArmy a) {
      final hasLiveEnemy = liveEnemyKeys.contains(a.key);
      final self = _world.entityById('army:${a.key}');
      final lowHp = self != null && self.stats.hpRatio < 0.85;
      if (a.stance == ArmyStance.fighting && hasLiveEnemy && lowHp) return 4;
      if (a.stance == ArmyStance.fighting && hasLiveEnemy) return 3;
      if (a.stance == ArmyStance.fighting) return 2;
      if (a.hasPendingPrompt || a.stance == ArmyStance.waiting) return 1;
      return 0;
    }

    final list = _snapshot.armies.where((a) => urgency(a) > 0).toList();
    list.sort((a, b) {
      final ua = urgency(a);
      final ub = urgency(b);
      if (ua != ub) return ub.compareTo(ua);
      return b.updatedAtMs.compareTo(a.updatedAtMs);
    });
    return list;
  }

  void _jumpHotspot({int step = 1}) {
    final hotspots = _collectHotspotArmies();
    if (hotspots.isEmpty) {
      _audio.play(BattleSfxKind.tap, _settings);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('当前没有正在交战的局部战区'),
            duration: Duration(milliseconds: 1400),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    final selectedArmyKey = _world.entityById(_selectedEntityId)?.armyRef?.key;
    final curIdx = selectedArmyKey == null
        ? -1
        : hotspots.indexWhere((a) => a.key == selectedArmyKey);
    final int nextIdx;
    if (hotspots.length == 1) {
      nextIdx = 0;
    } else if (curIdx >= 0) {
      nextIdx = (curIdx + step) % hotspots.length;
    } else {
      nextIdx = (_hotspotCursor % hotspots.length);
    }
    final normalized = (nextIdx + hotspots.length) % hotspots.length;
    _hotspotCursor = normalized;
    final target = hotspots[normalized];
    _audio.play(BattleSfxKind.radarPing, _settings);
    _focusAndDeployArmy(target, zoom: 1.18);
  }

  /// Lazily deploy a conversation's unique op/artifact/target units **inline**
  /// beside its project base and fly the camera right onto it!
  void _focusAndDeployArmy(
    BattleArmy army, {
    bool instant = false,
    double zoom = 0.92,
  }) {
    final cached = widget.client.getCachedSnapshot(army.hostId, army.threadId);
    Offset? target;
    if (cached != null) {
      target = _deployConversation(army, cached);
      unawaited(
        _ai.extractVerifiedEnemiesForItems(
          armyKey: army.key,
          armyTitle: army.title,
          items: cached.items,
          api: _api,
        ),
      );
    }
    final selfUnit = _world.entityById('army:${army.key}');
    final hq = _world.entityById('hq:${army.townId}');
    final focusPt = target ?? selfUnit?.position ?? hq?.position ?? _world.bounds.center;

    _selectedEntityId = selfUnit?.id ?? hq?.id;
    _followEntityId = null;
    _commandMode = false;
    _cam.focusOn(focusPt.dx, focusPt.dy, targetZoom: zoom);
    if (instant) {
      _cam.step(1.0);
    }
    _didInitialFit = true;
    _streamedFullKeys.add(army.key);
    _pumpViewportCachedDeploys(forceSyncSelected: true);
    _scheduleViewportPrefetch(immediate: true);
    unawaited(_ensureArenaLoaded(army));
    _api.recordEvent(
      verb: 'focus_conversation',
      summary: '已定位「${army.title}」（同一大地图内展开）',
      entityId: _selectedEntityId,
      source: 'ui',
    );
    if (mounted) {
      setState(() {});
      _bumpPaint();
    }
  }

  /// Lazily fetch full conversation snapshot via read-only `thread.read` RPC
  /// and deploy inline into the SAME unified mega-map.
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
      // Keep map running cleanly if offline.
    } finally {
      _fetchingArenaKeys.remove(key);
      if (!_disposed && mounted) {
        final snap = widget.client.getCachedSnapshot(army.hostId, army.threadId);
        if (snap != null) {
          final focusPt = _deployConversation(army, snap);
          _api.recordEvent(
            verb: 'deploy_ops',
            summary: '已内联展开「${army.title}」的作战单位与产物',
            source: 'live',
          );
          if (_world.focusArmy?.key == key) {
            _cam.focusOn(focusPt.dx, focusPt.dy, targetZoom: 0.92);
          }
          setState(() {});
          _bumpPaint();
        }
      }
    }
  }

  void _openDetailsFor(BattleArmy army) {
    final snap = widget.client.getCachedSnapshot(army.hostId, army.threadId);
    final arena = _world.focusArmy?.key == army.key && _world.arenaSnapshot != null
        ? _world.arenaSnapshot!
        : RtsBuilder.buildSkirmish(
            army: army,
            snapshot: snap,
            childSnapshots: _childSnapshotsFor(army),
          ).arenaSnapshot;
    if (arena == null) return;
    _audio.play(BattleSfxKind.tap, _settings);
    showBattlefieldArenaSheet(
      context: context,
      arena: arena,
      loading: _fetchingArenaKeys.contains(army.key),
      onOpenChat: () => _openArmyChat(army),
    );
  }

  void _openArmyChat(BattleArmy army) {
    final thread = widget.client.hosts[army.hostId]?.threads[army.threadId];
    if (thread == null) return;
    _audio.play(BattleSfxKind.confirm, _settings);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(
          client: widget.client,
          thread: thread,
        ),
      ),
    );
  }

  void _openEntityFile(RtsEntity entity) {
    final path = entity.resolvedFilePath;
    final army = entity.armyRef ?? _world.focusArmy;
    if (path == null || army == null) return;
    _audio.play(BattleSfxKind.tap, _settings);
    unawaited(
      showFilePreviewSheet(
        context: context,
        client: widget.client,
        hostId: army.hostId,
        path: path,
        label: entity.displayFullName,
      ),
    );
  }

  void _jumpToEntityChatItem(RtsEntity entity) {
    final army = entity.armyRef ?? _world.focusArmy;
    if (army == null) return;
    final thread = widget.client.hosts[army.hostId]?.threads[army.threadId];
    if (thread == null) return;
    final excerpt = (entity.sourceQuote?.trim().isNotEmpty ?? false)
        ? entity.sourceQuote!.trim()
        : entity.displayFullName;
    _audio.play(BattleSfxKind.confirm, _settings);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(
          client: widget.client,
          thread: thread,
          initialAnchorId: entity.sourceId,
          initialAnchorExcerpt: excerpt,
        ),
      ),
    );
  }

  void _openAssetIndex() {
    _audio.play(BattleSfxKind.tap, _settings);
    _assets.syncWorld(_world, armies: _snapshot.armies, notify: false);
    showRtsAssetIndexSheet(
      context: context,
      index: _assets,
      onRebuild: () {
        final snaps = <String, ThreadSnapshotData>{};
        for (final a in _snapshot.armies) {
          final s = widget.client.getCachedSnapshot(a.hostId, a.threadId);
          if (s != null && s.items.isNotEmpty) snaps[a.key] = s;
        }
        _assets.rebuildFrom(
          world: _world,
          armies: _snapshot.armies,
          blackbox: RtsBlackboxRecorder.instance.recentEntries(limit: 500),
          snapshotsByArmyKey: snaps,
        );
        _audio.play(BattleSfxKind.confirm, _settings);
      },
      onFocusEntity: (entityId, armyKey) {
        final target = _world.entityById(entityId) ??
            (armyKey != null ? _world.entityById('army:$armyKey') : null);
        if (target != null) {
          setState(() {
            _selectedEntityId = target.id;
            _followEntityId = null;
            _commandMode = false;
          });
          _cam.focusOn(target.x, target.y, targetZoom: 1.15);
          _audio.play(BattleSfxKind.selectUnit, _settings);
          _bumpPaint();
        } else if (armyKey != null) {
          final army = _snapshot.armyByKey(armyKey);
          if (army != null) _focusAndDeployArmy(army, zoom: 1.12);
        }
      },
      onOpenFile: (path, armyKey) {
        final army = (armyKey != null ? _snapshot.armyByKey(armyKey) : null) ??
            _world.focusArmy ??
            _snapshot.armies.firstOrNull;
        if (army == null) return;
        _audio.play(BattleSfxKind.tap, _settings);
        unawaited(
          showFilePreviewSheet(
            context: context,
            client: widget.client,
            hostId: army.hostId,
            path: path,
            label: path.split(RegExp(r'[/\\]')).last,
          ),
        );
      },
      onJumpToChatItem: (armyKey, itemId, excerpt) {
        final army = _snapshot.armyByKey(armyKey);
        if (army == null) return;
        final thread = widget.client.hosts[army.hostId]?.threads[army.threadId];
        if (thread == null) return;
        _audio.play(BattleSfxKind.confirm, _settings);
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ChatScreen(
              client: widget.client,
              thread: thread,
              initialAnchorId: itemId,
              initialAnchorExcerpt: excerpt,
            ),
          ),
        );
      },
      onOpenChat: (armyKey) {
        final army = _snapshot.armyByKey(armyKey);
        if (army != null) _openArmyChat(army);
      },
    );
  }

  void _openAiConsole() {
    _audio.play(BattleSfxKind.tap, _settings);
    showRtsAiCommandSheet(
      context: context,
      api: _api,
      ai: _ai,
      recorder: RtsBlackboxRecorder.instance,
      gatewayListenable: _jarvis,
      onOpenJarvisModelSettings: () {
        _audio.play(BattleSfxKind.tap, _settings);
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => JarvisModelSettings(_jarvis),
          ),
        );
      },
      onAfterMutate: () {
        if (!_disposed && mounted) {
          setState(() {});
          _bumpPaint();
        }
      },
    );
  }

  void _scheduleWorldRebuild() {
    if (_disposed) return;
    _rebuildDebounce?.cancel();
    _rebuildDebounce = Timer(const Duration(milliseconds: 450), () {
      if (_disposed || !mounted) return;
      final nextSnap = _compileSnapshot();
      final nextSig = _computeStructuralSig(nextSnap);
      _snapshot = nextSnap;
      if (nextSig == _structuralSig) {
        // Topology unchanged: patch live status, phases & changed snapshots IN PLACE
        // so watched battles NEVER vanish, heal, or teleport across the map!
        _patchWorldInPlace(nextSnap);
        _bumpPaint();
        return;
      }
      _structuralSig = nextSig;
      final prevWorld = _world;
      final nextWorld = _buildUnified(
        focusedArmyKey: prevWorld.focusArmy?.key,
        expandedArmyKeys: prevWorld.expandedArmyKeys,
      );
      RtsBuilder.preserveLiveState(prevWorld, nextWorld);
      _world = nextWorld;
      _persistence.applyToWorld(_world, RtsPersistence.scopeForWorld(_world));
      unawaited(_ensureTerrainBaked());
      setState(() {});
      _bumpPaint();
    });
  }

  void _onSettingsChanged() {
    if (_disposed || !mounted) return;
    if (RtsBlackboxRecorder.instance.enabled !=
        _settings.backgroundRecordingEnabled) {
      unawaited(
        RtsBlackboxRecorder.instance
            .setEnabled(_settings.backgroundRecordingEnabled),
      );
    }
    _labelCache.clear();
    unawaited(_ensureTerrainBaked());
    setState(() {});
    _bumpPaint();
  }

  void _onRecorderChanged() {
    if (_disposed || !mounted) return;
    final enabled = RtsBlackboxRecorder.instance.enabled;
    if (enabled == _lastRecorderEnabled) return;
    _lastRecorderEnabled = enabled;
    setState(() {});
  }

  void _toggleBackgroundRecording() {
    final next = !RtsBlackboxRecorder.instance.enabled;
    _settingsCtrl.update(_settings.copyWith(backgroundRecordingEnabled: next));
    unawaited(RtsBlackboxRecorder.instance.setEnabled(next));
    _audio.play(next ? BattleSfxKind.confirm : BattleSfxKind.tap, _settings);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(next
            ? '后台战斗黑匣子已开启（退出战场仍持续录制）'
            : '后台战斗黑匣子已暂停'),
        duration: const Duration(milliseconds: 1600),
      ),
    );
  }

  void _onThreadEvent(String hostId, String threadId, Map<String, dynamic> ev) {
    if (_disposed || !mounted) return;
    final rawKind = ev['kind']?.toString() ?? '';
    BattleEventKind? kind;
    if (rawKind.contains('prompt')) {
      kind = BattleEventKind.promptAlert;
    } else if (rawKind == 'turn.started') {
      kind = BattleEventKind.turnStart;
    } else if (rawKind == 'turn.completed') {
      kind = BattleEventKind.turnComplete;
    } else if (rawKind.contains('error')) {
      kind = BattleEventKind.error;
    } else if (rawKind == 'item.completed' || rawKind == 'item.started') {
      final item = ev['item'];
      final ik = item is Map ? item['kind']?.toString() ?? '' : '';
      kind = switch (ik) {
        'user' => BattleEventKind.userOrder,
        'reasoning' => BattleEventKind.reasoning,
        'plan' => BattleEventKind.plan,
        'tool' => BattleEventKind.toolStrike,
        'assistant' => BattleEventKind.assistantReply,
        _ => BattleEventKind.toolStrike,
      };
    }
    if (kind == null) return;

    final key = '$hostId::$threadId';
    final army = _snapshot.armyByKey(key);
    String? detailSnippet;
    final rawItem = ev['item'];
    if (rawItem is Map) {
      final rawTitle = (rawItem['title'] ?? rawItem['command'] ?? rawItem['name'] ?? '')
          .toString()
          .trim();
      final det = rawItem['detail']?.toString().trim() ?? '';
      final firstDet = det
          .split(RegExp(r'\r?\n'))
          .map((s) => s.trim())
          .firstWhere((s) => s.isNotEmpty, orElse: () => '');
      if (rawTitle.isEmpty ||
          rawTitle == 'command_execution' ||
          rawTitle == 'dynamic_tool') {
        detailSnippet = firstDet.replaceFirst(RegExp(r'^\$\s*'), '');
      } else {
        detailSnippet = rawTitle;
      }
      if (detailSnippet.isEmpty && rawItem['changes'] is List) {
        final changes = (rawItem['changes'] as List).whereType<Map>().toList();
        if (changes.isNotEmpty) {
          detailSnippet = '改 ${changes.first['path'] ?? ''}'.trim();
        }
      }
    }
    if (army != null) {
      final cachedSnap = widget.client.getCachedSnapshot(army.hostId, army.threadId);
      _world.phaseByArmyKey[army.key] =
          RtsBuilder.inferConversationPhase(army, cachedSnap);
    }
    final sfx = _sim.triggerThreadEvent(
      world: _world,
      armyKey: army?.key ?? key,
      armyTitle: army?.title ?? threadId,
      kind: kind,
      settings: _settings,
      detail: detailSnippet,
    );
    _api.recordEvent(
      verb: 'live_${kind.name}',
      summary: '${army?.title ?? threadId} · ${(detailSnippet != null && detailSnippet.isNotEmpty) ? detailSnippet : (rawKind.isEmpty ? kind.name : rawKind)}',
      entityId: army != null ? 'army:${army.key}' : null,
      source: 'live',
    );
    if (sfx != null) {
      _audio.play(sfx, _settings);
    }
    final rawItemMap = rawItem is Map ? rawItem : null;
    final itemStatus = rawItemMap?['status']?.toString() ?? '';
    final isFailed = kind == BattleEventKind.error ||
        itemStatus == 'failed' ||
        itemStatus == 'error';
    unawaited(
      _ai.scheduleLiveEvent(
        kind: kind,
        armyKey: army?.key ?? key,
        armyTitle: army?.title ?? threadId,
        api: _api,
        commandSnippet: detailSnippet,
        isFailed: isFailed,
      ),
    );
    if (army != null &&
        (kind == BattleEventKind.reasoning ||
            kind == BattleEventKind.error ||
            (kind == BattleEventKind.toolStrike && isFailed))) {
      final cachedSnap = widget.client.getCachedSnapshot(army.hostId, army.threadId);
      if (cachedSnap != null && cachedSnap.items.isNotEmpty) {
        unawaited(
          _ai.extractVerifiedEnemiesForItems(
            armyKey: army.key,
            armyTitle: army.title,
            items: cachedSnap.items,
            api: _api,
          ),
        );
      }
    }
    _bumpPaint();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = state == AppLifecycleState.resumed;
    if (visible == _appVisible) return;
    _appVisible = visible;
    if (visible) {
      _wakeRenderLoop(bump: true);
    } else {
      _idleWakeTimer?.cancel();
      _idleWakeTimer = null;
      _tickerSleeping = false;
      if (_ticker.isActive) _ticker.stop();
      _persistence.saveWorldNow(_world, RtsPersistence.scopeForWorld(_world));
    }
  }

  /// Wakes the VSync ticker immediately after calm-idle sleep (zero latency!).
  void _wakeRenderLoop({bool bump = false}) {
    if (_disposed || !_appVisible) return;
    _idleWakeTimer?.cancel();
    _idleWakeTimer = null;
    _calmFrames = 0;
    if (!_tickerReady) {
      if (bump) _paintTick.value++;
      return;
    }
    if (_tickerSleeping || !_ticker.isActive) {
      _tickerSleeping = false;
      _lastElapsed = Duration.zero;
      _frameAccum = 0;
      _ticker.start();
    }
    if (bump) _paintTick.value++;
  }

  void _sleepRenderLoop({required bool keepBackgroundEconomy}) {
    if (_disposed || !_tickerReady || !_ticker.isActive) return;
    _ticker.stop();
    _tickerSleeping = true;
    _lastElapsed = Duration.zero;
    _frameAccum = 0;
    _idleWakeTimer?.cancel();
    _idleWakeTimer = null;
    if (keepBackgroundEconomy) {
      _scheduleIdleEconomyTimer();
    }
  }

  void _scheduleIdleEconomyTimer() {
    _idleWakeTimer?.cancel();
    // Advance off-screen active/enemy units gently at 0.5 Hz without touching VSync or GPU!
    _idleWakeTimer = Timer(const Duration(seconds: 2), () {
      if (_disposed || !_appVisible || !_tickerSleeping) return;
      final margin = RtsViewportStreamer.overscanMarginForZoom(_cam.zoom) + 120.0;
      final changed = _sim.step(
        rawDt: 0.05,
        world: _world,
        settings: _settings,
        activeViewRect: _viewportSize.isEmpty
            ? null
            : _cam.visibleWorldRect(_viewportSize, margin: margin),
      );
      if (changed || _sim.hasLiveFx || _sim.lastVisibleHasCombat) {
        _wakeRenderLoop(bump: true);
      } else if (_sim.lastHasGlobalActive) {
        _scheduleIdleEconomyTimer();
      }
    });
  }

  void _onTick(Duration elapsed) {
    if (_disposed || !_appVisible) return;
    if (_lastElapsed == Duration.zero) {
      _lastElapsed = elapsed;
      return;
    }
    final rawDt = (elapsed - _lastElapsed).inMicroseconds / 1000000.0;
    _lastElapsed = elapsed;
    if (rawDt <= 0) return;

    final hasFollow = _followEntityId != null;
    final camBusy = _cam.step(rawDt, clampBounds: _world.bounds) || hasFollow;
    if (hasFollow) {
      final followed = _world.entityById(_followEntityId);
      if (followed != null) {
        _cam.focusOn(followed.x, followed.y);
      } else {
        _followEntityId = null;
      }
    }
    if (camBusy) {
      _onCameraMoved();
    }

    final gestureRecent =
        DateTime.now().millisecondsSinceEpoch - _lastGestureMs < 260;
    final boxSelecting = _boxSelectStartWorld != null;
    final hasFx = _sim.hasLiveFx;

    // 4-tier adaptive frame pacing driven by VISIBLE activity (not distant idle bases!):
    //  Tier 1: panning/zooming/selecting/FX/replay  -> full _settings.activeFps (30/45/60)
    //  Tier 2: active combat visible in viewport    -> capped 30 FPS (halves GPU & CPU!)
    //  Tier 3: calm view                            -> _settings.idleFps (4/8/15)
    //  Tier 4: settled calm + pauseWhenIdle         -> 0 Hz ticker sleep!
    final int targetFps;
    if (camBusy || gestureRecent || boxSelecting || hasFx) {
      targetFps = _settings.activeFps;
    } else if (_sim.lastVisibleHasCombat) {
      targetFps = math.min(_settings.activeFps, 30);
    } else {
      targetFps = _settings.idleFps;
    }
    final minFrameInterval = 1.0 / math.max(1, targetFps);
    _frameAccum += rawDt;
    if (_frameAccum < minFrameInterval) return;
    final stepDt = _frameAccum;
    _frameAccum = 0;

    final simMargin =
        RtsViewportStreamer.overscanMarginForZoom(_cam.zoom) + 120.0;
    final visibleChanged = _sim.step(
      rawDt: stepDt,
      world: _world,
      settings: _settings,
      activeViewRect: _viewportSize.isEmpty
          ? null
          : _cam.visibleWorldRect(_viewportSize, margin: simMargin),
    );

    final needPaint = camBusy || visibleChanged || hasFx || boxSelecting;
    if (needPaint) {
      _calmFrames = 0;
      _paintTick.value++;
    } else {
      _calmFrames++;
      if (_settings.pauseWhenIdle &&
          !gestureRecent &&
          !_sim.lastVisibleHasCombat &&
          _calmFrames >= 2) {
        _sleepRenderLoop(keepBackgroundEconomy: _sim.lastHasGlobalActive);
      }
    }
  }

  void _bumpPaint() {
    _wakeRenderLoop(bump: true);
  }

  void _handleTapUp(TapUpDetails d) {
    final worldPt = _cam.screenToWorld(d.localPosition, _viewportSize);
    final hit = _world.hitTest(
      worldPt.dx,
      worldPt.dy,
      extraPadding: 14,
      visibleFilter: _sim.isEntityVisible,
    );
    final selected = _world.entityById(_selectedEntityId);
    final commandedUnits = <RtsEntity>[];
    if (_commandMode) {
      for (final id in _multiSelectedIds) {
        final e = _world.entityById(id);
        if (e != null && e.isUnit && !e.isEnemy && !e.isDying) {
          commandedUnits.add(e);
        }
      }
      if (commandedUnits.isEmpty &&
          selected != null &&
          selected.isUnit &&
          !selected.isEnemy &&
          !selected.isDying) {
        commandedUnits.add(selected);
      }
    }

    if (_commandMode && commandedUnits.isNotEmpty) {
      if (hit != null &&
          commandedUnits.length == 1 &&
          hit.id == commandedUnits.first.id) {
        // Tapping the single commanded unit itself exits continuous maneuver mode.
        _audio.play(BattleSfxKind.tap, _settings);
        setState(() => _commandMode = false);
        _bumpPaint();
        return;
      }
      if (hit != null && !commandedUnits.any((u) => u.id == hit.id)) {
        for (final u in commandedUnits) {
          _sim.issueTargetOrder(u, hit, world: _world);
        }
        _sim.spawnEffectRing(
          hit.x,
          hit.y,
          hit.isEnemy || hit.resourceKind == RtsResourceKind.hostileTarget
              ? const Color(0xFFF87171)
              : (hit.isResource
                  ? const Color(0xFFFBBF24)
                  : const Color(0xFF38BDF8)),
          _settings,
        );
        _api.recordEvent(
          verb: 'target_order',
          summary: commandedUnits.length > 1
              ? '编队 ${commandedUnits.length} 单位锁定「${hit.label}」（持续机动）'
              : '「${commandedUnits.first.label}」锁定「${hit.label}」（持续机动）',
          entityId: commandedUnits.first.id,
          source: 'ui',
        );
      } else {
        for (var i = 0; i < commandedUnits.length; i++) {
          final off = commandedUnits.length > 1 ? _groupSlotOffset(i) : Offset.zero;
          _sim.issueMoveOrder(
            commandedUnits[i],
            worldPt.dx + off.dx,
            worldPt.dy + off.dy,
            _world.bounds,
            world: _world,
          );
        }
        _api.recordEvent(
          verb: 'move_unit',
          summary: commandedUnits.length > 1
              ? '编队调度 ${commandedUnits.length} 单位至 (${worldPt.dx.round()}, ${worldPt.dy.round()})'
              : '调度「${commandedUnits.first.label}」至 (${worldPt.dx.round()}, ${worldPt.dy.round()})（持续机动）',
          entityId: commandedUnits.first.id,
          source: 'ui',
        );
      }
      _audio.play(BattleSfxKind.orderMove, _settings);
      // Stay in continuous command mode until explicitly exited (long-press blank or exit pill)!
      _bumpPaint();
      return;
    }

    if (hit != null) {
      HapticFeedback.selectionClick();
      _audio.play(BattleSfxKind.selectUnit, _settings);
      final autoCommand = hit.isUnit && !hit.isEnemy && !hit.isDying;
      setState(() {
        _selectedEntityId = hit.id;
        _multiSelectedIds = {hit.id};
        _commandMode = autoCommand;
      });
      if (hit.armyRef != null) {
        _pumpViewportCachedDeploys(forceSyncSelected: true);
        _scheduleViewportPrefetch(immediate: true);
      }
      _bumpPaint();
    } else if (_selectedEntityId != null || _multiSelectedIds.isNotEmpty) {
      setState(() {
        _selectedEntityId = null;
        _multiSelectedIds = const <String>{};
        _followEntityId = null;
        _commandMode = false;
      });
      _bumpPaint();
    }
  }

  void _handleLongPress(LongPressStartDetails d) {
    final worldPt = _cam.screenToWorld(d.localPosition, _viewportSize);
    final hit = _world.hitTest(
      worldPt.dx,
      worldPt.dy,
      extraPadding: 18,
      visibleFilter: _sim.isEntityVisible,
    );
    final selected = _world.entityById(_selectedEntityId);

    // 0. Long-press EMPTY space while in command mode OR anything is selected
    //    -> cancel selection (immediately hides unit detail inspector) & exit mode!
    if (hit == null &&
        (_commandMode ||
            _selectedEntityId != null ||
            _multiSelectedIds.isNotEmpty)) {
      HapticFeedback.mediumImpact();
      _audio.play(BattleSfxKind.switchMode, _settings);
      final wasCommandMode = _commandMode;
      setState(() {
        _commandMode = false;
        _selectedEntityId = null;
        _multiSelectedIds = const <String>{};
        _followEntityId = null;
        _boxSelectStartWorld = null;
        _boxSelectEndWorld = null;
      });
      _sim.spawnEffectRing(
        worldPt.dx,
        worldPt.dy,
        const Color(0xFF94A3B8),
        _settings,
        text: wasCommandMode ? '已退出持续机动并取消选中' : '已取消选中',
      );
      _api.recordEvent(
        verb: 'selection_clear',
        summary: wasCommandMode
            ? '长按空白处退出持续机动指令模式并取消选中'
            : '长按空白处取消选中并隐藏详情面板',
        source: 'ui',
      );
      _bumpPaint();
      return;
    }

    // 0b. Nothing selected + long-press EMPTY space -> start Red Alert drag-resize BOX-SELECT!
    if (hit == null && _selectedEntityId == null && _multiSelectedIds.isEmpty) {
      HapticFeedback.mediumImpact();
      _audio.play(BattleSfxKind.selectUnit, _settings);
      setState(() {
        _boxSelectStartWorld = worldPt;
        _boxSelectEndWorld = worldPt;
        _followEntityId = null;
      });
      _bumpPaint();
      return;
    }

    // 1. Long-press any allied unit -> immediately select & enter CONTINUOUS maneuver command mode!
    if (hit != null && hit.isUnit && !hit.isEnemy && !hit.isDying) {
      HapticFeedback.mediumImpact();
      _audio.play(BattleSfxKind.selectUnit, _settings);
      setState(() {
        _arrangeMode = false;
        _selectedEntityId = hit.id;
        _multiSelectedIds = {hit.id};
        _commandMode = true;
      });
      _sim.spawnEffectRing(
        hit.x,
        hit.y,
        const Color(0xFF4ADE80),
        _settings,
        text: '持续机动 · 点地移动/点目标行动',
      );
      _api.recordEvent(
        verb: 'command_mode_enter',
        summary: '长按锁定「${hit.label}」进入持续机动指令模式',
        entityId: hit.id,
        source: 'ui',
      );
      _bumpPaint();
      return;
    }

    // 2. If already in continuous command mode, long-press dispatches target/move while staying active.
    if (_commandMode && selected != null && selected.isUnit) {
      HapticFeedback.mediumImpact();
      if (hit != null && hit.id != selected.id) {
        _sim.issueTargetOrder(selected, hit, world: _world);
        _api.recordEvent(
          verb: 'target_order',
          summary: '「${selected.label}」锁定「${hit.label}」（持续机动）',
          entityId: selected.id,
          source: 'ui',
        );
      } else {
        _sim.issueMoveOrder(selected, worldPt.dx, worldPt.dy, _world.bounds, world: _world);
        _api.recordEvent(
          verb: 'move_unit',
          summary: '调度「${selected.label}」至 (${worldPt.dx.round()}, ${worldPt.dy.round()})（持续机动）',
          entityId: selected.id,
          source: 'ui',
        );
      }
      _audio.play(BattleSfxKind.orderMove, _settings);
      _bumpPaint();
      return;
    }

    // 3. Long-press any other element (building, resource, shared nexus, enemy) -> quick tactical menu!
    if (hit != null && !hit.isDying) {
      HapticFeedback.mediumImpact();
      _audio.play(BattleSfxKind.selectUnit, _settings);
      setState(() {
        _selectedEntityId = hit.id;
        _multiSelectedIds = {hit.id};
        _commandMode = false;
      });
      final ringColor = hit.isEnemy || hit.resourceKind == RtsResourceKind.hostileTarget
          ? const Color(0xFFF43F5E)
          : (hit.isResource
              ? const Color(0xFFFBBF24)
              : const Color(0xFF38BDF8));
      _sim.spawnEffectRing(hit.x, hit.y, ringColor, _settings);
      _bumpPaint();
      _showLongPressEntityMenu(hit);
    }
  }

  void _handleLongPressMoveUpdate(LongPressMoveUpdateDetails d) {
    if (_boxSelectStartWorld == null) return;
    final worldPt = _cam.screenToWorld(d.localPosition, _viewportSize);
    setState(() {
      _boxSelectEndWorld = worldPt;
    });
    _bumpPaint();
  }

  void _handleLongPressEnd(LongPressEndDetails d) {
    final box = _selectionBoxWorld;
    if (box == null) return;
    final norm = Rect.fromLTRB(
      math.min(box.left, box.right),
      math.min(box.top, box.bottom),
      math.max(box.left, box.right),
      math.max(box.top, box.bottom),
    );
    final hits = <RtsEntity>[];
    if (norm.width > 6 || norm.height > 6) {
      final out = <RtsEntity>[];
      _world.queryRectInto(norm, out);
      for (final e in out) {
        if (!e.isUnit || e.isDying || !_sim.isEntityVisible(e)) continue;
        if (norm.contains(e.position)) hits.add(e);
      }
    }
    final allied = hits.where((e) => !e.isEnemy).toList();
    final picked = allied.isNotEmpty ? allied : hits;
    setState(() {
      _boxSelectStartWorld = null;
      _boxSelectEndWorld = null;
      if (picked.isNotEmpty) {
        _multiSelectedIds = picked.map((e) => e.id).toSet();
        _selectedEntityId = picked.first.id;
        _commandMode = allied.isNotEmpty;
      }
    });
    if (picked.isNotEmpty) {
      HapticFeedback.mediumImpact();
      _audio.play(BattleSfxKind.selectUnit, _settings);
      final squadCount = RtsPainter.squadKeysForSelection(
        _world,
        _selectedEntityId,
        _multiSelectedIds,
      ).length;
      _sim.spawnEffectRing(
        norm.center.dx,
        norm.center.dy,
        const Color(0xFF4ADE80),
        _settings,
        text: squadCount > 1
            ? '已框选 ${picked.length} 单位（跨 $squadCount 小队）'
            : '已框选 ${picked.length} 单位',
      );
      _api.recordEvent(
        verb: 'box_select',
        summary: '框选 ${picked.length} 个单位（高亮 $squadCount 个小队）',
        entityId: picked.first.id,
        source: 'ui',
      );
    }
    _bumpPaint();
  }

  void _showLongPressEntityMenu(RtsEntity hit) {
    final isHostile = hit.isEnemy || hit.resourceKind == RtsResourceKind.hostileTarget;
    final focusArmy = hit.armyRef ?? _world.focusArmy;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0E1713),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        Widget actionTile({
          required IconData icon,
          required Color color,
          required String title,
          required String subtitle,
          required VoidCallback onTap,
        }) =>
            ListTile(
              dense: true,
              leading: Icon(icon, color: color, size: 20),
              title: Text(
                title,
                style: TextStyle(
                  color: color,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              subtitle: Text(
                subtitle,
                style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                onTap();
              },
            );

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  child: Text(
                    '长按战术菜单 · ${hit.displayFullName}',
                    style: const TextStyle(
                      color: Color(0xFFFDE047),
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const Divider(color: Color(0xFF22332B), height: 10),
                if (isHostile)
                  actionTile(
                    icon: Icons.gps_fixed_rounded,
                    color: const Color(0xFFF87171),
                    title: '派附近武装集火攻击',
                    subtitle: '调度最近的我方作战单位锁定该目标',
                    onTap: () {
                      final defender = _world.nearestMatching(
                        hit.x,
                        hit.y,
                        (e) =>
                            e.isUnit &&
                            !e.isEnemy &&
                            !e.isDying &&
                            e.stats.attack > 0,
                        maxDist: 2000,
                      );
                      if (defender != null) {
                        _sim.issueTargetOrder(defender, hit, world: _world);
                        _audio.play(BattleSfxKind.orderMove, _settings);
                        setState(() {
                          _selectedEntityId = defender.id;
                          _commandMode = true;
                        });
                        _api.recordEvent(
                          verb: 'attack_target',
                          summary: '长按集火：「${defender.label}」->「${hit.label}」',
                          entityId: defender.id,
                          source: 'ui',
                        );
                        _bumpPaint();
                      }
                    },
                  ),
                if (hit.isResource && !isHostile)
                  actionTile(
                    icon: Icons.precision_manufacturing_rounded,
                    color: const Color(0xFFFBBF24),
                    title: '派最近采矿车前来采集',
                    subtitle: '自动调度采矿车或工程车前往',
                    onTap: () {
                      final worker = _world.nearestMatching(
                        hit.x,
                        hit.y,
                        (e) =>
                            e.isUnit &&
                            !e.isEnemy &&
                            !e.isDying &&
                            (e.unitKind == RtsUnitKind.harvester ||
                                e.unitKind == RtsUnitKind.engineer),
                        maxDist: 2200,
                      );
                      if (worker != null) {
                        _sim.issueTargetOrder(worker, hit, world: _world);
                        _audio.play(BattleSfxKind.orderMove, _settings);
                        setState(() => _selectedEntityId = worker.id);
                        _bumpPaint();
                      }
                    },
                  ),
                if (hit.isBuilding && !hit.isEnemy && hit.stats.hp < hit.stats.maxHp)
                  actionTile(
                    icon: Icons.build_rounded,
                    color: const Color(0xFF4ADE80),
                    title: '抢修该建筑',
                    subtitle: '当前 HP ${hit.stats.hp.round()}/${hit.stats.maxHp.round()}',
                    onTap: () {
                      _api.execute({
                        'cmd': 'repair_structure',
                        'entityId': hit.id,
                      }, source: 'ui');
                      _bumpPaint();
                    },
                  ),
                if (hit.isBuilding && !hit.isEnemy)
                  actionTile(
                    icon: Icons.auto_fix_high_rounded,
                    color: const Color(0xFFFB923C),
                    title: '演练开火 / 火力测试',
                    subtitle: '触发该建筑/防御炮台演练齐射',
                    onTap: () {
                      _sim.triggerDemoSalvo(hit, _world, _settings);
                      _audio.play(BattleSfxKind.sword, _settings);
                      _bumpPaint();
                    },
                  ),
                if (_canSelectLeader(hit))
                  actionTile(
                    icon: Icons.military_tech_rounded,
                    color: const Color(0xFFFEF08A),
                    title: '选中所属领队（对话主车）',
                    subtitle: hit.armyRef!.title,
                    onTap: () => _selectLeaderFor(hit),
                  ),
                if (hit.armyRef != null)
                  actionTile(
                    icon: Icons.zoom_in_map_rounded,
                    color: const Color(0xFF34D399),
                    title: '展开并聚焦该对话局部战场',
                    subtitle: hit.armyRef!.title,
                    onTap: () => _focusAndDeployArmy(hit.armyRef!),
                  ),
                if (hit.resolvedFilePath != null && (hit.armyRef ?? focusArmy) != null)
                  actionTile(
                    icon: Icons.description_outlined,
                    color: const Color(0xFF34D399),
                    title: '直接打开查看文件内容',
                    subtitle: hit.resolvedFilePath!,
                    onTap: () => _openEntityFile(hit),
                  ),
                if (hit.sourceId != null && (hit.armyRef ?? focusArmy) != null)
                  actionTile(
                    icon: Icons.my_location_rounded,
                    color: const Color(0xFFA78BFA),
                    title: '定位到对话中的具体位置',
                    subtitle: '跳转到来源消息并高亮定位',
                    onTap: () => _jumpToEntityChatItem(hit),
                  ),
                actionTile(
                  icon: Icons.open_with_rounded,
                  color: const Color(0xFF38BDF8),
                  title: _arrangeMode ? '退出自由布阵拖拽' : '进入自由布阵拖拽该元素',
                  subtitle: '拖动后自动持久保存位置',
                  onTap: () {
                    setState(() {
                      _arrangeMode = !_arrangeMode;
                      if (_arrangeMode) _commandMode = false;
                    });
                    _bumpPaint();
                  },
                ),
                actionTile(
                  icon: Icons.info_outline_rounded,
                  color: const Color(0xFFCBD5E1),
                  title: '查看超级详情与因果依据',
                  subtitle: '完整数值、来源与所属小队明细',
                  onTap: () => showRtsEntitySuperDetailSheet(
                    context,
                    entity: hit,
                    world: _world,
                    onDemoSalvo: () {
                      _sim.triggerDemoSalvo(hit, _world, _settings);
                      _audio.play(BattleSfxKind.sword, _settings);
                      _bumpPaint();
                    },
                    onEnterSkirmish: hit.armyRef != null
                        ? () => _focusAndDeployArmy(hit.armyRef!)
                        : null,
                    onOpenDetails: focusArmy != null
                        ? () => _openDetailsFor(focusArmy)
                        : null,
                    onOpenChat: focusArmy != null
                        ? () => _openArmyChat(focusArmy)
                        : null,
                    onOpenFile: (hit.resolvedFilePath != null &&
                            (hit.armyRef ?? focusArmy) != null)
                        ? () => _openEntityFile(hit)
                        : null,
                    onJumpToChatItem: (hit.sourceId != null &&
                            (hit.armyRef ?? focusArmy) != null)
                        ? () => _jumpToEntityChatItem(hit)
                        : null,
                    onSelectLeader: _canSelectLeader(hit)
                        ? () => _selectLeaderFor(hit)
                        : null,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _handleDoubleTap() {
    final sel = _world.entityById(_selectedEntityId);
    if (sel != null) {
      _cam.focusOn(sel.x, sel.y, targetZoom: 1.0);
    } else {
      _cam.fitWorld(_world.bounds, _viewportSize, instant: false);
    }
    _audio.play(BattleSfxKind.tap, _settings);
    _bumpPaint();
  }

  void _showAutoArrangeSheet() {
    _audio.play(BattleSfxKind.tap, _settings);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0F1714),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '自动布阵（排布与属性将自动持久保存）',
                  style: TextStyle(
                    color: Color(0xFFFDE047),
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                for (final preset in RtsFormationPreset.values)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      preset == RtsFormationPreset.perimeter
                          ? Icons.shield_rounded
                          : (preset == RtsFormationPreset.parade
                              ? Icons.grid_view_rounded
                              : Icons.restart_alt_rounded),
                      color: preset == RtsFormationPreset.reset
                          ? const Color(0xFFF87171)
                          : const Color(0xFF4ADE80),
                    ),
                    title: Text(
                      preset.label,
                      style: const TextStyle(
                        color: Color(0xFFF1F5F9),
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    subtitle: Text(
                      switch (preset) {
                        RtsFormationPreset.perimeter => '重甲/炮台朝东扇形展开，保护基地核心',
                        RtsFormationPreset.parade => '按兵种整齐列队，适合检阅与盘点',
                        RtsFormationPreset.reset => '清除已保存坐标，恢复默认大地图布局',
                      },
                      style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11.2),
                    ),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      unawaited(_applyFormation(preset));
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _applyFormation(RtsFormationPreset preset) async {
    final scope = RtsPersistence.scopeForWorld(_world);
    if (preset == RtsFormationPreset.reset) {
      await _persistence.clearScope(scope);
      _world = _buildUnified();
      unawaited(_ensureTerrainBaked());
      _audio.play(BattleSfxKind.switchMode, _settings);
    } else {
      RtsPersistence.applyAutoFormation(_world, preset, animate: true);
      await _persistence.saveWorld(_world, scope);
      _audio.play(BattleSfxKind.confirm, _settings);
    }
    _api.recordEvent(
      verb: 'arrange_formation',
      summary: '已应用「${preset.label}」',
      source: 'ui',
    );
    if (mounted) {
      setState(() => _arrangeMode = false);
      _bumpPaint();
    }
  }

  void _selectSessionMode(RtsSessionMode mode) {
    if (mode == _sim.sessionMode) return;
    HapticFeedback.selectionClick();
    if (mode == RtsSessionMode.live) {
      _sim.enterLiveMode();
      _audio.play(BattleSfxKind.switchMode, _settings);
    } else {
      if (_world.maxReplayStep <= 0) return;
      _sim.enterReplayMode(_world, startStep: 0, autoPlay: true);
      _audio.play(BattleSfxKind.confirm, _settings);
    }
    setState(() => _commandMode = false);
    _bumpPaint();
  }

  void _cycleReplaySpeed() {
    const speeds = [0.5, 1.0, 2.0, 4.0];
    final idx = speeds.indexOf(_sim.replaySpeed);
    setState(() => _sim.replaySpeed = speeds[(idx + 1) % speeds.length]);
    _audio.play(BattleSfxKind.tap, _settings);
  }

  void _selectLayout(BattleLayoutMode mode) {
    if (_layoutMode == mode) return;
    _audio.play(BattleSfxKind.switchMode, _settings);
    setState(() {
      _layoutMode = mode;
      _selectedEntityId = null;
      _followEntityId = null;
      _snapshot = _compileSnapshot();
      _world = _buildUnified();
      _persistence.applyToWorld(_world, RtsPersistence.scopeForWorld(_world));
    });
    _cam.fitWorld(_world.bounds, _viewportSize, instant: false);
    unawaited(_ensureTerrainBaked());
    _bumpPaint();
  }

  void _cycleTimeOfDay() {
    final order = BattleTimeOfDay.values;
    final idx = order.indexOf(_settings.timeOfDay);
    _settingsCtrl.update(
      _settings.copyWith(timeOfDay: order[(idx + 1) % order.length]),
    );
    _audio.play(BattleSfxKind.tap, _settings);
  }

  void _openSettings() {
    _audio.play(BattleSfxKind.tap, _settings);
    showBattlefieldSettingsSheet(
      context: context,
      controller: _settingsCtrl,
      onPreviewSfx: (k) => _audio.play(k, _settings),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    widget.client.removeListener(_scheduleWorldRebuild);
    widget.client.removeThreadEventListener(_onThreadEvent);
    _settingsCtrl.removeListener(_onSettingsChanged);
    RtsBlackboxRecorder.instance.removeListener(_onRecorderChanged);
    _assets.detachBlackbox();
    unawaited(_assets.flushToDisk());
    _settingsCtrl.dispose();
    _rebuildDebounce?.cancel();
    _viewportStreamDebounce?.cancel();
    _idleWakeTimer?.cancel();
    _streamer.clear();
    for (final tp in _labelCache.values) {
      tp.dispose();
    }
    _labelCache.clear();
    RtsPainter.clearTransientTextCache();
    _ticker.dispose();
    _paintTick.dispose();
    _terrain.dispose();
    _persistence.saveWorldNow(_world, RtsPersistence.scopeForWorld(_world));
    _audio.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected = _world.entityById(_selectedEntityId);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final focusArmy = _world.focusArmy;
    final isReplay = _sim.sessionMode == RtsSessionMode.replay;
    final minimapBottom = (isReplay
            ? (selected != null ? 260 : 84)
            : (selected != null ? 204 : 22)) +
        bottomInset;

    return Scaffold(
      backgroundColor: const Color(0xFF141D1B),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          _viewportSize = size;
          if (!_didInitialFit && size.width > 0 && size.height > 0) {
            _didInitialFit = true;
            final focusTarget = _snapshot.armyByKey(widget.initialFocusThreadKey);
            if (focusTarget != null) {
              final unit = _world.entityById('army:${focusTarget.key}');
              final hq = _world.entityById('hq:${focusTarget.townId}');
              final pt = unit?.position ?? hq?.position ?? _world.bounds.center;
              _cam.focusOn(pt.dx, pt.dy, targetZoom: 0.9);
              _cam.step(1.0);
            } else {
              _cam.fitWorld(_world.bounds, size, instant: true);
            }
          }

          return Stack(
            children: [
              // 1. Single Gigantic Unified Open-Map Red Alert Canvas
              Positioned.fill(
                child: Listener(
                  onPointerSignal: (event) {
                    if (event is PointerScrollEvent) {
                      final factor = event.scrollDelta.dy > 0 ? 0.88 : 1.14;
                      _cam.zoomAround(factor, event.localPosition, size);
                      _cam.clampTo(_world.bounds);
                      _onCameraMoved();
                      _bumpPaint();
                    }
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: _handleTapUp,
                    onLongPressStart: _handleLongPress,
                    onLongPressMoveUpdate: _handleLongPressMoveUpdate,
                    onLongPressEnd: _handleLongPressEnd,
                    onDoubleTap: _handleDoubleTap,
                    onScaleStart: (d) {
                      _lastGestureMs = DateTime.now().millisecondsSinceEpoch;
                      _lastPanMicros = DateTime.now().microsecondsSinceEpoch;
                      _panVelPx = Offset.zero;
                      _didPinchZoom = false;
                      _cam.stopInertia();
                      _gestureStartZoom = _cam.zoom;
                      _lastFocal = d.localFocalPoint;
                      if (_followEntityId != null) {
                        setState(() => _followEntityId = null);
                      }
                      if (_arrangeMode &&
                          d.pointerCount == 1 &&
                          _sim.sessionMode == RtsSessionMode.live) {
                        final wp = _cam.screenToWorld(d.localFocalPoint, size);
                        final hit = _world.hitTest(
                          wp.dx,
                          wp.dy,
                          extraPadding: 16,
                          visibleFilter: _sim.isEntityVisible,
                        );
                        if (hit != null) {
                          setState(() {
                            _draggingEntityId = hit.id;
                            _selectedEntityId = hit.id;
                          });
                          HapticFeedback.selectionClick();
                        }
                      }
                    },
                    onScaleUpdate: (d) {
                      _lastGestureMs = DateTime.now().millisecondsSinceEpoch;
                      final delta = d.localFocalPoint - _lastFocal;
                      _lastFocal = d.localFocalPoint;
                      if (_draggingEntityId != null && d.pointerCount == 1) {
                        final ent = _world.entityById(_draggingEntityId);
                        if (ent != null) {
                          final wp = _cam.screenToWorld(d.localFocalPoint, size);
                          ent.x = wp.dx.clamp(
                            _world.bounds.left + 24,
                            _world.bounds.right - 24,
                          );
                          ent.y = wp.dy.clamp(
                            _world.bounds.top + 24,
                            _world.bounds.bottom - 24,
                          );
                          ent.patrolCenterX = ent.x;
                          ent.patrolCenterY = ent.y;
                          ent.order = RtsOrderKind.idle;
                          ent.isPlayerOrdered = false;
                          _bumpPaint();
                          return;
                        }
                      }
                      if ((d.scale - 1.0).abs() > 0.015) {
                        _didPinchZoom = true;
                        _panVelPx = Offset.zero;
                        final targetZoom = (_gestureStartZoom * d.scale)
                            .clamp(BattlefieldCamera.minZoom, BattlefieldCamera.maxZoom);
                        _cam.zoomAround(
                          targetZoom / _cam.zoom,
                          d.localFocalPoint,
                          size,
                        );
                      } else {
                        final nowUs = DateTime.now().microsecondsSinceEpoch;
                        final dtUs = nowUs - _lastPanMicros;
                        _lastPanMicros = nowUs;
                        if (dtUs > 1000 && dtUs < 90000) {
                          final dtSec = dtUs / 1000000.0;
                          final inst = delta / dtSec;
                          _panVelPx = Offset(
                            _panVelPx.dx * 0.42 + inst.dx * 0.58,
                            _panVelPx.dy * 0.42 + inst.dy * 0.58,
                          );
                        }
                        _cam.panByScreenDelta(delta);
                      }
                      _cam.clampTo(_world.bounds);
                      _onCameraMoved();
                      _bumpPaint();
                    },
                    onScaleEnd: (d) {
                      if (_draggingEntityId != null) {
                        final ent = _world.entityById(_draggingEntityId);
                        if (ent != null) {
                          if (!_world.moveEntityInSpatial(ent) &&
                              _world.spatialDirty) {
                            _world.rebuildSpatial();
                          }
                          final scope = RtsPersistence.scopeForWorld(_world);
                          _persistence.saveEntity(_world, scope, ent, immediate: true);
                          _audio.play(BattleSfxKind.confirm, _settings);
                        }
                        setState(() => _draggingEntityId = null);
                        _bumpPaint();
                      } else if (!_didPinchZoom) {
                        final rawVel = d.velocity.pixelsPerSecond;
                        final useVel = rawVel.distance > 120.0
                            ? Offset(
                                rawVel.dx * 0.65 + _panVelPx.dx * 0.35,
                                rawVel.dy * 0.65 + _panVelPx.dy * 0.35,
                              )
                            : _panVelPx;
                        _cam.startFling(useVel);
                        _panVelPx = Offset.zero;
                        _bumpPaint();
                      }
                      _pumpViewportCachedDeploys(budgetMs: 4);
                      _scheduleViewportPrefetch(immediate: true);
                    },
                    child: RepaintBoundary(
                      child: CustomPaint(
                        size: size,
                        painter: RtsPainter(
                          world: _world,
                          sim: _sim,
                          camera: _cam,
                          terrain: _terrain,
                          settings: _settings,
                          selectedEntityId: _selectedEntityId,
                          multiSelectedIds: _multiSelectedIds,
                          selectionBoxWorld: _selectionBoxWorld,
                          followEntityId: _followEntityId,
                          labelCache: _labelCache,
                          arrangeMode: _arrangeMode,
                          draggingEntityId: _draggingEntityId,
                          repaint: _paintTick,
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // 2. Top Command Bar + Unified Mode Strip (isolated GPU layer)
              Positioned(
                top: MediaQuery.paddingOf(context).top + 6,
                left: 10,
                right: 10,
                child: RepaintBoundary(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                    RtsTopHudBar(
                      world: _world,
                      isSkirmish: false,
                      sfxEnabled: _settings.sfxEnabled,
                      sessionMode: _sim.sessionMode,
                      replayStep: _sim.replayStep,
                      loadingArena: focusArmy != null &&
                          _fetchingArenaKeys.contains(focusArmy.key),
                      onBack: () => Navigator.of(context).pop(),
                      onToggleSfx: () {
                        final next = !_settings.sfxEnabled;
                        _settingsCtrl.update(_settings.copyWith(sfxEnabled: next));
                        if (next) {
                          _audio.play(BattleSfxKind.confirm, _settings.copyWith(sfxEnabled: true));
                        }
                      },
                      onCycleTime: _cycleTimeOfDay,
                      onFitWorld: () {
                        _cam.fitWorld(_world.bounds, _viewportSize, instant: false);
                        _audio.play(BattleSfxKind.tap, _settings);
                        _bumpPaint();
                      },
                      onOpenSettings: _openSettings,
                    ),
                    const SizedBox(height: 6),
                    Builder(builder: (_) {
                      final hotspots = _collectHotspotArmies();
                      final selKey = selected?.armyRef?.key;
                      final activeIdx = hotspots.isEmpty
                          ? 0
                          : (() {
                              final idx = selKey == null
                                  ? -1
                                  : hotspots.indexWhere((a) => a.key == selKey);
                              return idx >= 0 ? idx : (_hotspotCursor % hotspots.length);
                            })();
                      return RtsModeStrip(
                        unifiedMode: true,
                        isSkirmish: false,
                        layoutMode: _layoutMode,
                        sessionMode: _sim.sessionMode,
                        onSelectLayout: _selectLayout,
                        onSelectSessionMode: _selectSessionMode,
                        onReturnTheater: () {
                          _cam.fitWorld(_world.bounds, _viewportSize, instant: false);
                          _bumpPaint();
                        },
                        onOpenAiConsole: _openAiConsole,
                        onOpenAssetIndex: _openAssetIndex,
                        assetIssueCount: _assets.unresolvedIssueCount,
                        backgroundRecordingEnabled:
                            RtsBlackboxRecorder.instance.enabled,
                        onToggleBackgroundRecording: _toggleBackgroundRecording,
                        onFitAll: () {
                          _cam.fitWorld(_world.bounds, _viewportSize, instant: false);
                          _audio.play(BattleSfxKind.tap, _settings);
                          _bumpPaint();
                        },
                        activeBattleCount: hotspots.length,
                        activeBattleIndex: activeIdx,
                        onJumpNextBattle: () => _jumpHotspot(step: 1),
                        onJumpPrevBattle: () => _jumpHotspot(step: -1),
                        onOpenDetails: () {
                          final army = selected?.armyRef ?? focusArmy ?? _snapshot.armies.firstOrNull;
                          if (army != null) _openDetailsFor(army);
                        },
                        onToggleCommandHint: () {
                          if (selected == null || !selected.isUnit) {
                            final candidate = _world.units.firstWhere(
                              (u) => u.active && _sim.isEntityVisible(u),
                              orElse: () => _world.units.first,
                            );
                            setState(() {
                              _selectedEntityId = candidate.id;
                              _commandMode = true;
                            });
                          } else {
                            setState(() => _commandMode = !_commandMode);
                          }
                          _audio.play(BattleSfxKind.selectUnit, _settings);
                          _bumpPaint();
                        },
                        commandMode: _commandMode,
                        arrangeMode: _arrangeMode,
                        onToggleArrangeMode: () {
                          setState(() {
                            _arrangeMode = !_arrangeMode;
                            if (_arrangeMode) _commandMode = false;
                          });
                          _audio.play(BattleSfxKind.tap, _settings);
                          _bumpPaint();
                        },
                        onAutoArrange: _showAutoArrangeSheet,
                        deduplicatedCount: _world.deduplicatedCount,
                        mergedOpCount: _world.mergedOpCount,
                        hasReplayTimeline: _world.maxReplayStep > 0,
                      );
                    }),
                    Builder(builder: (_) {
                      final phaseArmy = selected?.armyRef ?? focusArmy;
                      if (phaseArmy == null) return const SizedBox.shrink();
                      final phaseInfo = _world.phaseByArmyKey[phaseArmy.key];
                      if (phaseInfo == null) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: RtsPhaseBanner(
                          info: phaseInfo,
                          aiBadgeText: _ai.autoScheduleEnabled
                              ? (_ai.totalAutoActions > 0
                                  ? 'AI ${_ai.totalAutoActions}'
                                  : 'AI就绪')
                              : null,
                          onFocus: () => _focusAndDeployArmy(phaseArmy),
                          onOpenDetails: () => _openDetailsFor(phaseArmy),
                          onOpenChat: () => _openArmyChat(phaseArmy),
                        ),
                      );
                    }),
                  ],
                  ),
                ),
              ),

              // 3. Red Alert Live Radar Minimap (isolated GPU layer)
              if (_settings.showMinimap)
                Positioned(
                  right: 12,
                  bottom: minimapBottom,
                  child: RepaintBoundary(
                    child: RtsMinimapWidget(
                    world: _world,
                    camera: _cam,
                    viewportSize: size,
                    selectedEntityId: _selectedEntityId,
                    visibleFilter: _sim.isEntityVisible,
                    cacheKey: (_sim.sessionMode.index << 20) ^ _sim.replayStep,
                    repaint: _paintTick,
                    onJumpToWorld: (wx, wy) {
                      setState(() => _followEntityId = null);
                      _cam.focusOn(wx, wy);
                      _bumpPaint();
                    },
                  ),
                ),
                ),

              // 3b. Chronological Replay Scrubber Bar
              if (isReplay)
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: (selected != null ? 174 : 10) + bottomInset,
                  child: RtsReplayBar(
                    world: _world,
                    currentStep: _sim.replayStep,
                    playing: _sim.replayPlaying,
                    speed: _sim.replaySpeed,
                    onTogglePlay: () {
                      setState(() {
                        if (_sim.replayStep >= _world.maxReplayStep &&
                            !_sim.replayPlaying) {
                          _sim.seekReplay(_world, 0, _settings);
                        }
                        _sim.replayPlaying = !_sim.replayPlaying;
                      });
                      _audio.play(BattleSfxKind.tap, _settings);
                      _bumpPaint();
                    },
                    onCycleSpeed: _cycleReplaySpeed,
                    onSeek: (step) {
                      _sim.seekReplay(_world, step, _settings);
                      setState(() => _sim.replayPlaying = false);
                      _bumpPaint();
                    },
                    onExitReplay: () => _selectSessionMode(RtsSessionMode.live),
                  ),
                ),

              // 3.8 Active Continuous Maneuver Command Banner
              if (_commandMode && selected != null && selected.isUnit)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 184 + bottomInset,
                  child: Center(
                    child: Material(
                      color: const Color(0xFF0A241A).withValues(alpha: 0.94),
                      borderRadius: BorderRadius.circular(20),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: const Color(0xFF4ADE80),
                            width: 1.2,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFF4ADE80).withValues(alpha: 0.25),
                              blurRadius: 10,
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.near_me_rounded,
                              size: 14,
                              color: Color(0xFF4ADE80),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                _multiSelectedIds.length > 1
                                    ? '持续机动中 · 已框选 ${_multiSelectedIds.length} 单位 · 点地编队 / 长按空白退出'
                                    : '持续机动中 · ${selected.label} · 点地移动 / 长按空白退出',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFFDCFCE7),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            InkWell(
                              onTap: () {
                                setState(() => _commandMode = false);
                                _audio.play(BattleSfxKind.tap, _settings);
                                _bumpPaint();
                              },
                              borderRadius: BorderRadius.circular(14),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF14532D),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: const Text(
                                  '退出',
                                  style: TextStyle(
                                    color: Color(0xFF86EFAC),
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

              // 4. Entity Inspector Card (isolated GPU layer, close button on LEFT)
              if (selected != null)
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: 10 + bottomInset,
                  child: RepaintBoundary(
                    child: RtsEntityInspector(
                    entity: selected,
                    world: _world,
                    isFollowing: _followEntityId == selected.id,
                    isSkirmish: false,
                    commandMode: _commandMode,
                    onToggleFollow: () {
                      setState(() {
                        _followEntityId =
                            _followEntityId == selected.id ? null : selected.id;
                      });
                      _audio.play(BattleSfxKind.tap, _settings);
                    },
                    onToggleCommandMode: () {
                      setState(() => _commandMode = !_commandMode);
                      _audio.play(BattleSfxKind.selectUnit, _settings);
                    },
                    onDemoSalvo: () {
                      _sim.triggerDemoSalvo(selected, _world, _settings);
                      _audio.play(BattleSfxKind.sword, _settings);
                      _bumpPaint();
                    },
                    onClose: () {
                      setState(() {
                        _selectedEntityId = null;
                        _multiSelectedIds = const <String>{};
                        _followEntityId = null;
                        _commandMode = false;
                      });
                      _bumpPaint();
                    },
                    multiSelectedCount: _multiSelectedIds.length,
                    onSelectLeader: _canSelectLeader(selected)
                        ? () => _selectLeaderFor(selected)
                        : null,
                    onEnterSkirmish: selected.armyRef != null
                        ? () => _focusAndDeployArmy(selected.armyRef!)
                        : null,
                    onOpenDetails: (selected.armyRef ?? focusArmy) != null
                        ? () => _openDetailsFor(selected.armyRef ?? focusArmy!)
                        : null,
                    onOpenChat: (selected.armyRef ?? focusArmy) != null
                        ? () => _openArmyChat(selected.armyRef ?? focusArmy!)
                        : null,
                    onOpenFile: (selected.resolvedFilePath != null &&
                            (selected.armyRef ?? focusArmy) != null)
                        ? () => _openEntityFile(selected)
                        : null,
                    onJumpToChatItem: (selected.sourceId != null &&
                            (selected.armyRef ?? focusArmy) != null)
                        ? () => _jumpToEntityChatItem(selected)
                        : null,
                    onDamageEntity: () {
                      _api.execute({
                        'cmd': selected.isBuilding ? 'damage_structure' : 'damage_unit',
                        'entityId': selected.id,
                        'amount': 150,
                      }, source: 'ui');
                      if (_world.entityById(selected.id) == null) {
                        setState(() {
                          _selectedEntityId = null;
                          _multiSelectedIds = const <String>{};
                        });
                      }
                    },
                    onRepairEntity: () {
                      _api.execute({
                        'cmd': selected.isBuilding ? 'repair_structure' : 'repair_unit',
                        'entityId': selected.id,
                      }, source: 'ui');
                    },
                    onDestroyEntity: () {
                      _api.execute({
                        'cmd': selected.isBuilding ? 'destroy_structure' : 'destroy_unit',
                        'entityId': selected.id,
                      }, source: 'ui');
                      setState(() {
                        _selectedEntityId = null;
                        _multiSelectedIds = const <String>{};
                      });
                    },
                  ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
