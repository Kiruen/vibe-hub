import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'battlefield_models.dart';
import 'pixel_atlas.dart';

/// Pre-baked static terrain image cache (`PictureRecorder` -> `ui.Image`).
///
/// Rendering islands, beaches, biome dither, stone plazas, dirt roads, and
/// perimeter props once into a single GPU bitmap cuts per-frame terrain work
/// from thousands of draw ops down to ONE `drawImageRect` blit.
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

  /// Ensure the baked terrain matches [world] and [quality]/[einkFriendly].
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
    // Cap bitmap dimensions so even huge workspaces stay well under GPU limits.
    final maxDim = einkFriendly ? 1280.0 : (quality == BattleQuality.eco ? 1400.0 : 2048.0);
    final rawScale = quality.terrainScale;
    final fitScale = math.min(
      rawScale,
      maxDim / math.max(1.0, math.max(bounds.width, bounds.height)),
    ).clamp(0.35, 1.0);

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
      _drawIslandBase(canvas, island, einkFriendly: einkFriendly);
    }

    // Draw cobblestone plazas & connecting dirt paths inside each island.
    for (final island in world.islands) {
      final towns =
          world.towns.where((t) => t.islandId == island.id).toList();
      _drawTownRoads(canvas, towns, einkFriendly: einkFriendly);
      for (final town in towns) {
        _drawTownPlaza(canvas, town, einkFriendly: einkFriendly);
      }
    }

    // Draw baked decorative props (trees, flowers, rocks, lighthouse, dock).
    final transforms = <RSTransform>[];
    final srcRects = <Rect>[];
    for (final island in world.islands) {
      for (final deco in island.decos) {
        final sid = _decoSprite(deco.kind);
        final sr = atlas.rectOf(sid);
        final s = deco.scale * 1.45;
        transforms.add(RSTransform.fromComponents(
          rotation: 0,
          scale: s,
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

    // Tiny glowing beacon ring around lighthouses.
    if (!einkFriendly) {
      for (final island in world.islands) {
        for (final deco in island.decos) {
          if (deco.kind == DecoKind.lighthouse && deco.tint != null) {
            final glow = Paint()
              ..color = deco.tint!.withValues(alpha: 0.25)
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12);
            canvas.drawCircle(Offset(deco.x, deco.y - 26), 18, glow);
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
      DecoKind.oakTree => SpriteId.oakTree,
      DecoKind.pineTree => SpriteId.pineTree,
      DecoKind.autumnTree => SpriteId.autumnTree,
      DecoKind.flower => SpriteId.flower,
      DecoKind.bush => SpriteId.bush,
      DecoKind.rock => SpriteId.rock,
      DecoKind.signpost => SpriteId.signpost,
      DecoKind.lighthouse => SpriteId.lighthouse,
      DecoKind.dock => SpriteId.dock,
      DecoKind.windmill => SpriteId.windmill,
      DecoKind.fence => SpriteId.signpost,
      DecoKind.pond => SpriteId.bush,
    };
  }

  static (Color grass, Color grassAlt, Color cliff, Color sand, Color shelf)
      _palette(BiomeType biome, bool eink) {
    if (eink) {
      return (
        const Color(0xFFE5E7EB),
        const Color(0xFFD1D5DB),
        const Color(0xFF4B5563),
        const Color(0xFFF3F4F6),
        const Color(0xFF9CA3AF),
      );
    }
    return switch (biome) {
      BiomeType.meadow => (
        const Color(0xFF6BA84F),
        const Color(0xFF5D9744),
        const Color(0xFF8B5E3C),
        const Color(0xFFEAD29A),
        const Color(0xFF3E98B3),
      ),
      BiomeType.harvest => (
        const Color(0xFFA7B54D),
        const Color(0xFF93A140),
        const Color(0xFF8C5B33),
        const Color(0xFFF0D594),
        const Color(0xFF4395AD),
      ),
      BiomeType.autumn => (
        const Color(0xFF9C8446),
        const Color(0xFF887139),
        const Color(0xFF6E4730),
        const Color(0xFFE2C38C),
        const Color(0xFF3F7E9B),
      ),
      BiomeType.highland => (
        const Color(0xFF5D9676),
        const Color(0xFF4F8266),
        const Color(0xFF606875),
        const Color(0xFFD9C9A3),
        const Color(0xFF357B96),
      ),
      BiomeType.wetland => (
        const Color(0xFF4E8F7C),
        const Color(0xFF417B6A),
        const Color(0xFF57504A),
        const Color(0xFFCEBE96),
        const Color(0xFF2D7689),
      ),
      BiomeType.frost => (
        const Color(0xFF7B8E9D),
        const Color(0xFF6C7F8E),
        const Color(0xFF4A5563),
        const Color(0xFFCBD5E1),
        const Color(0xFF38536B),
      ),
    };
  }

  void _drawIslandBase(
    Canvas canvas,
    BattleIsland island, {
    required bool einkFriendly,
  }) {
    final r = island.bounds;
    final (grass, grassAlt, cliff, sand, shelf) =
        _palette(island.biome, einkFriendly);

    // 1. Shallow turquoise water shelf
    final shelfRect = r.inflate(26);
    canvas.drawRRect(
      RRect.fromRectAndRadius(shelfRect, const Radius.circular(56)),
      Paint()..color = shelf.withValues(alpha: einkFriendly ? 0.35 : 0.6),
    );

    // 2. Cliff side wall (gives cozy Stardew 2.5D thickness!)
    final cliffRect = Rect.fromLTWH(r.left - 4, r.top + 8, r.width + 8, r.height + 10);
    canvas.drawRRect(
      RRect.fromRectAndRadius(cliffRect, const Radius.circular(38)),
      Paint()..color = cliff,
    );

    // 3. Sandy shoreline border
    canvas.drawRRect(
      RRect.fromRectAndRadius(r.inflate(6), const Radius.circular(38)),
      Paint()..color = sand,
    );

    // 4. Main grass turf
    final grassRR = RRect.fromRectAndRadius(r, const Radius.circular(32));
    canvas.drawRRect(grassRR, Paint()..color = grass);

    // 5. Crisp pixel border outline
    canvas.drawRRect(
      grassRR,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = einkFriendly
            ? const Color(0xFF111827)
            : island.accent.withValues(alpha: island.online ? 0.55 : 0.3),
    );

    // 6. Subtle checkerboard pixel turf dither inside island bounds.
    canvas.save();
    canvas.clipRRect(grassRR);
    final tilePaint = Paint()..color = grassAlt;
    const tile = 28.0;
    var row = 0;
    for (var y = r.top; y < r.bottom; y += tile) {
      var col = 0;
      for (var x = r.left; x < r.right; x += tile) {
        if ((row + col).isEven) {
          canvas.drawRect(Rect.fromLTWH(x, y, tile, tile), tilePaint);
        }
        col++;
      }
      row++;
    }
    canvas.restore();
  }

  void _drawTownRoads(
    Canvas canvas,
    List<BattleTown> towns, {
    required bool einkFriendly,
  }) {
    if (towns.length < 2) return;
    final roadBorder = Paint()
      ..color = einkFriendly ? const Color(0xFF6B7280) : const Color(0xFF9E7B4F)
      ..strokeWidth = 14
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final roadFill = Paint()
      ..color = einkFriendly ? const Color(0xFFF3F4F6) : const Color(0xFFD8B888)
      ..strokeWidth = 9
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    // Simple chain/MST-like road connecting nearby towns sequentially.
    for (var i = 0; i < towns.length - 1; i++) {
      final a = Offset(towns[i].x, towns[i].y);
      final b = Offset(towns[i + 1].x, towns[i + 1].y);
      canvas.drawLine(a, b, roadBorder);
      canvas.drawLine(a, b, roadFill);
    }
  }

  void _drawTownPlaza(
    Canvas canvas,
    BattleTown town, {
    required bool einkFriendly,
  }) {
    final center = Offset(town.x, town.y);

    // Subtle territory border ring around the town's camp zone.
    final ringPaint = Paint()
      ..color = einkFriendly
          ? const Color(0xFF374151).withValues(alpha: 0.35)
          : town.accent.withValues(alpha: 0.16)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;
    canvas.drawOval(
      Rect.fromCenter(
        center: center,
        width: town.radius * 1.92,
        height: town.radius * 1.72,
      ),
      ringPaint,
    );

    // Warm sandy dirt courtyard under armies.
    canvas.drawOval(
      Rect.fromCenter(
        center: center,
        width: town.radius * 1.48,
        height: town.radius * 1.32,
      ),
      Paint()
        ..color = einkFriendly
            ? const Color(0xFFF9FAFB).withValues(alpha: 0.7)
            : const Color(0xFFCBB082).withValues(alpha: 0.34),
    );

    // Cobblestone center plaza directly beneath the citadel.
    canvas.drawOval(
      Rect.fromCenter(center: center, width: 92, height: 76),
      Paint()
        ..color = einkFriendly
            ? const Color(0xFF9CA3AF)
            : const Color(0xFF8C7A65).withValues(alpha: 0.65),
    );
    canvas.drawOval(
      Rect.fromCenter(center: center, width: 82, height: 66),
      Paint()
        ..color = einkFriendly
            ? const Color(0xFFF3F4F6)
            : const Color(0xFFC9C0AE),
    );
  }
}
