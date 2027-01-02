import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';
import 'battlefield_models.dart';
import 'battlefield_settings.dart';
import 'rts_models.dart';

class RtsParticle {
  bool alive = false;
  double x = 0;
  double y = 0;
  double vx = 0;
  double vy = 0;
  double size = 3;
  double age = 0;
  double life = 0.6;
  Color color = const Color(0xFFFFFFFF);
  bool isRing = false;
}

class RtsFloatText {
  bool alive = false;
  double x = 0;
  double y = 0;
  double vy = -24;
  double age = 0;
  double life = 1.25;
  String text = '';
  Color color = const Color(0xFFFDE047);
}

/// Pure decoupled **Red Alert 2 RTS Simulation Engine** supporting BOTH:
/// 1. **`LIVE` (`实时战况`)** — strictly synchronized with real thread/item state.
///    When a conversation is ended/idle, ALL units cease fire and hold calm
///    garrison formation (zero fake bullets, zero fake welding, zero fake loops!).
/// 2. **`REPLAY` (`战役回放`)** — plays back the real chronological timeline
///    step-by-step from HQ deployment to final ceasefire/victory.
class RtsSimulation {
  RtsSimulation({this.maxParticleCapacity = 220})
      : _particles = List<RtsParticle>.generate(
          maxParticleCapacity,
          (_) => RtsParticle(),
        ),
        _floatTexts = List<RtsFloatText>.generate(
          36,
          (_) => RtsFloatText(),
        );

  final int maxParticleCapacity;
  final List<RtsParticle> _particles;
  final List<RtsFloatText> _floatTexts;
  final List<RtsProjectile> projectiles = [];
  final List<RtsCrater> craters = [];
  final List<RtsTrackMark> tracks = [];
  final List<RtsGroundPulse> pulses = [];
  final ListQueue<BattleLiveLog> liveLogs = ListQueue<BattleLiveLog>();

  final math.Random _rng = math.Random(20270102);

  // Explicit LIVE vs REPLAY state
  RtsSessionMode sessionMode = RtsSessionMode.live;
  int replayStep = 0;
  bool replayPlaying = false;
  double replaySpeed = 1.0; // 0.5 | 1.0 | 2.0 | 4.0
  double _replayAccum = 0;

  double worldTime = 0;
  double _spatialRefreshTimer = 0;
  int _particleCursor = 0;
  int _textCursor = 0;
  int activeParticleCount = 0;
  int activeTextCount = 0;

  void Function(BattleSfxKind sfx)? onSfx;
  void Function(int step)? onReplayStepChanged;
  void Function(RtsEntity entity)? onEntitySettled;

  bool get hasLiveFx =>
      projectiles.isNotEmpty ||
      pulses.isNotEmpty ||
      activeParticleCount > 0 ||
      activeTextCount > 0 ||
      (sessionMode == RtsSessionMode.replay && replayPlaying);

  /// Whether [e] has been built/deployed yet at the current live/replay clock.
  bool isEntityVisible(RtsEntity e) {
    if (sessionMode == RtsSessionMode.live) return true;
    return e.spawnOrder <= replayStep;
  }

  /// The entity id currently highlighted by the active replay beat (if any).
  String? currentReplayEntityId(RtsWorld world) {
    if (sessionMode != RtsSessionMode.replay || world.replayTimeline.isEmpty) {
      return null;
    }
    for (final ev in world.replayTimeline) {
      if (ev.step == replayStep) return ev.entityId;
    }
    return null;
  }

  /// Strictly determines whether [e] should actually move/fire/mine right now.
  /// In LIVE mode, ended/idle conversations NEVER fake combat!
  bool isEntityActing(RtsEntity e, RtsWorld world) {
    if (e.isPlayerOrdered) return true;
    if (sessionMode == RtsSessionMode.replay) {
      if (!replayPlaying) return false;
      final beatId = currentReplayEntityId(world);
      return beatId != null && e.id == beatId;
    }
    // LIVE mode: strictly mirror real backend running state!
    return e.isLiveActive;
  }

  void enterLiveMode() {
    sessionMode = RtsSessionMode.live;
    replayPlaying = false;
    _replayAccum = 0;
    projectiles.clear();
  }

  void enterReplayMode(RtsWorld world, {int startStep = 0, bool autoPlay = true}) {
    sessionMode = RtsSessionMode.replay;
    replayStep = startStep.clamp(0, world.maxReplayStep);
    replayPlaying = autoPlay && world.maxReplayStep > 0;
    _replayAccum = 0;
    resetTransient();
    _triggerReplayBeatFx(world, replayStep, const BattlefieldSettings());
  }

