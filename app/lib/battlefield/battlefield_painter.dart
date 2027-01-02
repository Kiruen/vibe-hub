import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'battlefield_camera.dart';
import 'battlefield_models.dart';
import 'battlefield_settings.dart';
import 'battlefield_simulation.dart';
import 'pixel_atlas.dart';
import 'terrain_cache.dart';

/// Shared cached tactical plaque renderer + screen-space collision culler so
/// labels NEVER pile up into unreadable soup on crowded maps.
class TacticalLabelRenderer {
  TacticalLabelRenderer(this.cache);
  final Map<int, TextPainter> cache;
  final List<Rect> _placedScreenRects = [];

  void resetFrame() => _placedScreenRects.clear();

  /// Reserve a screen-space rect unconditionally (used for higher-priority banners).
  bool tryPlace(Rect screenRect, {bool force = false}) {
    if (!force) {
      for (final existing in _placedScreenRects) {
        if (existing.overlaps(screenRect)) return false;
      }
    }
    _placedScreenRects.add(screenRect);
    return true;
  }

  TextPainter getPainter(
    String text,
    Color fg,
    double fontSize, {
    double maxWidth = 180,
  }) {
    final key = Object.hash(text, fg.toARGB32(), (fontSize * 2).round());
    var tp = cache[key];
    if (tp == null) {
      if (cache.length > 320) {
        cache.remove(cache.keys.first);
      }
      tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: fg,
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
            height: 1.1,
          ),
        ),
        maxLines: 1,
        ellipsis: '…',
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: maxWidth);
      cache[key] = tp;
    }
    return tp;
  }

  void drawPlaque(
    Canvas canvas,
    Offset center,
    String text, {
    required Color bg,
    required Color border,
    required Color fg,
    required double fontSize,
    double padX = 6,
    double padY = 2,
    double maxWidth = 180,
  }) {
    final tp = getPainter(text, fg, fontSize, maxWidth: maxWidth);
    final rect = Rect.fromCenter(
      center: center,
      width: tp.width + padX * 2,
      height: tp.height + padY * 2,
    );
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(3.5));
    canvas.drawRRect(rr, Paint()..color = bg);
    canvas.drawRRect(
      rr,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
    tp.paint(canvas, Offset(rect.left + padX, rect.top + padY));
  }
}

/// Ultra-fast batched CustomPainter for the Modern Warfare Global Theater.
class BattlefieldPainter extends CustomPainter {
  BattlefieldPainter({
    required this.world,
    required this.camera,
    required this.simulation,
    required this.settings,
    required this.filter,
    required this.atlas,
    required this.terrain,
    required this.selectedArmyKey,
    required this.selectedTownId,
    required this.resolvedTime,
    required this.labelCache,
  });

  final BattleWorldSnapshot world;
  final BattlefieldCamera camera;
  final BattlefieldSimulation simulation;
  final BattlefieldSettings settings;
  final BattleFilter filter;
  final PixelAtlas? atlas;
  final TerrainCache terrain;
  final String? selectedArmyKey;
  final String? selectedTownId;
  final BattleTimeOfDay resolvedTime;
  final Map<int, TextPainter> labelCache;

  final Paint _pixelPaint = Paint()
    ..filterQuality = FilterQuality.none
    ..isAntiAlias = false;

