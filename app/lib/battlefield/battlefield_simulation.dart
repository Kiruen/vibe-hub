import 'dart:math' as math;
import 'dart:ui';
import 'battlefield_models.dart';
import 'battlefield_settings.dart';

/// Pooled particle slot — zero GC allocation in the frame loop.
class BattleParticleSlot {
  bool alive = false;
  double x = 0;
  double y = 0;
  double vx = 0;
  double vy = 0;
  double age = 0;
  double life = 1;
  double size = 3;
  Color color = const Color(0xFFFDE047);
  bool gravity = false;
  bool ring = false;
}

/// Pooled floating combat text slot (`+12`, `CMD`, `THINK`, `OK!`).
class BattleFloatTextSlot {
  bool alive = false;
  double x = 0;
  double y = 0;
  double vy = -22;
  double age = 0;
  double life = 1.2;
  String text = '';
  Color color = const Color(0xFFFFFFFF);
}

/// Drifting ambient cloud / seagull.
class AmbientCloud {
  AmbientCloud({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.speed,
  });
  double x;
  double y;
  final double w;
  final double h;
  final double speed;
}

/// Fixed-timestep lightweight simulation engine with ring-buffer object pools.
///
/// Tracks:
/// - Smooth march interpolation when armies relocate between layout modes.
/// - Real-time battle FX spawned from `CodexClient` thread events.
/// - Ambient idle life (campfires, embers, drifting clouds).
/// - Exact dirty/activity flag so the host screen can throttle down to low FPS
///   when the battlefield is quiet.
class BattlefieldSimulation {
  BattlefieldSimulation({int maxParticleCapacity = 200, int maxTextCapacity = 36})
      : particles = List.generate(maxParticleCapacity, (_) => BattleParticleSlot()),
        floatTexts = List.generate(maxTextCapacity, (_) => BattleFloatTextSlot());

  final List<BattleParticleSlot> particles;
  final List<BattleFloatTextSlot> floatTexts;
  final List<AmbientCloud> clouds = [];
  final List<BattleLiveLog> liveLogs = [];

  /// Smooth visual positions per army key (supports marching between layouts).
  final Map<String, Offset> _visualPos = {};
  final Map<String, double> _flashTimers = {}; // armyKey -> seconds remaining
  final math.Random _rng = math.Random(42);

  int _pCursor = 0;
  int _tCursor = 0;
  double elapsedSec = 0;
  double _emberAccum = 0;
  bool _marching = false;
  bool _cloudsInit = false;

  bool get isMarching => _marching;

  bool get hasLiveFx {
    if (_marching || _flashTimers.isNotEmpty) return true;
    for (final p in particles) {
      if (p.alive) return true;
    }
    for (final t in floatTexts) {
      if (t.alive) return true;
    }
    return false;
  }

  /// Visual world position of [army] (interpolated smoothly during marches).
  Offset visualPosOf(BattleArmy army) => _visualPos[army.key] ?? army.position;

  double flashIntensity(String armyKey) {
    final v = _flashTimers[armyKey];
    if (v == null || v <= 0) return 0;
    return (v / 0.85).clamp(0.0, 1.0);
  }

  /// Sync visual anchor table when a new [BattleWorldSnapshot] arrives.
  void syncWorld(BattleWorldSnapshot world, {bool snapInstant = false}) {
    final validKeys = <String>{};
    for (final a in world.armies) {
      validKeys.add(a.key);
      if (snapInstant || !_visualPos.containsKey(a.key)) {
        _visualPos[a.key] = a.position;
      } else {
        final cur = _visualPos[a.key]!;
        if ((cur - a.position).distanceSquared > 1.0) {
          _marching = true;
        }
      }
    }
    _visualPos.removeWhere((k, _) => !validKeys.contains(k));
    _flashTimers.removeWhere((k, _) => !validKeys.contains(k));

    if (!_cloudsInit) {
      _cloudsInit = true;
      clouds.clear();
      final b = world.worldBounds;
      for (var i = 0; i < 7; i++) {
        clouds.add(AmbientCloud(
          x: b.left + _rng.nextDouble() * b.width,
          y: b.top + _rng.nextDouble() * b.height,
          w: 72 + _rng.nextDouble() * 90,
          h: 22 + _rng.nextDouble() * 18,
          speed: 9 + _rng.nextDouble() * 11,
        ));
      }
    }
  }