  void seekReplay(RtsWorld world, int step, BattlefieldSettings settings) {
    final clamped = step.clamp(0, world.maxReplayStep);
    if (clamped == replayStep) return;
    replayStep = clamped;
    _replayAccum = 0;
    _triggerReplayBeatFx(world, clamped, settings);
    onReplayStepChanged?.call(clamped);
  }

  void resetTransient() {
    projectiles.clear();
    craters.clear();
    tracks.clear();
    pulses.clear();
    for (final p in _particles) {
      p.alive = false;
    }
    for (final t in _floatTexts) {
      t.alive = false;
    }
    activeParticleCount = 0;
    activeTextCount = 0;
    _spatialRefreshTimer = 0;
  }

  void issueMoveOrder(RtsEntity unit, double tx, double ty, Rect bounds) {
    if (!unit.isUnit) return;
    final gx = tx.clamp(bounds.left + 28, bounds.right - 28);
    final gy = ty.clamp(bounds.top + 28, bounds.bottom - 28);
    unit.order = RtsOrderKind.move;
    unit.goalX = gx;
    unit.goalY = gy;
    unit.patrolCenterX = gx;
    unit.patrolCenterY = gy;
    unit.targetEntityId = null;
    unit.isPlayerOrdered = true;
    pulses.add(RtsGroundPulse(
      x: gx,
      y: gy,
      color: const Color(0xFF4ADE80),
      isAttack: false,
    ));
    _spawnFloat(unit.x, unit.y - 20, '收到！机动', const Color(0xFF86EFAC));
  }

  void issueTargetOrder(RtsEntity unit, RtsEntity target) {
    if (!unit.isUnit) return;
    unit.targetEntityId = target.id;
    unit.isPlayerOrdered = true;
    if (unit.unitKind == RtsUnitKind.harvester && target.isResource) {
      unit.order = RtsOrderKind.harvest;
      pulses.add(RtsGroundPulse(x: target.x, y: target.y, color: const Color(0xFFFBBF24)));
      _spawnFloat(unit.x, unit.y - 20, '前往采矿', const Color(0xFFFDE047));
    } else if (unit.unitKind == RtsUnitKind.engineer &&
        (target.resourceKind == RtsResourceKind.constructionSite || target.isBuilding)) {
      unit.order = RtsOrderKind.repair;
      pulses.add(RtsGroundPulse(x: target.x, y: target.y, color: const Color(0xFF38BDF8)));
      _spawnFloat(unit.x, unit.y - 20, '前往施工', const Color(0xFF7DD3FC));
    } else if (unit.unitKind == RtsUnitKind.drone) {
      unit.order = RtsOrderKind.recon;
      unit.patrolCenterX = target.x;
      unit.patrolCenterY = target.y;
      pulses.add(RtsGroundPulse(x: target.x, y: target.y, color: const Color(0xFF22D3EE)));
      _spawnFloat(unit.x, unit.y - 20, '锁定侦察', const Color(0xFF67E8F9));
    } else {
      unit.order = RtsOrderKind.attack;
      pulses.add(RtsGroundPulse(
        x: target.x,
        y: target.y,
        color: const Color(0xFFF87171),
        isAttack: true,
      ));
      _spawnFloat(unit.x, unit.y - 20, '锁定目标', const Color(0xFFFCA5A5));
    }
  }

  /// Public helper allowing [RtsCommandApi] and UI tools to trigger a clean
  /// expanding ring + optional floating text without exposing private pools.
  void spawnEffectRing(
    double x,
    double y,
    Color color,
    BattlefieldSettings settings, {
    String? text,
  }) {
    _spawnRing(x, y, color, size: 34, settings: settings);
    if (text != null && text.isNotEmpty && settings.showFloatingText) {
      _spawnFloat(x, y - 22, text, color);
    }
  }

  /// Public helper allowing [RtsCommandApi] to trigger an impact explosion,
  /// crater, shockwave ring, and optional floating label.
  void spawnExplosion(
    double x,
    double y,
    BattlefieldSettings settings, {
    String? text,
  }) {
    _spawnBurst(x, y, const Color(0xFFFB923C), count: 14, speed: 66, settings: settings);
    _spawnRing(x, y, const Color(0xFFFBBF24), size: 32, settings: settings);
    craters.add(RtsCrater(x: x, y: y, radius: _rng.range(8, 14)));
    if (craters.length > 32) craters.removeAt(0);
    if (text != null && text.isNotEmpty && settings.showFloatingText) {
      _spawnFloat(x, y - 24, text, const Color(0xFFF87171));
    }
  }

