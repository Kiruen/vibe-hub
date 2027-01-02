import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'battlefield_models.dart';
import 'pixel_atlas.dart';

/// Pre-baked Modern Warfare tactical terrain cache (`PictureRecorder` -> `ui.Image`).
///
/// Replaces medieval grass checkerboards with military topographic grids,
/// armored concrete HQ base pads (`bayRect`), asphalt supply roads, perimeter
/// fences, and static military props baked into ONE GPU bitmap.
class TerrainCache {
  ui.Image? _image;
  int _signature = 0;
  Rect _worldBounds = Rect.zero;
  double _scale = 1.0;

  ui.Image? get image => _image;
  Rect get worldBounds => _worldBounds;
  double get scale => _scale;

  bool isValidFor(int signature) => _image != null && _signature == signature;

  void dispose() {
    _image?.dispose();
    _image = null;
    _signature = 0;
  }

  Future<void> ensureBuilt({
    required BattleWorldSnapshot world,
    required PixelAtlas atlas,
    required BattleQuality quality,
    required bool einkFriendly,
  }) async {
    final sig = Object.hash(
      world.terrainSignature,
      quality.terrainScale,
      einkFriendly,
    );
    if (isValidFor(sig)) return;

    final bounds = world.worldBounds;
    final maxDim = einkFriendly
        ? 1280.0
        : (quality == BattleQuality.eco ? 1400.0 : 2048.0);
    final fitScale = math
        .min(
          quality.terrainScale,
          maxDim / math.max(1.0, math.max(bounds.width, bounds.height)),
        )
        .clamp(0.32, 1.0);

    final pixelW = math.max(64, (bounds.width * fitScale).ceil());
    final pixelH = math.max(64, (bounds.height * fitScale).ceil());

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(fitScale, fitScale);
    canvas.translate(-bounds.left, -bounds.top);

    final spritePaint = Paint()
      ..filterQuality = FilterQuality.none
      ..isAntiAlias = false;

    for (final island in world.islands) {
      _drawSectorBase(canvas, island, einkFriendly: einkFriendly);
    }

    // Asphalt highways linking Army Group bases & concrete bay pads.
    for (final island in world.islands) {
      final towns = world.towns.where((t) => t.islandId == island.id).toList();
      _drawBaseHighways(canvas, towns, einkFriendly: einkFriendly);
      for (final town in towns) {
        _drawArmyGroupBay(canvas, town, einkFriendly: einkFriendly);
      }
    }

    // Bake static modern-warfare props (radar towers, sandbags, pine trees, piers).
    final transforms = <RSTransform>[];
    final srcRects = <Rect>[];
    for (final island in world.islands) {
      for (final deco in island.decos) {
        final sid = _decoSprite(deco.kind);
        final sr = atlas.rectOf(sid);
        transforms.add(RSTransform.fromComponents(
          rotation: 0,
          scale: deco.scale * 1.4,
          anchorX: sr.width * 0.5,
          anchorY: sr.height * 0.85,
          translateX: deco.x,
          translateY: deco.y,
        ));
        srcRects.add(sr);
      }
    }
    if (transforms.isNotEmpty) {
      canvas.drawAtlas(
        atlas.image,
        transforms,
        srcRects,
        null,
        null,
        null,
        spritePaint,
      );
    }

    // Subtle radar beacon glow on host command towers.
    if (!einkFriendly) {
      for (final island in world.islands) {
        for (final deco in island.decos) {
          if (deco.kind == DecoKind.radarTower && deco.tint != null) {
            final glow = Paint()
              ..color = deco.tint!.withValues(alpha: 0.25)
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12);
            canvas.drawCircle(Offset(deco.x, deco.y - 22), 18, glow);
          }
        }
      }
    }

    final picture = recorder.endRecording();
    final nextImage = await picture.toImage(pixelW, pixelH);
    picture.dispose();