  @override
  void paint(Canvas canvas, Size size) {
    final t = simulation.elapsedSec;
    final eink = settings.einkFriendly;
    final lod = camera.lod;
    final labels = TacticalLabelRenderer(labelCache);

    // Layer 0: Deep tactical slate sea
    final seaColor = eink
        ? const Color(0xFFFFFFFF)
        : switch (resolvedTime) {
            BattleTimeOfDay.dusk => const Color(0xFF142231),
            BattleTimeOfDay.night => const Color(0xFF0A141E),
            _ => const Color(0xFF112636),
          };
    canvas.drawRect(Offset.zero & size, Paint()..color = seaColor);

    canvas.save();
    canvas.translate(size.width * 0.5, size.height * 0.5);
    canvas.scale(camera.zoom, camera.zoom);
    canvas.translate(-camera.x, -camera.y);

    final visible = camera.visibleWorldRect(size, margin: 140);

    // Faint tactical coordinate grid across the ocean
    _drawTacticalGrid(
      canvas,
      visible,
      eink ? const Color(0x18000000) : const Color(0x1638BDF8),
    );

    // Subtle sonar ripple arcs
    if (!eink && settings.showCoastRipples && lod != BattleLodLevel.strategic) {
      _drawOceanWaves(canvas, visible, t);
    }

    // Layer 1: Pre-baked terrain bitmap (single GPU draw call!)
    final terrainImg = terrain.image;
    if (terrainImg != null) {
      canvas.drawImageRect(
        terrainImg,
        Rect.fromLTWH(
          0,
          0,
          terrainImg.width.toDouble(),
          terrainImg.height.toDouble(),
        ),
        terrain.worldBounds,
        _pixelPaint,
      );
    }

    // Layer 2: Command / fork supply lines
    if (settings.showSupplyLines && world.supplyLines.isNotEmpty) {
      _drawSupplyLines(canvas, visible, t, eink);
    }

    final atlasLocal = atlas;
    final transforms = <RSTransform>[];
    final srcRects = <Rect>[];
    final colors = <Color>[];
    final hasFilter = filter.isActive;

    // Layer 3: Army Group HQ Bunkers
    for (final town in world.towns) {
      if (!visible.inflate(100).contains(Offset(town.x, town.y))) continue;
      if (town.id == selectedTownId) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(town.bayRect.inflate(4), const Radius.circular(10)),
          Paint()
            ..color = const Color(0xFFFACC15).withValues(alpha: 0.85)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.6,
        );
      }
      if (atlasLocal != null) {
        final sid = town.pinned ? SpriteId.hqPinned : SpriteId.hqBunker;
        final sr = atlasLocal.rectOf(sid);
        transforms.add(RSTransform.fromComponents(
          rotation: 0,
          scale: town.pinned ? 1.55 : 1.4,
          anchorX: sr.width * 0.5,
          anchorY: sr.height * 0.72,
          translateX: town.x,
          translateY: town.y,
        ));
        srcRects.add(sr);
        colors.add(const Color(0xFFFFFFFF));
      }
    }

    // Layer 4: Legions (frustum-culled, crisp modern sprites!)
    final frameToggle = (t * 4.5).floor().isOdd;
    final nightLights = <Offset>[];
    final visibleLabelCandidates = <BattleArmy>[];

    for (final army in world.armies) {
      final pos = simulation.visualPosOf(army);
      if (!visible.contains(pos)) continue;

      final matches = !hasFilter || filter.matches(army);
      final alpha = matches ? 1.0 : 0.20;
      final isSelected = army.key == selectedArmyKey;
      final flash = simulation.flashIntensity(army.key);

      if (resolvedTime == BattleTimeOfDay.night &&
          !eink &&
          matches &&
          (army.isActiveVisual || isSelected || army.pinned)) {
        nightLights.add(pos);
      }

      // Subtle tactical formation pad grouping each sub-legion's squad cleanly
      if (!army.isReserve && lod != BattleLodLevel.strategic) {
        canvas.drawOval(
          Rect.fromCenter(center: Offset(pos.dx, pos.dy + 4), width: 64, height: 34),
          Paint()
            ..color = (eink ? const Color(0x14000000) : const Color(0x2E0F172A)),
        );
        canvas.drawOval(
          Rect.fromCenter(center: Offset(pos.dx, pos.dy + 4), width: 64, height: 34),
          Paint()
            ..color = (eink
                    ? const Color(0x30111827)
                    : army.unitClass.color.withValues(alpha: alpha * 0.30))
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0,
        );
      }

      if (isSelected) {
        final pulse = 1.0 + math.sin(t * 7.0) * 0.08;
        final w = army.isReserve ? 38.0 : 72.0;
        final h = army.isReserve ? 26.0 : 42.0;
        canvas.drawOval(
          Rect.fromCenter(center: Offset(pos.dx, pos.dy + 3), width: w * pulse, height: h * pulse),
          Paint()
            ..color = const Color(0xFFFACC15)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.4,
        );
      } else if (army.isFighting && matches) {
        final pulse = 0.28 + math.sin(t * 6.5 + army.seed) * 0.20;
        final w = army.isReserve ? 34.0 : 68.0;
        final h = army.isReserve ? 22.0 : 38.0;
        canvas.drawOval(
          Rect.fromCenter(center: Offset(pos.dx, pos.dy + 3), width: w, height: h),
          Paint()
            ..color = (eink ? const Color(0xFF111827) : const Color(0xFFEF4444))
                .withValues(alpha: pulse),
        );
      } else if (army.hasPendingPrompt && matches) {
        final pulse = 0.28 + math.sin(t * 8.0 + army.seed) * 0.20;
        final w = army.isReserve ? 34.0 : 68.0;
        final h = army.isReserve ? 22.0 : 38.0;
        canvas.drawOval(
          Rect.fromCenter(center: Offset(pos.dx, pos.dy + 3), width: w, height: h),
          Paint()..color = const Color(0xFFF59E0B).withValues(alpha: pulse),
        );
      }

      // Strategic zoom OR compact reserve rows render crisp 3-pip tactical squad clusters
      if (lod == BattleLodLevel.strategic ||
          (army.isReserve && lod == BattleLodLevel.tactical && !isSelected)) {
        final dotColor = (eink
                ? const Color(0xFF111827)
                : (army.isFighting
                    ? const Color(0xFFEF4444)
                    : army.unitClass.color))
            .withValues(alpha: alpha * (army.isReserve ? 0.85 : 1.0));
        final dotPaint = Paint()..color = dotColor;
        final pip = isSelected
            ? 5.8
            : (army.isActiveVisual ? 4.8 : (army.isReserve ? 3.4 : 4.2));
        final spreadX = army.isReserve ? 5.8 : 8.5;
        final spreadY = army.isReserve ? 3.6 : 5.0;
        // Render a cohesive 4-pip squad cluster for frontline, 3-pip for reserve
        canvas.drawRect(
          Rect.fromCenter(center: Offset(pos.dx - spreadX, pos.dy + spreadY), width: pip, height: pip),
          dotPaint,
        );
        canvas.drawRect(
          Rect.fromCenter(center: Offset(pos.dx + spreadX, pos.dy + spreadY), width: pip, height: pip),
          dotPaint,
        );
        canvas.drawRect(
          Rect.fromCenter(center: Offset(pos.dx, pos.dy - spreadY * 0.8), width: pip * 1.25, height: pip * 1.25),
          dotPaint,
        );
        if (!army.isReserve) {
          canvas.drawRect(
            Rect.fromCenter(center: Offset(pos.dx, pos.dy + spreadY * 1.45), width: pip, height: pip),
            dotPaint,
          );
        }
        if (army.unread || isSelected) {
          canvas.drawRect(
            Rect.fromCenter(
              center: pos,
              width: spreadX * 2 + pip * 1.8,
              height: spreadY * 3 + pip * 1.6,
            ),
            Paint()
              ..color = (isSelected
                      ? const Color(0xFFFACC15)
                      : const Color(0xFFFBBF24))
                  .withValues(alpha: alpha)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.3,
          );
        }
        if (isSelected || army.isActiveVisual) {
          visibleLabelCandidates.add(army);
        }
        continue;
      }

      if (atlasLocal != null) {
        final tint = Color.fromARGB(
          (alpha * 255).round(),
          255,
          flash > 0 ? 245 : 255,
          flash > 0 ? 210 : 255,
        );

        final actionFrame = army.isActiveVisual
            ? ((t * 5.6 + army.seed * 0.1).floor().isOdd)
            : (settings.showAmbientLife && frameToggle && (army.seed % 3 == 0));

        // Render a TRUE multi-unit Modern Warfare squad ("一堆小人"), NEVER a lone sprite!
        final squadCount = army.isReserve
            ? 3
            : _computeSquadCount(army);
        final offsets = army.isReserve ? _reserveSquadOffsets : _frontSquadOffsets;

        void pushUnit(
          SpriteId sid,
          double dx,
          double dy,
          double scale,
          bool isAir,
          int memberSeed,
        ) {
          final ur = atlasLocal.rectOf(sid);
          final bob = isAir
              ? math.sin(t * 4.5 + memberSeed) * 2.0
              : (army.isActiveVisual
                  ? math.sin(t * 7.5 + memberSeed).abs() * -1.4
                  : 0.0);
          transforms.add(RSTransform.fromComponents(
            rotation: 0,
            scale: scale,
            anchorX: ur.width * 0.5,
            anchorY: ur.height * 0.85,
            translateX: pos.dx + dx,
            translateY: pos.dy + dy + bob,
          ));
          srcRects.add(ur);
          colors.add(tint);
        }

        // Back-to-front ordering so front troopers naturally overlap rear ranks.
        final memberIndices = List<int>.generate(squadCount, (i) => i)
          ..sort((a, b) => offsets[a].dy.compareTo(offsets[b].dy));

        for (final mi in memberIndices) {
          final off = offsets[mi];
          final memberAnim = army.isActiveVisual
              ? ((t * 5.6 + army.seed * 0.1 + mi * 0.45).floor().isOdd)
              : (actionFrame && ((army.seed + mi) % 2 == 0));
          final isCommander = mi == 0;
          final spriteId = isCommander
              ? PixelAtlas.unitSprite(army.unitClass, memberAnim)
              : _squadMemberSprite(army, mi, memberAnim);
          final isAir = isCommander
              ? (army.unitClass == UnitClass.chopper ||
                  army.unitClass == UnitClass.drone)
              : (spriteId == SpriteId.chopperA ||
                  spriteId == SpriteId.chopperB ||
                  spriteId == SpriteId.droneA ||
                  spriteId == SpriteId.droneB);
          final scale = army.isReserve
              ? (isCommander ? 0.72 : 0.56)
              : (isCommander
                  ? (1.02 + (army.powerLevel - 1) * 0.06) *
                      (isSelected ? 1.12 : 1.0)
                  : (0.70 + (mi % 2 == 0 ? 0.04 : 0.0)) *
                      (isSelected ? 1.08 : 1.0));
          pushUnit(spriteId, off.dx, off.dy + 4, scale, isAir, army.seed + mi);
        }

        // Escort satellites orbiting T3 command vehicles (merged native Codex units)
        if (!army.isReserve && army.satellites.isNotEmpty) {
          for (final sat in army.satellites) {
            final ang = sat.orbitAngle + t * (sat.active ? 1.2 : 0.3);
            final sx = math.cos(ang) * (sat.orbitRadius + 10);
            final sy = math.sin(ang) * (sat.orbitRadius * 0.58 + 5);
            final sr = PixelAtlas.unitSprite(
              sat.unitClass,
              sat.active && frameToggle,
            );
            pushUnit(sr, sx, sy, 0.62, false, army.seed + 33);
          }
        }

        void pushBadge(SpriteId sid, double ox, double oy, double scale) {
          final br = atlasLocal.rectOf(sid);
          transforms.add(RSTransform.fromComponents(
            rotation: 0,
            scale: scale,
            anchorX: br.width * 0.5,
            anchorY: br.height * 0.5,
            translateX: pos.dx + ox,
            translateY: pos.dy + oy,
          ));
          srcRects.add(br);
          colors.add(tint);
        }

        final badgeY = army.isReserve ? -16.0 : -24.0;
        if (army.hasPendingPrompt) {
          pushBadge(SpriteId.alertQuest, 0, badgeY, 1.18);
        } else if (army.unread) {
          pushBadge(SpriteId.alertBang, 0, badgeY, 1.08);
        } else if (army.pinned) {
          pushBadge(SpriteId.crown, 0, badgeY, 0.98);
        } else if (army.stance == ArmyStance.paused) {
          pushBadge(SpriteId.pauseBadge, 0, badgeY, 0.98);
        }

        // Micro artifact indicators when zoomed close
        if (lod == BattleLodLevel.closeup && !army.isReserve) {
          if (army.artifactSummary.finalCount > 0) {
            pushBadge(SpriteId.star, 26, -18, 0.9);
          }
          if (army.hasDraft) pushBadge(SpriteId.quill, -26, -12, 0.9);
          if (army.hasNote) pushBadge(SpriteId.scroll, 26, -8, 0.85);
        }
      }

      if (matches || isSelected) {
        visibleLabelCandidates.add(army);
      }
    }

    // Submit ALL dynamic sprites in ONE batched GPU draw call!
    if (atlasLocal != null && transforms.isNotEmpty) {
      canvas.drawAtlas(
        atlasLocal.image,
        transforms,
        srcRects,
        colors,
        BlendMode.modulate,
        null,
        _pixelPaint,
      );
    }

    // Layer 5: Particles (sparks, blasts, shockwave rings)
    if (settings.showParticles) {
      _drawParticles(canvas, visible, eink);
    }

    // Layer 6: Priority-sorted anti-overlap labels
    _drawLabelsWithAntiOverlap(
      canvas,
      size,
      visible,
      lod,
      eink,
      visibleLabelCandidates,
      labels,
    );

    // Layer 7: Floating combat texts
    if (settings.showFloatingText) {
      _drawFloatingTexts(canvas, visible, eink);
    }

    // Night vision radar glow pools
    if (resolvedTime == BattleTimeOfDay.night &&
        !eink &&
        nightLights.isNotEmpty) {
      final glowPaint = Paint()
        ..color = const Color(0x1E34D399)
        ..blendMode = BlendMode.plus;
      for (final pt in nightLights) {
        canvas.drawCircle(pt, 32, glowPaint);
      }
    }

    canvas.restore();

    // Global tactical atmospheric tint
    if (!eink) {
      final tint = switch (resolvedTime) {
        BattleTimeOfDay.dusk => const Color(0x22C2410C),
        BattleTimeOfDay.night => const Color(0x46051F14),
        _ => null,
      };
      if (tint != null) {
        canvas.drawRect(Offset.zero & size, Paint()..color = tint);
      }
    }
  }

  void _drawTacticalGrid(Canvas canvas, Rect visible, Color color) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.0;
    const step = 128.0;
    final sx = (visible.left / step).floor() * step;
    final sy = (visible.top / step).floor() * step;
    for (var x = sx; x < visible.right; x += step) {
      canvas.drawLine(Offset(x, visible.top), Offset(x, visible.bottom), p);
    }
    for (var y = sy; y < visible.bottom; y += step) {
      canvas.drawLine(Offset(visible.left, y), Offset(visible.right, y), p);
    }
  }

  void _drawOceanWaves(Canvas canvas, Rect visible, double t) {
    final p = Paint()
      ..color = const Color(0x1E38BDF8)
      ..strokeWidth = 1.6;
    const stepX = 120.0;
    const stepY = 96.0;
    final startX = (visible.left / stepX).floor() * stepX;
    final startY = (visible.top / stepY).floor() * stepY;
    for (var y = startY; y < visible.bottom; y += stepY) {
      for (var x = startX; x < visible.right; x += stepX) {
        final phase = math.sin(t * 1.3 + x * 0.018 + y * 0.024) * 6.0;
        final wx = x + phase;
        canvas.drawLine(Offset(wx, y), Offset(wx + 14, y), p);
      }
    }
  }

  void _drawSupplyLines(Canvas canvas, Rect visible, double t, bool eink) {
    for (final line in world.supplyLines) {
      final fromArmy = world.armyByKey(line.fromKey);
      final toArmy = world.armyByKey(line.toKey);
      if (fromArmy == null || toArmy == null) continue;
      final p1 = simulation.visualPosOf(fromArmy);
      final p2 = simulation.visualPosOf(toArmy);
      if (!visible.overlaps(Rect.fromPoints(p1, p2).inflate(16))) continue;

      final paint = Paint()
        ..color = eink
            ? const Color(0xFF374151)
            : (line.active
                ? const Color(0xFF38BDF8).withValues(alpha: 0.72)
                : const Color(0xFF94A3B8).withValues(alpha: 0.35))
        ..strokeWidth = line.active ? 2.0 : 1.2;
      _drawAnimatedDash(canvas, p1, p2, paint, line.active ? t * 24.0 : 0.0);
    }
  }

  void _drawParticles(Canvas canvas, Rect visible, bool eink) {
    final fill = Paint();
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;
    for (final p in simulation.particles) {
      if (!p.alive || !visible.contains(Offset(p.x, p.y))) continue;
      final progress = (p.age / p.life).clamp(0.0, 1.0);
      final alpha = (1.0 - progress).clamp(0.0, 1.0);
      final c = (eink ? const Color(0xFF111827) : p.color).withValues(alpha: alpha);
      if (p.ring) {
        stroke.color = c;
        canvas.drawCircle(Offset(p.x, p.y), p.size + progress * 26, stroke);
      } else {
        fill.color = c;
        canvas.drawRect(
          Rect.fromCenter(center: Offset(p.x, p.y), width: p.size, height: p.size),
          fill,
        );
      }
    }
  }

  void _drawLabelsWithAntiOverlap(
    Canvas canvas,
    Size viewport,
    Rect visible,
    BattleLodLevel lod,
    bool eink,
    List<BattleArmy> candidates,
    TacticalLabelRenderer labels,
  ) {
    labels.resetFrame();
    final density = settings.labelDensity;

    // 1. Theater sector headers (always placed first — highest priority!)
    for (final island in world.islands) {
      final headerPos = Offset(island.bounds.center.dx, island.bounds.top + 18);
      if (!visible.inflate(160).contains(headerPos)) continue;
      final statusDot = island.online
          ? (island.transportKind == 'direct' ? '● ' : '◆ ')
          : '○ ';
      final text =
          '$statusDot${island.label}战区 (${island.armyCount}${island.activeCount > 0 ? " · 激战${island.activeCount}" : ""})';
      final fs = lod == BattleLodLevel.strategic ? 16.0 : 12.5;
      final tp = labels.getPainter(text, Colors.white, fs);
      final sc = camera.worldToScreen(headerPos, viewport);
      labels.tryPlace(
        Rect.fromCenter(center: sc, width: tp.width + 14, height: tp.height + 6),
        force: true,
      );
      labels.drawPlaque(
        canvas,
        headerPos,
        text,
        bg: eink ? const Color(0xFFFFFFFF) : const Color(0xE0111827),
        border: eink ? const Color(0xFF111827) : island.accent,
        fg: eink ? const Color(0xFF111827) : const Color(0xFFE2E8F0),
        fontSize: fs,
      );
    }

    // 2. Army Group HQ plaques (skip collisions cleanly)
    if (!(density == BattleLabelDensity.minimal &&
        lod == BattleLodLevel.strategic)) {
      final sortedTowns = List<BattleTown>.from(world.towns)
        ..sort((a, b) {
          if ((a.id == selectedTownId) != (b.id == selectedTownId)) {
            return a.id == selectedTownId ? -1 : 1;
          }
          if (a.activeCount != b.activeCount) {
            return b.activeCount.compareTo(a.activeCount);
          }
          return b.armyCount.compareTo(a.armyCount);
        });

      for (final town in sortedTowns) {
        final pos = Offset(town.x, town.y + 28);
        if (!visible.inflate(100).contains(pos)) continue;
        final isGroup = world.layoutMode == BattleLayoutMode.project;
        final name = isGroup ? '${town.label}集团军' : town.label;
        final text = town.activeCount > 0
            ? '$name · 激战${town.activeCount}/${town.armyCount}'
            : '$name (${town.armyCount})';
        final fs = lod == BattleLodLevel.strategic ? 11.5 : 10.5;
        final tp = labels.getPainter(text, Colors.white, fs);
        final sc = camera.worldToScreen(pos, viewport);
        final rect = Rect.fromCenter(
          center: sc,
          width: (tp.width + 12) * math.min(1.0, camera.zoom),
          height: (tp.height + 5) * math.min(1.0, camera.zoom),
        ).inflate(2);
        if (!labels.tryPlace(rect, force: town.id == selectedTownId)) continue;
        labels.drawPlaque(
          canvas,
          pos,
          text,
          bg: eink ? const Color(0xFFF9FAFB) : const Color(0xD81E293B),
          border: eink
              ? const Color(0xFF111827)
              : (town.pinned ? const Color(0xFFFACC15) : const Color(0xFF64748B)),
          fg: eink ? const Color(0xFF111827) : const Color(0xFFF1F5F9),
          fontSize: fs,
        );
      }
    }

    // 3. Individual legion labels — priority sorted + screen-space anti-overlap!
    if (density == BattleLabelDensity.minimal && selectedArmyKey == null) {
      return;
    }

    int labelPriority(BattleArmy a) {
      if (a.key == selectedArmyKey) return 0;
      if (a.isFighting) return 1;
      if (a.hasPendingPrompt) return 2;
      if (a.pinned) return 3;
      if (a.unread) return 4;
      if (!a.isReserve) return 5;
      return 6;
    }

    candidates.sort((a, b) {
      final pc = labelPriority(a).compareTo(labelPriority(b));
      if (pc != 0) return pc;
      return b.updatedAtMs.compareTo(a.updatedAtMs);
    });

    final maxLabels = density == BattleLabelDensity.all
        ? 48
        : (lod == BattleLodLevel.closeup
            ? 28
            : (lod == BattleLodLevel.tactical ? 14 : 6));
    var drawn = 0;

    for (final army in candidates) {
      final isSelected = army.key == selectedArmyKey;
      final isHigh = isSelected || army.isActiveVisual || army.unread || army.pinned;
      if (!isHigh &&
          density == BattleLabelDensity.auto &&
          lod != BattleLodLevel.closeup) {
        continue;
      }
      if (!isSelected && drawn >= maxLabels) break;
      final pos = simulation.visualPosOf(army);
      final labelWorld = Offset(pos.dx, pos.dy + (army.isReserve ? 14 : 18));
      const fs = 9.0;
      final tp = labels.getPainter(army.title, Colors.white, fs, maxWidth: 112);
      final sc = camera.worldToScreen(labelWorld, viewport);
      final scRect = Rect.fromCenter(
        center: sc,
        width: tp.width + 10,
        height: tp.height + 4,
      ).inflate(2);
      if (!labels.tryPlace(scRect, force: isSelected)) continue;

      labels.drawPlaque(
        canvas,
        labelWorld,
        army.title,
        bg: isSelected
            ? const Color(0xFFFACC15)
            : (eink ? const Color(0xFFFFFFFF) : const Color(0xCC0F172A)),
        border: isSelected
            ? const Color(0xFF0F172A)
            : (eink
                ? const Color(0xFF111827)
                : army.unitClass.color.withValues(alpha: 0.78)),
        fg: isSelected
            ? const Color(0xFF0F172A)
            : (eink ? const Color(0xFF111827) : const Color(0xFFF1F5F9)),
        fontSize: fs,
        padX: 5,
        padY: 1.5,
        maxWidth: 112,
      );
      drawn++;
    }
  }

  void _drawFloatingTexts(Canvas canvas, Rect visible, bool eink) {
    for (final ft in simulation.floatTexts) {
      if (!ft.alive || !visible.contains(Offset(ft.x, ft.y))) continue;
      final progress = (ft.age / ft.life).clamp(0.0, 1.0);
      final alpha = (1.0 - progress * progress).clamp(0.0, 1.0);
      final tp = TextPainter(
        text: TextSpan(
          text: ft.text,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            color: (eink ? const Color(0xFF111827) : ft.color)
                .withValues(alpha: alpha),
            shadows: eink
                ? null
                : [
                    Shadow(
                      color: const Color(0xFF0F172A).withValues(alpha: alpha),
                      offset: const Offset(1, 1),
                    ),
                  ],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(ft.x - tp.width * 0.5, ft.y - tp.height * 0.5));
    }
  }

  @override
  bool shouldRepaint(covariant BattlefieldPainter oldDelegate) => true;
}

