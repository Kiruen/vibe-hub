import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'battlefield_models.dart';

/// Keys for sprites packed inside [PixelAtlas.image].
enum SpriteId {
  castle,
  castlePinned,
  oakTree,
  pineTree,
  autumnTree,
  flower,
  bush,
  rock,
  signpost,
  lighthouse,
  dock,
  windmill,
  campfireA,
  campfireB,
  tent,
  // Unit sprites (idle A & action B)
  knightA,
  knightB,
  airshipA,
  airshipB,
  strategistA,
  strategistB,
  scholarA,
  scholarB,
  astrologerA,
  astrologerB,
  rangerA,
  rangerB,
  // Status & emblem icons
  alertBang,
  alertQuest,
  crown,
  scroll,
  quill,
  star,
  pauseBadge,
  swordFx,
  sparkFx,
  pigeonFx,
}

/// Zero-dependency procedural Stardew-Valley-inspired pixel-art atlas.
///
/// Packs every static prop, citadel, animated campfire, chibi unit class, and
/// status glyph into one GPU texture (`ui.Image`) so the renderer can emit
/// hundreds of crisp sprites via batched `canvas.drawAtlas` calls.
class PixelAtlas {
  PixelAtlas._(this.image, this.rects);

  final ui.Image image;
  final Map<SpriteId, ui.Rect> rects;

  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    image.dispose();
  }

  ui.Rect rectOf(SpriteId id) => rects[id]!;

  static SpriteId unitSprite(UnitClass cls, bool actionFrame) {
    return switch (cls) {
      UnitClass.knight => actionFrame ? SpriteId.knightB : SpriteId.knightA,
      UnitClass.airship => actionFrame ? SpriteId.airshipB : SpriteId.airshipA,
      UnitClass.strategist =>
        actionFrame ? SpriteId.strategistB : SpriteId.strategistA,
      UnitClass.scholar => actionFrame ? SpriteId.scholarB : SpriteId.scholarA,
      UnitClass.astrologer =>
        actionFrame ? SpriteId.astrologerB : SpriteId.astrologerA,
      UnitClass.ranger => actionFrame ? SpriteId.rangerB : SpriteId.rangerA,
    };
  }

  /// Build the entire pixel atlas asynchronously in ~3ms with zero asset files.
  static Future<PixelAtlas> build() async {
    const atlasW = 256;
    const atlasH = 256;
    final buf = Uint8List(atlasW * atlasH * 4);
    final rects = <SpriteId, ui.Rect>{};
    final packer = _ShelfPacker(atlasW, atlasH);

    void addSprite(
      SpriteId id,
      int w,
      int h,
      void Function(_PixelCanvas c) draw,
    ) {
      final pos = packer.alloc(w, h);
      final canvas = _PixelCanvas(buf, atlasW, pos.$1, pos.$2, w, h);
      draw(canvas);
      rects[id] = ui.Rect.fromLTWH(
        pos.$1.toDouble(),
        pos.$2.toDouble(),
        w.toDouble(),
        h.toDouble(),
      );
    }

    // ---- Citadels (32x32) ----
    addSprite(SpriteId.castle, 32, 32, (c) => _drawCastle(c, pinned: false));
    addSprite(SpriteId.castlePinned, 32, 32, (c) => _drawCastle(c, pinned: true));

    // ---- Props ----
    addSprite(SpriteId.oakTree, 16, 20,
        (c) => _drawRoundTree(c, 0xFF3E8948, 0xFF63C74D, 0xFF265C42));
    addSprite(SpriteId.autumnTree, 16, 20,
        (c) => _drawRoundTree(c, 0xFFD96B27, 0xFFF4B41B, 0xFF9E3B1D));
    addSprite(SpriteId.pineTree, 16, 20, _drawPineTree);
    addSprite(SpriteId.flower, 12, 12, _drawFlower);
    addSprite(SpriteId.bush, 14, 12, _drawBush);
    addSprite(SpriteId.rock, 14, 12, _drawRock);
    addSprite(SpriteId.signpost, 12, 14, _drawSignpost);
    addSprite(SpriteId.lighthouse, 16, 26, _drawLighthouse);
    addSprite(SpriteId.dock, 24, 14, _drawDock);
    addSprite(SpriteId.windmill, 16, 24, _drawWindmill);
    addSprite(SpriteId.tent, 16, 14, _drawTent);
    addSprite(SpriteId.campfireA, 14, 14, (c) => _drawCampfire(c, frame: 0));
    addSprite(SpriteId.campfireB, 14, 14, (c) => _drawCampfire(c, frame: 1));

    // ---- Six chibi unit classes (16x16 x 2 frames) ----
    addSprite(SpriteId.knightA, 16, 16, (c) => _drawKnight(c, action: false));
    addSprite(SpriteId.knightB, 16, 16, (c) => _drawKnight(c, action: true));
    addSprite(SpriteId.airshipA, 16, 16, (c) => _drawAirship(c, action: false));
    addSprite(SpriteId.airshipB, 16, 16, (c) => _drawAirship(c, action: true));
    addSprite(SpriteId.strategistA, 16, 16,
        (c) => _drawMage(c, 0xFF7C3AED, 0xFFC4B5FD, action: false));
    addSprite(SpriteId.strategistB, 16, 16,
        (c) => _drawMage(c, 0xFF7C3AED, 0xFFC4B5FD, action: true));
    addSprite(SpriteId.scholarA, 16, 16,
        (c) => _drawScholar(c, 0xFF059669, 0xFF6EE7B7, action: false));
    addSprite(SpriteId.scholarB, 16, 16,
        (c) => _drawScholar(c, 0xFF059669, 0xFF6EE7B7, action: true));
    addSprite(SpriteId.astrologerA, 16, 16,
        (c) => _drawMage(c, 0xFF2563EB, 0xFFFDE68A, action: false));
    addSprite(SpriteId.astrologerB, 16, 16,
        (c) => _drawMage(c, 0xFF2563EB, 0xFFFDE68A, action: true));
    addSprite(SpriteId.rangerA, 16, 16, (c) => _drawRanger(c, action: false));
    addSprite(SpriteId.rangerB, 16, 16, (c) => _drawRanger(c, action: true));

    // ---- Status icons (10x10 / 12x12) ----
    addSprite(SpriteId.alertBang, 10, 12, _drawAlertBang);
    addSprite(SpriteId.alertQuest, 10, 12, _drawAlertQuest);
    addSprite(SpriteId.crown, 12, 10, _drawCrown);
    addSprite(SpriteId.scroll, 10, 10, _drawScroll);
    addSprite(SpriteId.quill, 10, 10, _drawQuill);
    addSprite(SpriteId.star, 10, 10, _drawStar);
    addSprite(SpriteId.pauseBadge, 10, 10, _drawPause);
    addSprite(SpriteId.swordFx, 10, 10, _drawSwordFx);
    addSprite(SpriteId.sparkFx, 8, 8, _drawSparkFx);
    addSprite(SpriteId.pigeonFx, 10, 8, _drawPigeonFx);

    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      buf,
      atlasW,
      atlasH,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    final image = await completer.future;
    return PixelAtlas._(image, rects);
  }

  // ---- Pixel Palette Constants (warm Stardew outline #2E1F18) ----
  static const int _outline = 0xFF2E1F18;
  static const int _skin = 0xFFF5C69A;
  static const int _woodDark = 0xFF6B4226;
  static const int _woodMid = 0xFF9C6639;
  static const int _woodLight = 0xFFC89056;
  static const int _stoneDark = 0xFF6E717C;
  static const int _stoneMid = 0xFFA2A6B2;
  static const int _stoneLight = 0xFFD6DAE3;
  static const int _roofRed = 0xFFC94A38;
  static const int _roofRedHi = 0xFFE67355;
  static const int _roofGold = 0xFFD4921D;
  static const int _roofGoldHi = 0xFFF6C94E;
  static const int _cream = 0xFFF3E7CE;
  static const int _creamShade = 0xFFD4C19C;

  static void _drawCastle(_PixelCanvas c, {required bool pinned}) {
    final roof = pinned ? _roofGold : _roofRed;
    final roofHi = pinned ? _roofGoldHi : _roofRedHi;
    // Soft ground shadow
    c.fillRect(3, 27, 26, 4, 0x552E1F18);

    // Side towers
    for (final tx in [2, 23]) {
      c.fillRect(tx, 9, 7, 19, _outline);
      c.fillRect(tx + 1, 10, 5, 17, _stoneMid);
      c.fillRect(tx + 1, 10, 2, 17, _stoneLight);
      c.fillRect(tx + 4, 10, 2, 17, _stoneDark);
      // Battlement roof cap
      c.fillRect(tx - 1, 5, 9, 5, _outline);
      c.fillRect(tx, 6, 7, 3, roof);
      c.fillRect(tx, 6, 7, 1, roofHi);
      // Arrow slit
      c.fillRect(tx + 3, 14, 1, 4, _outline);
      c.fillRect(tx + 3, 21, 1, 3, _outline);
    }

    // Central keep body
    c.fillRect(8, 12, 16, 17, _outline);
    c.fillRect(9, 13, 14, 15, _cream);
    c.fillRect(9, 24, 14, 4, _stoneMid);
    c.fillRect(9, 13, 3, 11, 0xFFFFF8E7);
    c.fillRect(20, 13, 3, 11, _creamShade);

    // Pitched roof
    for (var row = 0; row < 6; row++) {
      final half = 3 + row;
      c.fillRect(16 - half - 1, 6 + row, (half + 1) * 2, 1, _outline);
      c.fillRect(16 - half, 6 + row, half * 2, 1, row < 2 ? roofHi : roof);
    }

    // Flag spire on top
    c.fillRect(15, 1, 1, 5, _outline);
    c.fillRect(16, 1, 5, 3, pinned ? 0xFFFDE047 : 0xFF38BDF8);
    c.px(16, 1, 0xFFFFFFFF);
    if (pinned) {
      c.fillRect(12, 2, 2, 2, 0xFFFDE047);
      c.fillRect(14, 1, 1, 1, 0xFFFDE047);
    }

    // Wooden gate arch
    c.fillRect(13, 20, 6, 9, _outline);
    c.fillRect(14, 21, 4, 8, _woodDark);
    c.fillRect(14, 21, 2, 8, _woodMid);
    c.px(16, 25, _roofGoldHi);

    // Cozy warm windows
    c.fillRect(10, 15, 2, 3, _outline);
    c.fillRect(20, 15, 2, 3, _outline);
    c.fillRect(10, 16, 1, 1, 0xFFFFE58F);
    c.fillRect(20, 16, 1, 1, 0xFFFFE58F);
  }

  static void _drawRoundTree(_PixelCanvas c, int mid, int hi, int shade) {
    c.fillRect(4, 17, 8, 2, 0x442E1F18);
    // Trunk
    c.fillRect(6, 12, 4, 6, _outline);
    c.fillRect(7, 12, 2, 5, _woodMid);
    c.px(7, 12, _woodDark);
    // Canopy silhouette
    c.fillCircle(8, 7, 6, _outline);
    c.fillCircle(8, 7, 5, mid);
    c.fillCircle(7, 5, 3, hi);
    c.fillRect(5, 9, 6, 2, shade);
    c.px(5, 5, 0xFFE8F59C);
    c.px(10, 8, shade);
  }

  static void _drawPineTree(_PixelCanvas c) {
    c.fillRect(4, 17, 8, 2, 0x442E1F18);
    c.fillRect(6, 14, 4, 4, _outline);
    c.fillRect(7, 14, 2, 3, _woodDark);
    for (var tier = 0; tier < 3; tier++) {
      final y0 = 2 + tier * 4;
      for (var r = 0; r < 5; r++) {
        final half = 1 + r + tier;
        c.fillRect(8 - half, y0 + r, half * 2, 1, _outline);
        c.fillRect(8 - half + 1, y0 + r, (half - 1) * 2, 1,
            r < 2 ? 0xFF3E8948 : 0xFF265C42);
      }
      c.px(7, y0 + 1, 0xFF63C74D);
    }
  }

  static void _drawFlower(_PixelCanvas c) {
    c.fillRect(5, 7, 2, 3, 0xFF3E8948);
    c.fillRect(3, 8, 2, 1, 0xFF63C74D);
    c.fillRect(7, 8, 2, 1, 0xFF63C74D);
    c.fillRect(4, 3, 4, 4, 0xFFFF7AA2);
    c.fillRect(5, 4, 2, 2, 0xFFFDE047);
  }

  static void _drawBush(_PixelCanvas c) {
    c.fillRect(2, 9, 10, 2, 0x442E1F18);
    c.fillCircle(7, 6, 5, _outline);
    c.fillCircle(7, 6, 4, 0xFF2E7D32);
    c.fillCircle(5, 5, 2, 0xFF63C74D);
    c.px(9, 6, 0xFFEF4444); // berry!
    c.px(5, 7, 0xFFF59E0B);
  }

  static void _drawRock(_PixelCanvas c) {
    c.fillRect(2, 9, 10, 2, 0x442E1F18);
    c.fillRect(2, 4, 10, 6, _outline);
    c.fillRect(3, 3, 8, 6, _outline);
    c.fillRect(3, 4, 8, 5, _stoneMid);
    c.fillRect(3, 4, 5, 2, _stoneLight);
    c.fillRect(6, 7, 5, 2, _stoneDark);
  }

  static void _drawSignpost(_PixelCanvas c) {
    c.fillRect(5, 7, 2, 6, _outline);
    c.fillRect(2, 2, 8, 5, _outline);
    c.fillRect(3, 3, 6, 3, _woodLight);
    c.fillRect(3, 4, 4, 1, _woodDark);
  }

  static void _drawLighthouse(_PixelCanvas c) {
    c.fillRect(3, 22, 10, 3, 0x552E1F18);
    c.fillRect(4, 10, 8, 13, _outline);
    c.fillRect(5, 11, 6, 11, 0xFFF8FAFC);
    c.fillRect(5, 14, 6, 3, _roofRed);
    c.fillRect(5, 19, 6, 2, _roofRed);
    // Lantern glass
    c.fillRect(4, 5, 8, 5, _outline);
    c.fillRect(5, 6, 6, 3, 0xFFFFF59D);
    c.fillRect(6, 6, 2, 3, 0xFFFFFFFF);
    // Cap
    c.fillRect(3, 3, 10, 2, _outline);
    c.fillRect(4, 4, 8, 1, _roofRedHi);
    c.fillRect(6, 1, 4, 2, _outline);
  }

  static void _drawDock(_PixelCanvas c) {
    c.fillRect(2, 1, 20, 12, _outline);
    for (var y = 2; y < 12; y += 3) {
      c.fillRect(3, y, 18, 2, y.isEven ? _woodMid : _woodLight);
    }
    c.fillRect(3, 9, 3, 4, _woodDark);
    c.fillRect(18, 9, 3, 4, _woodDark);
  }

  static void _drawWindmill(_PixelCanvas c) {
    c.fillRect(4, 8, 8, 14, _outline);
    c.fillRect(5, 9, 6, 12, _cream);
    c.fillRect(5, 9, 6, 2, _roofRed);
    c.fillRect(7, 17, 2, 4, _woodDark);
    // Cross blades
    c.fillRect(2, 7, 12, 2, _woodLight);
    c.fillRect(7, 2, 2, 12, _woodLight);
    c.fillRect(7, 7, 2, 2, _outline);
  }

  static void _drawTent(_PixelCanvas c) {
    c.fillRect(2, 11, 12, 2, 0x442E1F18);
    for (var r = 0; r < 9; r++) {
      final half = 1 + (r * 6 ~/ 9);
      c.fillRect(8 - half, 2 + r, half * 2, 1, _outline);
      c.fillRect(8 - half + 1, 2 + r, (half - 1) * 2, 1,
          r.isEven ? _cream : _creamShade);
    }
    c.fillRect(7, 7, 2, 4, _woodDark);
  }

  static void _drawCampfire(_PixelCanvas c, {required int frame}) {
    // Logs
    c.fillRect(2, 10, 10, 2, _outline);
    c.fillRect(3, 10, 8, 1, _woodMid);
    // Flames
    final shift = frame == 0 ? 0 : 1;
    c.fillRect(4 + shift, 5, 5, 5, 0xFFEA580C);
    c.fillRect(5, 3 + (1 - shift), 4, 6, 0xFFF59E0B);
    c.fillRect(6, 5, 2, 4, 0xFFFEF08A);
    c.px(6 + shift, 2, 0xFFFDE047);
  }

  static void _drawKnight(_PixelCanvas c, {required bool action}) {
    c.fillRect(4, 13, 8, 2, 0x552E1F18);
    final bob = action ? -1 : 0;
    // Helmet & cobalt plume
    c.fillRect(6, 1 + bob, 5, 2, 0xFF3B82F6);
    c.fillRect(5, 3 + bob, 6, 5, _outline);
    c.fillRect(6, 4 + bob, 4, 3, _stoneLight);
    c.fillRect(6, 6 + bob, 4, 1, _skin);
    // Armor torso
    c.fillRect(4, 8 + bob, 8, 5, _outline);
    c.fillRect(5, 9 + bob, 6, 3, 0xFF2563EB);
    c.fillRect(6, 9 + bob, 4, 2, _stoneLight);
    // Shield
    c.fillRect(2, 8 + bob, 3, 4, _outline);
    c.fillRect(3, 9 + bob, 1, 2, 0xFF60A5FA);
    // Sword (raised in action frame!)
    if (action) {
      c.fillRect(12, 3, 2, 7, _stoneLight);
      c.fillRect(11, 8, 4, 1, _roofGoldHi);
    } else {
      c.fillRect(12, 7, 1, 5, _stoneLight);
      c.fillRect(11, 10, 3, 1, _roofGoldHi);
    }
    // Boots
    c.fillRect(5, 13, 2, 2, _woodDark);
    c.fillRect(9, 13 - (action ? 1 : 0), 2, 2, _woodDark);
  }

  static void _drawAirship(_PixelCanvas c, {required bool action}) {
    final bob = action ? -1 : 1;
    c.fillRect(4, 14, 8, 1, 0x442E1F18);
    // Balloon hull
    c.fillRect(2, 3 + bob, 12, 6, _outline);
    c.fillRect(3, 4 + bob, 10, 4, 0xFF0EA5E9);
    c.fillRect(4, 4 + bob, 8, 2, 0xFF7DD3FC);
    c.fillRect(6, 4 + bob, 2, 4, 0xFFFFFFFF);
    // Gondola
    c.fillRect(5, 10 + bob, 6, 3, _outline);
    c.fillRect(6, 11 + bob, 4, 1, _woodLight);
    // Propeller glow
    c.fillRect(13, 5 + bob, 2, 2, action ? 0xFFFDE047 : _stoneLight);
  }

  static void _drawMage(
    _PixelCanvas c,
    int robe,
    int accent, {
    required bool action,
  }) {
    c.fillRect(4, 13, 8, 2, 0x552E1F18);
    final bob = action ? -1 : 0;
    // Pointy wizard hat
    c.fillRect(6, 1 + bob, 4, 2, _outline);
    c.fillRect(4, 3 + bob, 8, 2, _outline);
    c.fillRect(5, 3 + bob, 6, 1, robe);
    c.px(7, 2 + bob, accent);
    // Face
    c.fillRect(5, 5 + bob, 6, 3, _outline);
    c.fillRect(6, 6 + bob, 4, 2, _skin);
    c.px(7, 6 + bob, _outline);
    c.px(9, 6 + bob, _outline);
    // Cloak
    c.fillRect(4, 8 + bob, 8, 5, _outline);
    c.fillRect(5, 9 + bob, 6, 3, robe);
    c.fillRect(7, 9 + bob, 2, 3, accent);
    // Magic staff
    c.fillRect(12, action ? 2 : 5, 1, 8, _woodDark);
    c.fillRect(11, action ? 1 : 4, 3, 2, action ? 0xFFFFFFFF : accent);
  }

  static void _drawScholar(
    _PixelCanvas c,
    int tunic,
    int trim, {
    required bool action,
  }) {
    c.fillRect(4, 13, 8, 2, 0x552E1F18);
    final bob = action ? -1 : 0;
    // Head & beret
    c.fillRect(4, 2 + bob, 8, 3, _outline);
    c.fillRect(5, 3 + bob, 6, 1, tunic);
    c.fillRect(5, 5 + bob, 6, 3, _outline);
    c.fillRect(6, 5 + bob, 4, 3, _skin);
    // Robe
    c.fillRect(4, 8 + bob, 8, 5, _outline);
    c.fillRect(5, 9 + bob, 6, 3, tunic);
    c.fillRect(6, 9 + bob, 4, 1, trim);
    // Glowing tome
    c.fillRect(11, action ? 5 : 8, 4, 3, _outline);
    c.fillRect(12, action ? 6 : 9, 2, 1, 0xFFFEF3C7);
  }

  static void _drawRanger(_PixelCanvas c, {required bool action}) {
    c.fillRect(4, 13, 8, 2, 0x552E1F18);
    final bob = action ? -1 : 0;
    // Forest hood
    c.fillRect(4, 2 + bob, 8, 6, _outline);
    c.fillRect(5, 3 + bob, 6, 2, 0xFF15803D);
    c.fillRect(6, 5 + bob, 4, 2, _skin);
    // Tunic & scarf
    c.fillRect(4, 8 + bob, 8, 5, _outline);
    c.fillRect(5, 9 + bob, 6, 3, 0xFF22C55E);
    c.fillRect(5, 8 + bob, 6, 1, _roofGoldHi);
    // Bow
    c.fillRect(12, 5 + bob, 1, 6, _woodLight);
    c.px(11, 5 + bob, _woodDark);
    c.px(11, 10 + bob, _woodDark);
    if (action) {
      c.fillRect(12, 7, 3, 1, 0xFFFEF08A);
    }
  }

  static void _drawAlertBang(_PixelCanvas c) {
    c.fillRect(2, 1, 6, 10, _outline);
    c.fillRect(3, 2, 4, 8, 0xFFEF4444);
    c.fillRect(4, 3, 2, 4, 0xFFFFFFFF);
    c.fillRect(4, 8, 2, 1, 0xFFFFFFFF);
  }

  static void _drawAlertQuest(_PixelCanvas c) {
    c.fillRect(1, 1, 8, 10, _outline);
    c.fillRect(2, 2, 6, 8, 0xFFF59E0B);
    c.fillRect(3, 3, 4, 1, 0xFFFFFFFF);
    c.fillRect(5, 4, 2, 2, 0xFFFFFFFF);
    c.fillRect(4, 5, 2, 2, 0xFFFFFFFF);
    c.fillRect(4, 8, 2, 1, 0xFFFFFFFF);
  }

  static void _drawCrown(_PixelCanvas c) {
    c.fillRect(1, 4, 10, 5, _outline);
    c.fillRect(2, 5, 8, 3, _roofGoldHi);
    c.fillRect(2, 2, 2, 3, _roofGoldHi);
    c.fillRect(5, 1, 2, 4, _roofGoldHi);
    c.fillRect(8, 2, 2, 3, _roofGoldHi);
    c.px(5, 6, 0xFFEF4444);
  }

  static void _drawScroll(_PixelCanvas c) {
    c.fillRect(1, 1, 8, 8, _outline);
    c.fillRect(2, 2, 6, 6, _cream);
    c.fillRect(3, 3, 4, 1, _woodMid);
    c.fillRect(3, 5, 3, 1, _woodMid);
  }

  static void _drawQuill(_PixelCanvas c) {
    c.fillRect(5, 1, 4, 4, 0xFF60A5FA);
    c.fillRect(3, 4, 4, 3, 0xFFE0F2FE);
    c.fillRect(2, 7, 2, 2, _outline);
  }

  static void _drawStar(_PixelCanvas c) {
    c.fillRect(4, 1, 2, 8, 0xFFFDE047);
    c.fillRect(1, 4, 8, 2, 0xFFFDE047);
    c.fillRect(3, 3, 4, 4, 0xFFFEF9C3);
  }

  static void _drawPause(_PixelCanvas c) {
    c.fillRect(1, 1, 8, 8, _outline);
    c.fillRect(2, 2, 6, 6, 0xFF64748B);
    c.fillRect(3, 3, 1, 4, 0xFFFFFFFF);
    c.fillRect(6, 3, 1, 4, 0xFFFFFFFF);
  }

  static void _drawSwordFx(_PixelCanvas c) {
    for (var i = 1; i < 8; i++) {
      c.px(i, 8 - i, 0xFFFFFFFF);
      c.px(i + 1, 8 - i, 0xFFFDE047);
    }
    c.fillRect(1, 6, 3, 3, _roofGoldHi);
  }

  static void _drawSparkFx(_PixelCanvas c) {
    c.fillRect(3, 0, 2, 8, 0xFFFDE047);
    c.fillRect(0, 3, 8, 2, 0xFFFDE047);
    c.fillRect(3, 3, 2, 2, 0xFFFFFFFF);
  }

  static void _drawPigeonFx(_PixelCanvas c) {
    c.fillRect(2, 3, 6, 3, 0xFFFFFFFF);
    c.fillRect(1, 2, 3, 2, 0xFFE2E8F0);
    c.fillRect(6, 1, 3, 2, 0xFFFFFFFF);
    c.px(8, 3, 0xFFF59E0B);
  }
}

