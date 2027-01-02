import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';
import 'battlefield_models.dart';
import 'battlefield_settings.dart';
import 'rts_models.dart';
import 'rts_persistence.dart';
import 'rts_simulation.dart';

/// Structured append-only Red Alert event record emitted by [RtsCommandApi].
class RtsEventRecord {
  const RtsEventRecord({
    required this.seq,
    required this.timestampMs,
    required this.verb,
    required this.summary,
    required this.ok,
    this.entityId,
    this.source = 'api',
    this.payload = const {},
  });

  final int seq;
  final int timestampMs;
  final String verb;
  final String summary;
  final bool ok;
  final String? entityId;
  final String source; // 'ui' | 'api' | 'ai' | 'live'
  final Map<String, dynamic> payload;

  Map<String, dynamic> toJson() => {
        'seq': seq,
        'ts': timestampMs,
        'verb': verb,
        'summary': summary,
        'ok': ok,
        if (entityId != null) 'entityId': entityId,
        'source': source,
      };
}

/// Result returned from executing a command through [RtsCommandApi].
class RtsCommandResult {
  const RtsCommandResult({
    required this.ok,
    required this.verb,
    required this.message,
    this.entityId,
    this.data = const {},
  });

  final bool ok;
  final String verb;
  final String message;
  final String? entityId;
  final Map<String, dynamic> data;

  Map<String, dynamic> toJson() => {
        'ok': ok,
        'verb': verb,
        'message': message,
        if (entityId != null) 'entityId': entityId,
        if (data.isNotEmpty) 'data': data,
      };
}

/// First-class, schema-described **Red Alert Command & Event API**.
///
/// Every controllable action on the battlefield (creating/damaging/repairing/
/// destroying structures, training infantry/armor/harvesters/naval/air units,
/// moving/attacking/harvesting/patrolling/stopping, spawning resources,
/// auto-arranging formations, focusing camera, querying world JSON) is exposed
/// through [execute] / [executeBatch] so both UI controls, automated tests,
/// and external/local LLM directors drive the exact same deterministic core.
class RtsCommandApi {
  RtsCommandApi({
    required this.getWorld,
    required this.sim,
    required this.getSettings,
    required this.persistence,
    this.onFocusCamera,
    this.onSetSessionMode,
    this.onResetLayout,
    this.onSfx,
    this.onEvent,
    this.onWorldMutated,
    this.maxLogEntries = 180,
  });

  final RtsWorld Function() getWorld;
  final RtsSimulation sim;
  final BattlefieldSettings Function() getSettings;
  final RtsPersistence persistence;
  final void Function(double x, double y, {double? zoom})? onFocusCamera;
  final void Function(RtsSessionMode mode)? onSetSessionMode;
  final Future<void> Function()? onResetLayout;
  final void Function(BattleSfxKind kind)? onSfx;
  final void Function(RtsEventRecord record)? onEvent;
  final VoidCallback? onWorldMutated;
  final int maxLogEntries;

  final ListQueue<RtsEventRecord> eventLog = ListQueue<RtsEventRecord>();
  int _seq = 1;
  int _spawnCounter = 1;

  /// Append an external or live-sync event into the unified Red Alert event stream.
  void recordEvent({
    required String verb,
    required String summary,
    bool ok = true,
    String? entityId,
    String source = 'live',
    Map<String, dynamic> payload = const {},
  }) {
    final rec = RtsEventRecord(
      seq: _seq++,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      verb: verb,
      summary: summary,
      ok: ok,
      entityId: entityId,
      source: source,
      payload: payload,
    );
    eventLog.addFirst(rec);
    while (eventLog.length > maxLogEntries) {
      eventLog.removeLast();
    }
    onEvent?.call(rec);
  }

  /// Execute a batch of JSON commands sequentially.
  List<RtsCommandResult> executeBatch(
    List<Map<String, dynamic>> commands, {
    String source = 'api',
  }) {
    return [for (final c in commands) execute(c, source: source)];
  }