/// Dedicated spacious **Single-Conversation Modern Warfare Battle Arena** painter.
///
/// Clearly separates:
/// - **West**: Command HQ Bunker (user orders)
/// - **North-West**: Tactical Radar Dome (reasoning / planning)
/// - **Center**: Combat Front (active/recent commands, tanks/choppers/artillery)
/// - **North-East (Blue)**: READ Recon Targets (侦察读)
/// - **Mid-East (Orange)**: WRITE/EDIT Engineering Targets (施工写)
/// - **South-Center (Amber)**: Intermediate Artifacts (中间产物 ammo crates)
/// - **South-East (Gold)**: Final Deliverable Artifacts (最终产物 helipad beacon)
class BattleArenaPainter extends CustomPainter {
  BattleArenaPainter({
    required this.arena,
    required this.camera,
    required this.simulation,
    required this.settings,
    required this.atlas,
    required this.resolvedTime,
    required this.labelCache,
  });

  final BattleArenaSnapshot arena;
  final BattlefieldCamera camera;
  final BattlefieldSimulation simulation;
  final BattlefieldSettings settings;
  final PixelAtlas? atlas;
  final BattleTimeOfDay resolvedTime;
  final Map<int, TextPainter> labelCache;

  final Paint _pixelPaint = Paint()
    ..filterQuality = FilterQuality.none
    ..isAntiAlias = false;