  /// Explicit manual test fire ("演练开火") triggered ONLY by user button tap.
  void triggerDemoSalvo(RtsEntity entity, RtsWorld world, BattlefieldSettings settings) {
    final target = world.nearestMatching(
      entity.x,
      entity.y,
      (e) => e.id != entity.id && isEntityVisible(e) && (e.isResource || e.isBuilding),
      maxDist: 560,
    );
    // Trigger authentic combat SFX when engineer/tank/artillery fires during demo!
    if (target != null && entity.isUnit && entity.stats.attack > 0) {
      _fireWeapon(entity, target, settings, force: true);
    } else {
      _spawnBurst(entity.x, entity.y, const Color(0xFFFDE047), count: 14, speed: 68, settings: settings);
      _spawnRing(entity.x, entity.y, entity.accentColor, size: 32, settings: settings);
      onSfx?.call(BattleSfxKind.sword);
    }
    _spawnFloat(entity.x, entity.y - 24, '演练开火', const Color(0xFFFDE047));
  }

  BattleSfxKind? triggerThreadEvent({
    required RtsWorld world,
    required String armyKey,
    required String armyTitle,
    required BattleEventKind kind,
    required BattlefieldSettings settings,
  }) {
    if (sessionMode == RtsSessionMode.replay) return null;
    final anchor = world.units.firstWhere(
      (u) => u.armyRef?.key == armyKey || u.canonicalKey == 'legion:$armyKey',
      orElse: () => world.buildings.isNotEmpty ? world.buildings.first : world.units.first,
    );
    final label = _eventLabel(kind);
    liveLogs.addFirst(BattleLiveLog(
      armyKey: armyKey,
      armyTitle: armyTitle,
      kind: kind,
      label: label,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    ));
    while (liveLogs.length > 24) {
      liveLogs.removeLast();
    }

    if (settings.showFloatingText) {
      _spawnFloat(anchor.x, anchor.y - 22, label, _eventColor(kind));
    }
    _spawnRing(anchor.x, anchor.y, _eventColor(kind), size: 30, settings: settings);

    if (kind == BattleEventKind.toolStrike || kind == BattleEventKind.turnStart) {
      final tgt = world.nearestMatching(
        anchor.x,
        anchor.y,
        (e) => e.id != anchor.id && e.isResource,
        maxDist: 520,
      );
      if (tgt != null) {
        _fireWeapon(anchor, tgt, settings, force: true);
      }
    } else if (kind == BattleEventKind.fileDiff) {
      _spawnBurst(anchor.x, anchor.y, const Color(0xFFFB923C), count: 10, speed: 52, settings: settings);
    } else if (kind == BattleEventKind.error) {
      anchor.hitFlash = 0.4;
      _spawnBurst(anchor.x, anchor.y, const Color(0xFFEF4444), count: 12, speed: 60, settings: settings);
    }

    return switch (kind) {
      BattleEventKind.userOrder => BattleSfxKind.orderMove,
      BattleEventKind.reasoning => BattleSfxKind.radarPing,
      BattleEventKind.plan => BattleSfxKind.confirm,
      BattleEventKind.toolStrike => BattleSfxKind.sword,
      BattleEventKind.fileDiff => BattleSfxKind.hammer,
      BattleEventKind.assistantReply => BattleSfxKind.pigeon,
      BattleEventKind.promptAlert => BattleSfxKind.alert,
      BattleEventKind.turnStart => BattleSfxKind.horn,
      BattleEventKind.turnComplete => BattleSfxKind.victory,
      BattleEventKind.error => BattleSfxKind.error,
    };
  }

  void _triggerReplayBeatFx(RtsWorld world, int step, BattlefieldSettings settings) {
    if (step == 0) {
      final hq = world.entityById('bld:hq');
      if (hq != null) {
        _spawnRing(hq.x, hq.y, const Color(0xFFFDE047), size: 48, settings: settings);
        _spawnFloat(hq.x, hq.y - 34, '基地展开！', const Color(0xFFFDE047));
      }
      return;
    }
    RtsReplayEvent? ev;
    for (final e in world.replayTimeline) {
      if (e.step == step) {
        ev = e;
        break;
      }
    }
    if (ev == null) return;
    final ent = world.entityById(ev.entityId);
    if (ent == null) return;

    _spawnRing(ent.x, ent.y, ev.accent, size: 28, settings: settings);
    if (settings.showFloatingText) {
      _spawnFloat(ent.x, ent.y - 22, ev.label, ev.accent);
    }
    if (ev.failed) {
      ent.hitFlash = 0.45;
      _spawnBurst(ent.x, ent.y, const Color(0xFFEF4444), count: 12, speed: 55, settings: settings);
      onSfx?.call(BattleSfxKind.error);
      return;
    }
    final tgt = world.entityById(ent.targetEntityId);
    if (tgt != null && ent.isUnit) {
      _fireWeapon(ent, tgt, settings, force: true);
    } else if (ent.unitKind == RtsUnitKind.harvester) {
      onSfx?.call(BattleSfxKind.oreDump);
    } else {
      onSfx?.call(BattleSfxKind.tap);
    }
  }