  /// Execute a single JSON command on the live unified battlefield.
  RtsCommandResult execute(
    Map<String, dynamic> cmd, {
    String source = 'api',
  }) {
    final verb = (cmd['cmd'] ?? cmd['verb'] ?? cmd['action'] ?? '').toString().trim();
    final world = getWorld();
    final settings = getSettings();
    final scope = RtsPersistence.scopeForWorld(world);

    RtsCommandResult finish(
      bool ok,
      String msg, {
      String? entityId,
      Map<String, dynamic> data = const {},
      BattleSfxKind? sfx,
      bool mutate = false,
    }) {
      recordEvent(
        verb: verb.isEmpty ? 'unknown' : verb,
        summary: msg,
        ok: ok,
        entityId: entityId,
        source: source,
        payload: data,
      );
      if (sfx != null) onSfx?.call(sfx);
      if (mutate) onWorldMutated?.call();
      return RtsCommandResult(
        ok: ok,
        verb: verb,
        message: msg,
        entityId: entityId,
        data: data,
      );
    }

    double numOr(String k, double fallback) {
      final v = cmd[k];
      return v is num ? v.toDouble() : fallback;
    }

    int intOr(String k, int fallback) {
      final v = cmd[k];
      return v is num ? v.toInt() : fallback;
    }

    String strOr(String k, String fallback) {
      final v = cmd[k]?.toString().trim() ?? '';
      return v.isEmpty ? fallback : v;
    }

    switch (verb) {
      case 'build_structure':
        final kind = _parseBuildingKind(strOr('kind', 'barracks'));
        final anchor = _defaultAnchor(world, cmd);
        final pos = _pickBuildSpot(
          world,
          kind,
          anchor.dx,
          anchor.dy,
          explicitX: cmd['x'] is num ? (cmd['x'] as num).toDouble() : null,
          explicitY: cmd['y'] is num ? (cmd['y'] as num).toDouble() : null,
        );
        final id = strOr('id', 'bld:api:${kind.name}:${_spawnCounter++}');
        final label = strOr('label', '${kind.label} #${_spawnCounter - 1}');
        final maxHp = _buildingHp(kind);
        final ent = RtsEntity(
          id: id,
          canonicalKey: 'api:$id',
          category: RtsEntityCategory.building,
          faction: RtsFaction.allied,
          buildingKind: kind,
          label: label,
          subtitle: 'API 建造 · ${kind.label}',
          detail: '通过统一指令接口新建的「${kind.label}」。',
          x: pos.dx,
          y: pos.dy,
          radius: kind == RtsBuildingKind.hqYard ? 40 : (kind == RtsBuildingKind.turret || kind == RtsBuildingKind.samSite ? 21 : 32),
          teamColor: kind.accent,
          isLiveActive: true,
          isCompleted: true,
          spawnOrder: 0,
          showLabel: true,
          labelPriority: 88,
          seed: _spawnCounter * 31,
          deployProgress: 0.15,
          stats: RtsStats(
            hp: maxHp,
            maxHp: maxHp,
            armor: 28,
            attack: kind == RtsBuildingKind.turret
                ? 40
                : (kind == RtsBuildingKind.samSite ? 56 : 0),
            range: kind == RtsBuildingKind.radarDome
                ? 340
                : (kind == RtsBuildingKind.turret
                    ? 240
                    : (kind == RtsBuildingKind.samSite ? 270 : 0)),
            fireRate: kind == RtsBuildingKind.turret
                ? 1.25
                : (kind == RtsBuildingKind.samSite ? 1.45 : 1.0),
            powerDelta: _buildingPowerDelta(kind),
          ),
        );
        world.addEntity(ent);
        world.powerProduced += ent.stats.powerDelta > 0 ? ent.stats.powerDelta : 0;
        world.powerUsed += ent.stats.powerDelta < 0 ? -ent.stats.powerDelta : 0;
        persistence.saveEntity(world, scope, ent, immediate: true);
        sim.spawnEffectRing(ent.x, ent.y, kind.accent, settings, text: '建造完成：${kind.label}');
        return finish(
          true,
          '建造建筑「$label」(${kind.label}) @ (${pos.dx.round()}, ${pos.dy.round()})',
          entityId: id,
          sfx: BattleSfxKind.buildComplete,
          mutate: true,
          data: {'kind': kind.name, 'x': pos.dx, 'y': pos.dy},
        );

      case 'damage_structure':
      case 'damage_unit':
        final ent = _resolveEntity(world, cmd);
        if (ent == null) return finish(false, '未找到目标实体');
        final amt = numOr('amount', 120).clamp(1, 5000);
        var remaining = amt.toDouble();
        var absorbed = 0.0;
        if (ent.stats.shield > 0) {
          absorbed = math.min(ent.stats.shield, remaining);
          ent.stats.shield -= absorbed;
          remaining -= absorbed;
        }
        ent.stats.hp = math.max(0, ent.stats.hp - remaining);
        ent.hitFlash = 0.5;
        ent.lastHitTime = sim.worldTime;
        sim.spawnExplosion(
          ent.x,
          ent.y,
          settings,
          text: absorbed > 0
              ? '-${absorbed.round()}盾 -${remaining.round()}HP'
              : '-${amt.round()} HP',
        );
        if (ent.stats.hp <= 0) {
          ent.stats.shield = 0;
          world.removeEntity(ent.id);
          return finish(
            true,
            '目标「${ent.label}」被摧毁（-$amt HP）',
            entityId: ent.id,
            sfx: BattleSfxKind.error,
            mutate: true,
            data: {'destroyed': true, 'hp': 0, 'shieldAbsorbed': absorbed},
          );
        }
        persistence.saveEntity(world, scope, ent);
        return finish(
          true,
          '破坏「${ent.label}」-$amt（护盾抵消 ${absorbed.round()}，剩余 ${ent.stats.hp.round()}/${ent.stats.maxHp.round()}）',
          entityId: ent.id,
          sfx: BattleSfxKind.sword,
          mutate: true,
          data: {'destroyed': false, 'hp': ent.stats.hp, 'shieldAbsorbed': absorbed},
        );

      case 'repair_structure':
      case 'repair_unit':
        final ent = _resolveEntity(world, cmd);
        if (ent == null) return finish(false, '未找到目标实体');
        final amt = numOr('amount', ent.stats.maxHp).clamp(1, ent.stats.maxHp);
        ent.stats.hp = math.min(ent.stats.maxHp, ent.stats.hp + amt);
        if (ent.stats.hp >= ent.stats.maxHp) {
          ent.isFailed = false;
          ent.stats.buildProgress = 1.0;
        }
        sim.spawnEffectRing(ent.x, ent.y, const Color(0xFF4ADE80), settings, text: '已抢修');
        persistence.saveEntity(world, scope, ent);
        return finish(
          true,
          '维修「${ent.label}」至 ${ent.stats.hp.round()}/${ent.stats.maxHp.round()} HP',
          entityId: ent.id,
          sfx: BattleSfxKind.hammer,
          mutate: true,
        );

      case 'destroy_structure':
      case 'destroy_unit':
        final ent = _resolveEntity(world, cmd);
        if (ent == null) return finish(false, '未找到要销毁的实体');
        final label = ent.label;
        sim.spawnExplosion(ent.x, ent.y, settings, text: '已销毁');
        world.removeEntity(ent.id);
        return finish(
          true,
          '已销毁「$label」',
          entityId: ent.id,
          sfx: BattleSfxKind.error,
          mutate: true,
        );

      case 'train_unit':
        final kind = _parseUnitKind(strOr('kind', 'tank'));
        final count = intOr('count', 1).clamp(1, 12);
        String? lastId;
        for (var i = 0; i < count; i++) {
          final anchor = _defaultAnchorForUnit(world, kind, cmd);
          final rally = Offset(
            ((cmd['x'] is num ? (cmd['x'] as num).toDouble() : anchor.dx) + (i % 4) * 34.0)
                .clamp(world.bounds.left + 32, world.bounds.right - 32),
            ((cmd['y'] is num ? (cmd['y'] as num).toDouble() : anchor.dy) + (i ~/ 4) * 34.0)
                .clamp(world.bounds.top + 32, world.bounds.bottom - 32),
          );
          // Roll/fly/sail OUT from the factory/dock/helipad bay smoothly (NO instant pop-in!)
          final spawnStart = Offset(
            (anchor.dx - (kind.isAir ? 48 : 26)).clamp(world.bounds.left + 24, world.bounds.right - 24),
            (anchor.dy - (kind.isAir ? 36 : 0)).clamp(world.bounds.top + 24, world.bounds.bottom - 24),
          );
          final rollHeading = math.atan2(rally.dy - spawnStart.dy, rally.dx - spawnStart.dx);
          final id = 'unit:api:${kind.name}:${_spawnCounter++}';
          final label = count == 1
              ? strOr('label', '${kind.label} #${_spawnCounter - 1}')
              : '${strOr('label', kind.label)} #${i + 1}';
          final hp = _unitHp(kind);
          final ent = RtsEntity(
            id: id,
            canonicalKey: 'api:$id',
            category: RtsEntityCategory.unit,
            faction: RtsFaction.allied,
            unitKind: kind,
            label: label,
            subtitle: 'API 编队 · ${kind.label}',
            detail: '通过统一指令接口训练/生产的「${kind.label}」（从设施出口平滑驶出集结）。',
            x: spawnStart.dx,
            y: spawnStart.dy,
            heading: rollHeading,
            turretAngle: rollHeading,
            radius: kind == RtsUnitKind.destroyer || kind == RtsUnitKind.apocalypse ? 19 : 15,
            teamColor: kind.accent,
            order: kind == RtsUnitKind.harvester
                ? RtsOrderKind.harvest
                : (kind.isNaval || kind.isAir ? RtsOrderKind.patrol : RtsOrderKind.move),
            defaultOrder: kind == RtsUnitKind.harvester
                ? RtsOrderKind.harvest
                : (kind.isNaval || kind.isAir ? RtsOrderKind.patrol : RtsOrderKind.idle),
            goalX: rally.dx,
            goalY: rally.dy,
            patrolCenterX: rally.dx,
            patrolCenterY: rally.dy,
            targetEntityId: kind == RtsUnitKind.harvester
                ? world.resources
                    .where((r) =>
                        r.resourceKind == RtsResourceKind.oreIntermediate ||
                        r.resourceKind == RtsResourceKind.gemFinal)
                    .map((r) => r.id)
                    .firstOrNull
                : null,
            homeEntityId: kind == RtsUnitKind.harvester
                ? world.buildings
                    .where((b) => b.buildingKind == RtsBuildingKind.refinery)
                    .map((b) => b.id)
                    .firstOrNull
                : null,
            isLiveActive: true,
            isCompleted: true,
            deployProgress: 0.15,
            squadSize: kind == RtsUnitKind.infantry ? intOr('squadSize', 4).clamp(1, 5) : 1,
            showLabel: true,
            labelPriority: 84,
            seed: _spawnCounter * 17,
            stats: RtsStats(
              hp: hp,
              maxHp: hp,
              armor: kind == RtsUnitKind.apocalypse || kind == RtsUnitKind.destroyer ? 32 : 16,
              attack: kind == RtsUnitKind.harvester || kind == RtsUnitKind.engineer ? 0 : (kind == RtsUnitKind.apocalypse || kind == RtsUnitKind.destroyer ? 68 : 34),
              range: kind == RtsUnitKind.artillery || kind == RtsUnitKind.destroyer ? 300 : (kind.isAir ? 185 : 155),
              speed: kind.isAir ? 115 : (kind.isNaval ? 58 : (kind == RtsUnitKind.infantry ? 46 : 68)),
              maxCargo: kind == RtsUnitKind.harvester ? 180 : 0,
              fireRate: kind == RtsUnitKind.artillery ? 2.2 : 1.25,
            ),
          );
          world.addEntity(ent);
          persistence.saveEntity(world, scope, ent, immediate: i == count - 1);
          sim.spawnEffectRing(ent.x, ent.y, kind.accent, settings, text: '单位就绪：${kind.label}');
          lastId = id;
        }
        return finish(
          true,
          '生产 $count 个「${kind.label}」单位已投入战场',
          entityId: lastId,
          sfx: BattleSfxKind.confirm,
          mutate: true,
          data: {'kind': kind.name, 'count': count},
        );

      case 'move_unit':
        final unit = _resolveEntity(world, cmd);
        if (unit == null || !unit.isUnit) {
          return finish(false, '未找到可移动单位');
        }
        final tx = numOr('x', unit.x + 120);
        final ty = numOr('y', unit.y);
        sim.issueMoveOrder(unit, tx, ty, world.bounds, world: world);
        return finish(
          true,
          '调度「${unit.label}」机动至 (${tx.round()}, ${ty.round()})',
          entityId: unit.id,
          sfx: BattleSfxKind.orderMove,
          mutate: true,
        );

      case 'attack_target':
        final unit = _resolveEntity(world, cmd);
        final target = cmd['targetId'] != null
            ? world.entityById(cmd['targetId'].toString())
            : (unit != null
                ? (world.nearestMatching(
                      unit.x,
                      unit.y,
                      (e) => e.isEnemy && e.stats.hp > 0,
                      maxDist: 2400,
                    ) ??
                    world.resources
                        .where((r) => r.resourceKind == RtsResourceKind.hostileTarget)
                        .firstOrNull)
                : world.resources
                    .where((r) => r.resourceKind == RtsResourceKind.hostileTarget)
                    .firstOrNull);
        if (unit == null || !unit.isUnit) {
          return finish(false, '未找到攻击单位');
        }
        if (target == null) return finish(false, '未找到攻击目标');
        if (!RtsSimulation.canDamageTarget(unit, target)) {
          return finish(false, '禁止攻击友军或非敌对资源节点');
        }
        sim.issueTargetOrder(unit, target, world: world);
        unit.order = RtsOrderKind.attack;
        unit.isPlayerOrdered = true;
        return finish(
          true,
          '指令「${unit.label}」锁定攻击「${target.label}」',
          entityId: unit.id,
          sfx: BattleSfxKind.sword,
          mutate: true,
          data: {'targetId': target.id},
        );

      case 'harvest_resource':
        final unit = _resolveEntity(world, cmd);
        final target = cmd['targetId'] != null
            ? world.entityById(cmd['targetId'].toString())
            : world.resources
                .where((r) =>
                    r.resourceKind == RtsResourceKind.oreIntermediate ||
                    r.resourceKind == RtsResourceKind.gemFinal)
                .firstOrNull;
        if (unit == null || !unit.isUnit || target == null) {
          return finish(false, '采矿单位或矿脉不存在');
        }
        sim.issueTargetOrder(unit, target);
        unit.order = RtsOrderKind.harvest;
        unit.isPlayerOrdered = true;
        return finish(
          true,
          '派遣「${unit.label}」采集「${target.label}」',
          entityId: unit.id,
          sfx: BattleSfxKind.oreDump,
          mutate: true,
        );

      case 'stop_unit':
        if (cmd['all'] == true || cmd['entityId'] == null) {
          for (final u in world.units) {
            if (u.isEnemy) continue;
            u.order = RtsOrderKind.idle;
            u.isPlayerOrdered = false;
            u.isLiveActive = false;
          }
          return finish(true, '我方全军已停火待命', sfx: BattleSfxKind.tap, mutate: true);
        }
        final unit = _resolveEntity(world, cmd);
        if (unit == null) return finish(false, '未找到单位');
        unit.order = RtsOrderKind.idle;
        unit.isPlayerOrdered = false;
        return finish(true, '「${unit.label}」已停止行动', entityId: unit.id, mutate: true);

      case 'spawn_enemy':
        final rawKind = strOr('kind', 'tank').toLowerCase();
        final explicitX = cmd['x'] is num ? (cmd['x'] as num).toDouble() : null;
        final explicitY = cmd['y'] is num ? (cmd['y'] as num).toDouble() : null;
        if (rawKind == 'bunker' || rawKind == 'turret' || rawKind == 'enemybunker') {
          final anchor = _defaultAnchor(world, cmd);
          final x = (explicitX ?? anchor.dx + 220)
              .clamp(world.bounds.left + 44, world.bounds.right - 44);
          final y = (explicitY ?? anchor.dy)
              .clamp(world.bounds.top + 44, world.bounds.bottom - 44);
          final id = 'bld:enemy:bunker:${_spawnCounter++}';
          final label = strOr('label', '敌方磁暴堡 #${_spawnCounter - 1}');
        final ent = RtsEntity(
            id: id,
            canonicalKey: 'enemy:$id',
            category: RtsEntityCategory.building,
            faction: RtsFaction.enemy,
            buildingKind: RtsBuildingKind.turret,
            label: label,
            subtitle: '敌方防御工事 · 会主动还击',
            detail: '敌方磁暴防御堡，可被我方炮火摧毁并奖励经费与经验。',
            x: x,
            y: y,
            radius: 23,
            teamColor: const Color(0xFFF43F5E),
            isLiveActive: true,
            isCompleted: false,
            deployProgress: 0.15,
            showLabel: true,
            labelPriority: 88,
            seed: _spawnCounter * 23,
            stats: RtsStats(
              hp: 420,
              maxHp: 420,
              armor: 24,
              shield: 60,
              maxShield: 60,
              attack: 26,
              range: 250,
              fireRate: 1.4,
            ),
          );
          world.addEntity(ent);
          sim.spawnEffectRing(x, y, const Color(0xFFF43F5E), settings, text: '敌方堡垒出现！');
          return finish(
            true,
            '投放敌方建筑「$label」',
            entityId: id,
            sfx: BattleSfxKind.alert,
            mutate: true,
          );
        }
        final unitKind = _parseUnitKind(rawKind);
        final count = intOr('count', 1).clamp(1, 8);
        String? lastEnemyId;
        for (var i = 0; i < count; i++) {
          final enemy = sim.spawnEnemyUnit(
            world,
            kind: unitKind,
            x: explicitX != null ? explicitX + (i % 3) * 30.0 : null,
            y: explicitY != null ? explicitY + (i ~/ 3) * 30.0 : null,
            label: cmd['label']?.toString(),
            ttlSeconds: cmd['ttl'] is num ? (cmd['ttl'] as num).toDouble() : null,
            settings: settings,
          );
          lastEnemyId = enemy.id;
        }
        return finish(
          true,
          '投放 $count 个敌军「${unitKind.label}」进入交战',
          entityId: lastEnemyId,
          sfx: BattleSfxKind.alert,
          mutate: true,
          data: {'kind': unitKind.name, 'count': count},
        );

      case 'spawn_resource':
        final kind = _parseResourceKind(strOr('kind', 'hostileTarget'));
        final anchor = _defaultAnchor(world, cmd);
        final x = cmd['x'] is num ? (cmd['x'] as num).toDouble() : anchor.dx + 220;
        final y = cmd['y'] is num ? (cmd['y'] as num).toDouble() : anchor.dy;
        final id = 'res:api:${kind.name}:${_spawnCounter++}';
        final label = strOr('label', '${kind.label} #${_spawnCounter - 1}');
        final ent = RtsEntity(
          id: id,
          canonicalKey: 'api:$id',
          category: RtsEntityCategory.resource,
          faction: kind == RtsResourceKind.hostileTarget ? RtsFaction.objective : RtsFaction.neutral,
          resourceKind: kind,
          label: label,
          subtitle: 'API 投放 · ${kind.label}',
          x: x.clamp(world.bounds.left + 40, world.bounds.right - 40),
          y: y.clamp(world.bounds.top + 40, world.bounds.bottom - 40),
          radius: 26,
          teamColor: kind.accent,
          isLiveActive: kind == RtsResourceKind.hostileTarget,
          showLabel: true,
          labelPriority: 88,
          stats: RtsStats(hp: 600, maxHp: 600, cargo: 450, maxCargo: 450),
        );
        world.addEntity(ent);
        persistence.saveEntity(world, scope, ent, immediate: true);
        sim.spawnEffectRing(ent.x, ent.y, kind.accent, settings, text: '投放：${kind.label}');
        return finish(
          true,
          '投放「$label」(${kind.label})',
          entityId: id,
          sfx: BattleSfxKind.radarPing,
          mutate: true,
        );

      case 'arrange_formation':
        final presetName = strOr('preset', 'perimeter');
        if (presetName == 'reset') {
          onResetLayout?.call();
          return finish(true, '已还原默认布局', sfx: BattleSfxKind.switchMode, mutate: true);
        }
        final preset = presetName == 'parade'
            ? RtsFormationPreset.parade
            : RtsFormationPreset.perimeter;
        RtsPersistence.applyAutoFormation(world, preset, animate: true);
        persistence.saveWorld(world, scope);
        return finish(
          true,
          '已执行自动布阵「${preset.label}」并持久保存',
          sfx: BattleSfxKind.confirm,
          mutate: true,
        );

      case 'focus_camera':
        final ent = _resolveEntity(world, cmd);
        final fx = ent?.x ?? numOr('x', world.bounds.center.dx);
        final fy = ent?.y ?? numOr('y', world.bounds.center.dy);
        final zoom = cmd['zoom'] is num ? (cmd['zoom'] as num).toDouble() : null;
        onFocusCamera?.call(fx, fy, zoom: zoom);
        return finish(
          true,
          '镜头聚焦 (${fx.round()}, ${fy.round()})',
          entityId: ent?.id,
          sfx: BattleSfxKind.tap,
        );

      case 'rename_entity':
        final ent = _resolveEntity(world, cmd);
        final nextName = strOr('label', '');
        if (ent == null || nextName.isEmpty) {
          return finish(false, 'rename_entity 需要 entityId 和 label');
        }
        // Create replacement preserving EVERY dynamic & identity field (final label field)
        final updated = RtsEntity(
          id: ent.id,
          canonicalKey: ent.canonicalKey,
          category: ent.category,
          faction: ent.faction,
          label: nextName,
          subtitle: ent.subtitle,
          detail: ent.detail,
          x: ent.x,
          y: ent.y,
          radius: ent.radius,
          teamColor: ent.teamColor,
          stats: ent.stats,
          buildingKind: ent.buildingKind,
          unitKind: ent.unitKind,
          resourceKind: ent.resourceKind,
          sourceId: ent.sourceId,
          heading: ent.heading,
          turretAngle: ent.turretAngle,
          order: ent.order,
          defaultOrder: ent.defaultOrder,
          targetEntityId: ent.targetEntityId,
          homeEntityId: ent.homeEntityId,
          goalX: ent.goalX,
          goalY: ent.goalY,
          patrolCenterX: ent.patrolCenterX,
          patrolCenterY: ent.patrolCenterY,
          patrolRadius: ent.patrolRadius,
          isLiveActive: ent.isLiveActive,
          isCompleted: ent.isCompleted,
          isFailed: ent.isFailed,
          isPlayerOrdered: ent.isPlayerOrdered,
          stackCount: ent.stackCount,
          spawnOrder: ent.spawnOrder,
          pinned: ent.pinned,
          unread: ent.unread,
          hasPendingPrompt: ent.hasPendingPrompt,
          isFinal: ent.isFinal,
          showLabel: ent.showLabel,
          labelPriority: ent.labelPriority,
          seed: ent.seed,
          armyRef: ent.armyRef,
          townRef: ent.townRef,
          artifactRef: ent.artifactRef,
          opRef: ent.opRef,
          squadSize: ent.squadSize,
          hasSavedPose: ent.hasSavedPose,
          ttlSeconds: ent.ttlSeconds,
          isEphemeral: ent.isEphemeral,
          deployProgress: ent.deployProgress,
        )
          ..vx = ent.vx
          ..vy = ent.vy
          ..cooldown = ent.cooldown
          ..hitFlash = ent.hitFlash
          ..lastHitTime = ent.lastHitTime
          ..recoil = ent.recoil
          ..animPhase = ent.animPhase
          ..orbitAngle = ent.orbitAngle
          ..trailTimer = ent.trailTimer
          ..smokeTimer = ent.smokeTimer
          ..ageSeconds = ent.ageSeconds
          ..isRetreating = ent.isRetreating
          ..retreatElapsed = ent.retreatElapsed
          ..deathTimer = ent.deathTimer;
        world.addEntity(updated);
        return finish(true, '已重命名为「$nextName」', entityId: updated.id, mutate: true);

      case 'set_session_mode':
        final mode = strOr('mode', 'live') == 'replay'
            ? RtsSessionMode.replay
            : RtsSessionMode.live;
        onSetSessionMode?.call(mode);
        return finish(true, '切换时钟模式：${mode.label}', sfx: BattleSfxKind.switchMode);

      case 'query_state':
        final summary = queryWorldSummary();
        return finish(true, '已返回战场状态快照', data: summary);

      default:
        return finish(false, '未知指令 verb=$verb');
    }
  }