  @override
  void paint(Canvas canvas, Size size) {
    final t = simulation.elapsedSec;
    final eink = settings.einkFriendly;
    final labels = TacticalLabelRenderer(labelCache);

    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = eink ? Colors.white : const Color(0xFF0E1722),
    );

    canvas.save();
    canvas.translate(size.width * 0.5, size.height * 0.5);
    canvas.scale(camera.zoom, camera.zoom);
    canvas.translate(-camera.x, -camera.y);

    final b = arena.bounds;
    // Arena tactical floor plate
    canvas.drawRRect(
      RRect.fromRectAndRadius(b, const Radius.circular(18)),
      Paint()..color = eink ? const Color(0xFFF3F4F6) : const Color(0xFF1A252B),
    );
    _drawGrid(canvas, b, eink ? const Color(0x18000000) : const Color(0x1838BDF8));

    // ---- Clearly demarcated Modern Warfare tactical zones ----
    _drawZone(canvas, const Rect.fromLTWH(34, 210, 190, 260),
        '司令部 · HQ', const Color(0xFFFACC15), eink, labels);
    _drawZone(canvas, const Rect.fromLTWH(256, 48, 290, 118),
        '雷达推演区 · THINK', const Color(0xFFC084FC), eink, labels);
    _drawZone(canvas, const Rect.fromLTWH(256, 180, 290, 310),
        '前线作战区 · CMD / EXEC', const Color(0xFFF87171), eink, labels);
    _drawZone(canvas, const Rect.fromLTWH(566, 48, 480, 196),
        '侦察读取区 · READ', const Color(0xFF38BDF8), eink, labels);
    _drawZone(canvas, const Rect.fromLTWH(566, 258, 480, 196),
        '代码施工区 · WRITE / EDIT', const Color(0xFFFB923C), eink, labels);
    _drawZone(canvas, const Rect.fromLTWH(160, 502, 430, 148),
        '中间产物补给区 · TEMP / TEST', const Color(0xFFFBBF24), eink, labels);
    _drawZone(canvas, const Rect.fromLTWH(606, 470, 440, 180),
        '最终交付停机坪 · FINAL', const Color(0xFF34D399), eink, labels);