  void step({
    required double rawDt,
    required RtsWorld world,
    required BattlefieldSettings settings,
  }) {
    final dt = rawDt.clamp(0.0, 0.05);
    worldTime += dt;

    // 0. Advance Replay Timeline Clock when playing
    if (sessionMode == RtsSessionMode.replay && replayPlaying && world.maxReplayStep > 0) {
      final beatDuration = (1.35 / replaySpeed.clamp(0.25, 4.0));
      _replayAccum += dt;
      if (_replayAccum >= beatDuration) {
        _replayAccum -= beatDuration;
        if (replayStep < world.maxReplayStep) {
          replayStep++;
          _triggerReplayBeatFx(world, replayStep, settings);
          onReplayStepChanged?.call(replayStep);
        } else {
          replayPlaying = false;
          _spawnFloat(
            world.bounds.center.dx * 0.55,
            world.bounds.center.dy * 0.85,
            '战役结束 · 全军停火',
            const Color(0xFF4ADE80),
          );
          onSfx?.call(BattleSfxKind.victory);
          onReplayStepChanged?.call(replayStep);
        }
      }
    }

    // 1. Buildings: strictly mirror real state (NO fake turret fire during ceasefire!)
    for (final b in world.buildings) {
      if (!isEntityVisible(b)) continue;
      if (b.hitFlash > 0) b.hitFlash = math.max(0, b.hitFlash - dt * 2.4);
      if (b.recoil > 0) b.recoil = math.max(0, b.recoil - dt * 4.0);

      // Damaged/failed buildings gently emit dark smoke even in ceasefire!
      if ((b.isFailed || b.stats.hpRatio < 0.72) && settings.showParticles) {
        b.smokeTimer += dt;
        if (b.smokeTimer >= 0.48) {
          b.smokeTimer = 0;
          _spawnSmoke(b.x + _rng.range(-8, 8), b.y - 10, settings, dark: true);
        }
      }

      if (b.buildingKind == RtsBuildingKind.radarDome) {
        if (!world.isLowPower) {
          final speed = isEntityActing(b, world) ? 2.4 : 0.28; // slow standby sweep when idle
          b.turretAngle = (b.turretAngle + dt * speed) % (math.pi * 2);
        }
      } else if ((b.buildingKind == RtsBuildingKind.turret ||
              b.buildingKind == RtsBuildingKind.samSite) &&
          isEntityActing(b, world)) {
        b.cooldown = math.max(0, b.cooldown - dt);
        b.turretAngle += math.sin(worldTime * 0.8 + b.seed) * dt * 0.4;
      }
    }

    // 2. Resources (no fake looping progress bars in ceasefire!)
    for (final r in world.resources) {
      if (!isEntityVisible(r)) continue;
      if (r.hitFlash > 0) r.hitFlash = math.max(0, r.hitFlash - dt * 2.6);
      r.animPhase += dt;
    }

    // 3. Units: strictly calm parked garrison during ceasefire; ONLY act when live/replaying/ordered!
    final powerMult = world.isLowPower ? 0.72 : 1.0;
    for (final u in world.units) {
      if (!isEntityVisible(u)) continue;
      if (u.hitFlash > 0) u.hitFlash = math.max(0, u.hitFlash - dt * 2.6);
      if (u.recoil > 0) u.recoil = math.max(0, u.recoil - dt * 4.2);
      if (u.cooldown > 0) u.cooldown = math.max(0, u.cooldown - dt * powerMult);

      // Damaged/failed units gently emit smoke even while parked
      if (u.isFailed && settings.showParticles) {
        u.smokeTimer += dt;
        if (u.smokeTimer >= 0.55) {
          u.smokeTimer = 0;
          _spawnSmoke(u.x + _rng.range(-4, 4), u.y - 6, settings, dark: true);
        }
      }

      final acting = isEntityActing(u, world);
      if (!acting) {
        // Ceasefire / Standby: settle calmly, zero fake firing, zero fake wandering!
        u.vx *= 0.8;
        u.vy *= 0.8;
        u.animPhase += dt * (u.isAir ? 1.8 : 0.4);
        continue;
      }

      u.animPhase += dt * (u.isAir ? 16.0 : 7.5);
      _stepActiveUnitAi(u, world, dt, settings, powerMult);

      u.x = u.x.clamp(world.bounds.left + 24, world.bounds.right - 24);
      u.y = u.y.clamp(world.bounds.top + 24, world.bounds.bottom - 24);

      if (!u.isAir &&
          !u.isNaval &&
          (u.unitKind == RtsUnitKind.tank ||
              u.unitKind == RtsUnitKind.apocalypse ||
              u.unitKind == RtsUnitKind.artillery ||
              u.unitKind == RtsUnitKind.harvester) &&
          (u.vx * u.vx + u.vy * u.vy) > 90) {
        u.trailTimer += dt;
        if (u.trailTimer >= 0.25) {
          u.trailTimer = 0;
          tracks.add(RtsTrackMark(x: u.x, y: u.y + 4, angle: u.heading, life: 7.0));
          if (tracks.length > 96) tracks.removeAt(0);
        }
      } else if (u.isNaval &&
          settings.showParticles &&
          (u.vx * u.vx + u.vy * u.vy) > 40) {
        u.trailTimer += dt;
        if (u.trailTimer >= 0.34) {
          u.trailTimer = 0;
          _spawnRing(u.x, u.y, const Color(0xFFE0F2FE), size: 12, settings: settings);
        }
      }
    }

    _spatialRefreshTimer += dt;
    if (_spatialRefreshTimer >= 0.16) {
      _spatialRefreshTimer = 0;
      world.rebuildSpatial();
    }

    _stepProjectiles(world, dt, settings);

    for (var i = tracks.length - 1; i >= 0; i--) {
      tracks[i].life -= dt;
      if (tracks[i].life <= 0) tracks.removeAt(i);
    }
    for (var i = craters.length - 1; i >= 0; i--) {
      craters[i].alpha -= dt * 0.01;
      if (craters[i].alpha <= 0.02) craters.removeAt(i);
    }
    for (var i = pulses.length - 1; i >= 0; i--) {
      pulses[i].age += dt;
      if (pulses[i].age >= RtsGroundPulse.duration) pulses.removeAt(i);
    }

    var pAlive = 0;
    for (final p in _particles) {
      if (!p.alive) continue;
      p.age += dt;
      if (p.age >= p.life) {
        p.alive = false;
        continue;
      }
      p.x += p.vx * dt;
      p.y += p.vy * dt;
      p.vx *= (1.0 - dt * 2.2).clamp(0.0, 1.0);
      p.vy *= (1.0 - dt * 2.2).clamp(0.0, 1.0);
      pAlive++;
    }
    activeParticleCount = pAlive;

    var tAlive = 0;
    for (final t in _floatTexts) {
      if (!t.alive) continue;
      t.age += dt;
      if (t.age >= t.life) {
        t.alive = false;
        continue;
      }
      t.y += t.vy * dt;
      t.vy *= 0.96;
      tAlive++;
    }
    activeTextCount = tAlive;
  }

