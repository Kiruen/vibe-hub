import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'battlefield_camera.dart';
import 'battlefield_models.dart';
import 'battlefield_settings.dart';
import 'battlefield_simulation.dart';
import 'pixel_atlas.dart';
import 'terrain_cache.dart';

/// Ultra-fast batched CustomPainter for the Stardew-inspired 2D pixel world.
///
/// Key optimizations:
/// - Static terrain rendered via ONE pre-baked `drawImageRect` blit.
/// - Dynamic citadels, campfires, units, satellites, and status icons packed
///   into ONE `PixelAtlas` and submitted via batched `canvas.drawAtlas`.
/// - Viewport frustum culling skips off-screen armies, towns, and labels.
/// - LOD hides small text/badges when zoomed far out.
/// - `FilterQuality.none` keeps pixel art crisp at every zoom level.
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

    // Layer 0: Ocean background
    final oceanColor = eink
        ? const Color(0xFFFFFFFF)
        : switch (resolvedTime) {
            BattleTimeOfDay.dusk => const Color(0xFF1F4E6E),
            BattleTimeOfDay.night => const Color(0xFF0E2236),
            _ => const Color(0xFF287596),
          };
    canvas.drawRect(Offset.zero & size, Paint()..color = oceanColor);

    canvas.save();
    canvas.translate(size.width * 0.5, size.height * 0.5);
    canvas.scale(camera.zoom, camera.zoom);
    canvas.translate(-camera.x, -camera.y);

    final visible = camera.visibleWorldRect(size, margin: 120);

    // Subtle animated pixel wave dashes on the ocean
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

    // Optional soft tactical grid overlay
    if (settings.einkFriendly) {
      _drawSubtleOceanGrid(canvas, visible, const Color(0x18000000));
    }

    // Layer 2: Supply / fork lines between parent and branched armies
    if (settings.showSupplyLines && world.supplyLines.isNotEmpty) {
      _drawSupplyLines(canvas, visible, t, eink);
    }

    // Prepare batched sprite drawAtlas arrays for all visible dynamic sprites.
    final atlasLocal = atlas;
    final transforms = <RSTransform>[];
    final srcRects = <Rect>[];
    final colors = <Color>[];
    final hasFilter = filter.isActive;

    // Layer 3: Citadels (towns)
    for (final town in world.towns) {
      if (!visible.inflate(80).contains(Offset(town.x, town.y))) continue;
      if (town.id == selectedTownId) {
        canvas.drawOval(
          Rect.fromCenter(center: Offset(town.x, town.y), width: 98, height: 78),
          Paint()
            ..color = const Color(0xFFFDE047).withValues(alpha: 0.75)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.0,
        );
      }
      if (atlasLocal != null) {
        final sid = town.pinned ? SpriteId.castlePinned : SpriteId.castle;
        final sr = atlasLocal.rectOf(sid);
        transforms.add(RSTransform.fromComponents(
          rotation: 0,
          scale: town.pinned ? 1.85 : 1.65,
          anchorX: sr.width * 0.5,
          anchorY: sr.height * 0.65,
          translateX: town.x,
          translateY: town.y,
        ));
        srcRects.add(sr);
        colors.add(const Color(0xFFFFFFFF));
      }
    }

    // Layer 4: Armies (frustum-culled!)
    final frameToggle = (t * 4.2).floor().isOdd;
    final nightLights = <Offset>[];

    for (final army in world.armies) {
      final pos = simulation.visualPosOf(army);
      if (!visible.contains(pos)) continue;

      final matches = !hasFilter || filter.matches(army);
      final alpha = matches ? 1.0 : 0.24;
      final isSelected = army.key == selectedArmyKey;
      final flash = simulation.flashIntensity(army.key);

      // Night campfire light pool
      if (resolvedTime == BattleTimeOfDay.night &&
          !eink &&
          matches &&
          (army.isActiveVisual || isSelected || army.pinned)) {
        nightLights.add(pos);
      }

      // Selection / fighting ground aura ring
      if (isSelected) {
        final pulse = 1.0 + math.sin(t * 7.0) * 0.08;
        canvas.drawOval(
          Rect.fromCenter(
            center: pos,
            width: 44 * pulse,
            height: 28 * pulse,
          ),
          Paint()
            ..color = const Color(0xFFFDE047)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.6,
        );
      } else if (army.isFighting && matches) {
        final pulse = 0.45 + math.sin(t * 6.0 + army.seed) * 0.25;
        canvas.drawOval(
          Rect.fromCenter(center: pos, width: 34, height: 22),
          Paint()
            ..color = (eink ? const Color(0xFF111827) : const Color(0xFFEF4444))
                .withValues(alpha: pulse),
        );
      } else if (army.hasPendingPrompt && matches) {
        final pulse = 0.4 + math.sin(t * 8.0 + army.seed) * 0.3;
        canvas.drawOval(
          Rect.fromCenter(center: pos, width: 36, height: 22),
          Paint()
            ..color = const Color(0xFFFBBF24).withValues(alpha: pulse),
        );
      }

      if (lod == BattleLodLevel.strategic) {
        // Ultra-fast strategic badge dot when zoomed way out.
        final dotColor = (eink
                ? const Color(0xFF111827)
                : (army.isFighting
                    ? const Color(0xFFEF4444)
                    : army.unitClass.color))
            .withValues(alpha: alpha);
        canvas.drawCircle(pos, isSelected ? 10 : (army.isActiveVisual ? 8.5 : 6.0),
            Paint()..color = dotColor);
        canvas.drawCircle(
          pos,
          isSelected ? 10 : (army.isActiveVisual ? 8.5 : 6.0),
          Paint()
            ..color = const Color(0xFF2E1F18).withValues(alpha: alpha)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6,
        );
        continue;
      }

      // Detailed pixel sprites via drawAtlas!
      if (atlasLocal != null) {
        final tint = Color.fromARGB(
          (alpha * 255).round(),
          255,
          flash > 0 ? 245 : 255,
          flash > 0 ? 210 : 255,
        );

        // Camp tent behind resting armies, flickering campfire for active armies
        if (army.isFighting || army.hasPendingPrompt) {
          final fireId =
              ((t * 6.0 + army.seed).floor().isOdd)
                  ? SpriteId.campfireA
                  : SpriteId.campfireB;
          final fr = atlasLocal.rectOf(fireId);
          transforms.add(RSTransform.fromComponents(
            rotation: 0,
            scale: 1.25,
            anchorX: fr.width * 0.5,
            anchorY: fr.height * 0.85,
            translateX: pos.dx - 13,
            translateY: pos.dy + 4,
          ));
          srcRects.add(fr);
          colors.add(tint);
        } else if (army.powerLevel >= 2 && lod == BattleLodLevel.closeup) {
          final tr = atlasLocal.rectOf(SpriteId.tent);
          transforms.add(RSTransform.fromComponents(
            rotation: 0,
            scale: 1.05,
            anchorX: tr.width * 0.5,
            anchorY: tr.height * 0.85,
            translateX: pos.dx - 12,
            translateY: pos.dy - 2,
          ));
          srcRects.add(tr);
          colors.add(tint);
        }

        // Main unit hero sprite
        final actionFrame = army.isActiveVisual
            ? ((t * 5.2 + army.seed * 0.1).floor().isOdd)
            : (settings.showAmbientLife && frameToggle && (army.seed % 3 == 0));
        final bobY = army.isActiveVisual
            ? math.sin(t * 7.5 + army.seed).abs() * -2.2
            : 0.0;
        final unitScale = (1.35 + (army.powerLevel - 1) * 0.14) *
            (isSelected ? 1.18 : 1.0) *
            (flash > 0 ? 1.08 + flash * 0.12 : 1.0);
        final ur = atlasLocal.rectOf(PixelAtlas.unitSprite(army.unitClass, actionFrame));
        transforms.add(RSTransform.fromComponents(
          rotation: 0,
          scale: unitScale,
          anchorX: ur.width * 0.5,
          anchorY: ur.height * 0.85,
          translateX: pos.dx,
          translateY: pos.dy + 3 + bobY,
        ));
        srcRects.add(ur);
        colors.add(tint);

        // Orbiting satellite squads for T3 commanders!
        if (army.satellites.isNotEmpty && lod != BattleLodLevel.strategic) {
          for (final sat in army.satellites) {
            final ang = sat.orbitAngle + t * (sat.active ? 1.15 : 0.25);
            final sx = pos.dx + math.cos(ang) * sat.orbitRadius;
            final sy = pos.dy + math.sin(ang) * sat.orbitRadius * 0.65;
            final sr = atlasLocal.rectOf(
              PixelAtlas.unitSprite(sat.unitClass, sat.active && frameToggle),
            );
            transforms.add(RSTransform.fromComponents(
              rotation: 0,
              scale: 0.78,
              anchorX: sr.width * 0.5,
              anchorY: sr.height * 0.85,
              translateX: sx,
              translateY: sy,
            ));
            srcRects.add(sr);
            colors.add(tint);
          }
        }

        // Status glyph floating above army
        final badgeOffsetY = -23.0 + (army.isActiveVisual ? math.sin(t * 6.0) * 2.0 : 0.0);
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

        if (army.hasPendingPrompt) {
          pushBadge(SpriteId.alertQuest, 0, badgeOffsetY, 1.35);
        } else if (army.unread) {
          pushBadge(SpriteId.alertBang, 0, badgeOffsetY, 1.2);
        } else if (army.pinned) {
          pushBadge(SpriteId.crown, 0, badgeOffsetY, 1.1);
        } else if (army.stance == ArmyStance.paused) {
          pushBadge(SpriteId.pauseBadge, 0, badgeOffsetY, 1.1);
        }

        // Secondary corner markers in closeup
        if (lod == BattleLodLevel.closeup) {
          if (army.hasDraft) pushBadge(SpriteId.quill, 14, -10, 1.0);
          if (army.hasNote) pushBadge(SpriteId.scroll, -14, -10, 0.95);
          if (army.isFavorite) pushBadge(SpriteId.star, 14, -22, 0.95);
        }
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

    // Layer 5: Particles (sparks, embers, shockwave rings)
    if (settings.showParticles) {
      _drawParticles(canvas, visible, eink);
    }

    // Layer 6: Labels (LOD-aware!)
    _drawLabels(canvas, visible, lod, eink, hasFilter);

    // Layer 7: Floating combat texts
    if (settings.showFloatingText) {
      _drawFloatingTexts(canvas, visible, eink);
    }

    // Layer 8: Soft drifting clouds
    if (settings.showClouds && settings.showAmbientLife && !eink) {
      final cloudColor = switch (resolvedTime) {
        BattleTimeOfDay.dusk => const Color(0x28FDE68A),
        BattleTimeOfDay.night => const Color(0x14CBD5E1),
        _ => const Color(0x32FFFFFF),
      };
      final cloudPaint = Paint()..color = cloudColor;
      for (final c in simulation.clouds) {
        if (!visible.inflate(140).contains(Offset(c.x, c.y))) continue;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset(c.x, c.y), width: c.w, height: c.h),
            Radius.circular(c.h * 0.5),
          ),
          cloudPaint,
        );
      }
    }

    // Night lantern glow pools in world space
    if (resolvedTime == BattleTimeOfDay.night && !eink && nightLights.isNotEmpty) {
      final glowPaint = Paint()
        ..color = const Color(0x22FDE68A)
        ..blendMode = BlendMode.plus;
      for (final pt in nightLights) {
        canvas.drawCircle(pt, 34, glowPaint);
      }
    }

    canvas.restore();

    // Layer 9: Global atmospheric lighting tint (morning / dusk / campfire night)
    if (!eink) {
      final tint = switch (resolvedTime) {
        BattleTimeOfDay.dusk => const Color(0x26E07A3C),
        BattleTimeOfDay.night => const Color(0x52091224),
        _ => null,
      };
      if (tint != null) {
        canvas.drawRect(Offset.zero & size, Paint()..color = tint);
      }
    }
  }

  void _drawOceanWaves(Canvas canvas, Rect visible, double t) {
    final p = Paint()
      ..color = const Color(0x2EFFFFFF)
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.square;
    const stepX = 110.0;
    const stepY = 86.0;
    final startX = (visible.left / stepX).floor() * stepX;
    final startY = (visible.top / stepY).floor() * stepY;
    for (var y = startY; y < visible.bottom; y += stepY) {
      for (var x = startX; x < visible.right; x += stepX) {
        final phase = math.sin(t * 1.4 + x * 0.02 + y * 0.03) * 6.0;
        final wx = x + phase;
        canvas.drawLine(Offset(wx, y), Offset(wx + 16, y), p);
      }
    }
  }

  void _drawSubtleOceanGrid(Canvas canvas, Rect visible, Color color) {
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

  void _drawSupplyLines(Canvas canvas, Rect visible, double t, bool eink) {
    for (final line in world.supplyLines) {
      final fromArmy = world.armyByKey(line.fromKey);
      final toArmy = world.armyByKey(line.toKey);
      if (fromArmy == null || toArmy == null) continue;
      final p1 = simulation.visualPosOf(fromArmy);
      final p2 = simulation.visualPosOf(toArmy);
      final bounds = Rect.fromPoints(p1, p2).inflate(16);
      if (!visible.overlaps(bounds)) continue;

      final paint = Paint()
        ..color = eink
            ? const Color(0xFF374151)
            : (line.active
                ? const Color(0xFFFDE047).withValues(alpha: 0.72)
                : const Color(0xFFF8FAFC).withValues(alpha: 0.35))
        ..strokeWidth = line.active ? 2.2 : 1.4;

      // Dashed supply trail
      final dist = (p2 - p1).distance;
      if (dist < 2) continue;
      final dir = (p2 - p1) / dist;
      const dash = 7.0;
      const gap = 6.0;
      final offset = line.active ? (t * 22.0) % (dash + gap) : 0.0;
      for (var d = offset; d < dist; d += dash + gap) {
        final a = p1 + dir * d;
        final b = p1 + dir * math.min(dist, d + dash);
        canvas.drawLine(a, b, paint);
      }
    }
  }

  void _drawParticles(Canvas canvas, Rect visible, bool eink) {
    final fill = Paint();
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;
    for (final p in simulation.particles) {
      if (!p.alive) continue;
      if (!visible.contains(Offset(p.x, p.y))) continue;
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

  void _drawLabels(
    Canvas canvas,
    Rect visible,
    BattleLodLevel lod,
    bool eink,
    bool hasFilter,
  ) {
    final density = settings.labelDensity;

    // 1. Island header wooden banners (always visible!)
    for (final island in world.islands) {
      final headerPos = Offset(island.bounds.center.dx, island.bounds.top + 18);
      if (!visible.inflate(160).contains(headerPos)) continue;
      final statusDot = island.online
          ? (island.transportKind == 'direct' ? '● ' : '◆ ')
          : '○ ';
      final text =
          '$statusDot${island.label} (${island.armyCount}${island.activeCount > 0 ? " · ⚔${island.activeCount}" : ""})';
      _drawBannerTag(
        canvas,
        headerPos,
        text,
        bg: eink ? const Color(0xFFFFFFFF) : const Color(0xDD2E1F18),
        border: eink ? const Color(0xFF111827) : island.accent,
        fg: eink ? const Color(0xFF111827) : const Color(0xFFFFF8E7),
        fontSize: lod == BattleLodLevel.strategic ? 18 : 14,
      );
    }

    // 2. Army Group (project) HQ plaques
    if (!(density == BattleLabelDensity.minimal && lod == BattleLodLevel.strategic)) {
      for (final town in world.towns) {
        final pos = Offset(town.x, town.y + 30);
        if (!visible.inflate(100).contains(pos)) continue;
        final isGroup = world.layoutMode == BattleLayoutMode.project;
        final groupName = isGroup ? '${town.label}集团军' : town.label;
        final label = town.activeCount > 0
            ? '$groupName · ⚔${town.activeCount}/${town.armyCount}'
            : '$groupName (${town.armyCount}团)';
        _drawBannerTag(
          canvas,
          pos,
          label,
          bg: eink ? const Color(0xFFF9FAFB) : const Color(0xCC3B281E),
          border: eink
              ? const Color(0xFF111827)
              : (town.pinned ? const Color(0xFFF6C94E) : const Color(0xFF9C6639)),
          fg: eink ? const Color(0xFF111827) : const Color(0xFFFEF3C7),
          fontSize: lod == BattleLodLevel.strategic ? 13 : 11,
        );
      }
    }

    // 3. Individual army labels (density & LOD gated for crisp 60fps!)
    final showArmyLabels = density == BattleLabelDensity.all ||
        (density == BattleLabelDensity.auto && lod == BattleLodLevel.closeup);
    if (showArmyLabels || selectedArmyKey != null) {
      for (final army in world.armies) {
        final isSelected = army.key == selectedArmyKey;
        final forceShow = isSelected ||
            (density == BattleLabelDensity.auto &&
                lod == BattleLodLevel.tactical &&
                (army.isActiveVisual || army.unread));
        if (!showArmyLabels && !forceShow) continue;
        final matches = !hasFilter || filter.matches(army);
        if (!matches && !isSelected) continue;
        final pos = simulation.visualPosOf(army);
        if (!visible.contains(pos)) continue;

        _drawBannerTag(
          canvas,
          Offset(pos.dx, pos.dy + 17),
          army.title,
          bg: isSelected
              ? const Color(0xFFFDE047)
              : (eink ? const Color(0xFFFFFFFF) : const Color(0xB81E1A18)),
          border: isSelected
              ? const Color(0xFF2E1F18)
              : (eink ? const Color(0xFF111827) : army.unitClass.color.withValues(alpha: 0.7)),
          fg: isSelected
              ? const Color(0xFF2E1F18)
              : (eink ? const Color(0xFF111827) : const Color(0xFFF8FAFC)),
          fontSize: 9.5,
          padX: 5,
          padY: 1.5,
        );
      }
    }
  }

  void _drawFloatingTexts(Canvas canvas, Rect visible, bool eink) {
    for (final ft in simulation.floatTexts) {
      if (!ft.alive) continue;
      if (!visible.contains(Offset(ft.x, ft.y))) continue;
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
                      color: const Color(0xFF2E1F18).withValues(alpha: alpha),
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

  void _drawBannerTag(
    Canvas canvas,
    Offset center,
    String text, {
    required Color bg,
    required Color border,
    required Color fg,
    required double fontSize,
    double padX = 7,
    double padY = 2.5,
  }) {
    final cacheKey = Object.hash(text, fg.toARGB32(), (fontSize * 2).round());
    var tp = labelCache[cacheKey];
    if (tp == null) {
      if (labelCache.length > 260) {
        labelCache.remove(labelCache.keys.first);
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
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 220);
      labelCache[cacheKey] = tp;
    }

    final rect = Rect.fromCenter(
      center: center,
      width: tp.width + padX * 2,
      height: tp.height + padY * 2,
    );
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(4));
    canvas.drawRRect(rr, Paint()..color = bg);
    canvas.drawRRect(
      rr,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );
    tp.paint(canvas, Offset(rect.left + padX, rect.top + padY));
  }

  @override
  bool shouldRepaint(covariant BattlefieldPainter oldDelegate) => true;
}