    // ---- Animated combat beams & supply lines ----
    for (final link in arena.links) {
      final p1 = Offset(link.x1, link.y1);
      final p2 = Offset(link.x2, link.y2);
      final c = eink
          ? const Color(0xFF374151)
          : (link.isFinal ? const Color(0xFF34D399) : link.kind.color);
      final paint = Paint()
        ..color = c.withValues(alpha: link.active ? 0.85 : 0.36)
        ..strokeWidth = link.active ? 2.6 : 1.5;
      _drawAnimatedDash(canvas, p1, p2, paint, link.active ? t * 38.0 : 0.0);

      // Moving tracer projectile along active beams
      if (link.active && !eink) {
        final u = (t * 0.9 + (link.x1 + link.y2) * 0.01) % 1.0;
        final px = p1.dx + (p2.dx - p1.dx) * u;
        final py = p1.dy + (p2.dy - p1.dy) * u;
        canvas.drawCircle(Offset(px, py), 4.0, Paint()..color = c);
        canvas.drawCircle(Offset(px, py), 2.0, Paint()..color = Colors.white);
      }
    }

    // Rotating radar sweep cone around the THINK radar tower
    if (!eink) {
      final sweepAngle = t * 1.45;
      final radarPaint = Paint()
        ..color = const Color(0x28C084FC)
        ..style = PaintingStyle.fill;
      canvas.drawArc(
        Rect.fromCircle(center: arena.radarPos, radius: 52),
        sweepAngle,
        0.9,
        true,
        radarPaint,
      );
      canvas.drawCircle(
        arena.radarPos,
        52,
        Paint()
          ..color = const Color(0x44C084FC)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
    }

    // ---- Draw sprites via pixel atlas ----
    final atlasLocal = atlas;
    if (atlasLocal != null) {
      final transforms = <RSTransform>[];
      final srcRects = <Rect>[];
      final colors = <Color>[];
      final frameB = (t * 5.0).floor().isOdd;

      void push(SpriteId id, double x, double y, double scale,
          {Color tint = const Color(0xFFFFFFFF)}) {
        final sr = atlasLocal.rectOf(id);
        transforms.add(RSTransform.fromComponents(
          rotation: 0,
          scale: scale,
          anchorX: sr.width * 0.5,
          anchorY: sr.height * 0.6,
          translateX: x,
          translateY: y,
        ));
        srcRects.add(sr);
        colors.add(tint);
      }

      // HQ Bunker, guard squad & defense sandbags
      push(arena.army.pinned ? SpriteId.hqPinned : SpriteId.hqBunker,
          arena.hqPos.dx, arena.hqPos.dy, 2.3);
      push(SpriteId.sandbag, arena.hqPos.dx + 62, arena.hqPos.dy - 48, 1.8);
      push(SpriteId.sandbag, arena.hqPos.dx + 62, arena.hqPos.dy + 48, 1.8);
      push(frameB ? SpriteId.specOpsB : SpriteId.specOpsA,
          arena.hqPos.dx - 44, arena.hqPos.dy - 36, 1.25);
      push(frameB ? SpriteId.specOpsB : SpriteId.specOpsA,
          arena.hqPos.dx - 44, arena.hqPos.dy + 34, 1.25);
      push(SpriteId.cmdVecA, arena.hqPos.dx + 48, arena.hqPos.dy + 4, 1.3);
      // Radar Tower
      push(SpriteId.radarTower, arena.radarPos.dx, arena.radarPos.dy, 2.0);
      // Final Delivery Helipad
      push(SpriteId.helipad, arena.helipadPos.dx, arena.helipadPos.dy, 2.5);

      // Frontline fireteams / artillery batteries (multi-unit squads, never a lone sprite!)
      for (final op in arena.ops) {
        final SpriteId sid = switch (op.kind) {
          TacticalOpKind.command =>
            (op.active && frameB) ? SpriteId.artilleryB : SpriteId.artilleryA,
          TacticalOpKind.read =>
            (op.active && frameB) ? SpriteId.droneB : SpriteId.droneA,
          TacticalOpKind.write || TacticalOpKind.edit =>
            (op.active && frameB) ? SpriteId.tankB : SpriteId.tankA,
          TacticalOpKind.reasoning =>
            (op.active && frameB) ? SpriteId.samB : SpriteId.samA,
          TacticalOpKind.subagent =>
            (op.active && frameB) ? SpriteId.chopperB : SpriteId.chopperA,
          TacticalOpKind.plan =>
            (op.active && frameB) ? SpriteId.cmdVecB : SpriteId.cmdVecA,
          _ => PixelAtlas.unitSprite(arena.army.unitClass, op.active && frameB),
        };
        final escortId =
            (op.active && !frameB) ? SpriteId.specOpsB : SpriteId.specOpsA;
        final bob = op.active ? math.sin(t * 7.5 + op.x) * -2.2 : 0.0;
        // Rear wingmen / crew members
        push(escortId, op.x - 22, op.y - 10 + bob * 0.6, op.active ? 1.15 : 1.0);
        push(escortId, op.x - 20, op.y + 12 + bob * 0.6, op.active ? 1.15 : 1.0);
        push(sid, op.x + 18, op.y - 14 + bob * 0.4, op.active ? 1.05 : 0.9);
        // Lead vehicle/unit
        push(sid, op.x, op.y + bob, op.active ? 1.85 : 1.58);
        if (op.active) {
          push(SpriteId.alertBang, op.x + 18, op.y - 26, 1.1);
        }
      }

      // Artifact targets (READ depot / WRITE depot / Intermediate crate / Final beacon)
      for (final aa in arena.artifacts) {
        final SpriteId sid = switch (aa.zone) {
          'read' => SpriteId.depotRead,
          'write' => SpriteId.depotWrite,
          'final' => SpriteId.finalBeacon,
          _ => SpriteId.ammoCrate,
        };
        push(sid, aa.x, aa.y, aa.zone == 'final' ? 2.0 : 1.75);
      }

      canvas.drawAtlas(
        atlasLocal.image,
        transforms,
        srcRects,
        colors,
        BlendMode.modulate,
        null,
        _pixelPaint,
      );
    }

    // ---- Crisp labels for HQ, ops, and artifacts ----
    labels.drawPlaque(
      canvas,
      Offset(arena.hqPos.dx, arena.hqPos.dy + 48),
      arena.army.title,
      bg: const Color(0xE00F172A),
      border: const Color(0xFFFACC15),
      fg: const Color(0xFFFEF08A),
      fontSize: 12,
      maxWidth: 168,
    );
    labels.drawPlaque(
      canvas,
      Offset(arena.radarPos.dx + 12, arena.radarPos.dy + 34),
      '思考 ${arena.summary.reasoningOps}',
      bg: const Color(0xD81E1B4B),
      border: const Color(0xFFC084FC),
      fg: const Color(0xFFE9D5FF),
      fontSize: 10.5,
    );
    labels.drawPlaque(
      canvas,
      Offset(arena.helipadPos.dx, arena.helipadPos.dy + 38),
      '交付 ${arena.summary.finalCount}',
      bg: const Color(0xD8064E3B),
      border: const Color(0xFF34D399),
      fg: const Color(0xFFA7F3D0),
      fontSize: 10.5,
    );

    for (final op in arena.ops) {
      labels.drawPlaque(
        canvas,
        Offset(op.x, op.y + 24),
        op.active ? '▶ ${op.label}' : op.label,
        bg: op.active ? const Color(0xE83F1D1D) : const Color(0xD80F172A),
        border: op.failed ? const Color(0xFFEF4444) : op.kind.color,
        fg: op.active ? const Color(0xFFFEF08A) : const Color(0xFFF1F5F9),
        fontSize: 9.5,
        maxWidth: 128,
      );
    }

    for (final aa in arena.artifacts) {
      final n = aa.node;
      final diffStr = (n.additions > 0 || n.deletions > 0)
          ? ' +${n.additions}/-${n.deletions}'
          : '';
      final borderC = switch (aa.zone) {
        'read' => const Color(0xFF38BDF8),
        'write' => const Color(0xFFFB923C),
        'final' => const Color(0xFF34D399),
        _ => const Color(0xFFFBBF24),
      };
      labels.drawPlaque(
        canvas,
        Offset(aa.x, aa.y + 25),
        '${n.label}$diffStr',
        bg: const Color(0xDC0F172A),
        border: borderC,
        fg: const Color(0xFFF8FAFC),
        fontSize: 9.5,
        maxWidth: 150,
      );
    }

    canvas.restore();
  }