  /// Compact JSON snapshot of the battlefield tailored for LLM / MCP tools.
  Map<String, dynamic> queryWorldSummary() {
    final w = getWorld();
    if (w.spatialDirty) w.rebuildSpatial();
    final byBuilding = <String, int>{};
    for (final b in w.buildings) {
      final k = b.buildingKind?.name ?? 'hq';
      byBuilding[k] = (byBuilding[k] ?? 0) + 1;
    }
    final byUnit = <String, int>{};
    for (final u in w.units) {
      final k = u.unitKind?.name ?? 'tank';
      byUnit[k] = (byUnit[k] ?? 0) + 1;
    }
    return {
      'title': w.title,
      'bounds': {'w': w.bounds.width.round(), 'h': w.bounds.height.round()},
      'liveState': w.liveState.name,
      'credits': w.credits,
      'power': {'produced': w.powerProduced, 'used': w.powerUsed, 'low': w.isLowPower},
      'projects': w.totalProjectCount,
      'legions': w.totalLegionCount,
      'activeRunning': w.activeRunningCount,
      'failed': w.failedCount,
      'buildings': byBuilding,
      'units': byUnit,
      'resources': w.resources.length,
      'enemyCount': w.enemyCount,
      'sharedFileCount': w.sharedFileCount,
      'dyingCount': w.allEntities.where((e) => e.isDying).length,
      'recentEvents': eventLog.take(8).map((e) => e.toJson()).toList(),
    };
  }