  /// Advance simulation by [dt] seconds (clamped for stability after pause).
  void step({
    required double rawDt,
    required BattleWorldSnapshot world,
    required BattlefieldSettings settings,
  }) {
    final dt = rawDt.clamp(0.001, 0.08);
    elapsedSec += dt;

    // 1. Army march interpolation
    if (_marching) {
      var anyMoving = false;
      final lerpFactor = (1.0 - math.exp(-dt * 6.5)).clamp(0.04, 1.0);
      for (final a in world.armies) {
        final cur = _visualPos[a.key] ?? a.position;
        final dx = a.x - cur.dx;
        final dy = a.y - cur.dy;
        if (dx * dx + dy * dy > 0.64) {
          _visualPos[a.key] = Offset(cur.dx + dx * lerpFactor, cur.dy + dy * lerpFactor);
          anyMoving = true;
        } else {
          _visualPos[a.key] = a.position;
        }
      }
      _marching = anyMoving;
    }

    // 2. Decay army flash timers
    if (_flashTimers.isNotEmpty) {
      final expired = <String>[];
      _flashTimers.forEach((k, v) {
        final next = v - dt;
        if (next <= 0) {
          expired.add(k);
        } else {
          _flashTimers[k] = next;
        }
      });
      for (final k in expired) {
        _flashTimers.remove(k);
      }
    }

    // 3. Ambient campfire embers for fighting armies
    if (settings.showParticles && settings.showAmbientLife) {
      _emberAccum += dt * settings.quality.ambientScale;
      if (_emberAccum >= 0.22) {
        _emberAccum = 0;
        var emitted = 0;
        for (final a in world.armies) {
          if (!a.isFighting) continue;
          if (_rng.nextDouble() > 0.55) continue;
          final p = visualPosOf(a);
          _spawnParticle(
            x: p.dx + (_rng.nextDouble() - 0.5) * 14,
            y: p.dy - 6,
            vx: (_rng.nextDouble() - 0.5) * 14,
            vy: -18 - _rng.nextDouble() * 18,
            life: 0.6 + _rng.nextDouble() * 0.45,
            size: 2.5 + _rng.nextDouble() * 1.5,
            color: _rng.nextBool()
                ? const Color(0xFFFDE047)
                : const Color(0xFFFB923C),
            maxActive: settings.effectiveMaxParticles,
          );
          emitted++;
          if (emitted >= 4) break;
        }
      }
    }

    // 4. Update particles
    for (final p in particles) {
      if (!p.alive) continue;
      p.age += dt;
      if (p.age >= p.life) {
        p.alive = false;
        continue;
      }
      if (!p.ring) {
        p.x += p.vx * dt;
        p.y += p.vy * dt;
        if (p.gravity) p.vy += 42 * dt;
      }
    }

    // 5. Update floating texts
    for (final t in floatTexts) {
      if (!t.alive) continue;
      t.age += dt;
      if (t.age >= t.life) {
        t.alive = false;
        continue;
      }
      t.y += t.vy * dt;
      t.vy *= (1.0 - dt * 1.2).clamp(0.85, 1.0);
    }

    // 6. Drift clouds smoothly across the archipelago
    if (settings.showClouds && settings.showAmbientLife) {
      final b = world.worldBounds;
      for (final c in clouds) {
        c.x += c.speed * dt;
        if (c.x - c.w > b.right + 160) {
          c.x = b.left - c.w - 80;
          c.y = b.top + _rng.nextDouble() * math.max(100.0, b.height);
        }
      }
    }
  }