  void _drawZone(
    Canvas canvas,
    Rect rect,
    String label,
    Color accent,
    bool eink,
    TacticalLabelRenderer labels,
  ) {
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(10));
    canvas.drawRRect(
      rr,
      Paint()
        ..color = eink
            ? const Color(0xFFFFFFFF)
            : accent.withValues(alpha: 0.07),
    );
    canvas.drawRRect(
      rr,
      Paint()
        ..color = eink
            ? const Color(0xFF374151)
            : accent.withValues(alpha: 0.42)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    labels.drawPlaque(
      canvas,
      Offset(rect.left + 12 + (label.length * 4.5), rect.top + 14),
      label,
      bg: eink ? const Color(0xFFF3F4F6) : const Color(0xDD0F172A),
      border: eink ? const Color(0xFF111827) : accent.withValues(alpha: 0.8),
      fg: eink ? const Color(0xFF111827) : accent,
      fontSize: 9.5,
      padX: 6,
      padY: 2,
      maxWidth: 260,
    );
  }

  void _drawGrid(Canvas canvas, Rect bounds, Color color) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.0;
    const step = 40.0;
    for (var x = bounds.left; x <= bounds.right; x += step) {
      canvas.drawLine(Offset(x, bounds.top), Offset(x, bounds.bottom), p);
    }
    for (var y = bounds.top; y <= bounds.bottom; y += step) {
      canvas.drawLine(Offset(bounds.left, y), Offset(bounds.right, y), p);
    }
  }

  @override
  bool shouldRepaint(covariant BattleArenaPainter oldDelegate) => true;
}