  /// Machine-readable JSON Schema catalog for LLM function calling / MCP tools.
  static List<Map<String, dynamic>> schema() => const [
        {
          'cmd': 'build_structure',
          'desc': '建造红警建筑（支持海军船坞、作战实验室、战车工厂等）',
          'params': {
            'kind': 'hqYard|powerPlant|radarDome|battleLab|warFactory|barracks|refinery|navalYard|helipad|turret|samSite',
            'x': 'number?',
            'y': 'number?',
            'label': 'string?',
          },
        },
        {
          'cmd': 'damage_structure',
          'desc': '对建筑造成破坏（<=0 HP 时爆炸销毁）',
          'params': {'entityId': 'string', 'amount': 'number'},
        },
        {
          'cmd': 'repair_structure',
          'desc': '维修受损建筑或单位',
          'params': {'entityId': 'string', 'amount': 'number?'},
        },
        {
          'cmd': 'destroy_structure',
          'desc': '直接摧毁并移除指定建筑',
          'params': {'entityId': 'string'},
        },
        {
          'cmd': 'train_unit',
          'desc': '造兵/战车/采矿车/海军舰艇/空军飞行器',
          'params': {
            'kind': 'infantry|engineer|tank|apocalypse|artillery|samVehicle|harvester|destroyer|submarine|chopper|drone',
            'count': 'int 1..12?',
            'x': 'number?',
            'y': 'number?',
            'label': 'string?',
          },
        },
        {
          'cmd': 'move_unit',
          'desc': '调度单位移动到指定大地图坐标',
          'params': {'entityId': 'string', 'x': 'number', 'y': 'number'},
        },
        {
          'cmd': 'attack_target',
          'desc': '命令单位锁定攻击目标（默认锁定红色靶堡）',
          'params': {'entityId': 'string', 'targetId': 'string?'},
        },
        {
          'cmd': 'harvest_resource',
          'desc': '派遣采矿车前往矿脉采集',
          'params': {'entityId': 'string', 'targetId': 'string?'},
        },
        {
          'cmd': 'stop_unit',
          'desc': '停止指定单位或全军停火',
          'params': {'entityId': 'string?', 'all': 'bool?'},
        },
        {
          'cmd': 'destroy_unit',
          'desc': '销毁指定单位',
          'params': {'entityId': 'string'},
        },
        {
          'cmd': 'spawn_enemy',
          'desc': '投放真实敌军单位或敌方磁暴堡（会主动与我方炮塔/部队交战）',
          'params': {
            'kind': 'tank|apocalypse|drone|infantry|bunker',
            'count': 'int 1..8?',
            'x': 'number?',
            'y': 'number?',
            'ttl': 'number?',
            'label': 'string?',
          },
        },
        {
          'cmd': 'spawn_resource',
          'desc': '在大地图投放矿脉/金矿/情报信标/施工点/红色靶堡',
          'params': {
            'kind': 'oreIntermediate|gemFinal|intelBeacon|constructionSite|hostileTarget',
            'x': 'number?',
            'y': 'number?',
            'label': 'string?',
          },
        },
        {
          'cmd': 'arrange_formation',
          'desc': '自动布阵并持久化保存',
          'params': {'preset': 'perimeter|parade|reset'},
        },
        {
          'cmd': 'focus_camera',
          'desc': '镜头平滑飞行到指定实体或坐标',
          'params': {'entityId': 'string?', 'x': 'number?', 'y': 'number?', 'zoom': 'number?'},
        },
        {
          'cmd': 'rename_entity',
          'desc': '重命名实体',
          'params': {'entityId': 'string', 'label': 'string'},
        },
        {
          'cmd': 'set_session_mode',
          'desc': '切换实时/回放时钟模式',
          'params': {'mode': 'live|replay'},
        },
        {
          'cmd': 'query_state',
          'desc': '查询当前大地图状态摘要 JSON',
          'params': {},
        },
      ];

