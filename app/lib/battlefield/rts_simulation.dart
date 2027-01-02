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

/// Pure decoupled fixed-timestep **Red Alert RTS Simulation Engine**.
///
/// Drives independent entity movement, steering/separation, turret rotation,
/// harvester mining/refining loops, engineer welding/repairing, recon drone
/// orbits, ballistic projectiles, craters, tank tracks, and interactive
/// player move/attack/harvest orders — with bounded zero-GC pools.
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

  double worldTime = 0;
  double _spatialRefreshTimer = 0;
  int _particleCursor = 0;
  int _textCursor = 0;
  int activeParticleCount = 0;
  int activeTextCount = 0;

  /// Callback invoked sparingly when notable RTS events occur (e.g. ore dump,
  /// skirmish cannon boom, alert flare) so the host screen can play SFX.
  void Function(BattleSfxKind sfx)? onSfx;

  bool get hasLiveFx =>
      projectiles.isNotEmpty ||
      pulses.isNotEmpty ||
      activeParticleCount > 0 ||
      activeTextCount > 0;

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

  /// Issue an interactive Red Alert **Move** order to an entity.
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
    unit.active = true;
    unit.isPlayerOrdered = true;
    pulses.add(RtsGroundPulse(
      x: gx,
      y: gy,
      color: const Color(0xFF4ADE80),
      isAttack: false,
    ));
    _spawnFloat(unit.x, unit.y - 20, '收到！机动', const Color(0xFF86EFAC));
  }

  /// Issue an interactive **Attack / Harvest / Repair / Recon** order on [target].
  void issueTargetOrder(RtsEntity unit, RtsEntity target) {
    if (!unit.isUnit) return;
    unit.targetEntityId = target.id;
    unit.isPlayerOrdered = true;
    unit.active = true;
    if (unit.unitKind == RtsUnitKind.harvester && target.isResource) {
      unit.order = RtsOrderKind.harvest;
      pulses.add(RtsGroundPulse(
        x: target.x,
        y: target.y,
        color: const Color(0xFFFBBF24),
      ));
      _spawnFloat(unit.x, unit.y - 20, '前往采矿', const Color(0xFFFDE047));
    } else if (unit.unitKind == RtsUnitKind.engineer &&
        (target.resourceKind == RtsResourceKind.constructionSite ||
            target.isBuilding)) {
      unit.order = RtsOrderKind.repair;
      pulses.add(RtsGroundPulse(
        x: target.x,
        y: target.y,
        color: const Color(0xFF38BDF8),
      ));
      _spawnFloat(unit.x, unit.y - 20, '前往抢修', const Color(0xFF7DD3FC));
    } else if (unit.unitKind == RtsUnitKind.drone) {
      unit.order = RtsOrderKind.recon;
      unit.patrolCenterX = target.x;
      unit.patrolCenterY = target.y;
      pulses.add(RtsGroundPulse(
        x: target.x,
        y: target.y,
        color: const Color(0xFF22D3EE),
      ));
      _spawnFloat(unit.x, unit.y - 20, '锁定侦察', const Color(0xFF67E8F9));
    } else {
      unit.order = RtsOrderKind.attack;
      pulses.add(RtsGroundPulse(
        x: target.x,
        y: target.y,
        color: const Color(0xFFF87171),
        isAttack: true,
      ));
      _spawnFloat(unit.x, unit.y - 20, '锁定开火!', const Color(0xFFFCA5A5));
    }
  }

  /// Trigger a dramatic demonstration salvo or repair pulse on the selected entity.
  void triggerDemoSalvo(RtsEntity entity, RtsWorld world, BattlefieldSettings settings) {
    final target = world.nearestMatching(
      entity.x,
      entity.y,
      (e) => e.id != entity.id && (e.isResource || e.isBuilding),
      maxDist: 520,
    );
    if (target != null && entity.isUnit && entity.stats.attack > 0) {
      _fireWeapon(entity, target, settings, force: true);
    } else {
      _spawnBurst(entity.x, entity.y, const Color(0xFFFDE047), count: 14, speed: 68, settings: settings);
      _spawnRing(entity.x, entity.y, entity.accentColor, size: 32, settings: settings);
    }
    _spawnFloat(entity.x, entity.y - 24, '战术演练', const Color(0xFFFDE047));
  }

  /// React to a real-time vibe-hub thread event inside the RTS world.
  BattleSfxKind? triggerThreadEvent({
    required RtsWorld world,
    required String armyKey,
    required String armyTitle,
    required BattleEventKind kind,
    required BattlefieldSettings settings,
  }) {
    final anchor = world.units.firstWhere(
          (u) => u.armyRef?.key == armyKey,
          orElse: () => world.buildings.firstWhere(
            (b) => b.armyRef?.key == armyKey,
            orElse: () => world.buildings.isNotEmpty
                ? world.buildings.first
                : world.units.first,
          ),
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
        maxDist: 500,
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

  /// Advance the entire RTS world by [rawDt] seconds.
  void step({
    required double rawDt,
    required RtsWorld world,
    required BattlefieldSettings settings,
  }) {
    final dt = rawDt.clamp(0.0, 0.05);
    worldTime += dt;

    // 1. Update buildings (radar rotation, defense turrets auto-fire, hitFlash decay)
    for (final b in world.buildings) {
      if (b.hitFlash > 0) b.hitFlash = math.max(0, b.hitFlash - dt * 2.4);
      if (b.recoil > 0) b.recoil = math.max(0, b.recoil - dt * 4.0);
      if (b.buildingKind == RtsBuildingKind.radarDome) {
        b.turretAngle = (b.turretAngle + dt * (b.active ? 2.2 : 0.7)) % (math.pi * 2);
      } else if (b.buildingKind == RtsBuildingKind.turret ||
          b.buildingKind == RtsBuildingKind.samSite) {
        b.cooldown = math.max(0, b.cooldown - dt);
        b.turretAngle = (b.turretAngle + math.sin(worldTime * 0.8 + b.seed) * dt * 0.45);
        if (b.active && b.cooldown <= 0 && world.isSkirmish) {
          final target = world.nearestMatching(
            b.x,
            b.y,
            (e) => e.isResource && e.active,
            maxDist: b.stats.range,
          );
          if (target != null) {
            b.turretAngle = math.atan2(target.y - b.y, target.x - b.x);
            if (_rng.nextDouble() < 0.35) {
              _fireWeapon(b, target, settings);
            } else {
              b.cooldown = b.stats.fireRate * 0.7;
            }
          }
        }
      }
    }

    // 2. Update resources (hitFlash decay, gradual regen so ore fields stay lively)
    for (final r in world.resources) {
      if (r.hitFlash > 0) r.hitFlash = math.max(0, r.hitFlash - dt * 2.6);
      r.animPhase += dt;
      if ((r.resourceKind == RtsResourceKind.oreIntermediate ||
              r.resourceKind == RtsResourceKind.gemFinal) &&
          r.stats.cargo < r.stats.maxCargo * 0.25) {
        r.stats.cargo = math.min(r.stats.maxCargo, r.stats.cargo + dt * 42);
      }
    }

    // 3. Update mobile RTS units (AI orders, steering, separation, firing, mining)
    final isCrowdedTheater = !world.isSkirmish && world.units.length > 160;
    final powerMult = world.isLowPower ? 0.72 : 1.0;

    for (var i = 0; i < world.units.length; i++) {
      final u = world.units[i];
      if (u.hitFlash > 0) u.hitFlash = math.max(0, u.hitFlash - dt * 2.6);
      if (u.recoil > 0) u.recoil = math.max(0, u.recoil - dt * 4.2);
      if (u.cooldown > 0) u.cooldown = math.max(0, u.cooldown - dt * powerMult);
      u.animPhase += dt * (u.isAir ? 16.0 : (u.vx.abs() + u.vy.abs() > 4 ? 7.5 : 1.8));
      u.taskTimer += dt;

      // In huge global theaters, gently animate idle units less aggressively to save CPU.
      if (isCrowdedTheater && !u.active && !u.isPlayerOrdered && u.unitKind != RtsUnitKind.harvester) {
        u.orbitAngle += dt * 0.25;
        final gx = (u.patrolCenterX ?? u.x) + math.cos(u.orbitAngle + u.seed) * 10;
        final gy = (u.patrolCenterY ?? u.y) + math.sin(u.orbitAngle + u.seed) * 6;
        u.x += (gx - u.x) * dt * 1.4;
        u.y += (gy - u.y) * dt * 1.4;
        continue;
      }

      _stepUnitAi(u, world, dt, settings, powerMult);

      // Keep inside open world bounds
      u.x = u.x.clamp(world.bounds.left + 24, world.bounds.right - 24);
      u.y = u.y.clamp(world.bounds.top + 24, world.bounds.bottom - 24);

      // Ground tank tracks (skirmish & active heavy vehicles)
      if (!u.isAir &&
          (u.unitKind == RtsUnitKind.tank ||
              u.unitKind == RtsUnitKind.apocalypse ||
              u.unitKind == RtsUnitKind.artillery ||
              u.unitKind == RtsUnitKind.harvester) &&
          (u.vx * u.vx + u.vy * u.vy) > 90) {
        u.trailTimer += dt;
        if (u.trailTimer >= (world.isSkirmish ? 0.24 : 0.65)) {
          u.trailTimer = 0;
          tracks.add(RtsTrackMark(x: u.x, y: u.y + 4, angle: u.heading, life: 7.0));
          if (tracks.length > (world.isSkirmish ? 120 : 48)) {
            tracks.removeAt(0);
          }
        }
      }
    }

    // 4. Lightweight separation pass so moving ground units stay legible
    if (!isCrowdedTheater) {
      _applySeparation(world.units, dt);
    }

    // 5. Periodically rebuild spatial hash for accurate tap hit-testing on moving units
    _spatialRefreshTimer += dt;
    if (_spatialRefreshTimer >= 0.14) {
      _spatialRefreshTimer = 0;
      world.rebuildSpatial();
    }

    // 6. Step ballistic projectiles & tracers
    _stepProjectiles(world, dt, settings);

    // 7. Decay ground marks & order pulses
    for (var i = tracks.length - 1; i >= 0; i--) {
      tracks[i].life -= dt;
      if (tracks[i].life <= 0) tracks.removeAt(i);
    }
    for (var i = craters.length - 1; i >= 0; i--) {
      craters[i].alpha -= dt * 0.012;
      if (craters[i].alpha <= 0.02) craters.removeAt(i);
    }
    for (var i = pulses.length - 1; i >= 0; i--) {
      pulses[i].age += dt;
      if (pulses[i].age >= RtsGroundPulse.duration) pulses.removeAt(i);
    }

    // 8. Step particles & floating combat numbers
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

  void _stepUnitAi(
    RtsEntity u,
    RtsWorld world,
    double dt,
    BattlefieldSettings settings,
    double powerMult,
  ) {
    final spd = u.stats.speed * powerMult;

    switch (u.order) {
      case RtsOrderKind.idle:
      case RtsOrderKind.guard:
        u.vx *= 0.85;
        u.vy *= 0.85;
        if (u.unitKind?.hasTurret ?? false) {
          u.turretAngle = math.sin(worldTime * 0.9 + u.seed) * 0.8;
        }
        return;

      case RtsOrderKind.move:
        final gx = u.goalX ?? u.x;
        final gy = u.goalY ?? u.y;
        final dist = _steerToward(u, gx, gy, spd, dt, arriveRadius: 10);
        if (dist <= 12) {
          u.order = RtsOrderKind.patrol;
          u.patrolCenterX = gx;
          u.patrolCenterY = gy;
          u.isPlayerOrdered = false;
        }
        return;

      case RtsOrderKind.harvest:
        var node = world.entityById(u.targetEntityId);
        if (node == null || !node.isResource) {
          node = world.nearestMatching(
            u.x,
            u.y,
            (e) =>
                e.resourceKind == RtsResourceKind.oreIntermediate ||
                e.resourceKind == RtsResourceKind.gemFinal,
          );
          u.targetEntityId = node?.id;
        }
        if (node == null) {
          u.order = RtsOrderKind.patrol;
          return;
        }
        final d = _steerToward(u, node.x, node.y, spd, dt, arriveRadius: node.radius + u.radius + 10);
        if (d <= node.radius + u.radius + 14) {
          u.vx = 0;
          u.vy = 0;
          u.heading = math.atan2(node.y - u.y, node.x - u.x);
          final rate = node.isFinal ? 38.0 : 30.0;
          final mined = math.min(rate * dt, u.stats.maxCargo - u.stats.cargo);
          u.stats.cargo += mined;
          node.stats.cargo = math.max(12, node.stats.cargo - mined * 0.55);
          if (_rng.nextDouble() < 0.25 && settings.showParticles) {
            _spawnBurst(
              node.x + _rng.range(-8, 8),
              node.y + _rng.range(-8, 8),
              node.teamColor,
              count: 1,
              speed: 32,
              settings: settings,
            );
          }
          if (u.stats.cargo >= u.stats.maxCargo * 0.98) {
            u.order = RtsOrderKind.returnCargo;
          }
        }
        return;

      case RtsOrderKind.returnCargo:
        final home = world.entityById(u.homeEntityId);
        if (home == null) {
          u.order = RtsOrderKind.harvest;
          return;
        }
        final d = _steerToward(u, home.x, home.y, spd, dt, arriveRadius: home.radius + u.radius + 12);
        if (d <= home.radius + u.radius + 18) {
          final gained = (u.stats.cargo * 1.4).round();
          u.stats.cargo = 0;
          u.stats.kills += 1;
          u.stats.gainXp(18);
          world.credits += gained;
          home.stats.cargo = math.min(home.stats.maxCargo, home.stats.cargo + gained * 0.5);
          if (settings.showFloatingText && (world.isSkirmish || _rng.nextDouble() < 0.35)) {
            _spawnFloat(home.x, home.y - 26, '+\$$gained', const Color(0xFFFDE047));
          }
          if (world.isSkirmish) {
            onSfx?.call(BattleSfxKind.oreDump);
          }
          u.order = RtsOrderKind.harvest;
        }
        return;

      case RtsOrderKind.repair:
        var site = world.entityById(u.targetEntityId);
        if (site == null) {
          site = world.nearestMatching(
            u.x,
            u.y,
            (e) => e.resourceKind == RtsResourceKind.constructionSite,
          );
          u.targetEntityId = site?.id;
        }
        if (site == null) {
          u.order = RtsOrderKind.patrol;
          return;
        }
        final d = _steerToward(u, site.x, site.y, spd, dt, arriveRadius: site.radius + u.radius + 14);
        if (d <= site.radius + u.radius + 20) {
          u.vx = 0;
          u.vy = 0;
          u.heading = math.atan2(site.y - u.y, site.x - u.x);
          site.stats.buildProgress = (site.stats.buildProgress + dt * 0.04) % 1.02;
          site.stats.hp = math.min(site.stats.maxHp, site.stats.hp + dt * 16);
          if (u.cooldown <= 0) {
            u.cooldown = 0.65;
            projectiles.add(RtsProjectile(
              kind: RtsProjectileKind.laserWeld,
              x: u.x,
              y: u.y,
              startX: u.x,
              startY: u.y,
              tx: site.x + _rng.range(-10, 10),
              ty: site.y + _rng.range(-8, 8),
              speed: 5.0,
              color: const Color(0xFFFBBF24),
              damage: 0,
              sourceId: u.id,
              targetId: site.id,
            ));
            if (settings.showParticles) {
              _spawnBurst(site.x, site.y, const Color(0xFFFB923C), count: 2, speed: 38, settings: settings);
            }
          }
        }
        return;

      case RtsOrderKind.recon:
        final beacon = world.entityById(u.targetEntityId);
        final cx = beacon?.x ?? u.patrolCenterX ?? u.x;
        final cy = beacon?.y ?? u.patrolCenterY ?? u.y;
        u.orbitAngle += dt * (u.unitKind == RtsUnitKind.drone ? 1.15 : 0.78);
        final orbitR = u.patrolRadius;
        final tx = cx + math.cos(u.orbitAngle + u.seed) * orbitR;
        final ty = cy + math.sin(u.orbitAngle + u.seed) * (orbitR * 0.68);
        _steerToward(u, tx, ty, spd, dt, arriveRadius: 6);
        if (beacon != null && u.cooldown <= 0 && (Offset(beacon.x, beacon.y) - u.position).distance < orbitR + 60) {
          u.cooldown = u.stats.fireRate + _rng.range(0.3, 1.0);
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
        final target = world.entityById(u.targetEntityId) ??
            world.nearestMatching(
              u.x,
              u.y,
              (e) => e.isResource || (e.isBuilding && e.id != u.homeEntityId),
              maxDist: 360,
            );
        if (target == null) {
          u.order = RtsOrderKind.patrol;
          return;
        }
        final toTarget = (target.position - u.position).distance;
        final engageRange = math.max(58.0, u.stats.range * 0.85);
        if (toTarget > engageRange) {
          _steerToward(u, target.x, target.y, spd, dt, arriveRadius: engageRange * 0.7);
        } else {
          // Strafe gently around firing arc so units feel dynamic, not frozen!
          final tangentAngle = math.atan2(target.y - u.y, target.x - u.x) + math.pi * 0.5;
          final strafe = math.sin(worldTime * 0.7 + u.seed) * 16.0;
          u.vx = math.cos(tangentAngle) * strafe;
          u.vy = math.sin(tangentAngle) * strafe;
          u.x += u.vx * dt;
          u.y += u.vy * dt;
          if (u.isAir) {
            u.heading = math.atan2(target.y - u.y, target.x - u.x);
          }
        }
        final aim = math.atan2(target.y - u.y, target.x - u.x);
        u.turretAngle = _lerpAngle(u.turretAngle, aim, (dt * 6.0).clamp(0, 1));
        if (u.cooldown <= 0 && toTarget <= u.stats.range + 28) {
          _fireWeapon(u, target, settings);
        }
        return;

      case RtsOrderKind.patrol:
      case RtsOrderKind.build:
      case RtsOrderKind.extract:
        final cx = u.patrolCenterX ?? u.x;
        final cy = u.patrolCenterY ?? u.y;
        u.orbitAngle += dt * (u.isAir ? 0.65 : 0.34);
        final phase = u.orbitAngle + (u.seed % 17) * 0.4;
        final r = u.patrolRadius;
        final tx = cx + math.cos(phase) * r;
        final ty = cy + math.sin(phase * 0.85) * (r * 0.66);
        _steerToward(u, tx, ty, spd * (u.active ? 0.9 : 0.55), dt, arriveRadius: 8);
        if (u.unitKind?.hasTurret ?? false) {
          u.turretAngle = _lerpAngle(u.turretAngle, u.heading + math.sin(worldTime * 0.6 + u.seed) * 0.35, dt * 3.0);
        }
        // Fighting patrol units periodically pop off ambient tracer salvos
        if (u.active && u.stats.attack > 0 && u.cooldown <= 0 && (world.isSkirmish || _rng.nextDouble() < 0.25)) {
          final target = world.nearestMatching(
            u.x,
            u.y,
            (e) => e.id != u.id && (e.isResource || (e.isUnit && e.faction != u.faction)),
            maxDist: u.stats.range,
          );
          if (target != null) {
            u.turretAngle = math.atan2(target.y - u.y, target.x - u.x);
            _fireWeapon(u, target, settings);
          } else {
            u.cooldown = u.stats.fireRate * 1.4;
          }
        }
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
    final slow = dist < arriveRadius + 24 ? ((dist - arriveRadius * 0.3) / 24).clamp(0.2, 1.0) : 1.0;
    final desiredVx = (dx / dist) * speed * slow;
    final desiredVy = (dy / dist) * speed * slow;
    final blend = (dt * (u.isAir ? 4.2 : 5.5)).clamp(0.05, 1.0);
    u.vx += (desiredVx - u.vx) * blend;
    u.vy += (desiredVy - u.vy) * blend;
    u.x += u.vx * dt;
    u.y += u.vy * dt;
    if (u.vx * u.vx + u.vy * u.vy > 4) {
      final targetAngle = math.atan2(u.vy, u.vx);
      u.heading = _lerpAngle(u.heading, targetAngle, (dt * 6.5).clamp(0, 1));
    }
    return dist;
  }

  void _applySeparation(List<RtsEntity> units, double dt) {
    final n = units.length;
    for (var i = 0; i < n; i++) {
      final a = units[i];
      if (a.isAir) continue;
      for (var j = i + 1; j < n; j++) {
        final b = units[j];
        if (b.isAir) continue;
        final dx = b.x - a.x;
        final dy = b.y - a.y;
        final minDist = (a.radius + b.radius) * 0.92;
        final d2 = dx * dx + dy * dy;
        if (d2 > 0.01 && d2 < minDist * minDist) {
          final d = math.sqrt(d2);
          final push = (minDist - d) * 1.4 * dt;
          final nx = dx / d;
          final ny = dy / d;
          a.x -= nx * push;
          a.y -= ny * push;
          b.x += nx * push;
          b.y += ny * push;
        }
      }
    }
  }

  void _fireWeapon(
    RtsEntity shooter,
    RtsEntity target,
    BattlefieldSettings settings, {
    bool force = false,
  }) {
    if (!force && shooter.cooldown > 0) return;
    if (projectiles.length >= 64) return;
    shooter.cooldown = shooter.stats.fireRate * _rng.range(0.85, 1.35);
    shooter.recoil = 1.0;

    final kind = switch (shooter.unitKind) {
      RtsUnitKind.artillery => RtsProjectileKind.shell,
      RtsUnitKind.samVehicle => RtsProjectileKind.samMissile,
      RtsUnitKind.chopper => RtsProjectileKind.rocket,
      RtsUnitKind.drone => RtsProjectileKind.reconPing,
      RtsUnitKind.engineer => RtsProjectileKind.laserWeld,
      _ => shooter.buildingKind == RtsBuildingKind.samSite
          ? RtsProjectileKind.samMissile
          : RtsProjectileKind.tracer,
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
      tx: target.x + _rng.range(-10, 10),
      ty: target.y + _rng.range(-8, 8),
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

    if (shooter.stats.ammo > 0) {
      shooter.stats.ammo = shooter.stats.ammo > 1 ? shooter.stats.ammo - 1 : shooter.stats.maxAmmo;
    }

    if (settings.showParticles) {
      _spawnBurst(shooter.x, shooter.y, const Color(0xFFFEF08A), count: 3, speed: 34, settings: settings);
    }
  }

  void _stepProjectiles(RtsWorld world, double dt, BattlefieldSettings settings) {
    for (var i = projectiles.length - 1; i >= 0; i--) {
      final p = projectiles[i];
      p.progress += p.speed * dt;
      final t = p.progress.clamp(0.0, 1.0);
      p.x = p.startX + (p.tx - p.startX) * t;
      p.y = p.startY + (p.ty - p.startY) * t;

      // Smoke trail for arcing shells / rockets
      if ((p.kind == RtsProjectileKind.shell ||
              p.kind == RtsProjectileKind.rocket ||
              p.kind == RtsProjectileKind.samMissile) &&
          settings.showParticles &&
          _rng.nextDouble() < 0.45) {
        final arc = math.sin(t * math.pi) * p.arcHeight;
        _spawnSmoke(p.x, p.y - arc, settings);
      }

      if (p.progress >= 1.0) {
        if (p.kind == RtsProjectileKind.shell ||
            p.kind == RtsProjectileKind.rocket ||
            p.kind == RtsProjectileKind.samMissile) {
          _spawnBurst(p.tx, p.ty, const Color(0xFFFB923C), count: 9, speed: 58, settings: settings);
          _spawnRing(p.tx, p.ty, const Color(0xFFFBBF24), size: 22, settings: settings);
          craters.add(RtsCrater(x: p.tx, y: p.ty, radius: _rng.range(6, 12)));
          if (craters.length > 26) craters.removeAt(0);
          final shooter = world.entityById(p.sourceId);
          shooter?.stats.gainXp(4);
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

  void _spawnSmoke(double x, double y, BattlefieldSettings settings) {
    if (!settings.showParticles) return;
    final cap = math.min(_particles.length, settings.effectiveMaxParticles);
    final p = _particles[_particleCursor % cap];
    _particleCursor++;
    p.alive = true;
    p.x = x;
    p.y = y;
    p.vx = _rng.range(-8, 8);
    p.vy = _rng.range(-16, -4);
    p.size = _rng.range(3.0, 5.5);
    p.age = 0;
    p.life = _rng.range(0.4, 0.85);
    p.color = const Color(0xFFCBD5E1);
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
    ft.life = 1.2;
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
        BattleEventKind.turnComplete => '任务达成',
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
