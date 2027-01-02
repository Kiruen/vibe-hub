import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import '../models/codex_models.dart';
import '../screens/chat_screen.dart';
import '../services/codex_client.dart';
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

/// Stardew-Valley-inspired 2D pixel battlefield visualizing every VibeHub
/// conversation, project, host, AI category, harness, tag, and live activity.
///
/// Built on a zero-dependency micro-engine:
/// - Procedural `PixelAtlas` (`ui.Image`) + single-batch `drawAtlas`.
/// - Pre-baked `TerrainCache` (`ui.Image`) invalidated only on topology change.
/// - Ring-buffer particle & floating-text pools (zero GC pressure).
/// - Adaptive FPS throttling + complete `Ticker` stop when backgrounded.
/// - Optional procedural 8/16-bit WAV SFX with mute toggle & cooldown.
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
  /// Centers camera on that sub-legion while keeping the whole battlefield
  /// freely pannable and zoomable.
  final String? initialFocusThreadKey;

  @override
  State<BattlefieldScreen> createState() => _BattlefieldScreenState();
}

class _BattlefieldScreenState extends State<BattlefieldScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final BattlefieldSettingsController _settingsCtrl =
      BattlefieldSettingsController();
  final BattlefieldCamera _camera = BattlefieldCamera();
  final BattlefieldSimulation _simulation = BattlefieldSimulation();
  final BattlefieldAudio _audio = BattlefieldAudio();
  final TerrainCache _terrain = TerrainCache();
  final Map<int, TextPainter> _labelCache = {};

  PixelAtlas? _atlas;
  late BattleWorldSnapshot _world;
  BattleLayoutMode _layoutMode = BattleLayoutMode.project;
  BattleFilter _filter = const BattleFilter();
  String? _selectedArmyKey;
  String? _selectedTownId;
  bool _inspectorExpanded = true;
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

  BattlefieldSettings get _settings => _settingsCtrl.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _world = _compileWorld(snapInstant: true);
    _simulation.syncWorld(_world, snapInstant: true);
    if (widget.initialFocusThreadKey != null &&
        _world.armyByKey(widget.initialFocusThreadKey) != null) {
      _selectedArmyKey = widget.initialFocusThreadKey;
      // Start with compact pill so user sees the sub-legion & surrounding camp clearly.
      _inspectorExpanded = false;
    }

    widget.client.addListener(_scheduleWorldRebuild);
    widget.client.addThreadEventListener(_onThreadEvent);
    _settingsCtrl.addListener(_onSettingsChanged);

    _ticker = createTicker(_onTick)..start();

    unawaited(_initAsync());
  }

  Future<void> _initAsync() async {
    await _settingsCtrl.load();
    if (_disposed) return;
    if (_settings.defaultLayout != _layoutMode &&
        widget.initialFocusThreadKey == null) {
      _layoutMode = _settings.defaultLayout;
      _world = _compileWorld(snapInstant: true);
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
    } catch (_) {
      // Safe fallback in environments without pixel decoding.
    }
    if (mounted) {
      setState(() {});
      _bumpPaint();
    }
  }

  BattleWorldSnapshot _compileWorld({bool snapInstant = false}) {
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
    final next = _compileWorld(snapInstant: snapInstant);
    _world = next;
    _simulation.syncWorld(next, snapInstant: snapInstant);
    if (_selectedArmyKey != null && next.armyByKey(_selectedArmyKey) == null) {
      _selectedArmyKey = null;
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

    // Adaptive FPS gating: 60fps during motion/battles, low idle fps when calm.
    final needsHighFps = _cameraInteracting ||
        _camera.isAnimating ||
        _simulation.hasLiveFx ||
        _world.stats.fighting > 0 ||
        !_settings.pauseWhenIdle;
    final targetFps = needsHighFps ? _settings.activeFps : _settings.idleFps;
    final minInterval = 1.0 / targetFps;

    _frameAccum += rawDt;
    if (_frameAccum < minInterval * 0.92) return;
    final dt = _frameAccum;
    _frameAccum = 0;

    final camMoved = _camera.step(dt);
    _simulation.step(rawDt: dt, world: _world, settings: _settings);

    if (camMoved ||
        needsHighFps ||
        _settings.showAmbientLife ||
        _simulation.hasLiveFx) {
      _bumpPaint();
    }
  }

  void _bumpPaint() {
    _paintTick.value++;
  }

  void _switchLayout(BattleLayoutMode mode) {
    if (_layoutMode == mode) return;
    HapticFeedback.selectionClick();
    _audio.play(BattleSfxKind.switchMode, _settings);
    setState(() {
      _layoutMode = mode;
      _selectedTownId = null;
    });
    _rebuildWorld(snapInstant: false);
    _camera.fitWorld(_world.worldBounds, _viewportSize, instant: false);
  }

  void _handleCanvasTap(Offset localPos) {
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

    // Fallback: hit-test citadels/towns
    for (final town in _world.towns) {
      final d = (Offset(town.x, town.y) - worldPt).distance;
      if (d <= 38) {
        HapticFeedback.selectionClick();
        _audio.play(BattleSfxKind.confirm, _settings);
        setState(() {
          _selectedArmyKey = null;
          _selectedTownId = town.id;
        });
        _camera.focusOn(town.x, town.y,
            targetZoom: _camera.zoom < 0.85 ? 0.98 : _camera.zoom);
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
    if (widget.initialFocusThreadKey == army.key) {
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
      backgroundColor: const Color(0xFF1D1714),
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
                          '战旗筛选',
                          style: TextStyle(
                            color: Color(0xFFFEF3C7),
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
                            TextStyle(color: Color(0xFFD6C2AE), fontSize: 12)),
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
                      const Text('大陆 (主机)',
                          style: TextStyle(
                              color: Color(0xFFD6C2AE), fontSize: 12)),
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
                      const Text('军团标签',
                          style: TextStyle(
                              color: Color(0xFFD6C2AE), fontSize: 12)),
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
                                  const Color(0xFFF6C94E).withValues(alpha: 0.35),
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

    return Scaffold(
      backgroundColor:
          s.einkFriendly ? Colors.white : const Color(0xFF143547),
      body: LayoutBuilder(
        builder: (context, constraints) {
          _viewportSize = Size(constraints.maxWidth, constraints.maxHeight);
          if (!_didInitialFit && _viewportSize.width > 0) {
            _didInitialFit = true;
            final focusKey = widget.initialFocusThreadKey;
            final focusArmy = _world.armyByKey(focusKey);
            if (focusArmy != null) {
              _camera.fitWorld(_world.worldBounds, _viewportSize, instant: true);
              _camera.x = focusArmy.x;
              _camera.y = focusArmy.y;
              _camera.zoom = 1.42;
              _camera.focusOn(focusArmy.x, focusArmy.y, targetZoom: 1.42);
            } else {
              _camera.fitWorld(_world.worldBounds, _viewportSize, instant: true);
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
                        _camera.zoomAround(
                            factor, event.localPosition, _viewportSize);
                        _camera.clampTo(_world.worldBounds);
                        _bumpPaint();
                      }
                    },
                    child: GestureDetector(
                      onTapUp: (d) => _handleCanvasTap(d.localPosition),
                      onDoubleTapDown: (d) {
                        final pt = _camera.screenToWorld(
                            d.localPosition, _viewportSize);
                        final nextZoom =
                            _camera.zoom < 1.1 ? 1.35 : 0.65;
                        _camera.focusOn(pt.dx, pt.dy, targetZoom: nextZoom);
                        _bumpPaint();
                      },
                      onScaleStart: (d) {
                        _cameraInteracting = true;
                        _gestureStartZoom = _camera.zoom;
                        _lastFocal = d.localFocalPoint;
                      },
                      onScaleUpdate: (d) {
                        final delta = d.localFocalPoint - _lastFocal;
                        _lastFocal = d.localFocalPoint;
                        if (d.scale != 1.0) {
                          final targetZoom = (_gestureStartZoom * d.scale)
                              .clamp(BattlefieldCamera.minZoom,
                                  BattlefieldCamera.maxZoom);
                          final factor = targetZoom / _camera.zoom;
                          _camera.zoomAround(
                              factor, d.localFocalPoint, _viewportSize);
                        }
                        if (delta != Offset.zero) {
                          _camera.panByScreenDelta(delta);
                        }
                        _camera.clampTo(_world.worldBounds);
                        _bumpPaint();
                      },
                      onScaleEnd: (_) {
                        _cameraInteracting = false;
                      },
                      child: AnimatedBuilder(
                        animation: _paintTick,
                        builder: (_, __) => CustomPaint(
                          size: _viewportSize,
                          painter: BattlefieldPainter(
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

              // ---- Top Wooden Command Bar ----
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
                        _buildTopHud(stats, resolvedTime, s),
                        const SizedBox(height: 6),
                        _buildFormationStrip(s),
                      ],
                    ),
                  ),
                ),
              ),

              // ---- Corner Interactive Minimap ----
              if (s.showMinimap && (selectedArmy == null || !_inspectorExpanded))
                Positioned(
                  right: 12,
                  bottom: 16,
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

              // ---- Compact Sub-Legion Focus Pill (when opened from a chat) ----
              if (selectedArmy != null && !_inspectorExpanded)
                Positioned(
                  left: 12,
                  bottom: 16,
                  right: s.showMinimap ? 150 : 12,
                  child: SafeArea(
                    top: false,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: const Color(0xDD1F1814),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: selectedArmy.unitClass.color
                              .withValues(alpha: 0.75),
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
                                      color: Color(0xFFFEF3C7),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    '隶属 ${selectedArmy.projectLabel}集团军 · 点此展开',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFFD6C2AE),
                                      fontSize: 10.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () {
                              _audio.play(BattleSfxKind.tap, _settings);
                              _camera.fitWorld(_world.worldBounds, _viewportSize,
                                  instant: false);
                              _bumpPaint();
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF6C94E),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text(
                                '全局视野',
                                style: TextStyle(
                                  color: Color(0xFF1D1714),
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
              if (s.showBattleTicker &&
                  selectedArmy == null &&
                  _simulation.liveLogs.isNotEmpty)
                Positioned(
                  left: 12,
                  bottom: 16,
                  right: s.showMinimap ? 150 : 12,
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
                          color: const Color(0xCC1E1814),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: const Color(0xFF7C5A3E),
                            width: 1.2,
                          ),
                        ),
                        child: Text(
                          '战报 · ${_simulation.liveLogs.first.armyTitle}：${_simulation.liveLogs.first.label}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFFDE68A),
                            fontSize: 11.5,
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
                    color: Color(0xDD1D1714),
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Text(
                        '当前海图暂无军团，请先连接主机同步会话',
                        style: TextStyle(color: Color(0xFFFEF3C7)),
                      ),
                    ),
                  ),
                ),

              // ---- Selected Army Inspector Card ----
              if (selectedArmy != null && _inspectorExpanded)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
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
                      onFocusTown: () {
                        final town = _world.towns
                            .where((t) => t.id == selectedArmy.townId)
                            .firstOrNull;
                        if (town != null) {
                          _camera.focusOn(town.x, town.y, targetZoom: 0.95);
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
  ) {
    final timeIcon = switch (resolvedTime) {
      BattleTimeOfDay.morning => Icons.wb_sunny_rounded,
      BattleTimeOfDay.dusk => Icons.wb_twilight_rounded,
      _ => Icons.nights_stay_rounded,
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: s.einkFriendly
            ? const Color(0xEEFFFFFF)
            : const Color(0xDD1F1814),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: s.einkFriendly
              ? const Color(0xFF111827)
              : const Color(0xFF7C5A3E),
          width: 1.3,
        ),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: '返回主页',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            padding: EdgeInsets.zero,
            onPressed: () => Navigator.of(context).pop(),
            icon: Icon(
              Icons.arrow_back_rounded,
              size: 20,
              color: s.einkFriendly ? Colors.black : const Color(0xFFFEF3C7),
            ),
          ),
          Expanded(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '像素战场',
                  style: TextStyle(
                    color: s.einkFriendly
                        ? Colors.black
                        : const Color(0xFFF6C94E),
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    '⚔${stats.fighting}  集团军${stats.towns}  军团${stats.armies}',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: s.einkFriendly
                          ? const Color(0xFF374151)
                          : const Color(0xFFE7D9C6),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: s.sfxEnabled ? '关闭声效' : '开启声效',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            padding: EdgeInsets.zero,
            onPressed: _toggleSound,
            icon: Icon(
              s.sfxEnabled ? Icons.volume_up_rounded : Icons.volume_off_rounded,
              size: 18,
              color: s.einkFriendly
                  ? Colors.black
                  : (s.sfxEnabled
                      ? const Color(0xFF4ADE80)
                      : const Color(0xFF9CA3AF)),
            ),
          ),
          IconButton(
            tooltip: '切换昼夜 (${s.timeOfDay.label})',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            padding: EdgeInsets.zero,
            onPressed: _cycleTimeOfDay,
            icon: Icon(
              timeIcon,
              size: 18,
              color: s.einkFriendly ? Colors.black : const Color(0xFFFDE047),
            ),
          ),
          IconButton(
            tooltip: '全图复位',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            padding: EdgeInsets.zero,
            onPressed: () {
              _audio.play(BattleSfxKind.tap, _settings);
              _camera.fitWorld(_world.worldBounds, _viewportSize,
                  instant: false);
              _bumpPaint();
            },
            icon: Icon(
              Icons.center_focus_strong_rounded,
              size: 18,
              color: s.einkFriendly ? Colors.black : const Color(0xFFFEF3C7),
            ),
          ),
          IconButton(
            tooltip: '战场设置',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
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
              color: s.einkFriendly ? Colors.black : const Color(0xFFF6C94E),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFormationStrip(BattlefieldSettings s) {
    return SizedBox(
      height: 30,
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
              setState(() => _filter = _filter.copyWith(
                  onlyFighting: !_filter.onlyFighting));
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
            accent: const Color(0xFFFDE047),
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
        eink ? const Color(0xFF111827) : (accent ?? const Color(0xFFF6C94E));
    final idleBg =
        eink ? const Color(0xEEFFFFFF) : const Color(0xCC1F1814);
    final fg = active
        ? (eink ? Colors.white : const Color(0xFF1D1714))
        : (eink ? Colors.black : const Color(0xFFFEF3C7));
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? activeBg : idleBg,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: active
                ? activeBg
                : (eink
                    ? const Color(0xFF111827)
                    : const Color(0xFF6B5344)),
            width: 1.1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: fg,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