  void _stepActiveUnitAi(
    RtsEntity u,
    RtsWorld world,
    double dt,
    BattlefieldSettings settings,
    double powerMult,
  ) {
    final spd = u.stats.speed * powerMult;
    final effectiveOrder = u.order == RtsOrderKind.idle ? u.defaultOrder : u.order;

    switch (effectiveOrder) {
      case RtsOrderKind.idle:
      case RtsOrderKind.guard:
        u.vx *= 0.85;
        u.vy *= 0.85;
        return;

      case RtsOrderKind.move:
        final gx = u.goalX ?? u.x;
        final gy = u.goalY ?? u.y;
        final d = _steerToward(u, gx, gy, spd, dt, arriveRadius: 8);
        if (d <= 12) {
          u.order = RtsOrderKind.idle;
          u.patrolCenterX = gx;
          u.patrolCenterY = gy;
          u.isPlayerOrdered = false;
          onEntitySettled?.call(u);
        }
        return;

      case RtsOrderKind.harvest:
        final node = world.entityById(u.targetEntityId);
        if (node == null) return;
        final d = _steerToward(u, node.x, node.y, spd, dt, arriveRadius: node.radius + u.radius + 10);
        if (d <= node.radius + u.radius + 16) {
          u.vx = 0;
          u.vy = 0;
          u.heading = math.atan2(node.y - u.y, node.x - u.x);
          u.stats.cargo = math.min(u.stats.maxCargo, u.stats.cargo + dt * 32);
          if (u.stats.cargo >= u.stats.maxCargo * 0.98) {
            u.order = RtsOrderKind.returnCargo;
          }
        }
        return;

      case RtsOrderKind.returnCargo:
        final home = world.entityById(u.homeEntityId);
        if (home == null) return;
        final d = _steerToward(u, home.x, home.y, spd, dt, arriveRadius: home.radius + u.radius + 14);
        if (d <= home.radius + u.radius + 20) {
          final gained = (u.stats.cargo * 1.2).round();
          u.stats.cargo = 0;
          world.credits += gained;
          onSfx?.call(BattleSfxKind.oreDump);
          if (settings.showFloatingText) {
            _spawnFloat(home.x, home.y - 26, '+\$$gained', const Color(0xFFFDE047));
          }
          u.order = RtsOrderKind.harvest;
        }
        return;

      case RtsOrderKind.repair:
        final site = world.entityById(u.targetEntityId);
        if (site == null) return;
        final d = _steerToward(u, site.x, site.y, spd, dt, arriveRadius: site.radius + u.radius + 14);
        if (d <= site.radius + u.radius + 20) {
          u.vx = 0;
          u.vy = 0;
          u.heading = math.atan2(site.y - u.y, site.x - u.x);
          if (u.cooldown <= 0) {
            u.cooldown = 0.72;
            onSfx?.call(BattleSfxKind.hammer);
            projectiles.add(RtsProjectile(
              kind: RtsProjectileKind.laserWeld,
              x: u.x,
              y: u.y,
              startX: u.x,
              startY: u.y,
              tx: site.x + _rng.range(-8, 8),
              ty: site.y + _rng.range(-6, 6),
              speed: 4.5,
              color: const Color(0xFFFBBF24),
              damage: 0,
              sourceId: u.id,
              targetId: site.id,
            ));
          }
        }
        return;

      case RtsOrderKind.recon:
        final beacon = world.entityById(u.targetEntityId);
        final cx = beacon?.x ?? u.patrolCenterX ?? u.x;
        final cy = beacon?.y ?? u.patrolCenterY ?? u.y;
        u.orbitAngle += dt * 1.05;
        final tx = cx + math.cos(u.orbitAngle + u.seed) * 76;
        final ty = cy + math.sin(u.orbitAngle + u.seed) * 52;
        _steerToward(u, tx, ty, spd, dt, arriveRadius: 6);
        if (beacon != null && u.cooldown <= 0) {
          u.cooldown = 1.65;
          onSfx?.call(BattleSfxKind.radarPing);
          projectiles.add(RtsProjectile(
            kind: RtsProjectileKind.reconPing,
            x: u.x,
            y: u.y,
            startX: u.x,
            startY: u.y,
            tx: beacon.x,
            ty: beacon.y,
            speed: 3.2,
            color: const Color(0xFF38BDF8),
            damage: 0,
            sourceId: u.id,
            targetId: beacon.id,
          ));
        }
        return;

      case RtsOrderKind.attack:
        final target = world.entityById(u.targetEntityId);
        if (target == null) return;
        final dist = (target.position - u.position).distance;
        final engageRange = math.max(58.0, u.stats.range * 0.85);
        if (dist > engageRange) {
          _steerToward(u, target.x, target.y, spd, dt, arriveRadius: engageRange * 0.7);
        } else {
          u.vx = 0;
          u.vy = 0;
        }
        final aim = math.atan2(target.y - u.y, target.x - u.x);
        u.turretAngle = _lerpAngle(u.turretAngle, aim, (dt * 6.0).clamp(0, 1));
        if (u.cooldown <= 0 && dist <= u.stats.range + 28) {
          _fireWeapon(u, target, settings);
        }
        return;

      case RtsOrderKind.patrol:
      case RtsOrderKind.build:
      case RtsOrderKind.extract:
        final cx = u.patrolCenterX ?? u.x;
        final cy = u.patrolCenterY ?? u.y;
        u.orbitAngle += dt * (u.isAir ? 0.8 : 0.42);
        final tx = cx + math.cos(u.orbitAngle + u.seed) * u.patrolRadius;
        final ty = cy + math.sin(u.orbitAngle * 0.85 + u.seed) * (u.patrolRadius * 0.66);
        _steerToward(u, tx, ty, spd * 0.85, dt, arriveRadius: 8);
        return;
    }
  }