class _ShelfPacker {
  _ShelfPacker(this.maxW, this.maxH);
  final int maxW;
  final int maxH;
  int _x = 2;
  int _y = 2;
  int _shelfH = 0;

  (int, int) alloc(int w, int h) {
    if (_x + w + 2 > maxW) {
      _x = 2;
      _y += _shelfH + 2;
      _shelfH = 0;
    }
    final out = (_x, _y);
    _x += w + 2;
    if (h > _shelfH) _shelfH = h;
    assert(_y + h <= maxH, 'PixelAtlas overflow');
    return out;
  }
}

class _PixelCanvas {
  _PixelCanvas(this.buf, this.stride, this.ox, this.oy, this.w, this.h);
  final Uint8List buf;
  final int stride;
  final int ox;
  final int oy;
  final int w;
  final int h;

  void px(int x, int y, int argb) {
    if (x < 0 || y < 0 || x >= w || y >= h) return;
    final i = ((oy + y) * stride + (ox + x)) * 4;
    buf[i] = (argb >> 16) & 0xFF;
    buf[i + 1] = (argb >> 8) & 0xFF;
    buf[i + 2] = argb & 0xFF;
    buf[i + 3] = (argb >> 24) & 0xFF;
  }

  void fillRect(int x, int y, int rw, int rh, int argb) {
    for (var dy = 0; dy < rh; dy++) {
      for (var dx = 0; dx < rw; dx++) {
        px(x + dx, y + dy, argb);
      }
    }
  }

  void fillCircle(int cx, int cy, int r, int argb) {
    final r2 = r * r;
    for (var dy = -r; dy <= r; dy++) {
      for (var dx = -r; dx <= r; dx++) {
        if (dx * dx + dy * dy <= r2) {
          px(cx + dx, cy + dy, argb);
        }
      }
    }
  }
}
