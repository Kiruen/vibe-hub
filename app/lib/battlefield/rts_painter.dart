import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'battlefield_camera.dart';
import 'battlefield_models.dart';
import 'battlefield_settings.dart';
import 'rts_models.dart';
import 'rts_simulation.dart';
import 'rts_terrain.dart';
import 'rts_viewport_streamer.dart';

/// Ultra-fast procedural **Red Alert 2 2D RTS Painter**.
///
/// Renders:
/// 1. Pre-baked open terrain bitmap (`RtsTerrainCache`) in ONE GPU draw call.
/// 2. Persistent scorched craters & fading tank tread tracks.
/// 3. Selection corner brackets, weapon range ring, and live order waypoint line.
/// 4. Y-sorted Red Alert buildings (with rotating radar dishes & turrets!),
///    mineral/gem/intel/construction-site objectives, and moving multi-unit
///    RTS vehicles/aircraft/infantry squads ("一堆小人").
/// 5. Crisp unit HP bars, Harvester cargo bars, Construction progress bars,
///    and veterancy chevrons.
/// 6. Parabolic artillery shells with ground shadows, rockets, welding beams,
///    blue recon scan pulses, explosions, smoke, and floating combat numbers.
/// 7. Priority anti-overlap labels (only HQ / selected / key objectives).
class RtsPainter extends CustomPainter {
  RtsPainter({
    required this.world,
    required this.sim,
    required this.camera,
    required this.terrain,
    required this.settings,
    required this.selectedEntityId,
    required this.followEntityId,
    required this.labelCache,
    this.multiSelectedIds = const <String>{},
    this.selectionBoxWorld,
    this.arrangeMode = false,
    this.draggingEntityId,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final RtsWorld world;
  final RtsSimulation sim;
  final BattlefieldCamera camera;
  final RtsTerrainCache terrain;
  final BattlefieldSettings settings;
  final String? selectedEntityId;
  final Set<String> multiSelectedIds;
  final Rect? selectionBoxWorld;
  final String? followEntityId;
  final Map<int, TextPainter> labelCache;
  final bool arrangeMode;
  final String? draggingEntityId;

  // Reusable zero-allocation Paint / Path / Scratch containers for locked 60 FPS!
  static final Paint _fill = Paint()..style = PaintingStyle.fill;
  static final Paint _stroke = Paint()..style = PaintingStyle.stroke;
  static final Paint _line = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  static final Paint _imgPaint = Paint()..filterQuality = FilterQuality.low;
  static final Paint _alphaLayerPaint = Paint();
  static final Path _bunkerHex = Path()
    ..moveTo(-12, -14)
    ..lineTo(12, -14)
    ..lineTo(18, -6)
    ..lineTo(18, 6)
    ..lineTo(12, 14)
    ..lineTo(-12, 14)
    ..lineTo(-18, 6)
    ..lineTo(-18, -6)
    ..close();
  static final Path _destroyerHull = Path()
    ..moveTo(20, 0)
    ..lineTo(10, -8)
    ..lineTo(-16, -8)
    ..lineTo(-18, -4)
    ..lineTo(-18, 4)
    ..lineTo(-16, 8)
    ..lineTo(10, 8)
    ..close();
  static final List<RtsEntity> _visibleScratch = [];
  static final List<RtsEntity> _groundScratch = [];
  static final List<RtsEntity> _airScratch = [];
  static final List<RtsEntity> _dimGroundScratch = [];
  static final List<RtsEntity> _hiGroundScratch = [];
  static final List<RtsEntity> _dimAirScratch = [];
  static final List<RtsEntity> _hiAirScratch = [];
  static final List<RtsEntity> _labelCandScratch = [];
  static final List<Rect> _placedScratch = [];
  static final Map<int, TextPainter> _floatTextCache = {};

  static final RegExp _inlLocalPrefix = RegExp(r':(op|art|tgt|enemy|mon|unit|bldg|res):');

  /// Resolve the owning conversation squad key for ANY selected unit/entity.
  static String? squadKeyForEntity(RtsEntity? e) {
    if (e == null) return null;
    final refKey = e.armyRef?.key;
    if (refKey != null && refKey.isNotEmpty) return refKey;
    if (e.id.startsWith('army:')) {
      final tail = e.id.substring(5);
      return tail.isEmpty ? null : tail;
    }
    if (e.id.startsWith('inl:')) {
      final body = e.id.substring(4);
      final m = _inlLocalPrefix.firstMatch(body);
      if (m != null && m.start > 0) return body.substring(0, m.start);
      final sep = body.lastIndexOf(':');
      if (sep > 0) return body.substring(0, sep);
      return body.isEmpty ? null : body;
    }
    return null;
  }

  /// True when [e] belongs to the same conversation squad as [selected],
  /// including its MCV, inline op units, local resources/enemies, owned
  /// monuments, and any cross-conversation shared `gfile:` node touching it.
  static bool isEntityInSelectedSquad(
    RtsEntity e,
    RtsEntity? selected, {
    String? cachedSquadKey,
  }) {
    if (selected == null) return false;
    if (e.id == selected.id) return true;
    final key = cachedSquadKey ?? squadKeyForEntity(selected);
    if (key == null || key.isEmpty) return false;
    if (e.id == 'army:$key') return true;
    if (e.id.startsWith('inl:$key:')) return true;
    if (e.armyRef?.key == key) return true;
    if (e.id.startsWith('gfile:') && e.detail.contains(key)) return true;
    return false;
  }

  /// Compute the set of all owning squad keys touched by [selectedEntityId] and
  /// [multiSelectedIds]. Returns an empty set when nothing is selected.
  static Set<String> squadKeysForSelection(
    RtsWorld world,
    String? selectedEntityId,
    Set<String> multiSelectedIds,
  ) {
    final keys = <String>{};
    if (selectedEntityId != null) {
      final k = squadKeyForEntity(world.entityById(selectedEntityId));
      if (k != null && k.isNotEmpty) keys.add(k);
    }
    for (final id in multiSelectedIds) {
      final k = squadKeyForEntity(world.entityById(id));
      if (k != null && k.isNotEmpty) keys.add(k);
    }
    return keys;
  }

  /// True when [e] belongs to ANY squad in [squadKeys] (or is explicitly selected).
  static bool isEntityInAnySquad(
    RtsEntity e,
    Set<String> squadKeys, {
    String? selectedEntityId,
    Set<String> multiSelectedIds = const <String>{},
  }) {
    if (e.id == selectedEntityId || multiSelectedIds.contains(e.id)) return true;
    if (squadKeys.isEmpty) return false;
    final refKey = e.armyRef?.key;
    if (refKey != null && squadKeys.contains(refKey)) return true;
    if (e.id.startsWith('army:')) {
      return squadKeys.contains(e.id.substring(5));
    }
    if (e.id.startsWith('inl:')) {
      final body = e.id.substring(4);
      final m = _inlLocalPrefix.firstMatch(body);
      final k = m != null && m.start > 0
          ? body.substring(0, m.start)
          : (() {
              final sep = body.lastIndexOf(':');
              return sep > 0 ? body.substring(0, sep) : body;
            })();
      return squadKeys.contains(k);
    }
    if (e.id.startsWith('gfile:')) {
      for (final k in squadKeys) {
        if (e.detail.contains(k)) return true;
      }
    }
    return false;
  }

  bool _isExplicitlySelected(String id) =>
      id == selectedEntityId || multiSelectedIds.contains(id);

  @override
  void paint(Canvas canvas, Size size) {
    final timeMode = settings.timeOfDay.resolve(DateTime.now());
    final bgColor = settings.einkFriendly
        ? const Color(0xFFE5E7EB)
        : switch (timeMode) {
            BattleTimeOfDay.night => const Color(0xFF141D1B),
            BattleTimeOfDay.dusk => const Color(0xFF21241E),
            _ => const Color(0xFF1E2920),
          };
    _fill.color = bgColor;
    canvas.drawRect(Offset.zero & size, _fill);

    canvas.save();
    canvas.translate(size.width * 0.5, size.height * 0.5);
    canvas.scale(camera.zoom, camera.zoom);
    canvas.translate(-camera.x, -camera.y);

    final screenWorld = camera.visibleWorldRect(size, margin: 0);
    final cull = RtsViewportStreamer.computeCullingRects(screenWorld, camera.zoom);
    final visible = cull.outer;
    final spriteAlpha = RtsViewportStreamer.spriteLodAlpha(camera.zoom);
    final detailAlpha = RtsViewportStreamer.detailLodAlpha(camera.zoom);

    // 1. Pre-baked open Red Alert terrain
    final img = terrain.image;
    if (img != null) {
      final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
      canvas.drawImageRect(img, src, terrain.worldBounds, _imgPaint);
    } else {
      _fill.color = const Color(0xFF3E4D31);
      canvas.drawRect(world.bounds, _fill);
    }

    // 2. Tank tread tracks & blast craters
    if (sim.tracks.isNotEmpty || sim.craters.isNotEmpty) {
      _drawTracksAndCraters(canvas, visible);
    }

    // 2b. Subtle Red Alert placement grid when in peacetime arrange mode!
    if (arrangeMode) {
      final gp = Paint()
        ..color = const Color(0xFF4ADE80).withValues(alpha: 0.22)
        ..strokeWidth = 0.9;
      const step = 32.0;
      final minX = (visible.left / step).floor() * step;
      final minY = (visible.top / step).floor() * step;
      for (var gx = minX; gx <= visible.right; gx += step) {
        canvas.drawLine(Offset(gx, visible.top), Offset(gx, visible.bottom), gp);
      }
      for (var gy = minY; gy <= visible.bottom; gy += step) {
        canvas.drawLine(Offset(visible.left, gy), Offset(visible.right, gy), gp);
      }
      if (draggingEntityId != null) {
        final de = world.entityById(draggingEntityId);
        if (de != null) {
          canvas.drawCircle(
            de.position,
            de.radius + 14,
            Paint()
              ..color = const Color(0xFFFDE047).withValues(alpha: 0.22)
              ..style = PaintingStyle.fill,
          );
          canvas.drawCircle(
            de.position,
            de.radius + 14,
            Paint()
              ..color = const Color(0xFFFDE047).withValues(alpha: 0.9)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.0,
          );
        }
      }
    }

    // 3. Selected entity range ring & order waypoint line (supports single + multi-select!)
    final selected = world.entityById(selectedEntityId);
    final selectedSquadKeys = squadKeysForSelection(world, selectedEntityId, multiSelectedIds);
    final hasSquadSpotlight = selectedSquadKeys.isNotEmpty || multiSelectedIds.isNotEmpty || selected != null;
    if (selected != null && sim.isEntityVisible(selected)) {
      _drawSelectionUnderlay(canvas, selected);
    }
    if (multiSelectedIds.length > 1) {
      for (final id in multiSelectedIds) {
        if (id == selectedEntityId) continue;
        final me = world.entityById(id);
        if (me != null && sim.isEntityVisible(me)) {
          _drawSelectionUnderlay(canvas, me);
        }
      }
    }

    // 4. Interactive ground command pulses (green move chevron / red attack reticle)
    _drawGroundPulses(canvas);

    // 5. Gather visible entities into reusable scratch lists & Y-sort (zero GC!)
    world.queryRectInto(visible, _visibleScratch);
    final replayBeatId = sim.currentReplayEntityId(world);
    _groundScratch.clear();
    _airScratch.clear();
    for (var i = 0; i < _visibleScratch.length; i++) {
      final e = _visibleScratch[i];
      if (!sim.isEntityVisible(e)) continue;
      if (e.isAir) {
        _airScratch.add(e);
      } else {
        _groundScratch.add(e);
      }
    }
    _groundScratch.sort((a, b) => a.y.compareTo(b.y));
    _airScratch.sort((a, b) => a.y.compareTo(b.y));
    final visibleEntities = _visibleScratch;
    final groundItems = _groundScratch;
    final airItems = _airScratch;

    final isStrategic = detailAlpha < 0.5;
    final isPureStrategicDots = spriteAlpha <= 0.02;
    final isCrossfadingLod = spriteAlpha > 0.02 && spriteAlpha < 0.98;

    void drawStrategicDotLayer(double dotAlpha) {
      if (dotAlpha <= 0.02) return;
      for (var i = 0; i < groundItems.length; i++) {
        final e = groundItems[i];
        final edgeA = RtsViewportStreamer.computeEntityFadeAlpha(e, cull.inner, cull.outer);
        final isExp = _isExplicitlySelected(e.id);
        final inSquad = hasSquadSpotlight &&
            isEntityInAnySquad(
              e,
              selectedSquadKeys,
              selectedEntityId: selectedEntityId,
              multiSelectedIds: multiSelectedIds,
            );
        final dimMul = hasSquadSpotlight && !inSquad ? 0.28 : 1.0;
        final a = edgeA * dotAlpha * dimMul;
        if (a <= 0.02) continue;
        if (isExp) {
          _fill.color = const Color(0xFF22D3EE).withValues(alpha: 0.42 * edgeA * dotAlpha);
          canvas.drawCircle(e.position, (e.isBuilding ? e.radius * 1.75 : 22.0), _fill);
          _stroke
            ..color = const Color(0xFFFEF08A).withValues(alpha: 0.95 * edgeA * dotAlpha)
            ..strokeWidth = 2.6;
          canvas.drawCircle(e.position, (e.isBuilding ? e.radius * 1.55 : 18.0), _stroke);
        } else if (inSquad) {
          final haloCol = e.isEnemy
              ? const Color(0xFFFDA4AF)
              : (e.id.startsWith('gfile:') ? const Color(0xFF67E8F9) : const Color(0xFFFEF08A));
          _fill.color = haloCol.withValues(alpha: 0.34 * edgeA * dotAlpha);
          canvas.drawCircle(e.position, (e.isBuilding ? e.radius * 1.45 : 16.5), _fill);
        }
        if (e.isBuilding) {
          final baseCol = isExp
              ? const Color(0xFF4ADE80)
              : (inSquad ? Color.lerp(e.teamColor, Colors.white, 0.28)! : e.teamColor);
          _fill.color = a >= 0.98 ? baseCol : baseCol.withValues(alpha: baseCol.a * a);
          final rw = inSquad ? e.radius * 2.15 : e.radius * 1.9;
          final rh = inSquad ? e.radius * 1.85 : e.radius * 1.6;
          canvas.drawRect(
            Rect.fromCenter(center: e.position, width: rw, height: rh),
            _fill,
          );
          if (isExp) {
            canvas.save();
            canvas.translate(e.x, e.y);
            _drawSelectionBrackets(canvas, e.radius * 1.45, const Color(0xFFFEF08A));
            canvas.restore();
          }
        } else if (e.isResource) {
          final baseCol = inSquad ? Color.lerp(e.teamColor, Colors.white, 0.32)! : e.teamColor;
          _fill.color = a >= 0.98 ? baseCol : baseCol.withValues(alpha: baseCol.a * a);
          final sz = inSquad ? 22.0 : 18.0;
          canvas.drawRect(
            Rect.fromCenter(center: e.position, width: sz, height: sz),
            _fill,
          );
        } else {
          final rawCol = e.hasPendingPrompt
              ? const Color(0xFFFBBF24)
              : (e.isLiveActive ? const Color(0xFF4ADE80) : e.teamColor);
          final baseCol = isExp
              ? Color.lerp(rawCol, const Color(0xFFFEF08A), 0.45)!
              : (inSquad ? Color.lerp(rawCol, Colors.white, 0.30)! : rawCol);
          _fill.color = a >= 0.98 ? baseCol : baseCol.withValues(alpha: baseCol.a * a);
          canvas.drawCircle(
            e.position,
            isExp ? 17 : (inSquad ? 13 : 10),
            _fill,
          );
        }
      }
      for (var i = 0; i < airItems.length; i++) {
        final e = airItems[i];
        final edgeA = RtsViewportStreamer.computeEntityFadeAlpha(e, cull.inner, cull.outer);
        final isExp = _isExplicitlySelected(e.id);
        final inSquad = hasSquadSpotlight &&
            isEntityInAnySquad(
              e,
              selectedSquadKeys,
              selectedEntityId: selectedEntityId,
              multiSelectedIds: multiSelectedIds,
            );
        final dimMul = hasSquadSpotlight && !inSquad ? 0.28 : 1.0;
        final a = edgeA * dotAlpha * dimMul;
        if (a <= 0.02) continue;
        if (isExp) {
          _fill.color = const Color(0xFF22D3EE).withValues(alpha: 0.42 * edgeA * dotAlpha);
          canvas.drawCircle(e.position, 22.0, _fill);
          _stroke
            ..color = const Color(0xFFFEF08A).withValues(alpha: 0.95 * edgeA * dotAlpha)
            ..strokeWidth = 2.6;
          canvas.drawCircle(e.position, 18.0, _stroke);
        } else if (inSquad) {
          final haloCol = e.isEnemy ? const Color(0xFFFDA4AF) : const Color(0xFFFEF08A);
          _fill.color = haloCol.withValues(alpha: 0.34 * edgeA * dotAlpha);
          canvas.drawCircle(e.position, 17.5, _fill);
        }
        final rawCol = e.isLiveActive ? const Color(0xFF22D3EE) : e.teamColor;
        final baseCol = isExp
            ? Color.lerp(rawCol, const Color(0xFFFEF08A), 0.45)!
            : (inSquad ? Color.lerp(rawCol, Colors.white, 0.30)! : rawCol);
        _fill.color = a >= 0.98 ? baseCol : baseCol.withValues(alpha: baseCol.a * a);
        canvas.drawCircle(
          e.position,
          isExp ? 17 : (inSquad ? 13.5 : 11),
          _fill,
        );
      }
    }

    if (isPureStrategicDots) {
      // Ultra-fast strategic LOD for gigantic unified mega-maps (60fps even with 1000+ entities!)
      drawStrategicDotLayer(1.0);
      if (selectionBoxWorld != null) {
        _drawSelectionBox(canvas, selectionBoxWorld!, groundItems, airItems);
      }
      if (sim.projectiles.isNotEmpty) _drawProjectiles(canvas);
      _labelCandScratch.clear();
      for (var i = 0; i < visibleEntities.length; i++) {
        final e = visibleEntities[i];
        if (!sim.isEntityVisible(e)) continue;
        final inSquad = hasSquadSpotlight &&
            isEntityInAnySquad(
              e,
              selectedSquadKeys,
              selectedEntityId: selectedEntityId,
              multiSelectedIds: multiSelectedIds,
            );
        if (_isExplicitlySelected(e.id) ||
            inSquad ||
            (e.isBuilding && e.buildingKind == RtsBuildingKind.hqYard && e.labelPriority >= 60)) {
          _labelCandScratch.add(e);
        }
      }
      _drawLabels(
        canvas,
        size,
        _labelCandScratch,
        selected,
        cull.inner,
        cull.outer,
        selectedSquadKeys: selectedSquadKeys,
      );
      if (!settings.einkFriendly && timeMode == BattleTimeOfDay.night) {
        _fill.color = const Color(0xFF0A192F).withValues(alpha: 0.24);
        canvas.drawRect(visible, _fill);
      } else if (!settings.einkFriendly && timeMode == BattleTimeOfDay.dusk) {
        _fill.color = const Color(0xFF451A03).withValues(alpha: 0.10);
        canvas.drawRect(visible, _fill);
      }
      canvas.restore();
      return;
    }

    if (isCrossfadingLod) {
      // Smoothly cross-fade strategic dots OUT as detailed sprites fade IN!
      drawStrategicDotLayer(1.0 - spriteAlpha);
    }

    void drawSharedFileLinks({required bool highlightedOnly}) {
      if (world.sharedFileCount <= 0 || camera.zoom < 0.35) return;
      for (var i = 0; i < groundItems.length; i++) {
        final u = groundItems[i];
        if (!u.isUnit) continue;
        final tid = u.targetEntityId;
        if (tid == null || !tid.startsWith('gfile:')) continue;
        final target = world.entityById(tid);
        if (target == null || target.stackCount < 2 || !sim.isEntityVisible(target)) {
          continue;
        }
        final isHiLink = hasSquadSpotlight &&
            (isEntityInAnySquad(
                  u,
                  selectedSquadKeys,
                  selectedEntityId: selectedEntityId,
                  multiSelectedIds: multiSelectedIds,
                ) ||
                isEntityInAnySquad(
                  target,
                  selectedSquadKeys,
                  selectedEntityId: selectedEntityId,
                  multiSelectedIds: multiSelectedIds,
                ));
        if (highlightedOnly != isHiLink) continue;
        final linkColor = target.isLiveActive && u.isLiveActive
            ? const Color(0xFFF59E0B)
            : (u.order == RtsOrderKind.harvest
                ? const Color(0xFF34D399)
                : const Color(0xFF38BDF8));
        final alpha = isHiLink
            ? 0.92
            : (hasSquadSpotlight ? 0.16 : (u.isLiveActive ? 0.72 : 0.34));
        _drawDashedLine(
          canvas,
          u.position,
          target.position,
          linkColor.withValues(alpha: alpha),
          isHiLink ? 2.4 : (u.isLiveActive ? 2.0 : 1.2),
        );
      }
    }

    // 5b. Cross-conversation shared-file convergence links (skipped instantly when none exist!)
    drawSharedFileLinks(highlightedOnly: false);

    void drawWithOptionalFade(RtsEntity e, VoidCallback drawFn) {
      final a = RtsViewportStreamer.computeEntityFadeAlpha(e, cull.inner, cull.outer) * spriteAlpha;
      if (a <= 0.015) return;
      if (a >= 0.985) {
        drawFn();
        return;
      }
      // Allocate saveLayer ONLY for the tiny subset of currently fading entities!
      final pad = e.radius * (e.isBuilding ? 2.25 : 1.8) + 22;
      final bounds = Rect.fromCenter(center: e.position, width: pad * 2, height: pad * 2);
      _alphaLayerPaint.color = Color.fromARGB((a * 255).round().clamp(0, 255), 255, 255, 255);
      canvas.saveLayer(bounds, _alphaLayerPaint);
      drawFn();
      canvas.restore();
    }

    void drawSquadGlowHalo(RtsEntity e) {
      final a = RtsViewportStreamer.computeEntityFadeAlpha(e, cull.inner, cull.outer) * spriteAlpha;
      if (a <= 0.04) return;
      final isExp = _isExplicitlySelected(e.id);
      if (isExp) {
        // Distinct high-contrast SPECIAL highlight for explicitly selected / box-selected units!
        final pulse = 0.5 + 0.5 * math.sin(sim.worldTime * 6.5);
        final outerR = e.radius * (e.isBuilding ? 1.50 : 1.72) + 10.5 + pulse * 2.5;
        final innerR = e.radius * (e.isBuilding ? 1.32 : 1.48) + 6.0;
        _fill.color = const Color(0xFF22D3EE).withValues(alpha: (0.28 + pulse * 0.08) * a);
        canvas.drawCircle(e.position, outerR, _fill);
        _stroke
          ..color = const Color(0xFF22D3EE).withValues(alpha: 0.94 * a)
          ..strokeWidth = 2.6;
        canvas.drawCircle(e.position, outerR, _stroke);
        _stroke
          ..color = const Color(0xFFFEF08A).withValues(alpha: 0.98 * a)
          ..strokeWidth = 2.0;
        canvas.drawCircle(e.position, innerR, _stroke);
        canvas.save();
        canvas.translate(e.x, e.y);
        _drawSelectionBrackets(canvas, e.radius + 9.0, const Color(0xFFFEF08A));
        canvas.restore();
        return;
      }
      final haloCol = e.isEnemy
          ? const Color(0xFFFDA4AF)
          : (e.id.startsWith('gfile:')
              ? const Color(0xFF67E8F9)
              : const Color(0xFF86EFAC));
      final r = e.radius * (e.isBuilding ? 1.28 : 1.42) + 4.5;
      _fill.color = haloCol.withValues(alpha: 0.16 * a);
      canvas.drawCircle(e.position, r, _fill);
      _stroke
        ..color = haloCol.withValues(alpha: 0.48 * a)
        ..strokeWidth = 1.25;
      canvas.drawCircle(e.position, r, _stroke);
    }

    void drawGroundEntity(RtsEntity e) {
      final isBeat = replayBeatId != null && e.id == replayBeatId;
      if (isBeat) _drawReplayBeatRing(canvas, e);
      final isSel = _isExplicitlySelected(e.id);
      drawWithOptionalFade(e, () {
        if (e.isBuilding) {
          _drawBuilding(canvas, e, selected: isSel);
        } else if (e.isResource) {
          _drawResource(canvas, e, selected: isSel);
        } else {
          _drawUnit(canvas, e, selected: isSel, compact: isStrategic);
        }
      });
    }

    void drawAirEntity(RtsEntity e) {
      if (replayBeatId != null && e.id == replayBeatId) {
        _drawReplayBeatRing(canvas, e);
      }
      final isSel = _isExplicitlySelected(e.id);
      drawWithOptionalFade(e, () {
        _drawUnit(canvas, e, selected: isSel, compact: isStrategic);
      });
    }

    if (!hasSquadSpotlight) {
      for (final e in groundItems) {
        drawGroundEntity(e);
      }
      // 6. Airborne units drawn above ground with offset drop shadows!
      for (final e in airItems) {
        drawAirEntity(e);
      }
    } else {
      // Single-scrim squad spotlight (0 extra saveLayers -> full 60fps on mobile!):
      // Pass 1: draw non-squad entities -> apply one subtle dark scrim ->
      // Pass 2: draw all same-squad entities + glow halos on top at full brightness!
      _dimGroundScratch.clear();
      _hiGroundScratch.clear();
      _dimAirScratch.clear();
      _hiAirScratch.clear();
      for (var i = 0; i < groundItems.length; i++) {
        final e = groundItems[i];
        if (isEntityInAnySquad(
          e,
          selectedSquadKeys,
          selectedEntityId: selectedEntityId,
          multiSelectedIds: multiSelectedIds,
        )) {
          _hiGroundScratch.add(e);
        } else {
          _dimGroundScratch.add(e);
        }
      }
      for (var i = 0; i < airItems.length; i++) {
        final e = airItems[i];
        if (isEntityInAnySquad(
          e,
          selectedSquadKeys,
          selectedEntityId: selectedEntityId,
          multiSelectedIds: multiSelectedIds,
        )) {
          _hiAirScratch.add(e);
        } else {
          _dimAirScratch.add(e);
        }
      }

      for (final e in _dimGroundScratch) {
        drawGroundEntity(e);
      }
      for (final e in _dimAirScratch) {
        drawAirEntity(e);
      }

      // One filled rect dims all other squads by several shades with zero GPU saveLayer cost!
      _fill.color = (settings.einkFriendly ? const Color(0xFFFFFFFF) : const Color(0xFF040A08))
          .withValues(alpha: (settings.einkFriendly ? 0.52 : 0.44) * spriteAlpha);
      canvas.drawRect(visible, _fill);

      // Draw highlighted squad's shared-file links & luminous halos above the scrim!
      drawSharedFileLinks(highlightedOnly: true);
      for (final e in _hiGroundScratch) {
        drawSquadGlowHalo(e);
        drawGroundEntity(e);
      }
      for (final e in _hiAirScratch) {
        drawSquadGlowHalo(e);
        drawAirEntity(e);
      }
    }

    // 7. Ballistic projectiles, arcs, tracers, lasers, recon scans
    _drawProjectiles(canvas);

    // 8. Particles & shockwaves
    if (settings.showParticles) {
      _drawParticles(canvas);
    }

    // 9. Floating combat / economy numbers (+$180, 收到！机动, etc.)
    if (settings.showFloatingText) {
      _drawFloatTexts(canvas);
    }

    // 10. Priority anti-overlap labels with smooth overscan & zoom fade
    _drawLabels(
      canvas,
      size,
      visibleEntities,
      selected,
      cull.inner,
      cull.outer,
      selectedSquadKeys: selectedSquadKeys,
    );

    // 10b. Live Red Alert green drag-resize marquee selection box!
    if (selectionBoxWorld != null) {
      _drawSelectionBox(canvas, selectionBoxWorld!, groundItems, airItems);
    }

    // 11. Subtle night/dusk tactical atmosphere tint
    if (!settings.einkFriendly && timeMode == BattleTimeOfDay.night) {
      canvas.drawRect(
        visible,
        Paint()..color = const Color(0xFF0A192F).withValues(alpha: 0.24),
      );
    } else if (!settings.einkFriendly && timeMode == BattleTimeOfDay.dusk) {
      canvas.drawRect(
        visible,
        Paint()..color = const Color(0xFF451A03).withValues(alpha: 0.10),
      );
    }

    canvas.restore();
  }

  void _drawTracksAndCraters(Canvas canvas, Rect visible) {
    for (var i = 0; i < sim.tracks.length; i++) {
      final tr = sim.tracks[i];
      if (!visible.contains(Offset(tr.x, tr.y))) continue;
      final a = (tr.life / 7.0).clamp(0.0, 1.0) * 0.22;
      _fill.color = Colors.black.withValues(alpha: a);
      canvas.save();
      canvas.translate(tr.x, tr.y);
      canvas.rotate(tr.angle);
      canvas.drawRect(const Rect.fromLTWH(-4, -5, 5, 2.5), _fill);
      canvas.drawRect(const Rect.fromLTWH(-4, 2.5, 5, 2.5), _fill);
      canvas.restore();
    }

    for (var i = 0; i < sim.craters.length; i++) {
      final c = sim.craters[i];
      if (!visible.contains(Offset(c.x, c.y))) continue;
      _fill.color = const Color(0xFF1F1A14).withValues(alpha: c.alpha * 0.72);
      canvas.drawOval(
        Rect.fromCenter(center: Offset(c.x, c.y), width: c.radius * 2.2, height: c.radius * 1.4),
        _fill,
      );
      _fill.color = Colors.black.withValues(alpha: c.alpha * 0.65);
      canvas.drawOval(
        Rect.fromCenter(center: Offset(c.x, c.y), width: c.radius * 1.2, height: c.radius * 0.75),
        _fill,
      );
    }
  }

  void _drawSelectionUnderlay(Canvas canvas, RtsEntity e) {
    // Dashed weapon / radar range ring
    if (e.stats.range > 10) {
      final col = e.buildingKind == RtsBuildingKind.radarDome || e.unitKind == RtsUnitKind.drone
          ? const Color(0xFF38BDF8)
          : const Color(0xFF4ADE80);
      canvas.drawCircle(
        e.position,
        e.stats.range,
        Paint()
          ..color = col.withValues(alpha: 0.10)
          ..style = PaintingStyle.fill,
      );
      canvas.drawCircle(
        e.position,
        e.stats.range,
        Paint()
          ..color = col.withValues(alpha: 0.55)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );
    }

    // Active order waypoint / target line
    Offset? targetPos;
    Color lineColor = const Color(0xFF4ADE80);
    if (e.order == RtsOrderKind.move && e.goalX != null && e.goalY != null) {
      targetPos = Offset(e.goalX!, e.goalY!);
    } else if (e.targetEntityId != null) {
      final t = world.entityById(e.targetEntityId);
      if (t != null && sim.isEntityVisible(t)) {
        targetPos = t.position;
        final isActiveOrder = sim.isEntityActing(e, world) || e.isPlayerOrdered;
        lineColor = !isActiveOrder
            ? const Color(0xFF94A3B8)
            : (e.order == RtsOrderKind.attack
                ? const Color(0xFFF87171)
                : (e.order == RtsOrderKind.harvest
                    ? const Color(0xFFFBBF24)
                    : const Color(0xFF38BDF8)));
      }
    }
    if (targetPos != null) {
      _drawDashedLine(canvas, e.position, targetPos, lineColor.withValues(alpha: 0.8), 1.8);
      canvas.drawCircle(targetPos, 5, Paint()..color = lineColor.withValues(alpha: 0.8));
    }
  }

  void _drawGroundPulses(Canvas canvas) {
    for (final p in sim.pulses) {
      final t = (p.age / RtsGroundPulse.duration).clamp(0.0, 1.0);
      final r = 8 + t * 28;
      final alpha = 1.0 - t;
      final paint = Paint()
        ..color = p.color.withValues(alpha: alpha * 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4;
      canvas.drawCircle(Offset(p.x, p.y), r, paint);
      if (p.isAttack) {
        canvas.drawLine(Offset(p.x - r * 0.6, p.y), Offset(p.x + r * 0.6, p.y), paint);
        canvas.drawLine(Offset(p.x, p.y - r * 0.6), Offset(p.x, p.y + r * 0.6), paint);
      } else {
        canvas.drawCircle(Offset(p.x, p.y), 4 * (1 - t * 0.5), Paint()..color = p.color.withValues(alpha: alpha));
      }
    }
  }

  void _drawBuilding(Canvas canvas, RtsEntity b, {required bool selected}) {
    canvas.save();
    canvas.translate(b.x, b.y);
    final lifeScale = b.isDying
        ? (b.deathTimer / 0.55).clamp(0.25, 1.0)
        : (0.45 + 0.55 * b.deployProgress.clamp(0.0, 1.0));
    if (lifeScale < 0.999) canvas.scale(lifeScale, lifeScale);
    final flash = b.hitFlash > 0.02;
    final team = flash ? Colors.white : b.teamColor;
    final r = b.radius;

    // Ground drop shadow
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: const Offset(5, 7), width: r * 1.9, height: r * 1.5),
        const Radius.circular(6),
      ),
      Paint()..color = Colors.black.withValues(alpha: 0.34),
    );

    switch (b.buildingKind ?? RtsBuildingKind.hqYard) {
      case RtsBuildingKind.hqYard:
        // Classic Red Alert Construction Yard
        canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: r * 1.8, height: r * 1.45),
            Paint()..color = const Color(0xFF374151));
        canvas.drawRect(Rect.fromCenter(center: const Offset(-6, -4), width: r * 1.2, height: r * 0.95),
            Paint()..color = const Color(0xFF6B7280));
        // Yellow/black industrial crane roof stripe
        canvas.drawRect(Rect.fromLTWH(r * 0.15, -r * 0.55, r * 0.62, r * 1.1),
            Paint()..color = const Color(0xFF4B5563));
        canvas.drawRect(Rect.fromLTWH(-r * 0.72, -r * 0.56, r * 0.9, 6),
            Paint()..color = team);
        // Crane boom moves gently only when live/replaying, parked calmly in ceasefire
        final ang = sim.isEntityActing(b, world)
            ? math.sin(sim.worldTime * 0.9 + b.seed) * 0.35
            : -0.22;
        canvas.save();
        canvas.translate(r * 0.36, 0);
        canvas.rotate(ang);
        canvas.drawRect(const Rect.fromLTWH(-4, -3, 28, 5), Paint()..color = const Color(0xFFF59E0B));
        canvas.drawCircle(Offset.zero, 5, Paint()..color = const Color(0xFF1F2937));
        canvas.restore();
        // Status beacon mirrors true state (green=fighting, amber=waiting, red=error, slate=ceasefire)
        final pulse = b.isLiveActive ? (math.sin(sim.worldTime * 5 + b.seed) * 0.5 + 0.5) : 0.7;
        final beaconCol = b.hasPendingPrompt
            ? const Color(0xFFFBBF24)
            : (b.isLiveActive
                ? const Color(0xFF4ADE80)
                : (b.isFailed ? const Color(0xFFEF4444) : const Color(0xFF94A3B8)));
        canvas.drawCircle(
          Offset(-r * 0.45, r * 0.28),
          4,
          Paint()..color = beaconCol.withValues(alpha: 0.45 + pulse * 0.55),
        );
        break;