  RtsEntity? _resolveEntity(RtsWorld world, Map<String, dynamic> cmd) {
    final id = cmd['entityId']?.toString();
    if (id != null && id.isNotEmpty) {
      final hit = world.entityById(id);
      if (hit != null) return hit;
    }
    final label = cmd['label']?.toString();
    if (label != null && label.isNotEmpty) {
      return world.allEntities
          .where((e) => e.label.contains(label))
          .firstOrNull;
    }
    return null;
  }

  Offset _defaultAnchor(RtsWorld world, Map<String, dynamic> cmd) {
    final hq = world.buildings
            .where((b) => b.buildingKind == RtsBuildingKind.hqYard)
            .firstOrNull ??
        world.buildings.firstOrNull;
    return hq != null ? Offset(hq.x + 120, hq.y) : world.bounds.center;
  }

  Offset _pickBuildSpot(
    RtsWorld world,
    RtsBuildingKind kind,
    double ax,
    double ay, {
    double? explicitX,
    double? explicitY,
  }) {
    if (explicitX != null && explicitY != null) {
      return Offset(
        explicitX.clamp(world.bounds.left + 48, world.bounds.right - 48),
        explicitY.clamp(world.bounds.top + 48, world.bounds.bottom - 48),
      );
    }
    if (kind == RtsBuildingKind.navalYard && world.waterBodies.isNotEmpty) {
      final w = world.waterBodies.first;
      return Offset(w.center.dx, w.center.dy);
    }
    final angle = (_spawnCounter * 0.85) % (math.pi * 2);
    return Offset(
      (ax + math.cos(angle) * 145).clamp(world.bounds.left + 48, world.bounds.right - 48),
      (ay + math.sin(angle) * 125).clamp(world.bounds.top + 48, world.bounds.bottom - 48),
    );
  }