void _drawAnimatedDash(
  Canvas canvas,
  Offset p1,
  Offset p2,
  Paint paint,
  double phase,
) {
  final dist = (p2 - p1).distance;
  if (dist < 2) return;
  final dir = (p2 - p1) / dist;
  const dash = 8.0;
  const gap = 6.0;
  final offset = phase % (dash + gap);
  for (var d = offset; d < dist; d += dash + gap) {
    canvas.drawLine(p1 + dir * d, p1 + dir * math.min(dist, d + dash), paint);
  }
}

// ---- Multi-Unit Sub-Legion Formation Tables (zero per-frame allocations) ----
const List<Offset> _frontSquadOffsets = [
  Offset(0, 0),      // 0: commander center
  Offset(-18, -5),   // 1: left wing
  Offset(18, -5),    // 2: right wing
  Offset(-14, 9),    // 3: front-left trooper
  Offset(14, 9),     // 4: front-right trooper
  Offset(-26, 4),    // 5: outer-left flank
  Offset(26, 4),     // 6: outer-right flank
  Offset(-8, -12),   // 7: rear-left fire support
  Offset(8, -12),    // 8: rear-right radar/support
];

const List<Offset> _reserveSquadOffsets = [
  Offset(0, -1),     // 0: lead unit
  Offset(-11, 5),    // 1: left escort
  Offset(11, 5),     // 2: right escort
];