      case RtsBuildingKind.powerPlant:
        canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: r * 1.7, height: r * 1.4),
            Paint()..color = const Color(0xFF334155));
        // Two glowing cooling turbines
        for (final dx in [-r * 0.35, r * 0.35]) {
          canvas.drawCircle(Offset(dx, -2), r * 0.36, Paint()..color = const Color(0xFF475569));
          canvas.drawCircle(Offset(dx, -2), r * 0.22,
              Paint()..color = world.isLowPower ? const Color(0xFFEF4444) : const Color(0xFF38BDF8));
        }
        break;

      case RtsBuildingKind.radarDome:
        final acting = sim.isEntityActing(b, world);
        canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: r * 1.55, height: r * 1.35),
            Paint()..color = const Color(0xFF334155));
        canvas.drawCircle(const Offset(0, -2), r * 0.52, Paint()..color = const Color(0xFF64748B));
        // Spinning radar dish + scan cone (dim/off when low power or ceasefire)
        canvas.save();
        canvas.translate(0, -2);
        canvas.rotate(b.turretAngle);
        if (!world.isLowPower && !settings.einkFriendly) {
          canvas.drawArc(
            Rect.fromCircle(center: Offset.zero, radius: r * (acting ? 2.15 : 1.5)),
            -0.42,
            0.84,
            true,
            Paint()..color = const Color(0xFF38BDF8).withValues(alpha: acting ? 0.22 : 0.06),
          );
        }
        canvas.drawRect(Rect.fromLTWH(-3, -r * 0.46, 6, r * 0.92),
            Paint()..color = world.isLowPower ? const Color(0xFF64748B) : const Color(0xFFE2E8F0));
        canvas.drawRect(Rect.fromLTWH(2, -r * 0.28, 7, r * 0.56),
            Paint()..color = world.isLowPower ? const Color(0xFF475569) : team);
        canvas.restore();
        if (world.isLowPower) {
          final blink = (math.sin(sim.worldTime * 6) * 0.5 + 0.5);
          canvas.drawCircle(
            Offset(r * 0.48, -r * 0.42),
            4.0,
            Paint()..color = const Color(0xFFEF4444).withValues(alpha: 0.4 + blink * 0.6),
          );
        }
        break;

      case RtsBuildingKind.battleLab:
        // Iconic Red Alert 2 glowing purple/magenta Allied/Tech Battle Lab spire
        canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: r * 1.72, height: r * 1.44),
            Paint()..color = const Color(0xFF312E81));
        canvas.drawRect(Rect.fromLTWH(-r * 0.72, -r * 0.58, r * 1.44, r * 0.3),
            Paint()..color = const Color(0xFF581C87));
        // Glass dome
        canvas.drawCircle(const Offset(-2, -2), r * 0.48, Paint()..color = const Color(0xFF4C1D95));
        final labPulse = b.isLiveActive
            ? (0.62 + 0.38 * math.sin(sim.worldTime * 4.5 + b.seed))
            : 0.45;
        canvas.drawCircle(
          const Offset(-2, -2),
          r * 0.32,
          Paint()..color = const Color(0xFFE879F9).withValues(alpha: labPulse),
        );
        // Tech spire mast
        canvas.drawRect(Rect.fromLTWH(-2, -r * 0.85, 4, r * 0.6),
            Paint()..color = const Color(0xFFE2E8F0));
        canvas.drawCircle(
          Offset(0, -r * 0.86),
          4.2,
          Paint()..color = const Color(0xFFF0ABFC).withValues(alpha: labPulse),
        );
        // Side capacitor coils
        for (final dx in [-r * 0.66, r * 0.5]) {
          canvas.drawRect(Rect.fromLTWH(dx, -4, 5, 16), Paint()..color = const Color(0xFFC084FC));
        }
        break;

      case RtsBuildingKind.refinery:
        canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: r * 1.9, height: r * 1.4),
            Paint()..color = const Color(0xFF44403C));
        // Ore hopper bay
        canvas.drawRect(Rect.fromLTWH(-r * 0.72, -r * 0.42, r * 0.7, r * 0.85),
            Paint()..color = const Color(0xFF292524));
        canvas.drawRect(
          Rect.fromLTWH(-r * 0.64, -r * 0.34, r * 0.54, r * 0.68 * math.max(0.2, b.stats.cargoRatio)),
          Paint()..color = const Color(0xFFFBBF24),
        );
        // Smokestacks & roof
        canvas.drawRect(Rect.fromLTWH(0, -r * 0.55, r * 0.76, r * 1.1),
            Paint()..color = const Color(0xFF78716C));
        canvas.drawRect(Rect.fromLTWH(0, -r * 0.55, r * 0.76, 6), Paint()..color = team);
        canvas.drawCircle(Offset(r * 0.42, -r * 0.15), 7, Paint()..color = const Color(0xFF1C1917));
        break;

      case RtsBuildingKind.warFactory:
        canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: r * 1.95, height: r * 1.48),
            Paint()..color = const Color(0xFF3F3F46));
        // Vehicle exit ramp bay — glows warm ONLY when actively executing!
        canvas.drawRect(Rect.fromLTWH(r * 0.22, -r * 0.4, r * 0.74, r * 0.82),
            Paint()..color = b.isLiveActive ? const Color(0xFF78350F) : const Color(0xFF18181B));
        if (b.isLiveActive) {
          final bayGlow = 0.45 + 0.4 * math.sin(sim.worldTime * 5.0);
          canvas.drawRect(
            Rect.fromLTWH(r * 0.30, -r * 0.28, r * 0.58, r * 0.56),
            Paint()..color = const Color(0xFFFBBF24).withValues(alpha: bayGlow),
          );
        }
        // Roof stripes
        canvas.drawRect(Rect.fromLTWH(-r * 0.88, -r * 0.6, r * 1.1, r * 1.2),
            Paint()..color = const Color(0xFF52525B));
        canvas.drawRect(Rect.fromLTWH(-r * 0.88, -r * 0.6, r * 1.1, 7),
            Paint()..color = const Color(0xFFFB923C));
        canvas.drawRect(Rect.fromLTWH(-r * 0.72, -r * 0.22, r * 0.72, 6),
            Paint()..color = team);
        break;

      case RtsBuildingKind.barracks:
        canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: r * 1.65, height: r * 1.28),
            Paint()..color = const Color(0xFF365314));
        canvas.drawRect(Rect.fromLTWH(-r * 0.7, -r * 0.5, r * 1.4, r * 0.35),
            Paint()..color = team);
        canvas.drawRect(Rect.fromLTWH(-r * 0.28, r * 0.12, r * 0.56, r * 0.44),
            Paint()..color = const Color(0xFF1A2E05));
        break;

      case RtsBuildingKind.helipad:
        canvas.drawCircle(Offset.zero, r * 0.92, Paint()..color = const Color(0xFF374151));
        canvas.drawCircle(Offset.zero, r * 0.78,
            Paint()
              ..color = const Color(0xFFFBBF24)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.6);
        final hPaint = Paint()..color = const Color(0xFFF3F4F6);
        canvas.drawRect(Rect.fromLTWH(-11, -13, 4.5, 26), hPaint);
        canvas.drawRect(Rect.fromLTWH(6.5, -13, 4.5, 26), hPaint);
        canvas.drawRect(const Rect.fromLTWH(-11, -2.5, 22, 5), hPaint);
        break;

      case RtsBuildingKind.navalYard:
        // Coastal concrete dock piers framing a water slipway + gantry crane
        canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: r * 2.0, height: r * 1.5),
            Paint()..color = const Color(0xFF0C4A6E).withValues(alpha: 0.85));
        // Concrete left & top/bottom piers
        canvas.drawRect(Rect.fromLTWH(-r * 0.98, -r * 0.72, r * 0.42, r * 1.44),
            Paint()..color = const Color(0xFF64748B));
        canvas.drawRect(Rect.fromLTWH(-r * 0.98, -r * 0.72, r * 1.96, r * 0.28),
            Paint()..color = const Color(0xFF475569));
        canvas.drawRect(Rect.fromLTWH(-r * 0.98, r * 0.44, r * 1.96, r * 0.28),
            Paint()..color = const Color(0xFF475569));
        // Slipway guide rails
        canvas.drawLine(Offset(-r * 0.48, -r * 0.3), Offset(r * 0.86, -r * 0.3),
            Paint()..color = const Color(0xFF38BDF8).withValues(alpha: 0.6)..strokeWidth = 2);
        canvas.drawLine(Offset(-r * 0.48, r * 0.3), Offset(r * 0.86, r * 0.3),
            Paint()..color = const Color(0xFF38BDF8).withValues(alpha: 0.6)..strokeWidth = 2);
        // Yellow naval gantry crane bar
        canvas.drawRect(Rect.fromLTWH(-r * 0.15, -r * 0.76, 8, r * 1.52),
            Paint()..color = const Color(0xFFF59E0B));
        canvas.drawRect(Rect.fromLTWH(-r * 0.94, -r * 0.68, r * 0.36, 6),
            Paint()..color = team);
        break;

      case RtsBuildingKind.turret:
      case RtsBuildingKind.samSite:
        final isSam = b.buildingKind == RtsBuildingKind.samSite;
        final baseSteel = b.isEnemy ? const Color(0xFF450A0A) : const Color(0xFF475569);
        final innerMount = b.isEnemy ? const Color(0xFF2B0909) : const Color(0xFF1E293B);
        canvas.drawCircle(Offset.zero, r * 0.85, Paint()..color = baseSteel);
        canvas.drawCircle(Offset.zero, r * 0.65, Paint()..color = innerMount);
        canvas.save();
        canvas.rotate(b.turretAngle);
        final off = -b.recoil * 3.0;
        if (isSam) {
          canvas.drawRect(Rect.fromLTWH(-8 + off, -8, 18, 5), Paint()..color = const Color(0xFFEF4444));
          canvas.drawRect(Rect.fromLTWH(-8 + off, 3, 18, 5), Paint()..color = const Color(0xFFEF4444));
        } else {
          canvas.drawRect(Rect.fromLTWH(0 + off, -3, 18, 6), Paint()..color = flash ? Colors.white : const Color(0xFFCBD5E1));
        }
        canvas.drawCircle(Offset.zero, 8, Paint()..color = team);
        canvas.restore();
        break;

      case RtsBuildingKind.monument:
        // Permanent Deliverable Monument / Trophy Obelisk (e.g. .apk, .exe, .pdf, release builds)
        final lower = b.label.toLowerCase();
        final isApk = lower.contains('apk') || lower.contains('aab') || lower.contains('总装');
        final isDoc = lower.contains('.pdf') || lower.contains('.html') || lower.contains('.md') || lower.contains('报告');
        final gemColor = isApk
            ? const Color(0xFF34D399)
            : (isDoc ? const Color(0xFFFBBF24) : const Color(0xFF38BDF8));
        final tierBonus = (b.stackCount - 1).clamp(0, 6) * 2.4;
        final spireH = r * 1.48 + tierBonus;

        // Golden stone plinth & chamfered base terrace
        canvas.drawRect(
          Rect.fromCenter(center: Offset(0, r * 0.34), width: r * 1.72, height: r * 0.88),
          Paint()..color = const Color(0xFF3F3A2D),
        );
        canvas.drawRect(
          Rect.fromCenter(center: Offset(0, r * 0.30), width: r * 1.50, height: r * 0.68),
          Paint()..color = const Color(0xFF78716C),
        );
        canvas.drawRect(
          Rect.fromCenter(center: Offset(0, r * 0.24), width: r * 1.24, height: r * 0.42),
          Paint()..color = const Color(0xFFFDE047).withValues(alpha: 0.72),
        );

        // Stepped monolith obelisk rising skyward
        final spirePath = Path()
          ..moveTo(-r * 0.42, r * 0.22)
          ..lineTo(-r * 0.24, -spireH * 0.78)
          ..lineTo(0, -spireH)
          ..lineTo(r * 0.24, -spireH * 0.78)
          ..lineTo(r * 0.42, r * 0.22)
          ..close();
        canvas.drawPath(spirePath, Paint()..color = const Color(0xFF1F2937));
        // Illuminated right bevel for pixel-3D depth
        final bevelPath = Path()
          ..moveTo(0, r * 0.22)
          ..lineTo(0, -spireH)
          ..lineTo(r * 0.24, -spireH * 0.78)
          ..lineTo(r * 0.42, r * 0.22)
          ..close();
        canvas.drawPath(bevelPath, Paint()..color = const Color(0xFF334155));
        // Glowing golden edge trim
        canvas.drawPath(
          spirePath,
          Paint()
            ..color = const Color(0xFFFDE047).withValues(alpha: 0.65)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2,
        );

        // Floating artifact emblem diamond at apex
        final pulse = 0.72 + 0.28 * math.sin(sim.worldTime * 3.0 + b.seed);
        final apexY = -spireH - 4.0 + math.sin(sim.worldTime * 2.2 + b.seed) * 1.5;
        canvas.drawCircle(
          Offset(0, apexY),
          9.5 + (b.stats.rank * 1.5),
          Paint()..color = gemColor.withValues(alpha: 0.22 * pulse),
        );
        final diamond = Path()
          ..moveTo(0, apexY - 6.5)
          ..lineTo(5.5, apexY)
          ..lineTo(0, apexY + 6.5)
          ..lineTo(-5.5, apexY)
          ..close();
        canvas.drawPath(diamond, Paint()..color = gemColor);
        canvas.drawPath(
          diamond,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.85)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.9,
        );
        break;
    }

    // Pending prompt alert beacon
    if (b.hasPendingPrompt) {
      final bob = math.sin(sim.worldTime * 6) * 3;
      canvas.drawCircle(Offset(0, -r - 12 + bob), 7, Paint()..color = const Color(0xFFFBBF24));
      canvas.drawRect(Rect.fromLTWH(-1.4, -r - 16 + bob, 2.8, 5.5), Paint()..color = Colors.black);
      canvas.drawRect(Rect.fromLTWH(-1.4, -r - 9 + bob, 2.8, 2.4), Paint()..color = Colors.black);
    }

    if (selected) {
      _drawSelectionBrackets(canvas, r * 1.15, const Color(0xFF4ADE80));
    }

    // Enemy hazard ring or critical low-HP warning outline
    if (b.isEnemy) {
      final ep = 0.45 + 0.45 * math.sin(sim.worldTime * 5.2 + b.seed);
      canvas.drawCircle(
        Offset.zero,
        r * 1.12,
        Paint()
          ..color = const Color(0xFFF43F5E).withValues(alpha: ep * 0.65)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
    } else if (b.lifecycle == RtsEntityLifecycle.critical) {
      final cp = 0.35 + 0.55 * math.sin(sim.worldTime * 7.5 + b.seed);
      canvas.drawCircle(
        Offset.zero,
        r * 1.08,
        Paint()
          ..color = const Color(0xFFEF4444).withValues(alpha: cp)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8,
      );
    }

    // Building shield & HP bar
    if (b.stats.maxShield > 0 && b.stats.shield > 0) {
      _drawHealthBar(
        canvas,
        yOffset: -r - 11,
        width: math.max(32, r * 1.25),
        ratio: b.stats.shieldRatio,
        fillColor: const Color(0xFF38BDF8),
        height: 2.4,
        alwaysShow: true,
      );
    }
    _drawHealthBar(
      canvas,
      yOffset: -r - 7,
      width: math.max(32, r * 1.25),
      ratio: b.stats.hpRatio,
      alwaysShow: selected || b.isEnemy || b.stats.hpRatio < 0.99 || b.isLiveActive,
    );

    canvas.restore();
  }

  void _drawResource(Canvas canvas, RtsEntity e, {required bool selected}) {
    canvas.save();
    canvas.translate(e.x, e.y);
    final pulse = 0.5 + 0.5 * math.sin(sim.worldTime * 3.8 + e.seed);
    final r = e.radius;

    // Cross-conversation globally shared file/artifact nexus halo
    if (e.id.startsWith('gfile:') && e.stackCount >= 2) {
      final haloColor = e.isLiveActive
          ? const Color(0xFFF59E0B)
          : const Color(0xFF38BDF8);
      canvas.drawCircle(
        Offset.zero,
        r + 9 + pulse * 5,
        Paint()
          ..color = haloColor.withValues(alpha: 0.22 + pulse * 0.22)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
    }

    switch (e.resourceKind ?? RtsResourceKind.oreIntermediate) {
      case RtsResourceKind.oreIntermediate:
        final scale = 0.72 + 0.28 * e.stats.cargoRatio;
        canvas.scale(scale, scale);
        canvas.drawOval(Rect.fromCenter(center: const Offset(2, 5), width: 32, height: 18),
            Paint()..color = Colors.black.withValues(alpha: 0.25));
        for (final o in const [Offset(-9, 2), Offset(8, 3), Offset(0, -7), Offset(-2, 4)]) {
          canvas.drawRect(
            Rect.fromCenter(center: o, width: 11, height: 9),
            Paint()..color = const Color(0xFFD97706),
          );
          canvas.drawRect(
            Rect.fromCenter(center: o.translate(-1, -1.5), width: 5, height: 4),
            Paint()..color = const Color(0xFFFDE047),
          );
        }
        break;

      case RtsResourceKind.gemFinal:
        // Glowing final deliverable gem / gold tech crate cluster
        canvas.drawCircle(
          Offset.zero,
          r * (0.95 + pulse * 0.22),
          Paint()..color = const Color(0xFF34D399).withValues(alpha: 0.16 + pulse * 0.12),
        );
        final path = Path()
          ..moveTo(0, -16)
          ..lineTo(13, -4)
          ..lineTo(9, 10)
          ..lineTo(-9, 10)
          ..lineTo(-13, -4)
          ..close();
        canvas.drawPath(path, Paint()..color = const Color(0xFF059669));
        final inner = Path()
          ..moveTo(0, -12)
          ..lineTo(7, -3)
          ..lineTo(4, 6)
          ..lineTo(-4, 6)
          ..lineTo(-7, -3)
          ..close();
        canvas.drawPath(inner, Paint()..color = const Color(0xFF6EE7B7));
        break;

      case RtsResourceKind.intelBeacon:
        // Forward READ radar outpost beacon
        canvas.drawCircle(
          Offset.zero,
          r * (0.7 + pulse * 0.9),
          Paint()
            ..color = const Color(0xFF38BDF8).withValues(alpha: (1 - pulse) * 0.55)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0,
        );
        canvas.drawRect(Rect.fromCenter(center: const Offset(0, 4), width: 18, height: 10),
            Paint()..color = const Color(0xFF334155));
        canvas.drawRect(const Rect.fromLTWH(-2, -14, 4, 16), Paint()..color = const Color(0xFF94A3B8));
        canvas.drawCircle(const Offset(0, -15), 5, Paint()..color = const Color(0xFF38BDF8));
        break;

      case RtsResourceKind.constructionSite:
        // WRITE/EDIT construction site: orange active scaffold vs finished solid green/steel slab!
        final finished = e.isCompleted && e.stats.buildProgress >= 0.99;
        canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: 34, height: 24),
            Paint()..color = finished ? const Color(0xFF1E3A2F) : const Color(0xFF44403C));
        final fillW = 28 * e.stats.buildProgress.clamp(0.12, 1.0);
        canvas.drawRect(
          Rect.fromLTWH(-14, -9, fillW, 18),
          Paint()
            ..color = finished
                ? const Color(0xFF10B981)
                : (e.active ? const Color(0xFFFB923C) : const Color(0xFF60A5FA)),
        );
        canvas.drawRect(
          Rect.fromCenter(center: Offset.zero, width: 34, height: 24),
          Paint()
            ..color = finished ? const Color(0xFF6EE7B7) : const Color(0xFFFDE047)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0,
        );
        if (finished) {
          // Subtle completed checkmark
          final chk = Paint()
            ..color = Colors.white
            ..strokeWidth = 2.0
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round;
          canvas.drawPath(
            Path()
              ..moveTo(-6, 0)
              ..lineTo(-1, 5)
              ..lineTo(7, -5),
            chk,
          );
        }
        break;

      case RtsResourceKind.hostileTarget:
        // Red Alert armored enemy test bunker / anomaly target!
        canvas.drawCircle(
          Offset.zero,
          r * (0.95 + (e.isFailed ? pulse * 0.28 : 0.05)),
          Paint()
            ..color = const Color(0xFFEF4444).withValues(alpha: e.isFailed ? 0.24 : 0.14)
            ..style = PaintingStyle.fill,
        );
        canvas.drawOval(
          Rect.fromCenter(center: const Offset(3, 6), width: 38, height: 22),
          Paint()..color = Colors.black.withValues(alpha: 0.32),
        );
        // Octagonal armored bunker base (reused static Path!)
        _fill.color = const Color(0xFF3F3F46);
        canvas.drawPath(_bunkerHex, _fill);
        _stroke
          ..color = const Color(0xFFEF4444)
          ..strokeWidth = 2.0;
        canvas.drawPath(_bunkerHex, _stroke);
        // Crosshair / anomaly core
        canvas.drawCircle(Offset.zero, 8, Paint()..color = const Color(0xFF7F1D1D));
        canvas.drawCircle(
          Offset.zero,
          4.5,
          Paint()..color = Color.lerp(const Color(0xFFEF4444), const Color(0xFFFDE047), e.isFailed ? pulse : 0.25)!,
        );
        final xh = Paint()
          ..color = const Color(0xFFFCA5A5).withValues(alpha: 0.85)
          ..strokeWidth = 1.4;
        canvas.drawLine(const Offset(-11, 0), const Offset(-5, 0), xh);
        canvas.drawLine(const Offset(5, 0), const Offset(11, 0), xh);
        canvas.drawLine(const Offset(0, -11), const Offset(0, -5), xh);
        canvas.drawLine(const Offset(0, 5), const Offset(0, 11), xh);
        break;
    }

    if (selected) {
      _drawSelectionBrackets(canvas, r * 1.15, const Color(0xFFFBBF24));
    }

    // Shared global file nexus stack badge (×N conversations)
    if (e.id.startsWith('gfile:') && e.stackCount >= 2) {
      _drawStackBadge(canvas, '×${e.stackCount}', Offset(-r - 4, -r - 6));
    }

    final isHostileBunker = e.resourceKind == RtsResourceKind.hostileTarget;
    if (isHostileBunker && e.stats.maxShield > 0 && e.stats.shield > 0) {
      _drawHealthBar(
        canvas,
        yOffset: -r - 10,
        width: 34,
        ratio: e.stats.shieldRatio,
        fillColor: const Color(0xFF38BDF8),
        height: 2.3,
        alwaysShow: true,
      );
    }
    if (selected ||
        (isHostileBunker &&
            (e.isFailed || e.isLiveActive || e.stats.hpRatio < 0.99)) ||
        (e.resourceKind == RtsResourceKind.constructionSite &&
            e.stats.buildProgress < 0.99)) {
      _drawHealthBar(
        canvas,
        yOffset: -r - 6,
        width: isHostileBunker ? 34 : 30,
        ratio: e.resourceKind == RtsResourceKind.constructionSite
            ? e.stats.buildProgress
            : (isHostileBunker ? e.stats.hpRatio : e.stats.cargoRatio),
        fillColor: e.resourceKind == RtsResourceKind.constructionSite
            ? const Color(0xFF38BDF8)
            : (isHostileBunker
                ? const Color(0xFFF43F5E)
                : (e.isFinal ? const Color(0xFF34D399) : const Color(0xFFFBBF24))),
        alwaysShow: true,
      );
    }

    canvas.restore();
  }

  void _drawUnit(
    Canvas canvas,
    RtsEntity u, {
    required bool selected,
    required bool compact,
  }) {
    canvas.save();
    canvas.translate(u.x, u.y);
    final lifeScale = u.isDying
        ? (u.deathTimer / 0.55).clamp(0.25, 1.0)
        : (0.4 + 0.6 * u.deployProgress.clamp(0.0, 1.0));
    if (lifeScale < 0.999) canvas.scale(lifeScale, lifeScale);
    final flash = u.hitFlash > 0.02;
    final team = flash ? Colors.white : u.teamColor;
    final acting = sim.isEntityActing(u, world);
    final bob = u.isAir
        ? (acting ? math.sin(u.animPhase * 0.45 + u.seed) * 2.5 - 10 : -2.0)
        : 0.0;

    // Ground shadow
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(u.isAir && acting ? 6 : 2, u.isAir && acting ? 10 : 5),
        width: u.radius * (u.isAir ? 1.55 : 1.7),
        height: u.radius * 0.9,
      ),
      Paint()..color = Colors.black.withValues(alpha: u.isAir && acting ? 0.24 : 0.34),
    );

    canvas.translate(0, bob);

    final kind = u.unitKind ?? RtsUnitKind.tank;
    switch (kind) {
      case RtsUnitKind.tank:
      case RtsUnitKind.apocalypse:
      case RtsUnitKind.mcv:
        final isHeavy = kind == RtsUnitKind.apocalypse || kind == RtsUnitKind.mcv;
        final s = isHeavy ? 1.24 : 1.0;
        canvas.save();
        canvas.rotate(u.heading);
        canvas.scale(s, s);
        // Tracks
        canvas.drawRect(const Rect.fromLTWH(-12, -9, 24, 5), Paint()..color = const Color(0xFF1F2937));
        canvas.drawRect(const Rect.fromLTWH(-12, 4, 24, 5), Paint()..color = const Color(0xFF1F2937));
        // Armored Hull
        canvas.drawRect(const Rect.fromLTWH(-10, -6, 20, 12), Paint()..color = team);
        canvas.drawRect(const Rect.fromLTWH(-7, -4, 14, 8),
            Paint()..color = kind == RtsUnitKind.mcv ? const Color(0xFFFDE047) : const Color(0xFF374151));
        canvas.restore();

        if (kind != RtsUnitKind.mcv) {
          canvas.save();
          canvas.rotate(u.turretAngle);
          canvas.scale(s, s);
          final off = -u.recoil * 3.0;
          final barrelColor = flash ? Colors.white : const Color(0xFFE5E7EB);
          if (kind == RtsUnitKind.apocalypse) {
            canvas.drawRect(Rect.fromLTWH(2 + off, -3.6, 15, 2.5), Paint()..color = barrelColor);
            canvas.drawRect(Rect.fromLTWH(2 + off, 1.1, 15, 2.5), Paint()..color = barrelColor);
          } else {
            canvas.drawRect(Rect.fromLTWH(2 + off, -1.6, 14, 3.2), Paint()..color = barrelColor);
          }
          canvas.drawRect(const Rect.fromLTWH(-5, -4.5, 10, 9), Paint()..color = team);
          canvas.restore();
        }
        break;

      case RtsUnitKind.artillery:
      case RtsUnitKind.samVehicle:
        canvas.save();
        canvas.rotate(u.heading);
        canvas.drawRect(const Rect.fromLTWH(-12, -8, 24, 16), Paint()..color = const Color(0xFF27272A));
        canvas.drawRect(const Rect.fromLTWH(-9, -6, 18, 12), Paint()..color = team);
        canvas.restore();
        canvas.save();
        canvas.rotate(u.turretAngle);
        final off = -u.recoil * 3.5;
        canvas.drawRect(
          Rect.fromLTWH(-4 + off, -3, 21, 6),
          Paint()..color = kind == RtsUnitKind.samVehicle ? const Color(0xFFEF4444) : const Color(0xFFFBBF24),
        );
        canvas.restore();
        break;

      case RtsUnitKind.harvester:
        canvas.save();
        canvas.rotate(u.heading);
        canvas.drawRect(const Rect.fromLTWH(-13, -9, 26, 18), Paint()..color = const Color(0xFF374151));
        canvas.drawRect(const Rect.fromLTWH(-10, -7, 16, 14), Paint()..color = const Color(0xFFF59E0B));
        // Visible ore cargo load inside hopper!
        if (u.stats.cargoRatio > 0.08) {
          canvas.drawRect(
            Rect.fromLTWH(-9, -5, 13 * u.stats.cargoRatio, 10),
            Paint()..color = const Color(0xFFFDE047),
          );
        }
        // Front mining jaws
        canvas.drawRect(const Rect.fromLTWH(6, -8, 6, 4), Paint()..color = const Color(0xFF9CA3AF));
        canvas.drawRect(const Rect.fromLTWH(6, 4, 6, 4), Paint()..color = const Color(0xFF9CA3AF));
        canvas.restore();
        break;

      case RtsUnitKind.chopper:
        canvas.save();
        canvas.rotate(u.heading);
        canvas.drawOval(const Rect.fromLTWH(-10, -5, 22, 10), Paint()..color = team);
        canvas.drawRect(const Rect.fromLTWH(-16, -2, 8, 4), Paint()..color = const Color(0xFF1F2937));
        canvas.drawCircle(const Offset(6, 0), 3.5, Paint()..color = const Color(0xFF67E8F9));
        canvas.restore();
        // Rotor blades spin briskly only when acting, parked calmly when standing by!
        canvas.save();
        canvas.rotate(acting ? u.animPhase * 1.4 : 0.55);
        canvas.drawLine(const Offset(-16, 0), const Offset(16, 0),
            Paint()..color = const Color(0xFFE2E8F0).withValues(alpha: acting ? 0.78 : 0.9)..strokeWidth = 2.0);
        canvas.drawLine(const Offset(0, -16), const Offset(0, 16),
            Paint()..color = const Color(0xFFE2E8F0).withValues(alpha: acting ? 0.55 : 0.85)..strokeWidth = 1.6);
        canvas.restore();
        break;

      case RtsUnitKind.drone:
        canvas.save();
        canvas.rotate(u.heading);
        canvas.drawLine(const Offset(-8, -8), const Offset(8, 8),
            Paint()..color = const Color(0xFF94A3B8)..strokeWidth = 2.2);
        canvas.drawLine(const Offset(-8, 8), const Offset(8, -8),
            Paint()..color = const Color(0xFF94A3B8)..strokeWidth = 2.2);
        final rotorAlpha = acting ? (0.45 + 0.35 * math.sin(u.animPhase * 2.1).abs()) : 0.32;
        final rotorPaint = Paint()..color = const Color(0xFFE2E8F0).withValues(alpha: rotorAlpha);
        for (final ro in const [Offset(-8, -8), Offset(8, -8), Offset(-8, 8), Offset(8, 8)]) {
          canvas.drawCircle(ro, 3.4, rotorPaint);
        }
        canvas.drawCircle(Offset.zero, 4.5, Paint()..color = team);
        canvas.drawCircle(const Offset(4, 0), 2.2, Paint()..color = const Color(0xFF38BDF8));
        canvas.restore();
        break;

      case RtsUnitKind.engineer:
        final step = math.sin(u.animPhase) * 1.5;
        // Welder backpack + bright yellow safety helmet
        canvas.drawRect(Rect.fromLTWH(-5.8, -0.8 + step * 0.2, 3.0, 6.2), Paint()..color = const Color(0xFFFB923C));
        canvas.drawCircle(Offset(0, -4 + step * 0.4), 4.0, Paint()..color = const Color(0xFFFDE047));
        canvas.drawRect(Rect.fromLTWH(-4.4, -3.2 + step * 0.4, 8.8, 1.8), Paint()..color = const Color(0xFFF59E0B));
        canvas.drawRect(Rect.fromLTWH(-3.5, 0, 7, 7), Paint()..color = const Color(0xFF0EA5E9));
        break;

      case RtsUnitKind.infantry:
        // Draw a lively cluster of little troopers ("一堆小人")!
        final count = compact ? 1 : u.squadSize.clamp(1, 5);
        for (var i = 0; i < count; i++) {
          final ox = count == 1 ? 0.0 : ((i % 3) - (count > 2 ? 1 : 0.5)) * 8.5;
          final oy = count == 1 ? 0.0 : (i ~/ 3) * 7.0 - (count > 3 ? 2.5 : 0.0);
          final bobI = math.sin(u.animPhase + i * 1.4) * (u.active ? 1.4 : 0.4);
          canvas.drawCircle(Offset(ox, oy - 3 + bobI), 2.8, Paint()..color = const Color(0xFFE5E7EB));
          canvas.drawRect(Rect.fromLTWH(ox - 2.6, oy - 0.5 + bobI, 5.2, 5.5), Paint()..color = team);
        }
        break;

      case RtsUnitKind.destroyer:
        // Naval Aegis Destroyer with hull, wake, bridge tower, rotating dual turret
        canvas.save();
        canvas.rotate(u.heading);
        // Gentle white water wake
        canvas.drawLine(
          const Offset(-22, -7),
          const Offset(-10, -4),
          Paint()..color = const Color(0xFFE0F2FE).withValues(alpha: acting ? 0.55 : 0.25)..strokeWidth = 2,
        );
        canvas.drawLine(
          const Offset(-22, 7),
          const Offset(-10, 4),
          Paint()..color = const Color(0xFFE0F2FE).withValues(alpha: acting ? 0.55 : 0.25)..strokeWidth = 2,
        );
        _fill.color = const Color(0xFF64748B);
        canvas.drawPath(_destroyerHull, _fill);
        _stroke
          ..color = const Color(0xFFCBD5E1)
          ..strokeWidth = 1.0;
        canvas.drawPath(_destroyerHull, _stroke);
        canvas.drawRect(const Rect.fromLTWH(-12, -5, 16, 10), Paint()..color = team);
        canvas.drawRect(const Rect.fromLTWH(-9, -3.5, 8, 7), Paint()..color = const Color(0xFF0F172A));
        canvas.restore();
        canvas.save();
        canvas.rotate(u.turretAngle);
        final off = -u.recoil * 2.5;
        canvas.drawRect(Rect.fromLTWH(2 + off, -2.5, 12, 2.0), Paint()..color = const Color(0xFFE2E8F0));
        canvas.drawRect(Rect.fromLTWH(2 + off, 0.5, 12, 2.0), Paint()..color = const Color(0xFFE2E8F0));
        canvas.drawCircle(Offset.zero, 4.2, Paint()..color = const Color(0xFF334155));
        canvas.restore();
        break;

      case RtsUnitKind.submarine:
        // Stealth attack submarine with conning tower, periscope, faint wake
        canvas.save();
        canvas.rotate(u.heading);
        canvas.drawLine(
          const Offset(-20, 0),
          const Offset(-12, 0),
          Paint()..color = const Color(0xFF7DD3FC).withValues(alpha: acting ? 0.5 : 0.2)..strokeWidth = 3,
        );
        canvas.drawOval(const Rect.fromLTWH(-16, -5.5, 32, 11), Paint()..color = const Color(0xFF1E293B));
        canvas.drawOval(const Rect.fromLTWH(-13, -4, 26, 8), Paint()..color = const Color(0xFF334155));
        // Conning tower
        canvas.drawRRect(
          RRect.fromRectAndRadius(const Rect.fromLTWH(-5, -2.8, 10, 5.6), const Radius.circular(2.5)),
          Paint()..color = team,
        );
        // Periscope glint
        canvas.drawCircle(const Offset(1, 0), 1.6, Paint()..color = const Color(0xFF38BDF8));
        canvas.restore();
        break;
    }

    // Pending prompt alert icon
    if (u.hasPendingPrompt) {
      final abob = math.sin(sim.worldTime * 6 + u.seed) * 2.5;
      canvas.drawCircle(Offset(0, -u.radius - 11 + abob), 6, Paint()..color = const Color(0xFFFBBF24));
      canvas.drawRect(Rect.fromLTWH(-1.2, -u.radius - 14.5 + abob, 2.4, 4.5), Paint()..color = Colors.black);
    }

    // Selection brackets
    if (selected) {
      _drawSelectionBrackets(canvas, u.radius + 5, const Color(0xFF4ADE80));
    }

    // Subtle retreating indicator ring for units leaving the map edge
    if (u.isRetreating) {
      canvas.drawCircle(
        Offset.zero,
        u.radius + 5.0,
        Paint()
          ..color = const Color(0xFF94A3B8).withValues(alpha: 0.65)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
    }

    // Distinct crimson hazard halo for hostile enemy units & critical HP ring
    if (u.isEnemy) {
      final ep = 0.45 + 0.45 * math.sin(sim.worldTime * 5.8 + u.seed);
      canvas.drawCircle(
        Offset.zero,
        u.radius + 4.5,
        Paint()
          ..color = const Color(0xFFF43F5E).withValues(alpha: ep * 0.72)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );
    } else if (u.lifecycle == RtsEntityLifecycle.critical) {
      final cp = 0.35 + 0.55 * math.sin(sim.worldTime * 8.0 + u.seed);
      canvas.drawCircle(
        Offset.zero,
        u.radius + 3.5,
        Paint()
          ..color = const Color(0xFFEF4444).withValues(alpha: cp)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }

    // Unit shield + HP bar (shown when selected, damaged, enemy, active, or Harvester)
    if (!compact || selected || u.isEnemy || u.unread || u.hasPendingPrompt) {
      if (u.stats.maxShield > 0 && u.stats.shield > 0) {
        _drawHealthBar(
          canvas,
          yOffset: -u.radius - 9.5,
          width: math.max(18, u.radius * 1.4),
          ratio: u.stats.shieldRatio,
          fillColor: const Color(0xFF38BDF8),
          height: 2.2,
          alwaysShow: true,
        );
      }
      _drawHealthBar(
        canvas,
        yOffset: -u.radius - 6,
        width: math.max(18, u.radius * 1.4),
        ratio: u.stats.hpRatio,
        fillColor: u.isEnemy ? const Color(0xFFF43F5E) : null,
        alwaysShow: selected || u.isEnemy || u.active || u.stats.hpRatio < 0.99,
      );
      if (u.unitKind == RtsUnitKind.harvester && u.stats.cargoRatio > 0.02) {
        _drawHealthBar(
          canvas,
          yOffset: -u.radius - 2.5,
          width: math.max(18, u.radius * 1.4),
          ratio: u.stats.cargoRatio,
          fillColor: const Color(0xFFFDE047),
          height: 2.4,
          alwaysShow: true,
        );
      }
    }

    // Veterancy rank chevrons (1..3) or compact numeric star badge (4+: e.g. 5⭐)
    if (u.stats.rank > 0 && (!compact || selected)) {
      if (u.stats.rank > 3) {
        final badgeText = RtsStats.formatRankStars(u.stats.rank);
        final key = Object.hash('rank_badge', u.stats.rank);
        final tp = _cachedPainter(
          key,
          TextSpan(
            text: badgeText,
            style: const TextStyle(
              color: Color(0xFFFDE047),
              fontSize: 8.8,
              fontWeight: FontWeight.w900,
              height: 1.0,
            ),
          ),
        );
        final bx = u.radius + 3.0;
        final by = -u.radius * 0.5;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(bx - 2, by - 2, tp.width + 4, tp.height + 3),
            const Radius.circular(3.5),
          ),
          Paint()..color = const Color(0xFF1F1605).withValues(alpha: 0.90),
        );
        tp.paint(canvas, Offset(bx, by));
      } else {
        final chevPaint = Paint()
          ..color = const Color(0xFFFDE047)
          ..strokeWidth = 1.4
          ..style = PaintingStyle.stroke;
        for (var c = 0; c < u.stats.rank; c++) {
          final cx = u.radius + 5;
          final cy = -6 + c * 4.5;
          canvas.drawLine(Offset(cx - 2.5, cy + 1.5), Offset(cx, cy - 1), chevPaint);
          canvas.drawLine(Offset(cx, cy - 1), Offset(cx + 2.5, cy + 1.5), chevPaint);
        }
      }
    }

    // Overflow badge (+N) shown ONLY when repeated ops exceed the squad expansion cap
    if (u.stackCount > 1 && (!compact || selected)) {
      _drawStackBadge(canvas, '+${u.stackCount - 1}', Offset(-u.radius - 4, -u.radius - 5));
    }

    canvas.restore();
  }

  void _drawProjectiles(Canvas canvas) {
    for (final p in sim.projectiles) {
      final t = p.progress.clamp(0.0, 1.0);
      final arc = math.sin(t * math.pi) * p.arcHeight;
      switch (p.kind) {
        case RtsProjectileKind.laserWeld:
        case RtsProjectileKind.reconPing:
          canvas.drawLine(
            Offset(p.startX, p.startY),
            Offset(p.tx, p.ty),
            Paint()
              ..color = p.color.withValues(alpha: (1 - t) * 0.85)
              ..strokeWidth = p.kind == RtsProjectileKind.laserWeld ? 2.4 : 1.6,
          );
          break;
        case RtsProjectileKind.tracer:
          final prevT = (t - 0.14).clamp(0.0, 1.0);
          final px = p.startX + (p.tx - p.startX) * prevT;
          final py = p.startY + (p.ty - p.startY) * prevT;
          canvas.drawLine(
            Offset(px, py),
            Offset(p.x, p.y),
            Paint()
              ..color = p.color
              ..strokeWidth = 2.6
              ..strokeCap = StrokeCap.round,
          );
          break;
        case RtsProjectileKind.shell:
        case RtsProjectileKind.rocket:
        case RtsProjectileKind.samMissile:
          // Ground shadow beneath arcing shell / missile!
          canvas.drawCircle(
            Offset(p.x, p.y),
            3.2,
            Paint()..color = Colors.black.withValues(alpha: 0.35),
          );
          if (p.kind == RtsProjectileKind.rocket || p.kind == RtsProjectileKind.samMissile) {
            final tailT = (t - 0.10).clamp(0.0, 1.0);
            final tx = p.startX + (p.tx - p.startX) * tailT;
            final ty = p.startY + (p.ty - p.startY) * tailT - math.sin(tailT * math.pi) * p.arcHeight;
            canvas.drawLine(
              Offset(tx, ty),
              Offset(p.x, p.y - arc),
              Paint()
                ..color = const Color(0xFFFB923C).withValues(alpha: 0.82)
                ..strokeWidth = 3.0
                ..strokeCap = StrokeCap.round,
            );
          }
          canvas.drawCircle(
            Offset(p.x, p.y - arc),
            p.kind == RtsProjectileKind.shell ? 4.2 : 3.4,
            Paint()..color = p.color,
          );
          canvas.drawCircle(
            Offset(p.x, p.y - arc),
            2.0,
            Paint()..color = Colors.white,
          );
          break;
      }
    }
  }

  void _drawParticles(Canvas canvas) {
    if (sim.activeParticleCount == 0) return;
    for (final p in sim.aliveParticles) {
      final t = (p.age / p.life).clamp(0.0, 1.0);
      final alpha = (1.0 - t).clamp(0.0, 1.0);
      if (p.isRing) {
        _stroke
          ..color = p.color.withValues(alpha: alpha * 0.78)
          ..strokeWidth = 2.2 * (1 - t * 0.5);
        canvas.drawCircle(
          Offset(p.x, p.y),
          p.size * (0.4 + t * 1.15),
          _stroke,
        );
      } else {
        _fill.color = p.color.withValues(alpha: alpha * 0.85);
        canvas.drawCircle(
          Offset(p.x, p.y),
          p.size * (1.0 - t * 0.45),
          _fill,
        );
      }
    }
  }

  void _drawFloatTexts(Canvas canvas) {
    if (sim.activeTextCount == 0) return;
    for (final ft in sim.aliveFloatTexts) {
      final t = (ft.age / ft.life).clamp(0.0, 1.0);
      final alpha = (1.0 - t).clamp(0.0, 1.0);
      // Quantize alpha into 5 buckets (0.2..1.0) so ZERO offscreen saveLayer
      // targets and ZERO per-frame TextPainter allocations ever happen!
      final bucket = (alpha * 5).ceil().clamp(1, 5);
      final qa = bucket / 5.0;
      final key = Object.hash(ft.text, ft.color.toARGB32(), bucket);
      var tp = _floatTextCache[key];
      if (tp == null) {
        if (_floatTextCache.length > 96) {
          for (final p in _floatTextCache.values) {
            p.dispose();
          }
          _floatTextCache.clear();
        }
        tp = TextPainter(
          text: TextSpan(
            text: ft.text,
            style: TextStyle(
              color: ft.color.withValues(alpha: qa),
              fontSize: 12,
              fontWeight: FontWeight.w800,
              shadows: [
                Shadow(
                  color: Colors.black.withValues(alpha: qa * 0.9),
                  blurRadius: 3,
                ),
              ],
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        _floatTextCache[key] = tp;
      }
      tp.paint(canvas, Offset(ft.x - tp.width * 0.5, ft.y - tp.height * 0.5));
    }
  }

  TextPainter _cachedPainter(int key, TextSpan span) {
    final existing = labelCache[key];
    if (existing != null) return existing;
    if (labelCache.length > 260) {
      for (final p in labelCache.values) {
        p.dispose();
      }
      labelCache.clear();
    }
    final tp = TextPainter(
      text: span,
      textDirection: TextDirection.ltr,
    )..layout();
    labelCache[key] = tp;
    return tp;
  }

  void _drawStackBadge(Canvas canvas, String text, Offset origin) {
    final tp = _cachedPainter(
      Object.hash('stk', text),
      TextSpan(
        text: text,
        style: const TextStyle(
          color: Color(0xFFFEF08A),
          fontSize: 8.5,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
    final rect = Rect.fromLTWH(origin.dx, origin.dy, tp.width + 5, tp.height + 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(3)),
      Paint()..color = const Color(0xFF0F172A).withValues(alpha: 0.9),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(3)),
      Paint()
        ..color = const Color(0xFFF59E0B).withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
    tp.paint(canvas, Offset(rect.left + 2.5, rect.top + 1));
  }

  void _drawLabels(
    Canvas canvas,
    Size viewport,
    List<RtsEntity> visible,
    RtsEntity? selected,
    Rect innerRect,
    Rect outerRect, {
    Set<String> selectedSquadKeys = const <String>{},
  }) {
    if (settings.labelDensity == BattleLabelDensity.minimal &&
        selected == null &&
        multiSelectedIds.isEmpty) {
      return;
    }
    final hasSquadSpotlight =
        selectedSquadKeys.isNotEmpty || selected != null || multiSelectedIds.isNotEmpty;
    _labelCandScratch.clear();
    final densityAll = settings.labelDensity == BattleLabelDensity.all;
    final secondaryAlpha = RtsViewportStreamer.secondaryLabelAlpha(camera.zoom);
    final showSecondary = secondaryAlpha > 0.03;
    for (var i = 0; i < visible.length; i++) {
      final e = visible[i];
      if (e.isDying || !sim.isEntityVisible(e)) continue;
      final isExp = _isExplicitlySelected(e.id);
      final inSquad = hasSquadSpotlight &&
          isEntityInAnySquad(
            e,
            selectedSquadKeys,
            selectedEntityId: selectedEntityId,
            multiSelectedIds: multiSelectedIds,
          );
      if (isExp ||
          inSquad ||
          (densityAll
              ? (e.isBuilding || e.isResource || e.active)
              : (e.showLabel || (showSecondary && e.isBuilding)))) {
        _labelCandScratch.add(e);
      }
    }
    _labelCandScratch.sort((a, b) {
      final aExp = _isExplicitlySelected(a.id);
      final bExp = _isExplicitlySelected(b.id);
      if (aExp != bExp) return aExp ? -1 : 1;
      if (hasSquadSpotlight) {
        final aIn = isEntityInAnySquad(
          a,
          selectedSquadKeys,
          selectedEntityId: selectedEntityId,
          multiSelectedIds: multiSelectedIds,
        );
        final bIn = isEntityInAnySquad(
          b,
          selectedSquadKeys,
          selectedEntityId: selectedEntityId,
          multiSelectedIds: multiSelectedIds,
        );
        if (aIn != bIn) return aIn ? -1 : 1;
      }
      return b.labelPriority.compareTo(a.labelPriority);
    });

    _placedScratch.clear();
    final maxLabels = densityAll
        ? 48
        : (world.isSkirmish ? 22 : (camera.zoom >= 0.7 ? 34 : 26));

    for (var i = 0; i < _labelCandScratch.length; i++) {
      final e = _labelCandScratch[i];
      final isSel = _isExplicitlySelected(e.id);
      final inSquad = hasSquadSpotlight &&
          isEntityInAnySquad(
            e,
            selectedSquadKeys,
            selectedEntityId: selectedEntityId,
            multiSelectedIds: multiSelectedIds,
          );
      if (_placedScratch.length >= maxLabels && !isSel && !inSquad) break;
      final dimMul = hasSquadSpotlight && !inSquad ? 0.42 : 1.0;
      final baseLabelAlpha = isSel
          ? 1.0
          : (RtsViewportStreamer.computeEntityFadeAlpha(e, innerRect, outerRect) *
              (inSquad || e.showLabel || densityAll ? 1.0 : secondaryAlpha) *
              dimMul);
      if (baseLabelAlpha <= 0.04) continue;
      final phaseInfo = (camera.zoom >= 0.30 && e.id.startsWith('army:') && e.armyRef != null)
          ? world.phaseByArmyKey[e.armyRef!.key]
          : null;
      final showPhasePrefix = phaseInfo != null &&
          (isSel || e.isLiveActive || e.hasPendingPrompt || phaseInfo.phase == RtsTaskPhase.debugging);
      final rawText = e.label.length > 16 ? '${e.label.substring(0, 15)}…' : e.label;
      final isMonument = e.isBuilding && e.buildingKind == RtsBuildingKind.monument;
      final monOwnerTag = isMonument && e.armyRef != null && (isSel || camera.zoom >= 0.45)
          ? ' · ${e.stackCount > 1 ? '${e.stackCount}对话' : (e.armyRef!.title.length > 6 ? '${e.armyRef!.title.substring(0, 6)}…' : e.armyRef!.title)}'
          : '';
      final displayText = showPhasePrefix
          ? '[${phaseInfo.phase.shortLabel}] $rawText'
          : '$rawText$monOwnerTag';
      final alphaBucket = (isSel || inSquad) ? 5 : (baseLabelAlpha * 5).ceil().clamp(1, 5);
      final qa = alphaBucket / 5.0;
      final key = Object.hash(
        displayText,
        isSel,
        inSquad,
        e.isBuilding,
        e.isEnemy,
        showPhasePrefix ? phaseInfo.phase.index : -1,
        alphaBucket,
      );
      final tp = _cachedPainter(
        key,
        TextSpan(
          text: displayText,
          style: TextStyle(
            color: (isSel
                    ? const Color(0xFFFEF08A)
                    : (inSquad
                        ? (e.isEnemy ? const Color(0xFFFFE4E6) : const Color(0xFFFEF9C3))
                        : (e.isEnemy ? const Color(0xFFFECDD3) : const Color(0xFFF1F5F9))))
                .withValues(alpha: qa),
            fontSize: e.isBuilding || isSel ? 11.5 : 10.5,
            fontWeight: e.isBuilding || isSel || inSquad ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
      );

      final padX = 5.0;
      final padY = 2.0;
      final rect = Rect.fromCenter(
        center: Offset(e.x, e.y + e.radius + 11),
        width: tp.width + padX * 2,
        height: tp.height + padY * 2,
      );
      if (!isSel) {
        var overlap = false;
        for (var j = 0; j < _placedScratch.length; j++) {
          if (_placedScratch[j].overlaps(rect)) {
            overlap = true;
            break;
          }
        }
        if (overlap) continue;
      }
      _placedScratch.add(rect);

      _fill.color = (isSel
              ? const Color(0xFF0F2F1F)
              : (inSquad
                  ? (e.isEnemy ? const Color(0xFF4C1120) : const Color(0xFF133626))
                  : (e.isEnemy ? const Color(0xFF3F0D18) : const Color(0xFF0F172A))))
          .withValues(alpha: (inSquad ? 0.90 : 0.80) * qa);
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      canvas.drawRRect(rrect, _fill);
      if (isSel || inSquad || e.isBuilding || e.isEnemy) {
        _stroke
          ..color = (isSel
                  ? const Color(0xFF4ADE80)
                  : (inSquad
                      ? (e.isEnemy
                          ? const Color(0xFFFDA4AF)
                          : (e.id.startsWith('gfile:')
                              ? const Color(0xFF67E8F9)
                              : const Color(0xFF86EFAC)))
                      : (e.isEnemy ? const Color(0xFFF43F5E) : e.teamColor)))
              .withValues(alpha: (inSquad ? 0.92 : 0.78) * qa)
          ..strokeWidth = inSquad ? 1.3 : 1.0;
        canvas.drawRRect(rrect, _stroke);
      }
      tp.paint(canvas, Offset(rect.left + padX, rect.top + padY));
    }
  }

  void _drawReplayBeatRing(Canvas canvas, RtsEntity e) {
    final pulse = 0.5 + 0.5 * math.sin(sim.worldTime * 7.5);
    final r = e.radius + 9 + pulse * 8;
    canvas.drawCircle(
      e.position,
      r,
      Paint()
        ..color = const Color(0xFFFDE047).withValues(alpha: 0.22 + pulse * 0.14)
        ..style = PaintingStyle.fill,
    );
    canvas.drawCircle(
      e.position,
      r,
      Paint()
        ..color = const Color(0xFFFDE047).withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4,
    );
  }

  void _drawSelectionBrackets(Canvas canvas, double r, Color color) {
    _stroke
      ..color = color
      ..strokeWidth = 2.2;
    final len = math.max(6.0, r * 0.34);
    // 4 classic Red Alert corner brackets
    canvas.drawLine(Offset(-r, -r), Offset(-r + len, -r), _stroke);
    canvas.drawLine(Offset(-r, -r), Offset(-r, -r + len), _stroke);
    canvas.drawLine(Offset(r, -r), Offset(r - len, -r), _stroke);
    canvas.drawLine(Offset(r, -r), Offset(r, -r + len), _stroke);
    canvas.drawLine(Offset(-r, r), Offset(-r + len, r), _stroke);
    canvas.drawLine(Offset(-r, r), Offset(-r, r - len), _stroke);
    canvas.drawLine(Offset(r, r), Offset(r - len, r), _stroke);
    canvas.drawLine(Offset(r, r), Offset(r, r - len), _stroke);
  }

  void _drawHealthBar(
    Canvas canvas, {
    required double yOffset,
    required double width,
    required double ratio,
    double height = 3.5,
    Color? fillColor,
    bool alwaysShow = false,
  }) {
    if (!alwaysShow) return;
    final clamped = ratio.clamp(0.0, 1.0);
    final col = fillColor ??
        (clamped > 0.6
            ? const Color(0xFF4ADE80)
            : (clamped > 0.3 ? const Color(0xFFFBBF24) : const Color(0xFFEF4444)));
    final bg = Rect.fromLTWH(-width * 0.5, yOffset, width, height);
    _fill.color = Colors.black.withValues(alpha: 0.72);
    canvas.drawRect(bg, _fill);
    _fill.color = col;
    canvas.drawRect(Rect.fromLTWH(-width * 0.5, yOffset, width * clamped, height), _fill);
  }

  void _drawDashedLine(Canvas canvas, Offset a, Offset b, Color color, double width) {
    final diff = b - a;
    final len = diff.distance;
    if (len < 1) return;
    final dir = diff / len;
    const dash = 8.0;
    const gap = 6.0;
    _line
      ..color = color
      ..strokeWidth = width;
    for (var d = 0.0; d < len; d += dash + gap) {
      final p1 = a + dir * d;
      final p2 = a + dir * math.min(len, d + dash);
      canvas.drawLine(p1, p2, _line);
    }
  }

  void _drawSelectionBox(
    Canvas canvas,
    Rect box,
    List<RtsEntity> groundItems,
    List<RtsEntity> airItems,
  ) {
    final rect = Rect.fromLTRB(
      math.min(box.left, box.right),
      math.min(box.top, box.bottom),
      math.max(box.left, box.right),
      math.max(box.top, box.bottom),
    );
    if (rect.width < 2 && rect.height < 2) return;

    // Preview highlight rings for units currently swept by the marquee box
    final invZoom = (1.0 / camera.zoom).clamp(0.4, 3.2);
    var alliedHits = 0;
    void preview(List<RtsEntity> list) {
      for (var i = 0; i < list.length; i++) {
        final e = list[i];
        if (!e.isUnit || e.isDying || !sim.isEntityVisible(e)) continue;
        if (!rect.contains(e.position)) continue;
        if (!e.isEnemy) alliedHits++;
        _stroke
          ..color = (e.isEnemy ? const Color(0xFFFDA4AF) : const Color(0xFFFEF08A))
              .withValues(alpha: 0.92)
          ..strokeWidth = 2.0 * invZoom;
        canvas.drawCircle(e.position, e.radius + 5.0 * invZoom, _stroke);
      }
    }
    preview(groundItems);
    preview(airItems);

    _fill.color = const Color(0xFF4ADE80).withValues(alpha: 0.14);
    canvas.drawRect(rect, _fill);

    _stroke
      ..color = const Color(0xFF4ADE80).withValues(alpha: 0.94)
      ..strokeWidth = 1.9 * invZoom;
    canvas.drawRect(rect, _stroke);

    // Classic Red Alert bright corner ticks
    final tick = math.min(
      math.max(10.0 * invZoom, 10.0),
      math.min(rect.width, rect.height) * 0.35,
    );
    _stroke
      ..color = const Color(0xFFFEF08A)
      ..strokeWidth = 2.6 * invZoom;
    canvas.drawLine(rect.topLeft, rect.topLeft + Offset(tick, 0), _stroke);
    canvas.drawLine(rect.topLeft, rect.topLeft + Offset(0, tick), _stroke);
    canvas.drawLine(rect.topRight, rect.topRight + Offset(-tick, 0), _stroke);
    canvas.drawLine(rect.topRight, rect.topRight + Offset(0, tick), _stroke);
    canvas.drawLine(rect.bottomLeft, rect.bottomLeft + Offset(tick, 0), _stroke);
    canvas.drawLine(rect.bottomLeft, rect.bottomLeft + Offset(0, -tick), _stroke);
    canvas.drawLine(rect.bottomRight, rect.bottomRight + Offset(-tick, 0), _stroke);
    canvas.drawLine(rect.bottomRight, rect.bottomRight + Offset(0, -tick), _stroke);

    if (alliedHits > 0) {
      final badge = '框选 $alliedHits';
      final tp = _cachedPainter(
        Object.hash('selbox', badge),
        TextSpan(
          text: badge,
          style: TextStyle(
            color: const Color(0xFFDCFCE7),
            fontSize: 11.5 * invZoom,
            fontWeight: FontWeight.w900,
          ),
        ),
      );
      final padX = 6.0 * invZoom;
      final padY = 2.5 * invZoom;
      final br = Rect.fromLTWH(
        rect.left,
        rect.top - tp.height - padY * 2 - 4.0 * invZoom,
        tp.width + padX * 2,
        tp.height + padY * 2,
      );
      _fill.color = const Color(0xFF064E3B).withValues(alpha: 0.92);
      canvas.drawRRect(RRect.fromRectAndRadius(br, Radius.circular(4 * invZoom)), _fill);
      tp.paint(canvas, Offset(br.left + padX, br.top + padY));
    }
  }

  @override
  bool shouldRepaint(covariant RtsPainter oldDelegate) =>
      oldDelegate.world != world ||
      oldDelegate.selectedEntityId != selectedEntityId ||
      oldDelegate.multiSelectedIds.length != multiSelectedIds.length ||
      !identical(oldDelegate.multiSelectedIds, multiSelectedIds) ||
      oldDelegate.selectionBoxWorld != selectionBoxWorld ||
      oldDelegate.followEntityId != followEntityId ||
      oldDelegate.arrangeMode != arrangeMode ||
      oldDelegate.draggingEntityId != draggingEntityId ||
      oldDelegate.settings != settings ||
      oldDelegate.terrain.image != terrain.image;
}