  double _steerToward(
    RtsEntity u,
    double tx,
    double ty,
    double speed,
    double dt, {
    double arriveRadius = 10,
  }) {
    final dx = tx - u.x;
    final dy = ty - u.y;
    final dist = math.sqrt(dx * dx + dy * dy);
    if (dist <= 0.001) return 0;
    final slow = dist < arriveRadius + 24
        ? ((dist - arriveRadius * 0.3) / 24).clamp(0.2, 1.0)
        : 1.0;
    u.vx += ((dx / dist) * speed * slow - u.vx) * (dt * 5.0).clamp(0.05, 1.0);
    u.vy += ((dy / dist) * speed * slow - u.vy) * (dt * 5.0).clamp(0.05, 1.0);
    u.x += u.vx * dt;
    u.y += u.vy * dt;
    if (u.vx * u.vx + u.vy * u.vy > 4) {
      u.heading = _lerpAngle(u.heading, math.atan2(u.vy, u.vx), (dt * 6.5).clamp(0, 1));
    }
    return dist;
  }

  void _fireWeapon(
    RtsEntity shooter,
    RtsEntity target,
    BattlefieldSettings settings, {
    bool force = false,
  }) {
    if (!force && shooter.cooldown > 0) return;
    if (projectiles.length >= 64) return;
    shooter.cooldown = shooter.stats.fireRate * _rng.range(0.85, 1.25);
    shooter.recoil = 1.0;

    final kind = switch (shooter.unitKind) {
      RtsUnitKind.artillery => RtsProjectileKind.shell,
      RtsUnitKind.destroyer => RtsProjectileKind.shell,
      RtsUnitKind.submarine => RtsProjectileKind.rocket,
      RtsUnitKind.samVehicle => RtsProjectileKind.samMissile,
      RtsUnitKind.chopper => RtsProjectileKind.rocket,
      RtsUnitKind.drone => RtsProjectileKind.reconPing,
      RtsUnitKind.engineer => RtsProjectileKind.laserWeld,
      _ => RtsProjectileKind.tracer,
    };

    final dist = (target.position - shooter.position).distance;
    final speed = switch (kind) {
      RtsProjectileKind.shell => (170.0 / math.max(40, dist)).clamp(0.45, 1.2),
      RtsProjectileKind.rocket || RtsProjectileKind.samMissile =>
        (260.0 / math.max(40, dist)).clamp(0.75, 1.9),
      RtsProjectileKind.laserWeld || RtsProjectileKind.reconPing => 3.5,
      RtsProjectileKind.tracer => (380.0 / math.max(40, dist)).clamp(1.6, 3.8),
    };

    projectiles.add(RtsProjectile(
      kind: kind,
      x: shooter.x,
      y: shooter.y,
      startX: shooter.x,
      startY: shooter.y,
      tx: target.x + _rng.range(-8, 8),
      ty: target.y + _rng.range(-6, 6),
      speed: speed,
      color: switch (kind) {
        RtsProjectileKind.shell => const Color(0xFFFBBF24),
        RtsProjectileKind.rocket || RtsProjectileKind.samMissile => const Color(0xFFF87171),
        RtsProjectileKind.reconPing => const Color(0xFF38BDF8),
        RtsProjectileKind.laserWeld => const Color(0xFFFB923C),
        RtsProjectileKind.tracer => const Color(0xFFFEF08A),
      },
      damage: shooter.stats.attack.toDouble(),
      sourceId: shooter.id,
      targetId: target.id,
      arcHeight: kind == RtsProjectileKind.shell
          ? math.min(92.0, dist * 0.34)
          : (kind == RtsProjectileKind.samMissile ? 44.0 : 0.0),
    ));

    if (settings.showParticles) {
      _spawnBurst(shooter.x, shooter.y, const Color(0xFFFEF08A), count: 3, speed: 32, settings: settings);
    }

    // Play authentic combat SFX synced strictly with active weapon discharge!
    final sfx = switch (kind) {
      RtsProjectileKind.shell ||
      RtsProjectileKind.rocket ||
      RtsProjectileKind.samMissile ||
      RtsProjectileKind.tracer =>
        BattleSfxKind.sword,
      RtsProjectileKind.laserWeld => BattleSfxKind.hammer,
      RtsProjectileKind.reconPing => BattleSfxKind.radarPing,
    };
    onSfx?.call(sfx);
  }