  Offset _defaultAnchorForUnit(
    RtsWorld world,
    RtsUnitKind kind,
    Map<String, dynamic> cmd,
  ) {
    if (kind.isNaval) {
      final ny = world.buildings
          .where((b) => b.buildingKind == RtsBuildingKind.navalYard)
          .firstOrNull;
      if (ny != null) return Offset(ny.x + 56, ny.y + 18);
      if (world.waterBodies.isNotEmpty) return world.waterBodies.first.center;
    }
    if (kind.isAir) {
      final hp = world.buildings
          .where((b) => b.buildingKind == RtsBuildingKind.helipad)
          .firstOrNull;
      if (hp != null) return Offset(hp.x + 42, hp.y - 24);
    }
    if (kind == RtsUnitKind.harvester) {
      final rf = world.buildings
          .where((b) => b.buildingKind == RtsBuildingKind.refinery)
          .firstOrNull;
      if (rf != null) return Offset(rf.x + 68, rf.y + 20);
    }
    final wf = world.buildings
        .where((b) => b.buildingKind == RtsBuildingKind.warFactory)
        .firstOrNull;
    if (wf != null) return Offset(wf.x + 76, wf.y + 18);
    return _defaultAnchor(world, cmd);
  }

  static RtsBuildingKind _parseBuildingKind(String raw) {
    final k = raw.toLowerCase();
    for (final b in RtsBuildingKind.values) {
      if (b.name.toLowerCase() == k || b.label == raw) return b;
    }
    if (k.contains('hq') || k.contains('yard') || k.contains('基地')) {
      return RtsBuildingKind.hqYard;
    }
    if (k.contains('naval') || k.contains('ship') || k.contains('船')) {
      return RtsBuildingKind.navalYard;
    }
    if (k.contains('lab') || k.contains('实验')) return RtsBuildingKind.battleLab;
    if (k.contains('power') || k.contains('电')) return RtsBuildingKind.powerPlant;
    if (k.contains('radar') || k.contains('雷达')) return RtsBuildingKind.radarDome;
    if (k.contains('factory') || k.contains('战车')) return RtsBuildingKind.warFactory;
    if (k.contains('refin') || k.contains('矿')) return RtsBuildingKind.refinery;
    if (k.contains('heli') || k.contains('机场') || k.contains('停机')) {
      return RtsBuildingKind.helipad;
    }
    if (k.contains('turret') || k.contains('炮')) return RtsBuildingKind.turret;
    if (k.contains('sam') || k.contains('防空')) return RtsBuildingKind.samSite;
    return RtsBuildingKind.barracks;
  }

