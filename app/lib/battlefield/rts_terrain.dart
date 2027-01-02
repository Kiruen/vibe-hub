import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'battlefield_models.dart';
import 'rts_models.dart';

/// Pre-baked **Red Alert 2–style open terrain cache** (`PictureRecorder` -> `ui.Image`).
///
/// Renders organic olive-temperate grass, soil contour blobs, lakes with shallow
/// shelves, elevated rocky ridges, curving dirt/asphalt roads, subtle concrete
/// base slabs (NO boxed flowchart panels!), ore ground beds, and pine groves
/// into a single GPU bitmap so per-frame drawing costs ONE `drawImageRect`.
class RtsTerrainCache {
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
    required RtsWorld world,
    required BattleQuality quality,
    required bool einkFriendly,
  }) async {
    final sig = Object.hash(
      world.terrainSignature,
      world.isSkirmish,
      quality.terrainScale,
      einkFriendly,
    );
    if (isValidFor(sig)) return;

    final bounds = world.bounds;
    final maxDim = einkFriendly
        ? 1280.0
        : (quality == BattleQuality.eco ? 1400.0 : 2048.0);
    final fitScale = math
        .min(
          quality.terrainScale,
          maxDim / math.max(1.0, math.max(bounds.width, bounds.height)),
        )
        .clamp(0.28, 1.0);

    final pixelW = math.max(64, (bounds.width * fitScale).ceil());
    final pixelH = math.max(64, (bounds.height * fitScale).ceil());

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(fitScale, fitScale);
    canvas.translate(-bounds.left, -bounds.top);

    final baseGrass = einkFriendly
        ? const Color(0xFFD6D9CE)
        : const Color(0xFF3E4D31);
    final mossTone = einkFriendly
        ? const Color(0xFFC7CCC0)
        : const Color(0xFF334027);
    final dryTone = einkFriendly
        ? const Color(0xFFDDDBD0)
        : const Color(0xFF525838);
    final dirtTone = einkFriendly
        ? const Color(0xFFBBB6A8)
        : const Color(0xFF6B5B40);

    // 1. Base temperate terrain wash
    canvas.drawRect(bounds, Paint()..color = baseGrass);

    // 2. Organic soil / meadow patches (no checkerboard!)
    var rng = world.terrainSignature ^ 0x517cc1b7;
    double nextR() {
      rng = (rng * 1103515245 + 12345) & 0x7fffffff;
      return rng / 0x7fffffff;
    }

    final patchCount = world.isSkirmish ? 54 : 80;
    for (var i = 0; i < patchCount; i++) {
      final px = bounds.left + nextR() * bounds.width;
      final py = bounds.top + nextR() * bounds.height;
      final rx = 60 + nextR() * (world.isSkirmish ? 150 : 260);
      final ry = 40 + nextR() * (world.isSkirmish ? 105 : 180);
      final pick = i % 3;
      final col = pick == 0
          ? mossTone.withValues(alpha: 0.58)
          : (pick == 1
              ? dryTone.withValues(alpha: 0.45)
              : dirtTone.withValues(alpha: 0.24));
      canvas.drawOval(
        Rect.fromCenter(center: Offset(px, py), width: rx * 2, height: ry * 2),
        Paint()..color = col,
      );
    }

    // Subtle elevation contour lines (classic tactical map feel)
    final gridPaint = Paint()
      ..color = (einkFriendly ? const Color(0xFF9CA3AF) : const Color(0xFF6C7D52))
          .withValues(alpha: 0.14)
      ..strokeWidth = 1.0;
    const gridStep = 120.0;
    for (var x = (bounds.left / gridStep).floor() * gridStep;
        x <= bounds.right;
        x += gridStep) {
      canvas.drawLine(
        Offset(x, bounds.top),
        Offset(x, bounds.bottom),
        gridPaint,
      );
    }
    for (var y = (bounds.top / gridStep).floor() * gridStep;
        y <= bounds.bottom;
        y += gridStep) {
      canvas.drawLine(
        Offset(bounds.left, y),
        Offset(bounds.right, y),
        gridPaint,
      );
    }

    // 3. Water bodies (shoreline bank + shallow shelf + deep water)
    for (final w in world.waterBodies) {
      canvas.save();
      canvas.translate(w.center.dx, w.center.dy);
      canvas.rotate(w.rotation);
      canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: w.rx * 2 + 26, height: w.ry * 2 + 22),
        Paint()..color = einkFriendly ? const Color(0xFFB5B2A5) : const Color(0xFF7B6B4D),
      );
      canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: w.rx * 2 + 8, height: w.ry * 2 + 8),
        Paint()..color = einkFriendly ? const Color(0xFF94A3B8) : const Color(0xFF286073),
      );
      canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: w.rx * 1.72, height: w.ry * 1.66),
        Paint()..color = einkFriendly ? const Color(0xFF64748B) : const Color(0xFF184256),
      );
      // Specular wave glints
      final wavePaint = Paint()
        ..color = Colors.white.withValues(alpha: einkFriendly ? 0.25 : 0.16)
        ..strokeWidth = 2.0;
      for (var i = -2; i <= 2; i++) {
        final wy = i * w.ry * 0.26;
        final wx = (i.isEven ? -18.0 : 14.0);
        canvas.drawLine(Offset(wx - 22, wy), Offset(wx + 24, wy), wavePaint);
      }
      canvas.restore();
    }

    // 4. Rocky ridges / cliffs with stepped shadows
    for (final r in world.ridges) {
      final rect = r.rect;
      // Drop shadow
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect.shift(const Offset(10, 12)), const Radius.circular(24)),
        Paint()..color = Colors.black.withValues(alpha: 0.28),
      );
      // Lower cliff wall
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(22)),
        Paint()..color = einkFriendly ? const Color(0xFF6B7280) : const Color(0xFF4F4639),
      );
      // Upper rocky plateau
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          rect.deflate(10).shift(const Offset(-2, -6)),
          const Radius.circular(18),
        ),
        Paint()..color = einkFriendly ? const Color(0xFF9CA3AF) : const Color(0xFF6E624E),
      );
      // Sunlit grassy ridge cap
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          rect.deflate(20).shift(const Offset(-2, -9)),
          const Radius.circular(14),
        ),
        Paint()..color = einkFriendly ? const Color(0xFFD1D5DB) : const Color(0xFF4D5C3B),
      );
    }

    // 5. Curving dirt / asphalt supply roads
    for (final road in world.roads) {
      if (road.points.length < 2) continue;
      final path = Path()..moveTo(road.points.first.dx, road.points.first.dy);
      for (var i = 1; i < road.points.length; i++) {
        final prev = road.points[i - 1];
        final curr = road.points[i];
        final mid = Offset((prev.dx + curr.dx) * 0.5, (prev.dy + curr.dy) * 0.5);
        path.quadraticBezierTo(prev.dx, prev.dy, mid.dx, mid.dy);
      }
      path.lineTo(road.points.last.dx, road.points.last.dy);

      // Gravel shoulder
      canvas.drawPath(
        path,
        Paint()
          ..color = (einkFriendly ? const Color(0xFF9CA3AF) : const Color(0xFF5D5037))
              .withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = road.width + 10,
      );
      // Road surface
      canvas.drawPath(
        path,
        Paint()
          ..color = einkFriendly ? const Color(0xFFCBD5E1) : const Color(0xFF7D6B4A)
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = road.width,
      );
      // Faint center wear line
      canvas.drawPath(
        path,
        Paint()
          ..color = (einkFriendly ? Colors.white : const Color(0xFF9A855E))
              .withValues(alpha: 0.35)
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 2.0,
      );
    }

    // 6. Concrete Base Pads (organic Red Alert base foundation slabs!)
    for (final pad in world.basePads) {
      final rr = RRect.fromRectAndRadius(pad.rect, const Radius.circular(18));
      // Soft ambient soil blend around pad
      canvas.drawRRect(
        RRect.fromRectAndRadius(pad.rect.inflate(16), const Radius.circular(26)),
        Paint()
          ..color = (einkFriendly ? const Color(0xFF9CA3AF) : const Color(0xFF5A4E38))
              .withValues(alpha: 0.45),
      );
      // Concrete slab shadow
      canvas.drawRRect(
        rr.shift(const Offset(4, 6)),
        Paint()..color = Colors.black.withValues(alpha: 0.25),
      );
      // Slab surface
      final slabCol = einkFriendly
          ? const Color(0xFFE5E7EB)
          : (pad.online ? const Color(0xFF4B524E) : const Color(0xFF393E43));
      canvas.drawRRect(rr, Paint()..color = slabCol);

      // Subtle concrete tile joints inside base
      final jointPaint = Paint()
        ..color = Colors.black.withValues(alpha: 0.14)
        ..strokeWidth = 1.0;
      for (var tx = pad.rect.left + 44; tx < pad.rect.right; tx += 44) {
        canvas.drawLine(Offset(tx, pad.rect.top + 8), Offset(tx, pad.rect.bottom - 8), jointPaint);
      }
      for (var ty = pad.rect.top + 44; ty < pad.rect.bottom; ty += 44) {
        canvas.drawLine(Offset(pad.rect.left + 8, ty), Offset(pad.rect.right - 8, ty), jointPaint);
      }

      // Corner hazard stripe accents (subtle, Red Alert style — NO boxed border!)
      final hazardPaint = Paint()
        ..color = pad.accent.withValues(alpha: pad.online ? 0.65 : 0.30)
        ..strokeWidth = 3.0;
      const cl = 18.0;
      final r = pad.rect;
      canvas.drawLine(Offset(r.left + 8, r.top + 8), Offset(r.left + 8 + cl, r.top + 8), hazardPaint);
      canvas.drawLine(Offset(r.left + 8, r.top + 8), Offset(r.left + 8, r.top + 8 + cl), hazardPaint);
      canvas.drawLine(Offset(r.right - 8, r.top + 8), Offset(r.right - 8 - cl, r.top + 8), hazardPaint);
      canvas.drawLine(Offset(r.right - 8, r.top + 8), Offset(r.right - 8, r.top + 8 + cl), hazardPaint);
      canvas.drawLine(Offset(r.left + 8, r.bottom - 8), Offset(r.left + 8 + cl, r.bottom - 8), hazardPaint);
      canvas.drawLine(Offset(r.left + 8, r.bottom - 8), Offset(r.left + 8, r.bottom - 8 - cl), hazardPaint);
      canvas.drawLine(Offset(r.right - 8, r.bottom - 8), Offset(r.right - 8 - cl, r.bottom - 8), hazardPaint);
      canvas.drawLine(Offset(r.right - 8, r.bottom - 8), Offset(r.right - 8, r.bottom - 8 - cl), hazardPaint);

      // Optional Red Alert 2 perimeter concrete/sandbag walls with east & south gates
      if (pad.drawPerimeterWalls) {
        _drawPerimeterWalls(canvas, pad.rect, einkFriendly: einkFriendly);
      }
    }

    // 7. Ore & Gem ground crystal beds
    for (final patch in world.orePatches) {
      final base = patch.isGem ? const Color(0xFF10B981) : const Color(0xFFD97706);
      final hi = patch.isGem ? const Color(0xFF6EE7B7) : const Color(0xFFFDE047);
      canvas.drawCircle(
        patch.center,
        patch.radius,
        Paint()..color = base.withValues(alpha: 0.22),
      );
      var pr = patch.seed * 7919 + 13;
      double rnd() {
        pr = (pr * 1103515245 + 12345) & 0x7fffffff;
        return pr / 0x7fffffff;
      }

      for (var i = 0; i < 16; i++) {
        final a = rnd() * math.pi * 2;
        final d = rnd() * patch.radius * 0.85;
        final ox = patch.center.dx + math.cos(a) * d;
        final oy = patch.center.dy + math.sin(a) * d;
        final s = 3.0 + rnd() * 5.0;
        canvas.drawRect(
          Rect.fromCenter(center: Offset(ox, oy), width: s, height: s * 0.8),
          Paint()..color = i.isEven ? base.withValues(alpha: 0.65) : hi.withValues(alpha: 0.55),
        );
      }
    }

    // 8. Static pine trees baked cleanly into terrain
    for (final t in world.trees) {
      canvas.save();
      canvas.translate(t.x, t.y);
      canvas.scale(t.scale, t.scale);
      // Ground shadow
      canvas.drawOval(
        const Rect.fromLTWH(-10, 4, 22, 10),
        Paint()..color = Colors.black.withValues(alpha: 0.28),
      );
      // Trunk
      canvas.drawRect(
        const Rect.fromLTWH(-2, 0, 4, 8),
        Paint()..color = einkFriendly ? const Color(0xFF4B5563) : const Color(0xFF4B3621),
      );
      // Stepped pixel conifer crown
      final dark = einkFriendly ? const Color(0xFF6B7280) : const Color(0xFF1E3A24);
      final mid = einkFriendly ? const Color(0xFF9CA3AF) : const Color(0xFF2B5130);
      final top = einkFriendly ? const Color(0xFFD1D5DB) : const Color(0xFF3E6F41);
      canvas.drawRect(const Rect.fromLTWH(-10, -6, 20, 8), Paint()..color = dark);
      canvas.drawRect(const Rect.fromLTWH(-8, -12, 16, 7), Paint()..color = mid);
      canvas.drawRect(const Rect.fromLTWH(-5, -18, 10, 7), Paint()..color = top);
      canvas.drawRect(const Rect.fromLTWH(-2, -22, 4, 5), Paint()..color = top);
      canvas.restore();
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

  /// Draws crisp Red Alert 2–style perimeter sandbag/concrete walls around a
  /// base pad with wide east and south gate openings for vehicles to exit.
  void _drawPerimeterWalls(
    Canvas canvas,
    Rect r, {
    required bool einkFriendly,
  }) {
    final wallFill = einkFriendly
        ? const Color(0xFF9CA3AF)
        : const Color(0xFF6B7280);
    final wallTop = einkFriendly
        ? const Color(0xFFD1D5DB)
        : const Color(0xFF9CA3AF);
    final shadow = Paint()..color = Colors.black.withValues(alpha: 0.30);
    final postFill = einkFriendly
        ? const Color(0xFF4B5563)
        : const Color(0xFF475569);

    void drawWallSeg(Rect seg) {
      canvas.drawRect(seg.shift(const Offset(3, 4)), shadow);
      canvas.drawRect(seg, Paint()..color = wallFill);
      canvas.drawRect(
        Rect.fromLTWH(seg.left, seg.top, seg.width, math.min(4.0, seg.height * 0.45)),
        Paint()..color = wallTop,
      );
    }

    const thick = 9.0;
    const inset = 6.0;
    final left = r.left - inset;
    final right = r.right + inset;
    final top = r.top - inset;
    final bottom = r.bottom + inset;

    // North wall (continuous)
    drawWallSeg(Rect.fromLTWH(left, top, right - left, thick));
    // West wall (continuous)
    drawWallSeg(Rect.fromLTWH(left, top, thick, bottom - top));
    // East wall (wide central gate opening for units heading to objectives)
    final eastGateTop = r.center.dy - 58;
    final eastGateBot = r.center.dy + 58;
    if (eastGateTop > top + 24) {
      drawWallSeg(Rect.fromLTWH(right - thick, top, thick, eastGateTop - top));
    }
    if (bottom > eastGateBot + 24) {
      drawWallSeg(Rect.fromLTWH(right - thick, eastGateBot, thick, bottom - eastGateBot));
    }
    // South wall (wide central gate opening)
    final southGateL = r.center.dx - 48;
    final southGateR = r.center.dx + 48;
    if (southGateL > left + 24) {
      drawWallSeg(Rect.fromLTWH(left, bottom - thick, southGateL - left, thick));
    }
    if (right > southGateR + 24) {
      drawWallSeg(Rect.fromLTWH(southGateR, bottom - thick, right - southGateR, thick));
    }

    // Concrete bastion corner pillars & gate bollards
    final posts = <Offset>[
      Offset(left + 4.5, top + 4.5),
      Offset(right - 4.5, top + 4.5),
      Offset(left + 4.5, bottom - 4.5),
      Offset(right - 4.5, bottom - 4.5),
      Offset(right - 4.5, eastGateTop),
      Offset(right - 4.5, eastGateBot),
      Offset(southGateL, bottom - 4.5),
      Offset(southGateR, bottom - 4.5),
    ];
    for (final p in posts) {
      canvas.drawRect(
        Rect.fromCenter(center: p, width: 13, height: 13),
        Paint()..color = postFill,
      );
      canvas.drawRect(
        Rect.fromCenter(center: p.translate(0, -1), width: 7, height: 7),
        Paint()..color = const Color(0xFFF59E0B).withValues(alpha: 0.72),
      );
    }
  }
}