  void _stepProjectiles(RtsWorld world, double dt, BattlefieldSettings settings) {
    for (var i = projectiles.length - 1; i >= 0; i--) {
      final p = projectiles[i];
      p.progress += p.speed * dt;
      final t = p.progress.clamp(0.0, 1.0);
      p.x = p.startX + (p.tx - p.startX) * t;
      p.y = p.startY + (p.ty - p.startY) * t;

      if ((p.kind == RtsProjectileKind.shell ||
              p.kind == RtsProjectileKind.rocket ||
              p.kind == RtsProjectileKind.samMissile) &&
          settings.showParticles &&
          _rng.nextDouble() < 0.45) {
        final arc = math.sin(t * math.pi) * p.arcHeight;
        _spawnSmoke(p.x, p.y - arc, settings, dark: false);
      }

      if (p.progress >= 1.0) {
        if (p.kind == RtsProjectileKind.shell ||
            p.kind == RtsProjectileKind.rocket ||
            p.kind == RtsProjectileKind.samMissile) {
          _spawnBurst(p.tx, p.ty, const Color(0xFFFB923C), count: 9, speed: 58, settings: settings);
          _spawnRing(p.tx, p.ty, const Color(0xFFFBBF24), size: 22, settings: settings);
          craters.add(RtsCrater(x: p.tx, y: p.ty, radius: _rng.range(6, 12)));
          if (craters.length > 26) craters.removeAt(0);
          onSfx?.call(BattleSfxKind.hammer);
        } else if (p.kind == RtsProjectileKind.tracer) {
          _spawnBurst(p.tx, p.ty, const Color(0xFFFEF08A), count: 3, speed: 30, settings: settings);
        }
        final target = world.entityById(p.targetId);
        if (target != null && p.damage > 0) {
          target.hitFlash = 0.28;
        }
        projectiles.removeAt(i);
      }
    }
  }