  /// Dispatch a live battlefield event from a real `CodexClient` thread update.
  /// Returns the suggested SFX cue so the screen can trigger audio cleanly.
  BattleSfxKind? triggerEvent({
    required BattleArmy army,
    required BattleEventKind kind,
    required BattlefieldSettings settings,
    String? labelOverride,
  }) {
    final pos = visualPosOf(army);
    _flashTimers[army.key] = 0.85;

    final (label, color, sfx, burstCount) = switch (kind) {
      BattleEventKind.userOrder => (
        labelOverride ?? '电令!',
        const Color(0xFFFACC15),
        BattleSfxKind.horn,
        6,
      ),
      BattleEventKind.reasoning => (
        labelOverride ?? '雷达算',
        const Color(0xFFC084FC),
        BattleSfxKind.magic,
        5,
      ),
      BattleEventKind.plan => (
        labelOverride ?? '部署图',
        const Color(0xFF38BDF8),
        BattleSfxKind.confirm,
        4,
      ),
      BattleEventKind.toolStrike => (
        labelOverride ?? '开火!',
        const Color(0xFFF97316),
        BattleSfxKind.sword,
        8,
      ),
      BattleEventKind.fileDiff => (
        labelOverride ?? '施工写',
        const Color(0xFF34D399),
        BattleSfxKind.hammer,
        7,
      ),
      BattleEventKind.assistantReply => (
        labelOverride ?? '情报回',
        const Color(0xFF6EE7B7),
        BattleSfxKind.pigeon,
        4,
      ),
      BattleEventKind.promptAlert => (
        labelOverride ?? '待指令?',
        const Color(0xFFF59E0B),
        BattleSfxKind.alert,
        8,
      ),
      BattleEventKind.turnStart => (
        labelOverride ?? '出击!',
        const Color(0xFFF87171),
        BattleSfxKind.horn,
        9,
      ),
      BattleEventKind.turnComplete => (
        labelOverride ?? '达成!',
        const Color(0xFF34D399),
        BattleSfxKind.victory,
        10,
      ),
      BattleEventKind.error => (
        labelOverride ?? '战损!',
        const Color(0xFFEF4444),
        BattleSfxKind.error,
        7,
      ),
    };

    if (settings.showParticles) {
      // Expanding shockwave ring
      _spawnParticle(
        x: pos.dx,
        y: pos.dy,
        vx: 0,
        vy: 0,
        life: 0.55,
        size: 10,
        color: color,
        ring: true,
        maxActive: settings.effectiveMaxParticles,
      );
      for (var i = 0; i < burstCount; i++) {
        final ang = (i / burstCount) * math.pi * 2 + _rng.nextDouble() * 0.4;
        final spd = 22 + _rng.nextDouble() * 38;
        _spawnParticle(
          x: pos.dx,
          y: pos.dy - 6,
          vx: math.cos(ang) * spd,
          vy: math.sin(ang) * spd - 12,
          life: 0.48 + _rng.nextDouble() * 0.35,
          size: 2.5 + _rng.nextDouble() * 2.0,
          color: color,
          gravity: kind == BattleEventKind.toolStrike ||
              kind == BattleEventKind.fileDiff,
          maxActive: settings.effectiveMaxParticles,
        );
      }
    }

    if (settings.showFloatingText) {
      _spawnText(
        x: pos.dx + (_rng.nextDouble() - 0.5) * 14,
        y: pos.dy - 24,
        text: label,
        color: color,
      );
    }

    liveLogs.insert(
      0,
      BattleLiveLog(
        armyKey: army.key,
        armyTitle: army.title,
        kind: kind,
        label: label,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (liveLogs.length > 24) {
      liveLogs.removeRange(24, liveLogs.length);
    }

    return sfx;
  }

  /// Map a raw `CodexClient` thread event payload to a [BattleEventKind].
  static (BattleEventKind kind, String? label)? classifyThreadEvent(
      Map<String, dynamic> ev) {
    final type = (ev['kind'] ?? ev['type'] ?? ev['method'] ?? '')
        .toString()
        .toLowerCase();
    if (type.contains('prompt')) return (BattleEventKind.promptAlert, '待决?');
    if (type.contains('status')) {
      final st = (ev['status'] ?? '').toString().toLowerCase();
      if (st == 'active' || st == 'running') {
        return (BattleEventKind.turnStart, '出击!');
      }
      if (st == 'idle' || st == 'completed') {
        return (BattleEventKind.turnComplete, '达成!');
      }
      return null;
    }
    if (type.contains('turn.start') || type.contains('turn_start')) {
      return (BattleEventKind.turnStart, '开战!');
    }
    if (type.contains('turn.complete') || type.contains('turn_complete')) {
      return (BattleEventKind.turnComplete, '收兵');
    }
    if (type.contains('error') || type.contains('fail')) {
      return (BattleEventKind.error, '警报!');
    }
    final item = ev['item'];
    if (item is Map) {
      final itemKind = (item['kind'] ?? item['type'] ?? '').toString().toLowerCase();
      if (itemKind == 'user') return (BattleEventKind.userOrder, '电令');
      if (itemKind == 'reasoning') return (BattleEventKind.reasoning, '雷达');
      if (itemKind == 'plan') return (BattleEventKind.plan, '作战图');
      if (itemKind == 'tool') return (BattleEventKind.toolStrike, '炮火');
      if (itemKind == 'assistant') return (BattleEventKind.assistantReply, '回传');
      final changes = item['changes'];
      if (changes is List && changes.isNotEmpty) {
        return (BattleEventKind.fileDiff, '施工');
      }
    }
    if (type.contains('item')) {
      return (BattleEventKind.toolStrike, '行动');
    }
    return null;
  }

  void _spawnParticle({
    required double x,
    required double y,
    required double vx,
    required double vy,
    required double life,
    required double size,
    required Color color,
    bool gravity = false,
    bool ring = false,
    required int maxActive,
  }) {
    final cap = math.min(particles.length, maxActive);
    final slot = particles[_pCursor % cap];
    _pCursor = (_pCursor + 1) % cap;
    slot
      ..alive = true
      ..x = x
      ..y = y
      ..vx = vx
      ..vy = vy
      ..age = 0
      ..life = life
      ..size = size
      ..color = color
      ..gravity = gravity
      ..ring = ring;
  }

  void _spawnText({
    required double x,
    required double y,
    required String text,
    required Color color,
  }) {
    final slot = floatTexts[_tCursor % floatTexts.length];
    _tCursor = (_tCursor + 1) % floatTexts.length;
    slot
      ..alive = true
      ..x = x
      ..y = y
      ..vy = -26
      ..age = 0
      ..life = 1.15
      ..text = text
      ..color = color;
  }
}