  static RtsUnitKind _parseUnitKind(String raw) {
    final k = raw.toLowerCase();
    for (final u in RtsUnitKind.values) {
      if (u.name.toLowerCase() == k || u.label == raw) return u;
    }
    if (k.contains('apoc') || k.contains('天启')) return RtsUnitKind.apocalypse;
    if (k.contains('destr') || k.contains('驱逐') || k.contains('海军') || k.contains('舰')) {
      return RtsUnitKind.destroyer;
    }
    if (k.contains('sub') || k.contains('潜艇')) return RtsUnitKind.submarine;
    if (k.contains('chop') || k.contains('直升') || k.contains('空军')) {
      return RtsUnitKind.chopper;
    }
    if (k.contains('drone') || k.contains('飞行') || k.contains('无人') || k.contains('侦察')) {
      return RtsUnitKind.drone;
    }
    if (k.contains('harv') || k.contains('采矿') || k.contains('矿车')) {
      return RtsUnitKind.harvester;
    }
    if (k.contains('artil') || k.contains('v3') || k.contains('火箭') || k.contains('炮车') || k.contains('火炮') || k.contains('榴弹')) {
      return RtsUnitKind.artillery;
    }
    if (k.contains('sam') || k.contains('防空车') || k.contains('防空')) return RtsUnitKind.samVehicle;
    if (k.contains('eng') || k.contains('工程')) return RtsUnitKind.engineer;
    if (k.contains('inf') || k.contains('步兵') || k.contains('兵')) {
      return RtsUnitKind.infantry;
    }
    return RtsUnitKind.tank;
  }

