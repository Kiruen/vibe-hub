import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'battlefield_models.dart';

/// Keys for Modern Warfare sprites packed inside [PixelAtlas.image].
enum SpriteId {
  hqBunker,
  hqPinned,
  radarTower,
  helipad,
  sandbag,
  watchtower,
  ammoCrate, // intermediate artifact
  finalBeacon, // final deliverable artifact
  depotRead, // blue READ file target
  depotWrite, // orange WRITE/EDIT file target
  artilleryA,
  artilleryB,
  fuelTank,
  bunkerSmall,
  pineTree,
  scrub,
  crater,
  dockPier,
  barricade,
  // Modern Warfare 2-frame unit sprites
  tankA,
  tankB,
  chopperA,
  chopperB,
  cmdVecA,
  cmdVecB,
  droneA,
  droneB,
  samA,
  samB,
  specOpsA,
  specOpsB,
  // Tactical status & emblem icons
  alertBang,
  alertQuest,
  crown,
  scroll,
  quill,
  star,
  pauseBadge,
  blastFx,
  sparkFx,
}

/// Zero-dependency procedural Modern Warfare pixel-art atlas (Advance Wars /
/// Red Alert tactical style). Packs every HQ bunker, radar, artillery, ammo
/// crate, file depot, animated combat unit, and tactical marker into a single
/// GPU texture (`ui.Image`) for batched `canvas.drawAtlas` rendering.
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
      UnitClass.tank => actionFrame ? SpriteId.tankB : SpriteId.tankA,
      UnitClass.chopper => actionFrame ? SpriteId.chopperB : SpriteId.chopperA,
      UnitClass.commandVec =>
        actionFrame ? SpriteId.cmdVecB : SpriteId.cmdVecA,
      UnitClass.drone => actionFrame ? SpriteId.droneB : SpriteId.droneA,
      UnitClass.samRadar => actionFrame ? SpriteId.samB : SpriteId.samA,
      UnitClass.specOps => actionFrame ? SpriteId.specOpsB : SpriteId.specOpsA,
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

    // ---- HQ Bunkers (32x32) ----
    addSprite(SpriteId.hqBunker, 32, 32, (c) => _drawHqBunker(c, pinned: false));
    addSprite(SpriteId.hqPinned, 32, 32, (c) => _drawHqBunker(c, pinned: true));

    // ---- Tactical Installations & Artifacts ----
    addSprite(SpriteId.radarTower, 20, 24, _drawRadarTower);
    addSprite(SpriteId.helipad, 28, 22, _drawHelipad);
    addSprite(SpriteId.sandbag, 18, 10, _drawSandbag);
    addSprite(SpriteId.watchtower, 16, 22, _drawWatchtower);
    addSprite(SpriteId.ammoCrate, 16, 14, _drawAmmoCrate);
    addSprite(SpriteId.finalBeacon, 18, 20, _drawFinalBeacon);
    addSprite(SpriteId.depotRead, 18, 16, (c) => _drawFileDepot(c, isWrite: false));
    addSprite(SpriteId.depotWrite, 18, 16, (c) => _drawFileDepot(c, isWrite: true));
    addSprite(SpriteId.artilleryA, 22, 16, (c) => _drawArtillery(c, firing: false));
    addSprite(SpriteId.artilleryB, 22, 16, (c) => _drawArtillery(c, firing: true));
    addSprite(SpriteId.fuelTank, 18, 16, _drawFuelTank);
    addSprite(SpriteId.bunkerSmall, 18, 14, _drawBunkerSmall);
    addSprite(SpriteId.pineTree, 14, 18, _drawMilPine);
    addSprite(SpriteId.scrub, 12, 10, _drawScrub);
    addSprite(SpriteId.crater, 14, 10, _drawCrater);
    addSprite(SpriteId.dockPier, 22, 14, _drawDockPier);
    addSprite(SpriteId.barricade, 16, 10, _drawBarricade);

    // ---- 6 Modern Warfare 2-Frame Animated Units (22x18) ----
    addSprite(SpriteId.tankA, 22, 18, (c) => _drawTank(c, firing: false));
    addSprite(SpriteId.tankB, 22, 18, (c) => _drawTank(c, firing: true));
    addSprite(SpriteId.chopperA, 22, 18, (c) => _drawChopper(c, frameB: false));
    addSprite(SpriteId.chopperB, 22, 18, (c) => _drawChopper(c, frameB: true));
    addSprite(SpriteId.cmdVecA, 22, 18, (c) => _drawCmdVec(c, active: false));
    addSprite(SpriteId.cmdVecB, 22, 18, (c) => _drawCmdVec(c, active: true));
    addSprite(SpriteId.droneA, 20, 16, (c) => _drawDrone(c, frameB: false));
    addSprite(SpriteId.droneB, 20, 16, (c) => _drawDrone(c, frameB: true));
    addSprite(SpriteId.samA, 20, 18, (c) => _drawSam(c, frameB: false));
    addSprite(SpriteId.samB, 20, 18, (c) => _drawSam(c, frameB: true));
    addSprite(SpriteId.specOpsA, 16, 18, (c) => _drawSpecOps(c, frameB: false));
    addSprite(SpriteId.specOpsB, 16, 18, (c) => _drawSpecOps(c, frameB: true));

    // ---- Tactical Status Badges (10x10 / 12x12) ----
    addSprite(SpriteId.alertBang, 10, 12, (c) => _drawAlert(c, question: false));
    addSprite(SpriteId.alertQuest, 10, 12, (c) => _drawAlert(c, question: true));
    addSprite(SpriteId.crown, 12, 10, _drawGoldStarBadge);
    addSprite(SpriteId.scroll, 10, 10, _drawScroll);
    addSprite(SpriteId.quill, 10, 10, _drawQuill);
    addSprite(SpriteId.star, 10, 10, _drawStar);
    addSprite(SpriteId.pauseBadge, 10, 10, _drawPause);
    addSprite(SpriteId.blastFx, 14, 14, _drawBlast);
    addSprite(SpriteId.sparkFx, 10, 10, _drawSpark);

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

  // -------------------- Sprite Draw Routines --------------------

  static void _drawHqBunker(_PixelCanvas c, {required bool pinned}) {
    const out = 0xFF15191F;
    const concrete = 0xFF7B858F;
    const concreteLight = 0xFFA2ABB5;
    const concreteDark = 0xFF4F5963;
    const roof = 0xFF3E4C47;
    const accent = 0xFF38BDF8;
    const gold = 0xFFFACC15;

    // Ground shadow
    c.rect(2, 26, 28, 4, 0x66000000);
    // Main armored base slab
    c.rect(3, 12, 26, 16, out);
    c.rect(4, 13, 24, 14, concrete);
    c.rect(4, 13, 24, 3, concreteLight);
    c.rect(4, 24, 24, 3, concreteDark);
    // Armored roof bunker cap
    c.rect(6, 9, 20, 7, out);
    c.rect(7, 10, 18, 5, roof);
    c.rect(7, 10, 18, 2, 0xFF566B62);
    // Radio mast + antenna
    c.rect(22, 2, 2, 8, out);
    c.rect(20, 4, 6, 1, concreteLight);
    c.px(22, 1, pinned ? gold : 0xFFEF4444);
    c.px(23, 1, pinned ? gold : 0xFFFCA5A5);
    // Command windows slit
    c.rect(8, 17, 16, 3, out);
    c.rect(9, 18, 14, 1, pinned ? gold : accent);
    // Blast door
    c.rect(12, 21, 8, 6, out);
    c.rect(13, 22, 6, 5, 0xFF333A42);
    c.rect(15, 22, 1, 5, concreteDark);
    // Corner hazard stripes
    c.px(5, 25, 0xFFFACC15);
    c.px(6, 25, out);
    c.px(25, 25, 0xFFFACC15);
    c.px(26, 25, out);
    // Pinned golden star crest
    if (pinned) {
      c.rect(13, 5, 6, 4, out);
      c.rect(14, 6, 4, 2, gold);
      c.px(15, 5, gold);
      c.px(16, 5, gold);
    }
  }

  static void _drawRadarTower(_PixelCanvas c) {
    const out = 0xFF15191F;
    c.rect(3, 18, 14, 4, 0x55000000);
    // Steel tripod base
    c.rect(5, 13, 10, 8, out);
    c.rect(6, 14, 8, 6, 0xFF64748B);
    c.rect(8, 16, 4, 4, 0xFF334155);
    // Rotating dish housing
    c.rect(4, 4, 12, 10, out);
    c.rect(5, 5, 10, 8, 0xFFD1D5DB);
    c.rect(5, 5, 10, 2, 0xFFF3F4F6);
    c.rect(7, 8, 6, 4, 0xFF94A3B8);
    // Radar LED pulse
    c.rect(9, 2, 2, 3, 0xFF38BDF8);
    c.px(10, 1, 0xFFE0F2FE);
  }

  static void _drawHelipad(_PixelCanvas c) {
    c.rect(1, 2, 26, 18, 0xFF2B323A);
    c.rect(2, 3, 24, 16, 0xFF475569);
    // Corner yellow safety ticks
    c.rect(2, 3, 4, 2, 0xFFFACC15);
    c.rect(22, 3, 4, 2, 0xFFFACC15);
    c.rect(2, 17, 4, 2, 0xFFFACC15);
    c.rect(22, 17, 4, 2, 0xFFFACC15);
    // Dashed circle pad
    c.rect(7, 5, 14, 1, 0xFFE2E8F0);
    c.rect(7, 16, 14, 1, 0xFFE2E8F0);
    c.rect(5, 7, 1, 8, 0xFFE2E8F0);
    c.rect(22, 7, 1, 8, 0xFFE2E8F0);
    // Crisp H
    c.rect(10, 7, 2, 8, 0xFFFDE047);
    c.rect(16, 7, 2, 8, 0xFFFDE047);
    c.rect(12, 10, 4, 2, 0xFFFDE047);
  }

  static void _drawSandbag(_PixelCanvas c) {
    const out = 0xFF2E271E;
    const bag = 0xFFBFA574;
    const hi = 0xFFD9C398;
    c.rect(1, 5, 16, 4, out);
    c.rect(2, 6, 4, 2, bag);
    c.rect(7, 6, 4, 2, bag);
    c.rect(12, 6, 4, 2, bag);
    c.rect(3, 2, 12, 4, out);
    c.rect(4, 3, 4, 2, hi);
    c.rect(9, 3, 5, 2, hi);
  }

  static void _drawWatchtower(_PixelCanvas c) {
    const out = 0xFF15191F;
    c.rect(4, 10, 2, 11, out);
    c.rect(10, 10, 2, 11, out);
    c.rect(5, 14, 6, 1, 0xFF64748B);
    c.rect(3, 4, 10, 7, out);
    c.rect(4, 5, 8, 5, 0xFF6B7280);
    c.rect(5, 6, 6, 2, 0xFFFDE047);
    c.rect(2, 2, 12, 3, 0xFF3F4E46);
  }

  /// Intermediate artifact sprite: tactical amber ammo/supply crate.
  static void _drawAmmoCrate(_PixelCanvas c) {
    const out = 0xFF1F1A12;
    c.rect(1, 10, 14, 3, 0x55000000);
    c.rect(1, 2, 14, 10, out);
    c.rect(2, 3, 12, 8, 0xFF6D7A43);
    c.rect(2, 3, 12, 2, 0xFF8EA159);
    // Amber supply stripe + latch
    c.rect(2, 6, 12, 2, 0xFFFBBF24);
    c.rect(6, 5, 4, 4, out);
    c.rect(7, 6, 2, 2, 0xFFFDE68A);
  }

  /// Final deliverable artifact sprite: golden beacon/extraction crate with flag.
  static void _drawFinalBeacon(_PixelCanvas c) {
    const out = 0xFF1B1910;
    const gold = 0xFFFACC15;
    const emerald = 0xFF34D399;
    c.rect(2, 15, 14, 3, 0x55000000);
    // Base armored container
    c.rect(2, 8, 14, 9, out);
    c.rect(3, 9, 12, 7, 0xFF0F766E);
    c.rect(3, 9, 12, 2, emerald);
    // Gold framing
    c.rect(3, 12, 12, 1, gold);
    c.rect(7, 10, 4, 5, out);
    c.rect(8, 11, 2, 3, gold);
    // Beacon mast + flag
    c.rect(4, 1, 2, 8, out);
    c.rect(6, 1, 7, 4, out);
    c.rect(6, 2, 6, 2, gold);
    c.px(4, 0, 0xFFFEF08A);
  }

  /// File depot sprite: blue for READ targets, orange for WRITE/EDIT targets.
  static void _drawFileDepot(_PixelCanvas c, {required bool isWrite}) {
    const out = 0xFF15191F;
    final body = isWrite ? 0xFFC2410C : 0xFF0369A1;
    final hi = isWrite ? 0xFFFB923C : 0xFF38BDF8;
    final led = isWrite ? 0xFFFDE047 : 0xFFBAE6FD;

    c.rect(1, 12, 16, 3, 0x55000000);
    c.rect(1, 3, 16, 11, out);
    c.rect(2, 4, 14, 9, 0xFF334155);
    c.rect(2, 4, 14, 3, body);
    c.rect(3, 4, 12, 1, hi);
    // Server/data slot bars
    c.rect(4, 8, 10, 1, out);
    c.rect(4, 10, 7, 1, hi);
    c.rect(12, 10, 2, 1, led);
    // Rooftop micro-antenna
    c.rect(14, 0, 1, 4, out);
    c.px(14, 0, led);
  }

  static void _drawArtillery(_PixelCanvas c, {required bool firing}) {
    const out = 0xFF15191F;
    c.rect(2, 12, 16, 3, 0x55000000);
    // Gun carriage & wheels
    c.rect(3, 8, 11, 5, out);
    c.rect(4, 9, 9, 3, 0xFF4B5563);
    c.rect(4, 10, 4, 4, out);
    c.rect(5, 11, 2, 2, 0xFF9CA3AF);
    // Barrel tilted right-up
    c.rect(9, 4, 9, 3, out);
    c.rect(10, 5, 7, 1, 0xFFCBD5E1);
    if (firing) {
      c.rect(18, 3, 3, 5, 0xFFF97316);
      c.rect(19, 4, 2, 3, 0xFFFEF08A);
    }
  }

  static void _drawFuelTank(_PixelCanvas c) {
    const out = 0xFF15191F;
    c.rect(2, 12, 14, 3, 0x55000000);
    c.rect(2, 4, 14, 9, out);
    c.rect(3, 5, 12, 7, 0xFF94A3B8);
    c.rect(3, 5, 12, 2, 0xFFE2E8F0);
    c.rect(3, 8, 12, 2, 0xFFDC2626);
  }

  static void _drawBunkerSmall(_PixelCanvas c) {
    const out = 0xFF15191F;
    c.rect(2, 10, 14, 3, 0x55000000);
    c.rect(2, 4, 14, 8, out);
    c.rect(3, 5, 12, 6, 0xFF6B7280);
    c.rect(3, 5, 12, 2, 0xFF9CA3AF);
    c.rect(5, 7, 8, 2, out);
    c.px(6, 7, 0xFF38BDF8);
  }

  static void _drawMilPine(_PixelCanvas c) {
    c.rect(5, 13, 4, 4, 0xFF3B2F25);
    c.rect(2, 9, 10, 5, 0xFF1E3A2F);
    c.rect(3, 5, 8, 5, 0xFF28503E);
    c.rect(5, 2, 4, 4, 0xFF386B51);
  }

  static void _drawScrub(_PixelCanvas c) {
    c.rect(2, 4, 8, 4, 0xFF3F5940);
    c.rect(4, 2, 5, 3, 0xFF537552);
  }

  static void _drawCrater(_PixelCanvas c) {
    c.rect(2, 3, 10, 5, 0xFF3B352D);
    c.rect(4, 4, 6, 3, 0xFF231F1B);
    c.px(3, 2, 0xFF6B5D4D);
    c.px(10, 7, 0xFF6B5D4D);
  }

  static void _drawDockPier(_PixelCanvas c) {
    c.rect(1, 2, 20, 10, 0xFF1E293B);
    c.rect(2, 3, 18, 8, 0xFF64748B);
    for (var x = 4; x < 18; x += 4) {
      c.rect(x, 3, 1, 8, 0xFF475569);
    }
    c.rect(2, 2, 3, 3, 0xFFFACC15);
    c.rect(17, 2, 3, 3, 0xFFFACC15);
  }

  static void _drawBarricade(_PixelCanvas c) {
    const out = 0xFF15191F;
    c.rect(1, 4, 14, 5, out);
    c.rect(2, 5, 12, 3, 0xFFFACC15);
    c.rect(4, 5, 2, 3, out);
    c.rect(8, 5, 2, 3, out);
    c.rect(12, 5, 2, 3, out);
  }

  // ---- Modern Warfare Units ----

  /// Main Battle Tank (Codex).
  static void _drawTank(_PixelCanvas c, {required bool firing}) {
    const out = 0xFF121820;
    const armor = 0xFF3B82F6;
    const armorHi = 0xFF7DD3FC;
    const tread = 0xFF334155;
    c.rect(2, 13, 16, 3, 0x55000000);
    // Treads
    c.rect(2, 10, 15, 5, out);
    c.rect(3, 11, 13, 3, tread);
    for (var x = 4; x <= 14; x += 3) {
      c.px(x, 12, 0xFF94A3B8);
    }
    // Hull & turret
    c.rect(3, 6, 12, 5, out);
    c.rect(4, 7, 10, 3, armor);
    c.rect(5, 4, 8, 4, out);
    c.rect(6, 5, 6, 2, armorHi);
    // Cannon barrel
    c.rect(12, 5, 7, 2, out);
    c.rect(12, 5, 6, 1, 0xFFE2E8F0);
    if (firing) {
      c.rect(19, 3, 3, 5, 0xFFF97316);
      c.rect(20, 4, 2, 3, 0xFFFEF08A);
    }
  }

  /// Attack Helicopter (Antigravity).
  static void _drawChopper(_PixelCanvas c, {required bool frameB}) {
    const out = 0xFF0F172A;
    const body = 0xFF06B6D4;
    const hi = 0xFF67E8F9;
    c.rect(5, 14, 12, 2, 0x44000000);
    // Spinning main rotor
    if (frameB) {
      c.rect(1, 2, 20, 1, 0xFFE2E8F0);
    } else {
      c.rect(5, 2, 12, 1, 0xFF94A3B8);
      c.rect(3, 1, 16, 1, 0xFFE2E8F0);
    }
    c.rect(10, 3, 2, 3, out);
    // Tail boom & fin
    c.rect(1, 7, 7, 3, out);
    c.rect(2, 8, 6, 1, body);
    c.rect(1, 5, 2, 3, 0xFF38BDF8);
    // Fuselage & cockpit canopy
    c.rect(7, 5, 11, 6, out);
    c.rect(8, 6, 9, 4, body);
    c.rect(13, 6, 4, 2, 0xFFE0F2FE);
    c.rect(9, 6, 4, 1, hi);
    // Rocket pod & skids
    c.rect(8, 11, 9, 2, out);
    c.rect(10, 10, 4, 1, 0xFFEF4444);
  }

  /// Armored Command Vehicle / MLRS (T3).
  static void _drawCmdVec(_PixelCanvas c, {required bool active}) {
    const out = 0xFF151021;
    const body = 0xFF7C3AED;
    const hi = 0xFFC4B5FD;
    c.rect(2, 13, 18, 3, 0x55000000);
    // Wheels
    c.rect(3, 11, 4, 4, out);
    c.rect(9, 11, 4, 4, out);
    c.rect(15, 11, 4, 4, out);
    c.px(4, 12, 0xFF94A3B8);
    c.px(10, 12, 0xFF94A3B8);
    c.px(16, 12, 0xFF94A3B8);
    // Armored body
    c.rect(2, 6, 18, 6, out);
    c.rect(3, 7, 16, 4, body);
    c.rect(3, 7, 16, 1, hi);
    // Missile rack / command dome
    c.rect(5, 3, 9, 4, out);
    c.rect(6, 4, 7, 2, active ? 0xFFFDE047 : 0xFFA78BFA);
    // Tall comms whip antenna
    c.rect(17, 0, 1, 6, out);
    c.px(17, 0, active ? 0xFFEF4444 : 0xFF38BDF8);
  }

  /// Recon Drone (ChatGPT).
  static void _drawDrone(_PixelCanvas c, {required bool frameB}) {
    const out = 0xFF0B1F19;
    const body = 0xFF10B981;
    const hi = 0xFF6EE7B7;
    c.rect(5, 13, 10, 2, 0x33000000);
    // Arms & glowing rotors
    c.rect(2, 5, 16, 2, out);
    c.rect(3, 5, 14, 1, 0xFFCBD5E1);
    final rotC = frameB ? 0xFFFEF08A : 0xFF34D399;
    c.rect(1, 3, 4, 2, rotC);
    c.rect(15, 3, 4, 2, rotC);
    // Center camera pod
    c.rect(6, 5, 8, 6, out);
    c.rect(7, 6, 6, 4, body);
    c.rect(8, 7, 4, 2, hi);
    c.px(9, 8, frameB ? 0xFF38BDF8 : 0xFFFFFFFF);
  }

  /// SAM Air-Defense & Radar Unit (Gemini).
  static void _drawSam(_PixelCanvas c, {required bool frameB}) {
    const out = 0xFF111827;
    const body = 0xFF2563EB;
    c.rect(3, 14, 14, 2, 0x55000000);
    // Tracked chassis
    c.rect(3, 10, 14, 5, out);
    c.rect(4, 11, 12, 3, 0xFF334155);
    // Dish + dual missile tubes
    c.rect(5, 4, 6, 7, out);
    c.rect(6, 5, 4, 5, body);
    c.rect(11, 2, 5, 7, out);
    c.rect(12, 3, 3, 5, 0xFFE2E8F0);
    c.px(13, 2, frameB ? 0xFFEF4444 : 0xFF38BDF8);
    if (frameB) {
      c.px(7, 2, 0xFF93C5FD);
      c.px(5, 3, 0xFF60A5FA);
    }
  }

  /// Special Forces Squad Trooper (Gemini CLI).
  static void _drawSpecOps(_PixelCanvas c, {required bool frameB}) {
    const out = 0xFF111A14;
    const suit = 0xFF15803D;
    const visor = 0xFF4ADE80;
    c.rect(4, 15, 8, 2, 0x55000000);
    // Helmet & night-vision visor
    c.rect(4, 2, 8, 5, out);
    c.rect(5, 3, 6, 3, 0xFF374151);
    c.rect(7, 4, 4, 2, visor);
    // Tactical vest body
    c.rect(4, 7, 8, 6, out);
    c.rect(5, 8, 6, 4, suit);
    // Rifle
    c.rect(10, 9, 5, 2, out);
    if (frameB) {
      c.px(15, 9, 0xFFFEF08A);
    }
    // Boots
    c.rect(5, 13, 2, 3, out);
    c.rect(9, frameB ? 12 : 13, 2, 3, out);
  }

  // ---- Tactical Badges ----

  static void _drawAlert(_PixelCanvas c, {required bool question}) {
    final bg = question ? 0xFFF59E0B : 0xFFEF4444;
    c.rect(1, 1, 8, 10, 0xFF111827);
    c.rect(2, 2, 6, 8, bg);
    if (question) {
      c.rect(3, 3, 4, 1, 0xFFFFFFFF);
      c.rect(5, 4, 1, 2, 0xFFFFFFFF);
      c.rect(4, 6, 1, 1, 0xFFFFFFFF);
      c.rect(4, 8, 1, 1, 0xFFFFFFFF);
    } else {
      c.rect(4, 3, 2, 4, 0xFFFFFFFF);
      c.rect(4, 8, 2, 1, 0xFFFFFFFF);
    }
  }

  static void _drawGoldStarBadge(_PixelCanvas c) {
    c.rect(2, 2, 8, 6, 0xFF111827);
    c.rect(5, 1, 2, 8, 0xFFFACC15);
    c.rect(2, 4, 8, 2, 0xFFFACC15);
    c.rect(3, 3, 6, 4, 0xFFFDE047);
  }

  static void _drawScroll(_PixelCanvas c) {
    c.rect(2, 1, 6, 8, 0xFF111827);
    c.rect(3, 2, 4, 6, 0xFFE2E8F0);
    c.rect(3, 4, 4, 1, 0xFF38BDF8);
  }

  static void _drawQuill(_PixelCanvas c) {
    c.rect(3, 2, 5, 5, 0xFF38BDF8);
    c.rect(2, 7, 2, 2, 0xFFFFFFFF);
  }

  static void _drawStar(_PixelCanvas c) {
    c.rect(4, 1, 2, 8, 0xFFFACC15);
    c.rect(1, 4, 8, 2, 0xFFFACC15);
    c.rect(3, 3, 4, 4, 0xFFFEF08A);
  }

  static void _drawPause(_PixelCanvas c) {
    c.rect(1, 1, 8, 8, 0xFF1E293B);
    c.rect(3, 3, 1, 4, 0xFFE2E8F0);
    c.rect(6, 3, 1, 4, 0xFFE2E8F0);
  }

  static void _drawBlast(_PixelCanvas c) {
    c.rect(3, 3, 8, 8, 0xFFEF4444);
    c.rect(4, 4, 6, 6, 0xFFF97316);
    c.rect(5, 5, 4, 4, 0xFFFEF08A);
  }

  static void _drawSpark(_PixelCanvas c) {
    c.rect(4, 1, 2, 8, 0xFFFDE047);
    c.rect(1, 4, 8, 2, 0xFFF97316);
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
    buf[i] = (argb >> 16) & 0xff;
    buf[i + 1] = (argb >> 8) & 0xff;
    buf[i + 2] = argb & 0xff;
    buf[i + 3] = (argb >> 24) & 0xff;
  }

  void rect(int x, int y, int rw, int rh, int argb) {
    for (var dy = 0; dy < rh; dy++) {
      for (var dx = 0; dx < rw; dx++) {
        px(x + dx, y + dy, argb);
      }
    }
  }
}

class _ShelfPacker {
  _ShelfPacker(this.maxW, this.maxH);
  final int maxW;
  final int maxH;
  int _x = 2;
  int _y = 2;
  int _rowH = 0;

  (int, int) alloc(int w, int h) {
    if (_x + w + 2 > maxW) {
      _x = 2;
      _y += _rowH + 2;
      _rowH = 0;
    }
    final res = (_x, _y);
    _x += w + 2;
    if (h > _rowH) _rowH = h;
    return res;
  }
}
