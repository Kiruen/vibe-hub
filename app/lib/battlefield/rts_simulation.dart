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
  final List<String> _pendingRemovalIds = [];
  int _tickCounter = 0;

  // Per-step viewport telemetry driving adaptive FPS & 0 Hz idle ticker sleep.
  bool lastStepVisibleChanged = true;
  bool lastVisibleHasCombat = false;
  bool lastHasGlobalActive = false;

  final math.Random _rng = math.Random(20270102);

  // Explicit LIVE vs REPLAY state
  RtsSessionMode sessionMode = RtsSessionMode.live;
  int replayStep = 0;
  bool replayPlaying = false;
  double replaySpeed = 1.0; // 0.5 | 1.0 | 2.0 | 4.0
  double _replayAccum = 0;
  String? _replayFocusArmyKey;

  double worldTime = 0;
  int _particleCursor = 0;
  int _textCursor = 0;
  int _enemySpawnSeq = 0;
  final Map<String, int> _armyErrorCounts = {};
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
  /// In unified mega-map replay, only the focused conversation's own inline
  /// items are step-filtered so sibling conversations remain visible on canvas.
  bool isEntityVisible(RtsEntity e) {
    if (sessionMode == RtsSessionMode.live) return true;
    final focusKey = _replayFocusArmyKey;
    if (focusKey != null && e.id.startsWith('inl:') && !e.id.startsWith('inl:$focusKey:')) {
      return true;
    }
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
  /// True for historical/conversation-scoped anomaly escorts (NOT global live raids).
  static bool isEscortEnemy(RtsEntity e) =>
      e.isEnemy &&
      (e.id.contains('enemy:escort-') ||
          e.canonicalKey.contains('enemy:escort:'));

  /// In LIVE mode, ended/idle conversations NEVER fake combat!
  /// Dormant anomaly escorts of completed conversations also stand down.
  /// Global live raid enemies and retreating units keep moving smoothly.
  bool isEntityActing(RtsEntity e, RtsWorld world) {
    if (e.isDying) return false;
    if (sessionMode == RtsSessionMode.replay) {
      if (!replayPlaying) return false;
      if (e.isEnemy || e.isRetreating) return true;
      final beatId = currentReplayEntityId(world);
      return beatId != null && e.id == beatId;
    }
    if (isEscortEnemy(e)) return e.isLiveActive;
    if (e.isEnemy || e.isRetreating) return true;
    if (e.isPlayerOrdered) return true;
    // LIVE mode: mirror real backend running state, PLUS immediate self-defense
    // alert when an allied unit itself is actively under fire!
    if (e.isLiveActive) return true;
    if (!e.isEnemy && !e.isCompleted && worldTime - e.lastHitTime < 4.5) {
      return true;
    }
    return false;
  }

  void enterLiveMode() {
    sessionMode = RtsSessionMode.live;
    replayPlaying = false;
    _replayAccum = 0;
    _replayFocusArmyKey = null;
    projectiles.clear();
  }

  void enterReplayMode(RtsWorld world, {int startStep = 0, bool autoPlay = true}) {
    sessionMode = RtsSessionMode.replay;
    _replayFocusArmyKey = world.isSkirmish ? null : world.focusArmy?.key;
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
  }

  void issueMoveOrder(
    RtsEntity unit,
    double tx,
    double ty,
    Rect bounds, {
    RtsWorld? world,
  }) {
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

    var followerCount = 0;
    if (world != null && unit.id.startsWith('army:')) {
      final armyKey = unit.id.substring('army:'.length);
      final followers = world
          .squadUnitsOf(armyKey)
          .where((m) => !m.isDying && m.id != unit.id)
          .toList()
        ..sort((a, b) => a.id.compareTo(b.id));
      for (var i = 0; i < followers.length; i++) {
        final m = followers[i];
        final slot = _convoySlotOffset(i);
        final fx = (gx + slot.dx).clamp(bounds.left + 28, bounds.right - 28);
        final fy = (gy + slot.dy).clamp(bounds.top + 28, bounds.bottom - 28);
        m.order = RtsOrderKind.move;
        m.goalX = fx;
        m.goalY = fy;
        m.patrolCenterX = fx;
        m.patrolCenterY = fy;
        m.targetEntityId = null;
        m.isPlayerOrdered = true;
        followerCount++;
      }
    }

    if (followerCount > 0) {
      _spawnFloat(
        unit.x,
        unit.y - 20,
        '全队机动！(共${followerCount + 1}单元)',
        const Color(0xFF86EFAC),
      );
    } else {
      _spawnFloat(unit.x, unit.y - 20, '收到！机动', const Color(0xFF86EFAC));
    }
  }

  /// Concentric zero-pileup formation offsets around a moving command vehicle.
  static Offset _convoySlotOffset(int index) {
    // Ring 0: 6 slots @ 56px, Ring 1: 12 slots @ 96px, Ring 2+: +40px per ring.
    var remaining = index;
    var ring = 0;
    while (true) {
      final cap = 6 * (ring + 1);
      if (remaining < cap) {
        final radius = 56.0 + ring * 40.0;
        final angleOffset = (ring.isOdd ? math.pi / cap : 0.0) - math.pi * 0.5;
        final angle = angleOffset + (remaining * 2 * math.pi) / cap;
        return Offset(math.cos(angle) * radius, math.sin(angle) * radius);
      }
      remaining -= cap;
      ring++;
    }
  }

  /// Defense-in-depth predicate: strictly forbids friendly fire (same-faction
  /// allied↔allied or enemy↔enemy) and protects non-hostile resources/files
  /// from combat weapon damage.
  static bool canDamageTarget(RtsEntity? shooter, RtsEntity target) {
    if (target.isDying || target.stats.hp <= 0) return false;
    if (target.isResource &&
        target.resourceKind != RtsResourceKind.hostileTarget) {
      return false;
    }
    if (shooter != null && shooter.faction == target.faction) {
      return false;
    }
    return true;
  }

  void issueTargetOrder(
    RtsEntity unit,
    RtsEntity target, {
    RtsWorld? world,
  }) {
    if (!unit.isUnit) return;
    final sameFaction = unit.faction == target.faction;
    final isHostile = canDamageTarget(unit, target) &&
        (target.resourceKind == RtsResourceKind.hostileTarget ||
            target.faction != unit.faction);
    unit.isPlayerOrdered = true;
    if (unit.unitKind == RtsUnitKind.harvester && target.isResource) {
      unit.targetEntityId = target.id;
      unit.order = RtsOrderKind.harvest;
      pulses.add(RtsGroundPulse(x: target.x, y: target.y, color: const Color(0xFFFBBF24)));
      _spawnFloat(unit.x, unit.y - 20, '前往采矿', const Color(0xFFFDE047));
    } else if (unit.unitKind == RtsUnitKind.engineer &&
        (target.resourceKind == RtsResourceKind.constructionSite ||
            (sameFaction && (target.isBuilding || target.isUnit)))) {
      unit.targetEntityId = target.id;
      unit.order = RtsOrderKind.repair;
      pulses.add(RtsGroundPulse(x: target.x, y: target.y, color: const Color(0xFF38BDF8)));
      _spawnFloat(unit.x, unit.y - 20, sameFaction ? '前往抢修' : '前往施工', const Color(0xFF7DD3FC));
    } else if (unit.unitKind == RtsUnitKind.drone) {
      unit.targetEntityId = target.id;
      unit.order = RtsOrderKind.recon;
      unit.patrolCenterX = target.x;
      unit.patrolCenterY = target.y;
      pulses.add(RtsGroundPulse(x: target.x, y: target.y, color: const Color(0xFF22D3EE)));
      _spawnFloat(unit.x, unit.y - 20, '锁定侦察', const Color(0xFF67E8F9));
    } else if (isHostile) {
      unit.targetEntityId = target.id;
      unit.order = RtsOrderKind.attack;
      pulses.add(RtsGroundPulse(
        x: target.x,
        y: target.y,
        color: const Color(0xFFF87171),
        isAttack: true,
      ));
      _spawnFloat(unit.x, unit.y - 20, '锁定目标', const Color(0xFFFCA5A5));
    } else {
      // Never attack same-faction allies or non-hostile file/ore nodes: rally beside target!
      final offset = _convoySlotOffset(0);
      final gx = world != null
          ? (target.x + offset.dx).clamp(world.bounds.left + 28, world.bounds.right - 28)
          : target.x + offset.dx;
      final gy = world != null
          ? (target.y + offset.dy).clamp(world.bounds.top + 28, world.bounds.bottom - 28)
          : target.y + offset.dy;
      unit.targetEntityId = null;
      unit.order = RtsOrderKind.move;
      unit.goalX = gx;
      unit.goalY = gy;
      unit.patrolCenterX = gx;
      unit.patrolCenterY = gy;
      pulses.add(RtsGroundPulse(x: target.x, y: target.y, color: const Color(0xFF4ADE80)));
      _spawnFloat(unit.x, unit.y - 20, sameFaction ? '友军禁伤·集结' : '前往协同', const Color(0xFF86EFAC));
    }

    // Command vehicle target order rallies its attached allied squad too!
    if (world != null && unit.id.startsWith('army:')) {
      final armyKey = unit.id.substring('army:'.length);
      final followers = world
          .squadUnitsOf(armyKey)
          .where((m) => !m.isDying && m.id != unit.id)
          .toList()
        ..sort((a, b) => a.id.compareTo(b.id));
      for (var i = 0; i < followers.length; i++) {
        final m = followers[i];
        if (isHostile && m.stats.attack > 0 && canDamageTarget(m, target)) {
          m.order = RtsOrderKind.attack;
          m.targetEntityId = target.id;
          m.isPlayerOrdered = true;
        } else if (target.isResource && m.unitKind == RtsUnitKind.harvester) {
          m.order = RtsOrderKind.harvest;
          m.targetEntityId = target.id;
          m.isPlayerOrdered = true;
        } else if (m.unitKind == RtsUnitKind.drone && isHostile) {
          m.order = RtsOrderKind.recon;
          m.targetEntityId = target.id;
          m.patrolCenterX = target.x;
          m.patrolCenterY = target.y;
          m.isPlayerOrdered = true;
        } else {
          final slot = _convoySlotOffset(i);
          final fx = (target.x + slot.dx).clamp(world.bounds.left + 28, world.bounds.right - 28);
          final fy = (target.y + slot.dy).clamp(world.bounds.top + 28, world.bounds.bottom - 28);
          m.order = RtsOrderKind.move;
          m.goalX = fx;
          m.goalY = fy;
          m.patrolCenterX = fx;
          m.patrolCenterY = fy;
          m.targetEntityId = null;
          m.isPlayerOrdered = true;
        }
      }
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
  /// Prefers real enemy units or hostile firing-range bunkers over allied bases.
  void triggerDemoSalvo(RtsEntity entity, RtsWorld world, BattlefieldSettings settings) {
    final target = world.nearestMatching(
          entity.x,
          entity.y,
          (e) =>
              e.id != entity.id &&
              !e.isDying &&
              isEntityVisible(e) &&
              (e.isEnemy || e.resourceKind == RtsResourceKind.hostileTarget),
          maxDist: 640,
        ) ??
        world.nearestMatching(
          entity.x,
          entity.y,
          (e) => e.id != entity.id && !e.isDying && isEntityVisible(e) && e.isResource,
          maxDist: 560,
        );
    // Trigger authentic combat SFX when firing at a real hostile target!
    if (target != null &&
        entity.isUnit &&
        entity.stats.attack > 0 &&
        canDamageTarget(entity, target)) {
      _fireWeapon(entity, target, settings, force: true);
    } else {
      _spawnBurst(entity.x, entity.y, const Color(0xFFFDE047), count: 14, speed: 68, settings: settings);
      _spawnRing(entity.x, entity.y, entity.accentColor, size: 32, settings: settings);
      onSfx?.call(BattleSfxKind.sword);
    }
    _spawnFloat(entity.x, entity.y - 24, '演练开火', const Color(0xFFFDE047));
  }

  List<RtsEntity> _sectorUnits(
    RtsWorld world,
    String armyKey,
    RtsEntity anchor, {
    int limit = 4,
    bool combatOnly = false,
  }) {
    final inSector = world
        .squadUnitsOf(armyKey)
        .where((u) =>
            !u.isDying &&
            isEntityVisible(u) &&
            u.stats.hp > 0 &&
            (!combatOnly || u.stats.attack > 0))
        .toList();
    if (inSector.isEmpty) {
      inSector.addAll(world.units.where((u) =>
          !u.isEnemy &&
          !u.isDying &&
          isEntityVisible(u) &&
          u.stats.hp > 0 &&
          (!combatOnly || u.stats.attack > 0) &&
          (world.isSkirmish || (u.position - anchor.position).distance <= 720)));
    }
    inSector.sort((a, b) => (a.position - anchor.position)
        .distanceSquared
        .compareTo((b.position - anchor.position).distanceSquared));
    return inSector.take(limit).toList();
  }

  BattleSfxKind? triggerThreadEvent({
    required RtsWorld world,
    required String armyKey,
    required String armyTitle,
    required BattleEventKind kind,
    required BattlefieldSettings settings,
    String? detail,
  }) {
    if (sessionMode == RtsSessionMode.replay) return null;
    if (world.units.isEmpty && world.buildings.isEmpty) return null;
    final anchor = world.units.firstWhere(
      (u) => u.armyRef?.key == armyKey || u.canonicalKey == 'legion:$armyKey',
      orElse: () => world.buildings.isNotEmpty ? world.buildings.first : world.units.first,
    );
    // Keep unit active/ceasefire flags immediately in sync with real live events!
    if (kind == BattleEventKind.turnStart ||
        kind == BattleEventKind.toolStrike ||
        kind == BattleEventKind.fileDiff ||
        kind == BattleEventKind.reasoning) {
      anchor.isLiveActive = true;
      for (final u in world.inlineEntitiesOf(armyKey)) {
        if (u.isUnit) u.isLiveActive = true;
      }
    } else if (kind == BattleEventKind.turnComplete ||
        kind == BattleEventKind.promptAlert) {
      anchor.isLiveActive = false;
      for (final u in world.inlineEntitiesOf(armyKey)) {
        if (u.isUnit) u.isLiveActive = false;
      }
    }
    final baseLabel = _eventLabel(kind);
    final cleanDetail = detail?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
    final label = cleanDetail.isEmpty
        ? baseLabel
        : '$baseLabel · ${cleanDetail.length > 26 ? '${cleanDetail.substring(0, 26)}…' : cleanDetail}';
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

    switch (kind) {
      case BattleEventKind.reasoning:
        // Wide cyan radar scan wave + inner echo + spin nearby radar dome
        _spawnRing(anchor.x, anchor.y, const Color(0xFF38BDF8), size: 86, settings: settings);
        _spawnRing(anchor.x, anchor.y, const Color(0xFF7DD3FC), size: 46, settings: settings);
        final dome = world.nearestMatching(
          anchor.x,
          anchor.y,
          (e) => e.buildingKind == RtsBuildingKind.radarDome && !e.isEnemy,
          maxDist: 900,
        );
        if (dome != null) {
          dome.turretAngle += 1.4;
          _spawnRing(dome.x, dome.y, const Color(0xFF38BDF8), size: 68, settings: settings);
        }
        break;

      case BattleEventKind.plan:
        _spawnRing(anchor.x, anchor.y, const Color(0xFFFDE047), size: 72, settings: settings);
        for (final u in _sectorUnits(world, armyKey, anchor, limit: 4)) {
          _spawnRing(u.x, u.y, const Color(0xFF38BDF8), size: 28, settings: settings);
        }
        break;

      case BattleEventKind.turnStart:
      case BattleEventKind.toolStrike:
        _spawnRing(
          anchor.x,
          anchor.y,
          _eventColor(kind),
          size: kind == BattleEventKind.turnStart ? 76 : 44,
          settings: settings,
        );
        final targetMaxDist = world.isSkirmish ? 1250.0 : 820.0;
        final tgt = world.nearestMatching(
              anchor.x,
              anchor.y,
              (e) => e.id != anchor.id && (e.isEnemy || e.resourceKind == RtsResourceKind.hostileTarget) && e.stats.hp > 0,
              maxDist: targetMaxDist,
            ) ??
            world.nearestMatching(
              anchor.x,
              anchor.y,
              (e) => e.id != anchor.id && e.isResource,
              maxDist: targetMaxDist,
            );
        if (tgt != null) {
          final shooters = _sectorUnits(world, armyKey, anchor, limit: 3, combatOnly: true);
          if (shooters.isEmpty) {
            if (anchor.stats.attack > 0) {
              _fireWeapon(anchor, tgt, settings, force: true);
            } else {
              _spawnBurst(tgt.x, tgt.y, const Color(0xFFFB923C), count: 8, speed: 46, settings: settings);
            }
          } else {
            for (final s in shooters) {
              s.turretAngle = math.atan2(tgt.y - s.y, tgt.x - s.x);
              _fireWeapon(s, tgt, settings, force: true);
            }
          }
          _spawnRing(tgt.x, tgt.y, const Color(0xFFFB923C), size: 34, settings: settings);
        }
        break;

      case BattleEventKind.fileDiff:
        _spawnRing(anchor.x, anchor.y, const Color(0xFFFB923C), size: 42, settings: settings);
        final fileNode = world.nearestMatching(
          anchor.x,
          anchor.y,
          (e) =>
              e.id != anchor.id &&
              (e.id.startsWith('gfile:') ||
                  e.resourceKind == RtsResourceKind.constructionSite ||
                  e.resourceKind == RtsResourceKind.gemFinal),
          maxDist: world.isSkirmish ? 1250.0 : 820.0,
        );
        if (fileNode != null) {
          final workers = _sectorUnits(world, armyKey, anchor, limit: 2);
          final welders = workers.isEmpty ? [anchor] : workers;
          for (final w in welders) {
            projectiles.add(RtsProjectile(
              kind: RtsProjectileKind.laserWeld,
              x: w.x,
              y: w.y,
              startX: w.x,
              startY: w.y,
              tx: fileNode.x + _rng.range(-8, 8),
              ty: fileNode.y + _rng.range(-6, 6),
              speed: 4.0,
              color: const Color(0xFFFBBF24),
              damage: 0,
              sourceId: w.id,
              targetId: fileNode.id,
            ));
          }
          _spawnBurst(fileNode.x, fileNode.y, const Color(0xFFFB923C), count: 14, speed: 60, settings: settings);
          _spawnRing(fileNode.x, fileNode.y, const Color(0xFFFBBF24), size: 38, settings: settings);
        } else {
          _spawnBurst(anchor.x, anchor.y, const Color(0xFFFB923C), count: 12, speed: 54, settings: settings);
        }
        break;

      case BattleEventKind.error:
        final errCount = (_armyErrorCounts[armyKey] ?? 0) + 1;
        _armyErrorCounts[armyKey] = errCount;
        while (_armyErrorCounts.length > 128) {
          _armyErrorCounts.remove(_armyErrorCounts.keys.first);
        }
        anchor.hitFlash = 0.5;
        _spawnRing(anchor.x, anchor.y, const Color(0xFFEF4444), size: 62, settings: settings);
        _spawnBurst(anchor.x, anchor.y, const Color(0xFFEF4444), count: 14, speed: 64, settings: settings);
        final liveEnemies = world.enemyUnitCount;
        if (liveEnemies < 14) {
          final causeNote = cleanDetail.isNotEmpty
              ? '触发依据：$cleanDetail（来自「$armyTitle」）'
              : '来自「$armyTitle」的实时失败事件（第 $errCount 次）';
          spawnEnemyUnit(
            world,
            kind: RtsUnitKind.drone,
            x: anchor.x + _rng.range(95, 165) * (_rng.nextBool() ? 1 : -1),
            y: anchor.y + _rng.range(-90, 90),
            label: '异常突袭机',
            subtitle: causeNote,
            detail: causeNote,
            ttlSeconds: 90,
            settings: settings,
          );
          if (errCount % 2 == 0 && liveEnemies < 13) {
            spawnEnemyUnit(
              world,
              kind: RtsUnitKind.infantry,
              x: anchor.x + _rng.range(110, 185) * (_rng.nextBool() ? 1 : -1),
              y: anchor.y + _rng.range(-100, 100),
              label: '异常突击班',
              subtitle: causeNote,
              detail: causeNote,
              ttlSeconds: 95,
              settings: settings,
            );
          }
          if (errCount >= 3 && errCount % 3 == 0 && liveEnemies < 12) {
            spawnEnemyUnit(
              world,
              kind: RtsUnitKind.tank,
              x: anchor.x + _rng.range(130, 210) * (_rng.nextBool() ? 1 : -1),
              y: anchor.y + _rng.range(-110, 110),
              label: '异常磁暴坦克',
              subtitle: causeNote,
              detail: causeNote,
              ttlSeconds: 110,
              settings: settings,
            );
          }
        }
        break;

      case BattleEventKind.turnComplete:
        _spawnRing(anchor.x, anchor.y, const Color(0xFF4ADE80), size: 84, settings: settings);
        for (final u in _sectorUnits(world, armyKey, anchor, limit: 4)) {
          _spawnRing(u.x, u.y, const Color(0xFF4ADE80), size: 32, settings: settings);
        }
        break;

      default:
        _spawnRing(anchor.x, anchor.y, _eventColor(kind), size: 34, settings: settings);
        break;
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

  Offset _nearestMapEdge(RtsWorld world, double x, double y) {
    final b = world.bounds;
    final dLeft = (x - b.left).abs();
    final dRight = (b.right - x).abs();
    final dTop = (y - b.top).abs();
    final dBottom = (b.bottom - y).abs();
    final minD = math.min(math.min(dLeft, dRight), math.min(dTop, dBottom));
    if (minD == dLeft) return Offset(b.left + 20, y.clamp(b.top + 32, b.bottom - 32));
    if (minD == dRight) return Offset(b.right - 20, y.clamp(b.top + 32, b.bottom - 32));
    if (minD == dTop) return Offset(x.clamp(b.left + 32, b.right - 32), b.top + 20);
    return Offset(x.clamp(b.left + 32, b.right - 32), b.bottom - 20);
  }

  /// Spawns a real hostile `RtsFaction.enemy` unit that marches/flies INBOUND
  /// from the perimeter rather than popping directly beside your base.
  RtsEntity spawnEnemyUnit(
    RtsWorld world, {
    required RtsUnitKind kind,
    double? x,
    double? y,
    String? label,
    String? subtitle,
    String? detail,
    double? ttlSeconds,
    BattlefieldSettings? settings,
  }) {
    _enemySpawnSeq++;
    final hq = world.buildings
            .where((b) => !b.isEnemy && b.buildingKind == RtsBuildingKind.hqYard)
            .firstOrNull ??
        world.buildings.where((b) => !b.isEnemy).firstOrNull;
    final rallyX = (x ?? ((hq?.x ?? world.bounds.center.dx) + 210))
        .clamp(world.bounds.left + 44, world.bounds.right - 44);
    final rallyY = (y ?? ((hq?.y ?? world.bounds.center.dy) + _rng.range(-120, 120)))
        .clamp(world.bounds.top + 44, world.bounds.bottom - 44);
    // Start further outward toward the nearest edge and roll/fly INBOUND smoothly!
    final edge = _nearestMapEdge(world, rallyX, rallyY);
    final dirX = edge.dx - rallyX;
    final dirY = edge.dy - rallyY;
    final dirLen = math.sqrt(dirX * dirX + dirY * dirY);
    final entryDist = x == null ? math.min(dirLen, 360.0) : math.min(dirLen, 95.0);
    final sx = dirLen > 1
        ? (rallyX + (dirX / dirLen) * entryDist).clamp(world.bounds.left + 26, world.bounds.right - 26)
        : rallyX;
    final sy = dirLen > 1
        ? (rallyY + (dirY / dirLen) * entryDist).clamp(world.bounds.top + 26, world.bounds.bottom - 26)
        : rallyY;
    final entryHeading = math.atan2(rallyY - sy, rallyX - sx);
    final hp = switch (kind) {
      RtsUnitKind.apocalypse || RtsUnitKind.destroyer => 360.0,
      RtsUnitKind.tank || RtsUnitKind.artillery => 210.0,
      RtsUnitKind.drone || RtsUnitKind.chopper => 115.0,
      _ => 130.0,
    };
    final shield = switch (kind) {
      RtsUnitKind.apocalypse => 80.0,
      RtsUnitKind.drone => 30.0,
      _ => 0.0,
    };
    final id = 'enemy:${kind.name}:$_enemySpawnSeq';
    final ent = RtsEntity(
      id: id,
      canonicalKey: 'enemy:$id',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.enemy,
      unitKind: kind,
      label: label ?? '敌军${kind.label} #$_enemySpawnSeq',
      subtitle: subtitle ?? '敌对突袭单位 · 机动进场',
      detail: detail ?? '敌方突袭单位（从战区外缘机动进场，主动攻击我方建筑与部队，被摧毁后奖励经费与经验）。',
      x: sx,
      y: sy,
      heading: entryHeading,
      turretAngle: entryHeading,
      radius: kind == RtsUnitKind.apocalypse ? 18 : 14,
      teamColor: const Color(0xFFF43F5E),
      order: RtsOrderKind.attack,
      defaultOrder: RtsOrderKind.attack,
      goalX: rallyX,
      goalY: rallyY,
      isLiveActive: true,
      isCompleted: false,
      showLabel: true,
      labelPriority: 86,
      seed: _enemySpawnSeq * 29,
      ttlSeconds: ttlSeconds,
      isEphemeral: ttlSeconds != null,
      deployProgress: 0.15,
      stats: RtsStats(
        hp: hp,
        maxHp: hp,
        armor: kind == RtsUnitKind.apocalypse ? 22 : 10,
        shield: shield,
        maxShield: shield,
        attack: kind == RtsUnitKind.apocalypse ? 34 : 18,
        range: kind.isAir ? 175 : 160,
        speed: kind.isAir ? 82 : 48,
        fireRate: kind == RtsUnitKind.apocalypse ? 1.55 : 1.35,
      ),
    );
    world.addEntity(ent);
    if (settings != null) {
      _spawnRing(sx, sy, const Color(0xFFF43F5E), size: 32, settings: settings);
      if (settings.showFloatingText) {
        _spawnFloat(sx, sy - 22, '警报！${ent.label} 进场', const Color(0xFFF43F5E));
      }
    }
    return ent;
  }

  /// Applies real shield absorption, armor mitigation, crit roll, XP/rank-up,
  /// bounty credits, and destruction cleanup.
  void _applyCombatDamage(
    RtsWorld world,
    RtsEntity? shooter,
    RtsEntity target,
    double rawDamage,
    BattlefieldSettings settings,
  ) {
    if (rawDamage <= 0 || !canDamageTarget(shooter, target)) return;
    target.hitFlash = 0.34;
    target.lastHitTime = worldTime;

    var remaining = rawDamage;
    // 1. Shield absorbs first
    if (target.stats.shield > 0) {
      final absorbed = math.min(target.stats.shield, remaining);
      target.stats.shield -= absorbed;
      remaining -= absorbed;
      if (settings.showFloatingText && absorbed >= 1) {
        _spawnFloat(
          target.x + _rng.range(-10, 10),
          target.y - 28,
          '-${absorbed.round()}盾',
          const Color(0xFF38BDF8),
        );
      }
    }
    if (remaining <= 0) return;

    // 2. Armor mitigation + crit chance
    final isCrit = _rng.nextDouble() < 0.18;
    final mitigated = math.max(3.0, remaining - target.stats.armor * 0.28);
    final finalDmg = isCrit ? mitigated * 1.45 : mitigated;
    target.stats.hp = math.max(0, target.stats.hp - finalDmg);

    if (settings.showFloatingText) {
      _spawnFloat(
        target.x + _rng.range(-8, 8),
        target.y - 18,
        isCrit ? '暴击 -${finalDmg.round()}!' : '-${finalDmg.round()}',
        isCrit ? const Color(0xFFFDE047) : const Color(0xFFFCA5A5),
      );
    }

    // 3. Destruction & lifecycle termination
    if (target.stats.hp <= 0) {
      final protectAmbientHq = !target.isEnemy &&
          target.buildingKind == RtsBuildingKind.hqYard &&
          !target.id.startsWith('bld:api:');
      if (protectAmbientHq) {
        target.stats.hp = 1;
        if (settings.showFloatingText) {
          _spawnFloat(target.x, target.y - 28, '基地濒危!', const Color(0xFFEF4444));
        }
        return;
      }
      spawnExplosion(target.x, target.y, settings, text: '已摧毁！');
      // Smooth 0.55s wreckage fade instead of instant frame pop-out!
      target.stats.shield = 0;
      target.deathTimer = 0.55;
      target.vx = 0;
      target.vy = 0;
      target.isLiveActive = false;
      target.isPlayerOrdered = false;
      target.isRetreating = false;
      onSfx?.call(BattleSfxKind.error);

      if (target.isEnemy || target.resourceKind == RtsResourceKind.hostileTarget) {
        final bounty = target.isBuilding ? 160 : 80;
        world.credits += bounty;
        if (settings.showFloatingText) {
          _spawnFloat(target.x, target.y - 36, '+\$$bounty', const Color(0xFF4ADE80));
        }
      }

      if (shooter != null && shooter.stats.hp > 0) {
        final prevRank = shooter.stats.rank;
        shooter.stats.kills += 1;
        shooter.stats.gainXp(target.isBuilding ? 50 : 25);
        if (shooter.stats.rank > prevRank && settings.showFloatingText) {
          _spawnFloat(
            shooter.x,
            shooter.y - 30,
            '★ 升星 ${RtsStats.formatRankStars(shooter.stats.rank)}!',
            const Color(0xFFFDE047),
          );
          _spawnRing(shooter.x, shooter.y, const Color(0xFFFDE047), size: 32, settings: settings);
        }
      }
    }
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

  bool step({
    required double rawDt,
    required RtsWorld world,
    required BattlefieldSettings settings,
    Rect? activeViewRect,
  }) {
    final dt = rawDt.clamp(0.0, 0.05);
    worldTime += dt;
    _tickCounter++;

    var visibleChanged = false;
    var visibleHasCombat = false;
    var hasGlobalActive = false;
    _pendingRemovalIds.clear();

    // 0. Advance Replay Timeline Clock when playing
    if (sessionMode == RtsSessionMode.replay && replayPlaying && world.maxReplayStep > 0) {
      hasGlobalActive = true;
      visibleChanged = true;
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

    // 1. Buildings: mirror real state, ramp deploy, tick death fade, emit damage smoke/fire, auto-defend
    // Zero per-frame list copy: deletions are deferred into _pendingRemovalIds.
    final buildings = world.buildings;
    for (var bi = 0; bi < buildings.length; bi++) {
      final b = buildings[bi];
      if (!isEntityVisible(b)) continue;
      final inView =
          activeViewRect == null || activeViewRect.contains(Offset(b.x, b.y));
      if (b.deployProgress < 1.0) {
        b.deployProgress = math.min(1.0, b.deployProgress + dt * 3.6);
        if (inView) visibleChanged = true;
      }
      if (!inView &&
          !b.isDying &&
          !b.isLiveActive &&
          !b.isEnemy &&
          b.ttlSeconds == null &&
          b.hitFlash <= 0 &&
          b.recoil <= 0) {
        if (b.stats.maxShield > 0 &&
            worldTime - b.lastHitTime >= 3.5 &&
            b.stats.shield < b.stats.maxShield) {
          b.stats.shield = math.min(b.stats.maxShield, b.stats.shield + dt * 2.5);
        }
        continue;
      }
      if (b.isDying) {
        hasGlobalActive = true;
        b.deathTimer -= dt;
        b.smokeTimer += dt;
        if (inView) {
          visibleChanged = true;
          if (b.smokeTimer >= 0.14 && settings.showParticles) {
            b.smokeTimer = 0;
            _spawnSmoke(b.x + _rng.range(-10, 10), b.y - 8, settings, dark: true);
          }
        }
        if (b.deathTimer <= 0) {
          _pendingRemovalIds.add(b.id);
        }
        continue;
      }
      if (b.stats.hp <= 0) continue;
      if (b.hitFlash > 0) {
        b.hitFlash = math.max(0, b.hitFlash - dt * 2.4);
        if (inView) visibleChanged = true;
      }
      if (b.recoil > 0) {
        b.recoil = math.max(0, b.recoil - dt * 4.0);
        if (inView) visibleChanged = true;
      }

      // Shield regenerates only after 3.5s out of combat (never mid-firefight!)
      if (b.stats.maxShield > 0 &&
          worldTime - b.lastHitTime >= 3.5 &&
          b.stats.shield < b.stats.maxShield) {
        b.stats.shield = math.min(b.stats.maxShield, b.stats.shield + dt * 2.5);
        if (inView) visibleChanged = true;
      }

      // Ephemeral TTL lifecycle expiration (smooth fade before removal)
      if (b.ttlSeconds != null) {
        hasGlobalActive = true;
        b.ageSeconds += dt;
        if (b.ageSeconds >= b.ttlSeconds!) {
          spawnExplosion(b.x, b.y, settings, text: '生命周期到期');
          b.deathTimer = 0.55;
          if (inView) visibleChanged = true;
          continue;
        }
      }

      final acting = isEntityActing(b, world);
      if (acting) {
        hasGlobalActive = true;
        if (inView) {
          visibleHasCombat = true;
          visibleChanged = true;
        }
      }

      // Damaged/critical buildings emit dark smoke (<50%) & fire sparks (<25%)
      if (inView && (b.isFailed || b.stats.hpRatio < 0.52) && settings.showParticles) {
        visibleChanged = true;
        b.smokeTimer += dt;
        if (b.smokeTimer >= (b.stats.hpRatio < 0.25 ? 0.28 : 0.48)) {
          b.smokeTimer = 0;
          _spawnSmoke(b.x + _rng.range(-8, 8), b.y - 10, settings, dark: true);
          if (b.stats.hpRatio < 0.25) {
            _spawnBurst(b.x + _rng.range(-6, 6), b.y - 6, const Color(0xFFFB923C),
                count: 2, speed: 28, settings: settings);
          }
        }
      }

      if (b.buildingKind == RtsBuildingKind.radarDome) {
        if (!world.isLowPower && (inView || acting)) {
          final speed = acting ? 2.4 : 0.28; // slow standby sweep when idle
          b.turretAngle = (b.turretAngle + dt * speed) % (math.pi * 2);
          if (inView && acting) visibleChanged = true;
        }
      } else if (b.buildingKind == RtsBuildingKind.turret ||
          b.buildingKind == RtsBuildingKind.samSite) {
        if (b.cooldown > 0) b.cooldown = math.max(0, b.cooldown - dt);
        // Fast skip: allied turrets skip spatial scans completely when no enemies exist,
        // and stagger off-screen turret scans 4x just like off-screen units!
        RtsEntity? enemy;
        if ((b.isEnemy || world.enemyCount > 0) &&
            (inView || ((b.seed + _tickCounter) & 3) == 0)) {
          enemy = world.nearestMatching(
            b.x,
            b.y,
            (e) =>
                isEntityVisible(e) &&
                e.stats.hp > 0 &&
                (b.isEnemy ? !e.isEnemy && !e.isResource : e.isEnemy),
            maxDist: b.stats.range > 0 ? b.stats.range : 255,
          );
        }
        if (enemy != null) {
          hasGlobalActive = true;
          final aim = math.atan2(enemy.y - b.y, enemy.x - b.x);
          b.turretAngle = _lerpAngle(b.turretAngle, aim, (dt * 7.0).clamp(0, 1));
          if (inView) {
            visibleHasCombat = true;
            visibleChanged = true;
          }
          if (b.cooldown <= 0 && (!world.isLowPower || b.isEnemy)) {
            _fireWeapon(b, enemy, settings);
          }
        } else if (acting) {
          b.turretAngle += math.sin(worldTime * 0.8 + b.seed) * dt * 0.4;
          if (inView) visibleChanged = true;
        }
      }
    }

    // 2. Resources (fast branch skip when already deployed and unhit!)
    final resources = world.resources;
    for (var ri = 0; ri < resources.length; ri++) {
      final r = resources[ri];
      if (r.deployProgress >= 1.0 && r.hitFlash <= 0) continue;
      if (!isEntityVisible(r)) continue;
      final inView =
          activeViewRect == null || activeViewRect.contains(Offset(r.x, r.y));
      if (r.deployProgress < 1.0) {
        r.deployProgress = math.min(1.0, r.deployProgress + dt * 3.6);
        if (inView) visibleChanged = true;
      }
      if (r.hitFlash > 0) {
        r.hitFlash = math.max(0, r.hitFlash - dt * 2.6);
        if (inView) visibleChanged = true;
      }
    }

    // 3. Units: calm garrison in ceasefire; off-screen sleep + staggered AI ticking;
    //    incremental spatial grid updates (NO full 3,800-entity rebuild every 160ms!).
    final powerMult = world.isLowPower ? 0.72 : 1.0;
    final units = world.units;
    final isLiveMode = sessionMode == RtsSessionMode.live || !replayPlaying;
    for (var ui = 0; ui < units.length; ui++) {
      final u = units[ui];
      if (!isEntityVisible(u)) continue;

      final inView =
          activeViewRect == null || activeViewRect.contains(Offset(u.x, u.y));

      // Ultra-fast pure-field sleep gate executed BEFORE `isEntityActing` so
      // 95%+ of settled off-screen units out of ~10k skip helper/string checks!
      if (!inView &&
          isLiveMode &&
          !u.isLiveActive &&
          !u.isEnemy &&
          !u.isRetreating &&
          !u.isPlayerOrdered &&
          !u.isDying &&
          u.deployProgress >= 1.0 &&
          u.hitFlash <= 0 &&
          u.recoil <= 0 &&
          u.cooldown <= 0 &&
          u.ttlSeconds == null &&
          u.stats.shield >= u.stats.maxShield &&
          (u.isCompleted || worldTime - u.lastHitTime >= 4.5)) {
        continue;
      }

      final acting = isEntityActing(u, world);

      if (!inView &&
          !acting &&
          !u.isDying &&
          u.deployProgress >= 1.0 &&
          u.hitFlash <= 0 &&
          u.recoil <= 0 &&
          u.cooldown <= 0 &&
          u.ttlSeconds == null &&
          u.stats.shield >= u.stats.maxShield) {
        continue;
      }

      if (u.deployProgress < 1.0) {
        u.deployProgress = math.min(1.0, u.deployProgress + dt * 3.6);
        if (inView) visibleChanged = true;
      }
      if (u.isDying) {
        hasGlobalActive = true;
        u.deathTimer -= dt;
        u.smokeTimer += dt;
        if (inView) {
          visibleChanged = true;
          if (u.smokeTimer >= 0.14 && settings.showParticles) {
            u.smokeTimer = 0;
            _spawnSmoke(u.x + _rng.range(-5, 5), u.y - 4, settings, dark: true);
          }
        }
        if (u.deathTimer <= 0) {
          _pendingRemovalIds.add(u.id);
        }
        continue;
      }
      if (u.stats.hp <= 0) continue;
      if (u.hitFlash > 0) {
        u.hitFlash = math.max(0, u.hitFlash - dt * 2.6);
        if (inView) visibleChanged = true;
      }
      if (u.recoil > 0) {
        u.recoil = math.max(0, u.recoil - dt * 4.2);
        if (inView) visibleChanged = true;
      }
      if (u.cooldown > 0) u.cooldown = math.max(0, u.cooldown - dt * powerMult);

      // Shield regenerates only after 3.5s out of combat (never mid-firefight!)
      if (u.stats.maxShield > 0 &&
          worldTime - u.lastHitTime >= 3.5 &&
          u.stats.shield < u.stats.maxShield) {
        u.stats.shield = math.min(u.stats.maxShield, u.stats.shield + dt * 2.2);
        if (inView) visibleChanged = true;
      }

      // Ephemeral unit lifecycle expiry -> orderly RETREAT to nearest map edge (NO instant pop-out!)
      if (u.ttlSeconds != null) {
        hasGlobalActive = true;
        u.ageSeconds += dt;
        if (u.ageSeconds >= u.ttlSeconds! && !u.isRetreating) {
          u.isRetreating = true;
          u.retreatElapsed = 0;
          final edge = _nearestMapEdge(world, u.x, u.y);
          u.goalX = edge.dx;
          u.goalY = edge.dy;
          u.targetEntityId = null;
          u.order = RtsOrderKind.move;
          if (inView) {
            visibleChanged = true;
            _spawnRing(u.x, u.y, const Color(0xFF94A3B8), size: 22, settings: settings);
            if (settings.showFloatingText) {
              _spawnFloat(u.x, u.y - 20, '撤离退场…', const Color(0xFFCBD5E1));
            }
          }
        }
      }

      if (u.isRetreating) {
        hasGlobalActive = true;
        u.retreatElapsed += dt;
        final gx = u.goalX ?? u.x;
        final gy = u.goalY ?? u.y;
        final dist = _steerToward(u, gx, gy, math.max(58.0, u.stats.speed * 1.15), dt, arriveRadius: 6);
        world.moveEntityInSpatial(u);
        if (inView) visibleChanged = true;
        if (dist <= 32 || u.retreatElapsed >= 8.0) {
          u.deathTimer = 0.25;
        }
        continue;
      }

      // Damaged/critical/failed units emit smoke (<50%) & fire sparks (<25%) only inside active view!
      if (inView && (u.isFailed || u.stats.hpRatio < 0.50) && settings.showParticles) {
        visibleChanged = true;
        u.smokeTimer += dt;
        if (u.smokeTimer >= (u.stats.hpRatio < 0.25 ? 0.30 : 0.55)) {
          u.smokeTimer = 0;
          _spawnSmoke(u.x + _rng.range(-4, 4), u.y - 6, settings, dark: true);
          if (u.stats.hpRatio < 0.25) {
            _spawnBurst(u.x, u.y - 4, const Color(0xFFFB923C),
                count: 2, speed: 24, settings: settings);
          }
        }
      }

      if (!acting) {
        // Ceasefire / Standby: settle calmly, zero fake firing, zero fake wandering!
        if (isEscortEnemy(u)) u.targetEntityId = null;
        if (u.vx.abs() > 0.1 || u.vy.abs() > 0.1) {
          u.vx *= 0.8;
          u.vy *= 0.8;
          if (inView) visibleChanged = true;
        }
        if (inView && (u.isLiveActive || u.hasPendingPrompt)) {
          u.animPhase += dt * (u.isAir ? 1.8 : 0.4);
          visibleChanged = true;
        }
        continue;
      }

      hasGlobalActive = true;
      if (inView) {
        visibleHasCombat = true;
        visibleChanged = true;
      } else {
        // Staggered off-screen AI ticking: 4× fewer off-screen AI steps at identical travel speed!
        if (((u.seed + _tickCounter) & 3) != 0) continue;
      }

      final effDt = inView ? dt : (dt * 4.0).clamp(0.0, 0.08);
      u.animPhase += effDt * (u.isAir ? 16.0 : 7.5);
      final prevX = u.x;
      final prevY = u.y;
      _stepActiveUnitAi(u, world, effDt, settings, powerMult);

      u.x = u.x.clamp(world.bounds.left + 24, world.bounds.right - 24);
      u.y = u.y.clamp(world.bounds.top + 24, world.bounds.bottom - 24);
      final mdx = u.x - prevX;
      final mdy = u.y - prevY;
      if (mdx * mdx + mdy * mdy > 0.04) {
        world.moveEntityInSpatial(u);
      }

      if (inView &&
          !u.isAir &&
          !u.isNaval &&
          (u.unitKind == RtsUnitKind.tank ||
              u.unitKind == RtsUnitKind.apocalypse ||
              u.unitKind == RtsUnitKind.artillery ||
              u.unitKind == RtsUnitKind.harvester) &&
          (u.vx * u.vx + u.vy * u.vy) > 90) {
        u.trailTimer += effDt;
        if (u.trailTimer >= 0.25) {
          u.trailTimer = 0;
          tracks.add(RtsTrackMark(x: u.x, y: u.y + 4, angle: u.heading, life: 7.0));
          if (tracks.length > 96) tracks.removeAt(0);
        }
      } else if (inView &&
          u.isNaval &&
          settings.showParticles &&
          (u.vx * u.vx + u.vy * u.vy) > 40) {
        u.trailTimer += effDt;
        if (u.trailTimer >= 0.34) {
          u.trailTimer = 0;
          _spawnRing(u.x, u.y, const Color(0xFFE0F2FE), size: 12, settings: settings);
        }
      }
    }

    // Apply deferred entity removals safely after index iteration.
    if (_pendingRemovalIds.isNotEmpty) {
      for (var i = 0; i < _pendingRemovalIds.length; i++) {
        world.removeEntity(_pendingRemovalIds[i]);
      }
      _pendingRemovalIds.clear();
    }

    // Only rebuild the entire grid when batch topology marked it dirty.
    if (world.spatialDirty) {
      world.rebuildSpatial();
    }

    if (projectiles.isNotEmpty) {
      _stepProjectiles(world, dt, settings);
      visibleChanged = true;
    }

    if (tracks.isNotEmpty) {
      for (var i = tracks.length - 1; i >= 0; i--) {
        tracks[i].life -= dt;
        if (tracks[i].life <= 0) tracks.removeAt(i);
      }
    }
    if (craters.isNotEmpty) {
      for (var i = craters.length - 1; i >= 0; i--) {
        craters[i].alpha -= dt * 0.01;
        if (craters[i].alpha <= 0.02) craters.removeAt(i);
      }
    }
    if (pulses.isNotEmpty) {
      for (var i = pulses.length - 1; i >= 0; i--) {
        pulses[i].age += dt;
        if (pulses[i].age >= RtsGroundPulse.duration) pulses.removeAt(i);
      }
      visibleChanged = true;
    }

    if (activeParticleCount > 0) {
      var pAlive = 0;
      for (var i = 0; i < _particles.length; i++) {
        final p = _particles[i];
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
      visibleChanged = true;
    }

    if (activeTextCount > 0) {
      var tAlive = 0;
      for (var i = 0; i < _floatTexts.length; i++) {
        final t = _floatTexts[i];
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
      visibleChanged = true;
    }

    lastStepVisibleChanged = visibleChanged;
    lastVisibleHasCombat = visibleHasCombat;
    lastHasGlobalActive = hasGlobalActive || hasLiveFx;
    return visibleChanged;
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
        u.vx *= 0.85;
        u.vy *= 0.85;
        return;

      case RtsOrderKind.guard:
        // Active Red Alert Guard stance: engage & return fire against nearby hostiles
        // instead of standing frozen while taking damage!
        if (u.stats.attack > 0 && world.enemyCount > 0) {
          final threat = world.nearestMatching(
            u.x,
            u.y,
            (e) =>
                isEntityVisible(e) &&
                !e.isDying &&
                e.stats.hp > 0 &&
                (u.isEnemy
                    ? (!e.isEnemy && !e.isResource && !e.isCompleted)
                    : ((e.isEnemy && (!isEscortEnemy(e) || e.isLiveActive)) ||
                        e.resourceKind == RtsResourceKind.hostileTarget)),
            maxDist: math.max(260.0, u.stats.range * 1.65),
          );
          if (threat != null) {
            final aim = math.atan2(threat.y - u.y, threat.x - u.x);
            u.turretAngle = _lerpAngle(u.turretAngle, aim, (dt * 7.5).clamp(0, 1));
            final dist = (threat.position - u.position).distance;
            if (dist > math.max(60.0, u.stats.range * 0.9)) {
              _steerToward(u, threat.x, threat.y, spd * 0.9, dt, arriveRadius: u.stats.range * 0.8);
            } else {
              u.vx *= 0.8;
              u.vy *= 0.8;
            }
            if (u.cooldown <= 0 && dist <= u.stats.range + 30) {
              _fireWeapon(u, threat, settings);
            }
            return;
          }
        }
        // Calmly drift back to assigned guard post once threats are cleared.
        final gx = u.patrolCenterX;
        final gy = u.patrolCenterY;
        if (gx != null && gy != null) {
          final dHome = (Offset(gx, gy) - u.position).distance;
          if (dHome > 24) {
            _steerToward(u, gx, gy, spd * 0.65, dt, arriveRadius: 14);
            return;
          }
        }
        u.vx *= 0.82;
        u.vy *= 0.82;
        return;

      case RtsOrderKind.move:
        final gx = u.goalX ?? u.x;
        final gy = u.goalY ?? u.y;
        final d = _steerToward(u, gx, gy, spd, dt, arriveRadius: 8);
        if (d <= 12) {
          u.order = RtsOrderKind.idle;
          u.goalX = null;
          u.goalY = null;
          u.patrolCenterX = gx;
          u.patrolCenterY = gy;
          u.isPlayerOrdered = false;
          onEntitySettled?.call(u);
        }
        return;

      case RtsOrderKind.harvest:
        final node = world.entityById(u.targetEntityId);
        if (node == null || node.stats.hp <= 0) {
          // Find next available ore/gem vein if previous vein was depleted
          final nextNode = world.nearestMatching(
            u.x,
            u.y,
            (e) =>
                e.stats.hp > 0 &&
                (e.resourceKind == RtsResourceKind.oreIntermediate ||
                    e.resourceKind == RtsResourceKind.gemFinal),
            maxDist: 1600,
          );
          if (nextNode != null) {
            u.targetEntityId = nextNode.id;
          } else if (u.stats.cargo > 0) {
            u.order = RtsOrderKind.returnCargo;
          }
          return;
        }
        final d = _steerToward(u, node.x, node.y, spd, dt, arriveRadius: node.radius + u.radius + 10);
        if (d <= node.radius + u.radius + 16) {
          u.vx = 0;
          u.vy = 0;
          u.heading = math.atan2(node.y - u.y, node.x - u.x);
          final mined = dt * 32;
          u.stats.cargo = math.min(u.stats.maxCargo, u.stats.cargo + mined);
          // Drain real vein durability / cargo proportionally!
          if (node.stats.maxCargo > 0) {
            node.stats.cargo = math.max(0, node.stats.cargo - mined);
            node.stats.hp = node.stats.maxHp * node.stats.cargoRatio;
            if (node.stats.cargo <= 0) {
              _spawnRing(node.x, node.y, const Color(0xFFFBBF24), size: 28, settings: settings);
              if (settings.showFloatingText) {
                _spawnFloat(node.x, node.y - 20, '矿脉采空', const Color(0xFFFDE047));
              }
              world.removeEntity(node.id);
              u.order = RtsOrderKind.returnCargo;
              return;
            }
          }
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
        // Combat Field Medic: prioritize welding critically damaged allied MCV /
        // squad units inside the same conversation first before construction sites!
        RtsEntity? site;
        if (!u.isEnemy) {
          final injuredAlly = world.nearestMatching(
            u.x,
            u.y,
            (e) =>
                e.id != u.id &&
                !e.isEnemy &&
                !e.isResource &&
                !e.isDying &&
                e.stats.hp > 0 &&
                e.stats.hpRatio < 0.86 &&
                (u.armyRef == null || e.armyRef?.key == u.armyRef?.key) &&
                isEntityVisible(e),
            maxDist: 380,
          );
          if (injuredAlly != null) {
            site = injuredAlly;
          }
        }
        site ??= world.entityById(u.targetEntityId);
        if (site == null) return;
        final d = _steerToward(u, site.x, site.y, spd, dt, arriveRadius: site.radius + u.radius + 14);
        if (d <= site.radius + u.radius + 22) {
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
              color: site.isUnit ? const Color(0xFF4ADE80) : const Color(0xFFFBBF24),
              damage: 0,
              sourceId: u.id,
              targetId: site.id,
            ));
            // Advance real buildProgress & HP durability (or heal injured ally)!
            if (site.stats.buildProgress < 1.0) {
              final wasBuilding = site.stats.buildProgress < 0.99;
              site.stats.buildProgress = math.min(1.0, site.stats.buildProgress + 0.12);
              site.stats.hp = math.min(
                site.stats.maxHp,
                site.stats.hp + site.stats.maxHp * 0.14,
              );
              if (wasBuilding && site.stats.buildProgress >= 0.99) {
                u.stats.gainXp(20);
                onSfx?.call(BattleSfxKind.buildComplete);
                _spawnRing(site.x, site.y, const Color(0xFF4ADE80), size: 34, settings: settings);
                if (settings.showFloatingText) {
                  _spawnFloat(site.x, site.y - 24, '建造完工！', const Color(0xFF4ADE80));
                }
              }
            } else if (site.stats.hp < site.stats.maxHp) {
              final heal = math.max(12.0, site.stats.maxHp * 0.08);
              site.stats.hp = math.min(site.stats.maxHp, site.stats.hp + heal);
              if (site.isUnit && settings.showFloatingText) {
                _spawnFloat(site.x, site.y - 20, '+${heal.round()}抢修', const Color(0xFF4ADE80));
              }
            }
          }
        }
        return;

      case RtsOrderKind.recon:
        // Recon Drones orbit enemy/intel frontline pulsing target-lock beams
        // AND light EMP harass pings against real threats!
        RtsEntity? enemyFocus;
        if (!u.isEnemy && world.enemyCount > 0) {
          enemyFocus = world.nearestMatching(
            u.x,
            u.y,
            (e) =>
                e.isEnemy &&
                (!isEscortEnemy(e) || e.isLiveActive) &&
                !e.isDying &&
                e.stats.hp > 0 &&
                (u.armyRef == null || e.armyRef == null || e.armyRef?.key == u.armyRef?.key) &&
                isEntityVisible(e),
            maxDist: 420,
          );
        }
        final beacon = enemyFocus ?? world.entityById(u.targetEntityId);
        final cx = beacon?.x ?? u.patrolCenterX ?? u.x;
        final cy = beacon?.y ?? u.patrolCenterY ?? u.y;
        u.orbitAngle += dt * (enemyFocus != null ? 1.45 : 1.05);
        final tx = cx + math.cos(u.orbitAngle + u.seed) * 76;
        final ty = cy + math.sin(u.orbitAngle + u.seed) * 52;
        _steerToward(u, tx, ty, spd, dt, arriveRadius: 6);
        if (beacon != null && u.cooldown <= 0) {
          final isHostileTarget = beacon.isEnemy ||
              beacon.resourceKind == RtsResourceKind.hostileTarget;
          u.cooldown = isHostileTarget ? math.max(1.1, u.stats.fireRate) : 1.65;
          onSfx?.call(BattleSfxKind.radarPing);
          projectiles.add(RtsProjectile(
            kind: RtsProjectileKind.reconPing,
            x: u.x,
            y: u.y,
            startX: u.x,
            startY: u.y,
            tx: beacon.x,
            ty: beacon.y,
            speed: 3.4,
            color: isHostileTarget ? const Color(0xFF22D3EE) : const Color(0xFF38BDF8),
            damage: isHostileTarget ? math.max(4.0, u.stats.attack.toDouble()) : 0,
            sourceId: u.id,
            targetId: beacon.id,
          ));
        }
        return;

      case RtsOrderKind.attack:
        final escort = isEscortEnemy(u);
        if (escort && !u.isLiveActive) {
          u.targetEntityId = null;
          u.vx = 0;
          u.vy = 0;
          return;
        }
        var target = world.entityById(u.targetEntityId);
        // Never allow friendly fire or firing on non-hostile file/ore nodes!
        if (target != null && !canDamageTarget(u, target)) {
          u.targetEntityId = null;
          target = null;
        }
        // Never allow anomaly escorts to keep shooting completed/ceasefire allied units!
        if (escort &&
            target != null &&
            (target.isCompleted || !target.isLiveActive)) {
          u.targetEntityId = null;
          target = null;
        }
        // Auto-acquire hostile enemy or allied target when current target is missing/dying/destroyed
        if (target == null || target.stats.hp <= 0 || target.isDying) {
          if (u.isEnemy) {
            if (escort) {
              // Conversation anomaly escorts ONLY engage active allied units of their own active army.
              target = world.nearestMatching(
                u.x,
                u.y,
                (e) =>
                    !e.isEnemy &&
                    !e.isResource &&
                    !e.isDying &&
                    !e.isCompleted &&
                    e.isLiveActive &&
                    e.stats.hp > 0 &&
                    (u.armyRef == null || e.armyRef?.key == u.armyRef?.key) &&
                    isEntityVisible(e),
                maxDist: 900,
              );
            } else {
              // Global live raid enemies prefer active units and NEVER shoot completed ceasefire armies.
              target = world.nearestMatching(
                    u.x,
                    u.y,
                    (e) =>
                        !e.isEnemy &&
                        !e.isResource &&
                        !e.isDying &&
                        !e.isCompleted &&
                        e.isLiveActive &&
                        e.stats.hp > 0 &&
                        isEntityVisible(e),
                    maxDist: 1400,
                  ) ??
                  world.nearestMatching(
                    u.x,
                    u.y,
                    (e) =>
                        !e.isEnemy &&
                        e.isBuilding &&
                        !e.isDying &&
                        !e.isCompleted &&
                        e.stats.hp > 0 &&
                        isEntityVisible(e),
                    maxDist: 1400,
                  );
            }
          } else {
            target = world.nearestMatching(
              u.x,
              u.y,
              (e) =>
                  (e.isEnemy || e.resourceKind == RtsResourceKind.hostileTarget) &&
                  !e.isDying &&
                  e.stats.hp > 0 &&
                  isEntityVisible(e),
              maxDist: math.max(240.0, u.stats.range * 1.4),
            );
          }
          u.targetEntityId = target?.id;
          if (target == null) return;
        }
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
        // Patrolling armed units (MCVs, destroyers, choppers) engage enemies in range!
        if (u.stats.attack > 0 && world.enemyCount > 0) {
          final threat = world.nearestMatching(
            u.x,
            u.y,
            (e) =>
                isEntityVisible(e) &&
                !e.isDying &&
                e.stats.hp > 0 &&
                (u.isEnemy
                    ? (!e.isEnemy && !e.isResource && !e.isCompleted)
                    : (e.isEnemy && (!isEscortEnemy(e) || e.isLiveActive))),
            maxDist: math.max(240.0, u.stats.range * 1.45),
          );
          if (threat != null) {
            final aim = math.atan2(threat.y - u.y, threat.x - u.x);
            u.turretAngle = _lerpAngle(u.turretAngle, aim, (dt * 7.0).clamp(0, 1));
            final dist = (threat.position - u.position).distance;
            if (dist <= u.stats.range + 28 && u.cooldown <= 0) {
              _fireWeapon(u, threat, settings);
            } else if (dist > u.stats.range * 0.85) {
              _steerToward(u, threat.x, threat.y, spd, dt, arriveRadius: u.stats.range * 0.75);
              return;
            }
          }
        }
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
    if (!canDamageTarget(shooter, target)) return;
    if (projectiles.length >= 64) return;
    shooter.cooldown = shooter.stats.fireRate * _rng.range(0.85, 1.25);
    shooter.recoil = 1.0;

    final kind = shooter.buildingKind == RtsBuildingKind.samSite
        ? RtsProjectileKind.samMissile
        : shooter.buildingKind == RtsBuildingKind.turret
            ? RtsProjectileKind.shell
            : switch (shooter.unitKind) {
                RtsUnitKind.tank => RtsProjectileKind.shell,
                RtsUnitKind.apocalypse => RtsProjectileKind.shell,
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
      RtsProjectileKind.shell => (shooter.unitKind == RtsUnitKind.tank ||
              shooter.unitKind == RtsUnitKind.apocalypse)
          ? (265.0 / math.max(40, dist)).clamp(0.85, 2.2)
          : (170.0 / math.max(40, dist)).clamp(0.45, 1.2),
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
      color: shooter.isEnemy
          ? const Color(0xFFF43F5E)
          : switch (kind) {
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
          ? ((shooter.unitKind == RtsUnitKind.tank ||
                  shooter.unitKind == RtsUnitKind.apocalypse)
              ? math.min(34.0, dist * 0.14)
              : math.min(92.0, dist * 0.34))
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
        final shooter = world.entityById(p.sourceId);
        final target = world.entityById(p.targetId);
        if (target != null && !target.isDying && p.damage > 0) {
          _applyCombatDamage(world, shooter, target, p.damage, settings);
          // Hostile/failed bunkers return defensive crimson counter-fire when hit!
          if (target.stats.hp > 0 &&
              target.resourceKind == RtsResourceKind.hostileTarget &&
              target.isFailed &&
              shooter != null &&
              !shooter.isEnemy &&
              projectiles.length < 60 &&
              _rng.nextDouble() < 0.45) {
            projectiles.add(RtsProjectile(
              kind: RtsProjectileKind.tracer,
              x: target.x,
              y: target.y,
              startX: target.x,
              startY: target.y,
              tx: shooter.x + _rng.range(-6, 6),
              ty: shooter.y + _rng.range(-6, 6),
              speed: 2.6,
              color: const Color(0xFFF43F5E),
              damage: 14,
              sourceId: target.id,
              targetId: shooter.id,
            ));
          }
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
