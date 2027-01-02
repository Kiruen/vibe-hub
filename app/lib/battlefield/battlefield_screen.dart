import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import '../models/codex_models.dart';
import '../screens/chat_screen.dart';
import '../services/codex_client.dart';
import 'battlefield_arena_sheet.dart';
import 'battlefield_audio.dart';
import 'battlefield_camera.dart';
import 'battlefield_mapper.dart';
import 'battlefield_models.dart';
import 'battlefield_settings.dart';
import 'battlefield_settings_sheet.dart';
import 'rts_builder.dart';
import 'rts_models.dart';
import 'rts_painter.dart';
import 'rts_simulation.dart';
import 'rts_terrain.dart';
import 'rts_widgets.dart';

/// **Command & Conquer: Red Alert–style 2D RTS Battlefield** visualizing every
/// VibeHub host, project, conversation, operation, and artifact as independent
/// entities with real numeric stats moving, harvesting, building, patrolling,
/// and fighting across an open continental/valley terrain map.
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
  /// Launches directly into that conversation's open **Red Alert Skirmish**.
  final String? initialFocusThreadKey;

  @override
  State<BattlefieldScreen> createState() => _BattlefieldScreenState();
}

class _BattlefieldScreenState extends State<BattlefieldScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final BattlefieldSettingsController _settingsCtrl =
      BattlefieldSettingsController();
  final BattlefieldCamera _theaterCam = BattlefieldCamera();
  final BattlefieldCamera _skirmishCam = BattlefieldCamera();
  final RtsSimulation _sim = RtsSimulation();
  final BattlefieldAudio _audio = BattlefieldAudio();
  final RtsTerrainCache _terrain = RtsTerrainCache();
  final Map<int, TextPainter> _labelCache = {};

  late BattleWorldSnapshot _snapshot;
  late RtsWorld _theaterWorld;
  RtsWorld? _skirmishWorld;
  bool _isSkirmish = false;
  BattleLayoutMode _layoutMode = BattleLayoutMode.project;
  String? _selectedEntityId;
  String? _followEntityId;
  bool _commandMode = false;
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
  Timer? _rebuildDebounce;
  final Set<String> _fetchingArenaKeys = {};
  final Set<String> _arenaFetchAttemptedKeys = {};

  BattlefieldSettings get _settings => _settingsCtrl.value;
  RtsWorld get _activeWorld =>
      _isSkirmish && _skirmishWorld != null ? _skirmishWorld! : _theaterWorld;
  BattlefieldCamera get _activeCam => _isSkirmish ? _skirmishCam : _theaterCam;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _sim.onSfx = (kind) => _audio.play(kind, _settings);

    _snapshot = _compileSnapshot();
    _theaterWorld = RtsBuilder.buildTheater(_snapshot);

    final focusArmy = _snapshot.armyByKey(widget.initialFocusThreadKey);
    if (focusArmy != null) {
      _enterSkirmish(focusArmy, fitInstant: true, silent: true);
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
      _snapshot = _compileSnapshot();
      _theaterWorld = RtsBuilder.buildTheater(_snapshot);
      _didInitialFit = false;
    }
    await _ensureTerrainBaked();
    if (mounted) {
      setState(() {});
      _bumpPaint();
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

  RtsWorld _compileSkirmish(BattleArmy army) {
    final snap = widget.client.getCachedSnapshot(army.hostId, army.threadId);
    final childSnaps = <({String label, ThreadSnapshotData snapshot})>[];
    for (final childKey in _snapshot.boundChildKeysOf(army.key)) {
      final sep = childKey.indexOf('::');
      if (sep <= 0) continue;
      final chHost = childKey.substring(0, sep);
      final chId = childKey.substring(sep + 2);
      final cs = widget.client.getCachedSnapshot(chHost, chId);
      if (cs != null) {
        childSnaps.add((label: cs.title.isNotEmpty ? cs.title : chId, snapshot: cs));
      }
    }
    return RtsBuilder.buildSkirmish(
      army: army,
      snapshot: snap,
      childSnapshots: childSnaps,
    );
  }

  Future<void> _ensureTerrainBaked() async {
    try {
      await _terrain.ensureBuilt(
        world: _activeWorld,
        quality: _settings.quality,
        einkFriendly: _settings.einkFriendly,
      );
      if (!_disposed && mounted) _bumpPaint();
    } catch (_) {}
  }

  /// Lazily load full conversation snapshot via read-only `thread.read` RPC.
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
      // Keep live skirmish map running cleanly if offline.
    } finally {
      _fetchingArenaKeys.remove(key);
      if (!_disposed && mounted && _isSkirmish && _skirmishWorld?.focusArmy?.key == key) {
        final updated = _compileSkirmish(army);
        _skirmishWorld = updated;
        _sim.resetTransient();
        unawaited(_ensureTerrainBaked());
        setState(() {});
        _bumpPaint();
      }
    }
  }

  void _enterSkirmish(
    BattleArmy army, {
    bool fitInstant = false,
    bool silent = false,
  }) {
    if (!silent) {
      HapticFeedback.selectionClick();
      _audio.play(BattleSfxKind.switchMode, _settings);
    }
    final next = _compileSkirmish(army);
    _skirmishWorld = next;
    _isSkirmish = true;
    _selectedEntityId = 'bld:hq';
    _followEntityId = null;
    _commandMode = false;
    _sim.resetTransient();
    if (_viewportSize.width > 0) {
      _skirmishCam.fitWorld(next.bounds, _viewportSize, instant: fitInstant);
    }
    _didInitialFit = true;
    unawaited(_ensureTerrainBaked());
    unawaited(_ensureArenaLoaded(army));
    if (mounted) {
      setState(() {});
      _bumpPaint();
    }
  }

  void _returnToTheater() {
    HapticFeedback.selectionClick();
    _audio.play(BattleSfxKind.switchMode, _settings);
    _isSkirmish = false;
    _selectedEntityId = null;
    _followEntityId = null;
    _commandMode = false;
    _sim.resetTransient();
    if (_viewportSize.width > 0) {
      _theaterCam.fitWorld(_theaterWorld.bounds, _viewportSize, instant: false);
    }
    unawaited(_ensureTerrainBaked());
    setState(() {});
    _bumpPaint();
  }

  void _openDetailsFor(BattleArmy army) {
    final arena = _isSkirmish && _skirmishWorld?.focusArmy?.key == army.key
        ? _skirmishWorld?.arenaSnapshot
        : _compileSkirmish(army).arenaSnapshot;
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

  void _scheduleWorldRebuild() {
    if (_disposed) return;
    _rebuildDebounce?.cancel();
    _rebuildDebounce = Timer(const Duration(milliseconds: 350), () {
      if (_disposed || !mounted) return;
      _snapshot = _compileSnapshot();
      _theaterWorld = RtsBuilder.buildTheater(_snapshot);
      if (_isSkirmish && _skirmishWorld?.focusArmy != null) {
        final refreshed = _snapshot.armyByKey(_skirmishWorld!.focusArmy!.key);
        if (refreshed != null &&
            _skirmishWorld!.focusArmy!.stance != refreshed.stance) {
          _skirmishWorld = _compileSkirmish(refreshed);
        }
      }
      unawaited(_ensureTerrainBaked());
      setState(() {});
      _bumpPaint();
    });
  }

  void _onSettingsChanged() {
    if (_disposed || !mounted) return;
    _labelCache.clear();
    unawaited(_ensureTerrainBaked());
    setState(() {});
    _bumpPaint();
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
    final sfx = _sim.triggerThreadEvent(
      world: _activeWorld,
      armyKey: army?.key ?? key,
      armyTitle: army?.title ?? threadId,
      kind: kind,
      settings: _settings,
    );
    if (sfx != null) {
      _audio.play(sfx, _settings);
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
    if (_disposed || !_appVisible) return;
    if (_lastElapsed == Duration.zero) {
      _lastElapsed = elapsed;
      return;
    }
    final rawDt = (elapsed - _lastElapsed).inMicroseconds / 1000000.0;
    _lastElapsed = elapsed;
    if (rawDt <= 0) return;

    final hasFollow = _followEntityId != null;
    final camBusy = _activeCam.step(rawDt) || hasFollow;
    if (hasFollow) {
      final followed = _activeWorld.entityById(_followEntityId);
      if (followed != null) {
        _activeCam.focusOn(followed.x, followed.y);
      } else {
        _followEntityId = null;
      }
    }

    final targetFps = (camBusy || _sim.hasLiveFx || _isSkirmish)
        ? _settings.activeFps
        : _settings.idleFps;
    final minFrameInterval = 1.0 / targetFps;
    _frameAccum += rawDt;
    if (_frameAccum < minFrameInterval) return;
    final stepDt = _frameAccum;
    _frameAccum = 0;

    _sim.step(rawDt: stepDt, world: _activeWorld, settings: _settings);
    _bumpPaint();
  }

  void _bumpPaint() {
    _paintTick.value++;
  }

  void _handleTapUp(TapUpDetails d) {
    final worldPt = _activeCam.screenToWorld(d.localPosition, _viewportSize);
    final hit = _activeWorld.hitTest(worldPt.dx, worldPt.dy, extraPadding: 14);
    final selected = _activeWorld.entityById(_selectedEntityId);

    // Interactive Red Alert Command Mode: tap ground or target to command selected unit!
    if (_commandMode && selected != null && selected.isUnit) {
      if (hit != null && hit.id != selected.id) {
        _sim.issueTargetOrder(selected, hit);
        _audio.play(BattleSfxKind.orderMove, _settings);
      } else {
        _sim.issueMoveOrder(selected, worldPt.dx, worldPt.dy, _activeWorld.bounds);
        _audio.play(BattleSfxKind.orderMove, _settings);
      }
      setState(() => _commandMode = false);
      _bumpPaint();
      return;
    }

    if (hit != null) {
      HapticFeedback.selectionClick();
      _audio.play(BattleSfxKind.selectUnit, _settings);
      setState(() {
        _selectedEntityId = hit.id;
        _commandMode = false;
      });
      _bumpPaint();
    } else if (_selectedEntityId != null) {
      setState(() {
        _selectedEntityId = null;
        _followEntityId = null;
        _commandMode = false;
      });
      _bumpPaint();
    }
  }

  void _handleLongPress(LongPressStartDetails d) {
    final selected = _activeWorld.entityById(_selectedEntityId);
    if (selected == null || !selected.isUnit) return;
    final worldPt = _activeCam.screenToWorld(d.localPosition, _viewportSize);
    final hit = _activeWorld.hitTest(worldPt.dx, worldPt.dy, extraPadding: 14);
    HapticFeedback.mediumImpact();
    if (hit != null && hit.id != selected.id) {
      _sim.issueTargetOrder(selected, hit);
    } else {
      _sim.issueMoveOrder(selected, worldPt.dx, worldPt.dy, _activeWorld.bounds);
    }
    _audio.play(BattleSfxKind.orderMove, _settings);
    _bumpPaint();
  }

  void _handleDoubleTap() {
    final sel = _activeWorld.entityById(_selectedEntityId);
    if (sel != null) {
      _activeCam.focusOn(sel.x, sel.y, targetZoom: _isSkirmish ? 1.15 : 1.0);
    } else {
      _activeCam.fitWorld(_activeWorld.bounds, _viewportSize, instant: false);
    }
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
      _theaterWorld = RtsBuilder.buildTheater(_snapshot);
    });
    _theaterCam.fitWorld(_theaterWorld.bounds, _viewportSize, instant: false);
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
    _settingsCtrl.dispose();
    _rebuildDebounce?.cancel();
    _ticker.dispose();
    _paintTick.dispose();
    _terrain.dispose();
    _audio.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected = _activeWorld.entityById(_selectedEntityId);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final focusArmy = _skirmishWorld?.focusArmy;

    return Scaffold(
      backgroundColor: const Color(0xFF141D1B),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          _viewportSize = size;
          if (!_didInitialFit && size.width > 0 && size.height > 0) {
            _didInitialFit = true;
            _activeCam.fitWorld(_activeWorld.bounds, size, instant: true);
          }

          return Stack(
            children: [
              // 1. Unified Open-Map Red Alert Canvas
              Positioned.fill(
                child: Listener(
                  onPointerSignal: (event) {
                    if (event is PointerScrollEvent) {
                      final factor = event.scrollDelta.dy > 0 ? 0.88 : 1.14;
                      _activeCam.zoomAround(factor, event.localPosition, size);
                      _activeCam.clampTo(_activeWorld.bounds);
                      _bumpPaint();
                    }
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: _handleTapUp,
                    onLongPressStart: _handleLongPress,
                    onDoubleTap: _handleDoubleTap,
                    onScaleStart: (d) {
                      _gestureStartZoom = _activeCam.zoom;
                      _lastFocal = d.localFocalPoint;
                      if (_followEntityId != null) {
                        setState(() => _followEntityId = null);
                      }
                    },
                    onScaleUpdate: (d) {
                      final delta = d.localFocalPoint - _lastFocal;
                      _lastFocal = d.localFocalPoint;
                      if ((d.scale - 1.0).abs() > 0.015) {
                        final targetZoom = (_gestureStartZoom * d.scale)
                            .clamp(BattlefieldCamera.minZoom, BattlefieldCamera.maxZoom);
                        _activeCam.zoomAround(
                          targetZoom / _activeCam.zoom,
                          d.localFocalPoint,
                          size,
                        );
                      } else {
                        _activeCam.panByScreenDelta(delta);
                      }
                      _activeCam.clampTo(_activeWorld.bounds);
                      _bumpPaint();
                    },
                    child: CustomPaint(
                      size: size,
                      painter: RtsPainter(
                        world: _activeWorld,
                        sim: _sim,
                        camera: _activeCam,
                        terrain: _terrain,
                        settings: _settings,
                        selectedEntityId: _selectedEntityId,
                        followEntityId: _followEntityId,
                        labelCache: _labelCache,
                        repaint: _paintTick,
                      ),
                    ),
                  ),
                ),
              ),

              // 2. Top Command Bar + Mode Strip
              Positioned(
                top: MediaQuery.paddingOf(context).top + 6,
                left: 10,
                right: 10,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RtsTopHudBar(
                      world: _activeWorld,
                      isSkirmish: _isSkirmish,
                      sfxEnabled: _settings.sfxEnabled,
                      loadingArena: focusArmy != null &&
                          _fetchingArenaKeys.contains(focusArmy.key),
                      onBack: () {
                        if (_isSkirmish && widget.initialFocusThreadKey == null) {
                          _returnToTheater();
                        } else {
                          Navigator.of(context).pop();
                        }
                      },
                      onToggleSfx: () {
                        final next = !_settings.sfxEnabled;
                        _settingsCtrl.update(_settings.copyWith(sfxEnabled: next));
                        if (next) _audio.play(BattleSfxKind.confirm, _settings.copyWith(sfxEnabled: true));
                      },
                      onCycleTime: _cycleTimeOfDay,
                      onFitWorld: () {
                        _activeCam.fitWorld(_activeWorld.bounds, _viewportSize, instant: false);
                        _audio.play(BattleSfxKind.tap, _settings);
                      },
                      onOpenSettings: _openSettings,
                    ),
                    const SizedBox(height: 6),
                    RtsModeStrip(
                      isSkirmish: _isSkirmish,
                      layoutMode: _layoutMode,
                      onSelectLayout: _selectLayout,
                      onReturnTheater: _returnToTheater,
                      onOpenDetails: () {
                        if (focusArmy != null) _openDetailsFor(focusArmy);
                      },
                      onToggleCommandHint: () {
                        if (selected == null || !selected.isUnit) {
                          // Auto-select a lively mobile unit if none is selected
                          final candidate = _activeWorld.units.firstWhere(
                            (u) => u.active,
                            orElse: () => _activeWorld.units.first,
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
                      deduplicatedCount: _theaterWorld.deduplicatedCount,
                    ),
                  ],
                ),
              ),

              // 3. Red Alert Live Radar Minimap (above bottom inspector)
              if (_settings.showMinimap)
                Positioned(
                  right: 12,
                  bottom: (selected != null ? 178 : 22) + bottomInset,
                  child: RtsMinimapWidget(
                    world: _activeWorld,
                    camera: _activeCam,
                    viewportSize: size,
                    selectedEntityId: _selectedEntityId,
                    repaint: _paintTick,
                    onJumpToWorld: (wx, wy) {
                      setState(() => _followEntityId = null);
                      _activeCam.focusOn(wx, wy);
                      _bumpPaint();
                    },
                  ),
                ),

              // 4. Entity Inspector Card (when any building / unit / resource selected)
              if (selected != null)
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: 10 + bottomInset,
                  child: RtsEntityInspector(
                    entity: selected,
                    isFollowing: _followEntityId == selected.id,
                    isSkirmish: _isSkirmish,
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
                      _sim.triggerDemoSalvo(selected, _activeWorld, _settings);
                      _audio.play(BattleSfxKind.sword, _settings);
                      _bumpPaint();
                    },
                    onClose: () {
                      setState(() {
                        _selectedEntityId = null;
                        _followEntityId = null;
                        _commandMode = false;
                      });
                      _bumpPaint();
                    },
                    onEnterSkirmish: selected.armyRef != null
                        ? () => _enterSkirmish(selected.armyRef!)
                        : null,
                    onOpenDetails: (selected.armyRef ?? focusArmy) != null
                        ? () => _openDetailsFor(selected.armyRef ?? focusArmy!)
                        : null,
                    onOpenChat: (selected.armyRef ?? focusArmy) != null
                        ? () => _openArmyChat(selected.armyRef ?? focusArmy!)
                        : null,
                  ),
                ),

              // 5. Subtle floating hint pill when nothing is selected in Skirmish
              if (selected == null && _isSkirmish && focusArmy != null)
                Positioned(
                  left: 12,
                  right: 140,
                  bottom: 14 + bottomInset,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0E1713).withValues(alpha: 0.88),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF33473A)),
                    ),
                    child: Text(
                      '点选建筑/单位/矿脉查看属性 · 长按地面发令机动',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFFCBD5E1),
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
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