  void _spawnBurst(
    double x,
    double y,
    Color color, {
    required int count,
    required double speed,
    required BattlefieldSettings settings,
  }) {
    if (!settings.showParticles) return;
    final cap = math.min(_particles.length, settings.effectiveMaxParticles);
    for (var i = 0; i < count; i++) {
      final p = _particles[_particleCursor % cap];
      _particleCursor++;
      final ang = _rng.nextDouble() * math.pi * 2;
      final spd = speed * _rng.range(0.35, 1.05);
      p.alive = true;
      p.x = x;
      p.y = y;
      p.vx = math.cos(ang) * spd;
      p.vy = math.sin(ang) * spd;
      p.size = _rng.range(2.0, 4.5);
      p.age = 0;
      p.life = _rng.range(0.28, 0.72);
      p.color = color;
      p.isRing = false;
    }
  }

  void _spawnSmoke(double x, double y, BattlefieldSettings settings, {required bool dark}) {
    if (!settings.showParticles) return;
    final cap = math.min(_particles.length, settings.effectiveMaxParticles);
    final p = _particles[_particleCursor % cap];
    _particleCursor++;
    p.alive = true;
    p.x = x;
    p.y = y;
    p.vx = _rng.range(-7, 7);
    p.vy = _rng.range(-18, -6);
    p.size = dark ? _rng.range(4.0, 7.0) : _rng.range(3.0, 5.5);
    p.age = 0;
    p.life = dark ? _rng.range(0.65, 1.2) : _rng.range(0.4, 0.85);
    p.color = dark ? const Color(0xFF475569) : const Color(0xFFCBD5E1);
    p.isRing = false;
  }

  void _spawnRing(
    double x,
    double y,
    Color color, {
    required double size,
    required BattlefieldSettings settings,
  }) {
    if (!settings.showParticles) return;
    final cap = math.min(_particles.length, settings.effectiveMaxParticles);
    final p = _particles[_particleCursor % cap];
    _particleCursor++;
    p.alive = true;
    p.x = x;
    p.y = y;
    p.vx = 0;
    p.vy = 0;
    p.size = size;
    p.age = 0;
    p.life = 0.55;
    p.color = color;
    p.isRing = true;
  }

  void _spawnFloat(double x, double y, String text, Color color) {
    final ft = _floatTexts[_textCursor % _floatTexts.length];
    _textCursor++;
    ft.alive = true;
    ft.x = x;
    ft.y = y;
    ft.vy = -26;
    ft.age = 0;
    ft.life = 1.25;
    ft.text = text;
    ft.color = color;
  }

  Iterable<RtsParticle> get aliveParticles sync* {
    for (final p in _particles) {
      if (p.alive) yield p;
    }
  }

  Iterable<RtsFloatText> get aliveFloatTexts sync* {
    for (final t in _floatTexts) {
      if (t.alive) yield t;
    }
  }

  static double _lerpAngle(double a, double b, double t) {
    var diff = (b - a) % (math.pi * 2);
    if (diff > math.pi) diff -= math.pi * 2;
    if (diff < -math.pi) diff += math.pi * 2;
    return a + diff * t;
  }

  static String _eventLabel(BattleEventKind kind) => switch (kind) {
        BattleEventKind.userOrder => '新电令',
        BattleEventKind.reasoning => '雷达推演',
        BattleEventKind.plan => '作战调整',
        BattleEventKind.toolStrike => '火力执行',
        BattleEventKind.fileDiff => '战地施工',
        BattleEventKind.assistantReply => '战报回传',
        BattleEventKind.promptAlert => '请求指令!',
        BattleEventKind.turnStart => '战斗打响',
        BattleEventKind.turnComplete => '停火完工',
        BattleEventKind.error => '战损警报!',
      };

  static Color _eventColor(BattleEventKind kind) => switch (kind) {
        BattleEventKind.userOrder => const Color(0xFFFDE047),
        BattleEventKind.reasoning => const Color(0xFFC084FC),
        BattleEventKind.plan => const Color(0xFF2DD4BF),
        BattleEventKind.toolStrike => const Color(0xFFFB923C),
        BattleEventKind.fileDiff => const Color(0xFF60A5FA),
        BattleEventKind.assistantReply => const Color(0xFF34D399),
        BattleEventKind.promptAlert => const Color(0xFFFBBF24),
        BattleEventKind.turnStart => const Color(0xFFF87171),
        BattleEventKind.turnComplete => const Color(0xFF4ADE80),
        BattleEventKind.error => const Color(0xFFEF4444),
      };
}

extension _RngExt on math.Random {
  double range(double a, double b) => a + (b - a) * nextDouble();
}