  static RtsResourceKind _parseResourceKind(String raw) {
    final k = raw.toLowerCase();
    for (final r in RtsResourceKind.values) {
      if (r.name.toLowerCase() == k || r.label == raw) return r;
    }
    if (k.contains('gem') || k.contains('金')) return RtsResourceKind.gemFinal;
    if (k.contains('ore') || k.contains('矿')) return RtsResourceKind.oreIntermediate;
    if (k.contains('intel') || k.contains('情报')) return RtsResourceKind.intelBeacon;
    if (k.contains('site') || k.contains('施工')) return RtsResourceKind.constructionSite;
    return RtsResourceKind.hostileTarget;
  }

  static int _buildingPowerDelta(RtsBuildingKind k) => switch (k) {
        RtsBuildingKind.hqYard => 80,
        RtsBuildingKind.powerPlant => 160,
        RtsBuildingKind.battleLab => -40,
        RtsBuildingKind.warFactory => -35,
        RtsBuildingKind.refinery || RtsBuildingKind.navalYard => -30,
        RtsBuildingKind.radarDome => -25,
        RtsBuildingKind.barracks || RtsBuildingKind.helipad => -20,
        RtsBuildingKind.samSite => -18,
        RtsBuildingKind.turret => -15,
        RtsBuildingKind.monument => 0,
      };

  static double _buildingHp(RtsBuildingKind k) => switch (k) {
        RtsBuildingKind.hqYard => 1200,
        RtsBuildingKind.warFactory || RtsBuildingKind.navalYard => 850,
        RtsBuildingKind.refinery => 760,
        RtsBuildingKind.battleLab => 620,
        _ => 500,
      };

  static double _unitHp(RtsUnitKind k) => switch (k) {
        RtsUnitKind.apocalypse || RtsUnitKind.destroyer => 620,
        RtsUnitKind.mcv || RtsUnitKind.submarine => 460,
        RtsUnitKind.tank || RtsUnitKind.harvester => 340,
        RtsUnitKind.artillery || RtsUnitKind.chopper => 260,
        _ => 160,
      };
}