    _image?.dispose();
    _image = nextImage;
    _signature = sig;
    _worldBounds = bounds;
    _scale = fitScale;
  }

  static SpriteId _decoSprite(DecoKind kind) {
    return switch (kind) {
      DecoKind.pineTree => SpriteId.pineTree,
      DecoKind.scrub => SpriteId.scrub,
      DecoKind.radarTower => SpriteId.radarTower,
      DecoKind.helipad => SpriteId.helipad,
      DecoKind.sandbag => SpriteId.sandbag,
      DecoKind.watchtower => SpriteId.watchtower,
      DecoKind.ammoCrate => SpriteId.ammoCrate,
      DecoKind.fuelTank => SpriteId.fuelTank,
      DecoKind.bunkerSmall => SpriteId.bunkerSmall,
      DecoKind.crater => SpriteId.crater,
      DecoKind.dockPier => SpriteId.dockPier,
      DecoKind.barricade => SpriteId.barricade,
    };
  }

  static (Color ground, Color grid, Color wall, Color shore, Color shelf)
      _palette(BiomeType biome, bool eink) {
    if (eink) {
      return (
        const Color(0xFFE5E7EB),
        const Color(0xFF9CA3AF),
        const Color(0xFF4B5563),
        const Color(0xFFF3F4F6),
        const Color(0xFFCBD5E1),
      );
    }
    return switch (biome) {
      BiomeType.oliveBase => (
        const Color(0xFF2F3E34),
        const Color(0x1E9FE2B2),
        const Color(0xFF1F2A24),
        const Color(0xFF4E5E52),
        const Color(0xFF1C3A4A),
      ),
      BiomeType.desertOps => (
        const Color(0xFF4B4232),
        const Color(0x1EF5D08A),
        const Color(0xFF2E271E),
        const Color(0xFF6B5D45),
        const Color(0xFF1B3646),
      ),
      BiomeType.urbanGrid => (
        const Color(0xFF2D3540),
        const Color(0x1E7DD3FC),
        const Color(0xFF1B2129),
        const Color(0xFF475569),
        const Color(0xFF162F40),
      ),
      BiomeType.alpineRadar => (
        const Color(0xFF313F47),
        const Color(0x1E93C5FD),
        const Color(0xFF1E272E),
        const Color(0xFF4F626E),
        const Color(0xFF153243),
      ),
      BiomeType.coastalPort => (
        const Color(0xFF293B3F),
        const Color(0x1E5EEAD4),
        const Color(0xFF19262A),
        const Color(0xFF456066),
        const Color(0xFF123644),
      ),
      BiomeType.frozenReserve => (
        const Color(0xFF2C3440),
        const Color(0x1694A3B8),
        const Color(0xFF191F27),
        const Color(0xFF475569),
        const Color(0xFF14212E),
      ),
    };
  }

  void _drawSectorBase(
    Canvas canvas,
    BattleIsland island, {
    required bool einkFriendly,
  }) {
    final r = island.bounds;
    final (ground, grid, wall, shore, shelf) =
        _palette(island.biome, einkFriendly);

    // Coastal defense perimeter shelf
    canvas.drawRRect(
      RRect.fromRectAndRadius(r.inflate(20), const Radius.circular(18)),
      Paint()..color = shelf.withValues(alpha: einkFriendly ? 0.35 : 0.72),
    );

    // Elevated seawall bevel
    final wallRect =
        Rect.fromLTWH(r.left - 3, r.top + 6, r.width + 6, r.height + 8);
    canvas.drawRRect(
      RRect.fromRectAndRadius(wallRect, const Radius.circular(12)),
      Paint()..color = wall,
    );

    // Concrete retaining rim
    canvas.drawRRect(
      RRect.fromRectAndRadius(r.inflate(4), const Radius.circular(12)),
      Paint()..color = shore,
    );

    // Main tactical theater ground
    final baseRR = RRect.fromRectAndRadius(r, const Radius.circular(10));
    canvas.drawRRect(baseRR, Paint()..color = ground);

    // Topographic grid lines inside theater sector (NO medieval checkerboard!)
    canvas.save();
    canvas.clipRRect(baseRR);
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1.0;
    const step = 48.0;
    for (var x = r.left; x < r.right; x += step) {
      canvas.drawLine(Offset(x, r.top), Offset(x, r.bottom), gridPaint);
    }
    for (var y = r.top; y < r.bottom; y += step) {
      canvas.drawLine(Offset(r.left, y), Offset(r.right, y), gridPaint);
    }
    canvas.restore();

    // Accent border outline
    canvas.drawRRect(
      baseRR,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..color = einkFriendly
            ? const Color(0xFF111827)
            : island.accent.withValues(alpha: island.online ? 0.75 : 0.35),
    );
  }

  void _drawBaseHighways(
    Canvas canvas,
    List<BattleTown> towns, {
    required bool einkFriendly,
  }) {
    if (towns.length < 2) return;
    final roadBase = Paint()
      ..color = einkFriendly ? const Color(0xFF9CA3AF) : const Color(0xFF1D232A)
      ..strokeWidth = 14
      ..strokeCap = StrokeCap.square
      ..style = PaintingStyle.stroke;
    final roadDash = Paint()
      ..color = einkFriendly ? const Color(0xFF374151) : const Color(0x66FACC15)
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.square
      ..style = PaintingStyle.stroke;

    for (var i = 0; i < towns.length - 1; i++) {
      final a = Offset(towns[i].x, towns[i].y);
      final b = Offset(towns[i + 1].x, towns[i + 1].y);
      canvas.drawLine(a, b, roadBase);
      final d = (b - a).distance;
      if (d < 4) continue;
      final dir = (b - a) / d;
      for (var t = 12.0; t < d - 12.0; t += 24.0) {
        canvas.drawLine(a + dir * t, a + dir * math.min(d, t + 10.0), roadDash);
      }
    }
  }

  void _drawArmyGroupBay(
    Canvas canvas,
    BattleTown town, {
    required bool einkFriendly,
  }) {
    final rect = town.bayRect;
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(8));

    // Concrete military base apron
    canvas.drawRRect(
      rr,
      Paint()
        ..color = einkFriendly
            ? const Color(0xFFF3F4F6)
            : const Color(0xFF1E252D).withValues(alpha: 0.72),
    );
    // Subtle corner border
    canvas.drawRRect(
      rr,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = town.pinned ? 2.2 : 1.3
        ..color = einkFriendly
            ? const Color(0xFF111827)
            : (town.pinned
                ? const Color(0xFFFACC15).withValues(alpha: 0.75)
                : town.accent.withValues(alpha: 0.42)),
    );

    // Concrete command pad under the HQ bunker
    final pad = Rect.fromCenter(
      center: Offset(town.x, town.y),
      width: 68,
      height: 46,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(pad, const Radius.circular(5)),
      Paint()
        ..color = einkFriendly
            ? const Color(0xFFD1D5DB)
            : const Color(0xFF334155).withValues(alpha: 0.9),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(pad, const Radius.circular(5)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = einkFriendly
            ? const Color(0xFF111827)
            : const Color(0x5594A3B8),
    );
  }
}