int _computeSquadCount(BattleArmy army) {
  final art = army.artifactSummary;
  final opTotal = art.readOps + art.writeOps + art.cmdOps;
  var count = 5; // Every frontline sub-legion renders at least a 5-unit squad!
  if (army.powerLevel >= 2 || army.cachedTurns >= 3 || opTotal >= 3) count++;
  if (army.powerLevel >= 3 || army.cachedTools >= 6 || opTotal >= 8) count++;
  if (army.isFighting || army.powerLevel >= 4) count++;
  if (army.satellites.isNotEmpty || opTotal >= 16) count++;
  return count.clamp(5, _frontSquadOffsets.length);
}

SpriteId _squadMemberSprite(BattleArmy army, int slot, bool anim) {
  final art = army.artifactSummary;
  return switch (slot) {
    1 => art.readOps > 0
        ? (anim ? SpriteId.droneB : SpriteId.droneA)
        : (anim ? SpriteId.specOpsB : SpriteId.specOpsA),
    2 => art.writeOps > 0
        ? (anim ? SpriteId.tankB : SpriteId.tankA)
        : (anim ? SpriteId.specOpsB : SpriteId.specOpsA),
    3 => anim ? SpriteId.specOpsB : SpriteId.specOpsA,
    4 => anim ? SpriteId.specOpsB : SpriteId.specOpsA,
    5 => art.cmdOps > 0
        ? (anim ? SpriteId.artilleryB : SpriteId.artilleryA)
        : PixelAtlas.unitSprite(army.unitClass, anim),
    6 => anim ? SpriteId.specOpsB : SpriteId.specOpsA,
    7 => art.cmdOps > 0
        ? (anim ? SpriteId.artilleryB : SpriteId.artilleryA)
        : (anim ? SpriteId.cmdVecB : SpriteId.cmdVecA),
    _ => art.reasoningOps > 0
        ? (anim ? SpriteId.samB : SpriteId.samA)
        : (anim ? SpriteId.specOpsB : SpriteId.specOpsA),
  };
}
