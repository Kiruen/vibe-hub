import 'dart:math' as math;
import 'dart:ui';
import '../models/codex_models.dart';
import 'battlefield_artifacts.dart';
import 'battlefield_mapper.dart';
import 'battlefield_models.dart';
import 'rts_models.dart';

/// Deterministic PRNG for organic open-map Red Alert placement.
class _RtsRng {
  _RtsRng(int seed) : _s = (seed ^ 0x5f3759df) & 0xffffffff;
  int _s;

  double next() {
    _s = (_s + 0x6d2b79f5) & 0xffffffff;
    var t = _s;
    t = (((t ^ (t >> 15)) * (t | 1)) & 0xffffffff);
    t = (t ^ (t + (((t ^ (t >> 7)) * (t | 61)) & 0xffffffff))) & 0xffffffff;
    return ((t ^ (t >> 14)) & 0x7fffffff) / 0x7fffffff;
  }

  double range(double a, double b) => a + (b - a) * next();
  int nextInt(int max) => max <= 0 ? 0 : (next() * max).floor().clamp(0, max - 1);
}

/// Compiles VibeHub domain state into a unified **Command & Conquer: Red Alert**
/// open-map RTS world for BOTH single-conversation Skirmish and global Theater.
class RtsBuilder {
  /// Build a rich, open-terrain 1800×1200 Red Alert RTS skirmish map for ONE
  /// conversation — zero boxed zone panels, zero static flowchart arrows!
  static RtsWorld buildSkirmish({
    required BattleArmy army,
    required ThreadSnapshotData? snapshot,
    List<({String label, ThreadSnapshotData snapshot})> childSnapshots =
        const [],
    BattleArenaSnapshot? prebuiltArena,
  }) {
    final arena = prebuiltArena ??
        BattlefieldArtifacts.buildArena(
          army: army,
          snapshot: snapshot,
          childSnapshots: childSnapshots,
        );

    const bounds = Rect.fromLTWH(0, 0, 1800, 1200);
    final rng = _RtsRng(stableHash32('skirmish::${army.key}'));
    final sum = arena.summary;
    final buildings = <RtsEntity>[];
    final units = <RtsEntity>[];
    final resources = <RtsEntity>[];
    final orePatches = <RtsOrePatch>[];
    final roads = <RtsRoad>[];
    final waterBodies = <RtsWaterBody>[];
    final ridges = <RtsRidge>[];
    final trees = <RtsTreeProp>[];

    // ---- 1. Organic Open-Map Base Pad (West / South-West) ----
    const baseRect = Rect.fromLTWH(130, 410, 490, 460);
    final basePads = <RtsBasePad>[
      RtsBasePad(
        rect: baseRect,
        accent: army.hostColor,
        biome: BiomeType.oliveBase,
        label: '${army.projectLabel} 前进基地',
        online: army.stance != ArmyStance.offline,
      ),
    ];

    final maxHpBase = 900.0 + army.powerLevel * 300.0 + army.cachedTurns * 15.0;
    final hqId = 'bld:hq';
    final refineryId = 'bld:refinery';
    final radarId = 'bld:radar';
    final factoryId = 'bld:factory';
    final barracksId = 'bld:barracks';
    final helipadId = 'bld:helipad';

    final ctxUsed = army.cachedContextPct.clamp(5, 99);
    final powerProduced = 160 + (100 - ctxUsed) * 2 + (army.pinned ? 60 : 0);
    final powerUsed = 80 + sum.cmdOps * 4 + sum.writeOps * 3 + ctxUsed;

    // Main Construction Yard / HQ
    buildings.add(RtsEntity(
      id: hqId,
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.hqYard,
      label: army.title,
      subtitle: '${army.projectLabel} · ${army.hostLabel}',
      detail: '指挥中心：对话「${army.rawTitle}」\n轮次 ${army.cachedTurns} · 工具 ${army.cachedTools} · diff +${army.cachedDiffAdd}/-${army.cachedDiffDel}',
      x: 270,
      y: 620,
      radius: 44,
      teamColor: army.hostColor,
      active: army.isActiveVisual,
      pinned: army.pinned,
      hasPendingPrompt: army.hasPendingPrompt,
      showLabel: true,
      labelPriority: 100,
      armyRef: army,
      seed: army.seed,
      stats: RtsStats(
        hp: maxHpBase,
        maxHp: maxHpBase,
        armor: 45,
        attack: 0,
        powerDelta: 40,
        rank: (army.powerLevel - 1).clamp(0, 3),
        kills: army.cachedTools + army.cachedTurns,
        additions: army.cachedDiffAdd,
        deletions: army.cachedDiffDel,
      ),
    ));

    // Power Plant
    buildings.add(RtsEntity(
      id: 'bld:power',
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.powerPlant,
      label: '发电厂',
      subtitle: '上下文负载 $ctxUsed%',
      detail: '提供基地电力，映射当前对话上下文剩余容量。',
      x: 195,
      y: 505,
      radius: 30,
      teamColor: army.hostColor,
      active: true,
      showLabel: false,
      stats: RtsStats(
        hp: 520,
        maxHp: 520,
        armor: 22,
        powerDelta: powerProduced,
        kills: ctxUsed,
      ),
    ));

    // Radar Dome (Reasoning / Thinking Ops)
    buildings.add(RtsEntity(
      id: radarId,
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.radarDome,
      label: '雷达站',
      subtitle: '推演 ${sum.reasoningOps} 次',
      detail: '持续扫描全图情报与侦察信标，映射模型思考与检索推演。',
      x: 345,
      y: 485,
      radius: 30,
      teamColor: army.hostColor,
      active: army.isFighting || sum.reasoningOps > 0,
      showLabel: true,
      labelPriority: 70,
      stats: RtsStats(
        hp: 480,
        maxHp: 480,
        armor: 20,
        range: 340,
        powerDelta: -30,
        kills: sum.reasoningOps,
      ),
    ));

    // Ore Refinery (Intermediate & Final economy depot)
    buildings.add(RtsEntity(
      id: refineryId,
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.refinery,
      label: '矿石精炼厂',
      subtitle: '中间 ${sum.intermediateCount} · 最终 ${sum.finalCount}',
      detail: '采矿车将野外中间产物矿石与交付金矿运回此处精炼结算。',
      x: 475,
      y: 525,
      radius: 36,
      teamColor: army.hostColor,
      active: true,
      showLabel: true,
      labelPriority: 72,
      stats: RtsStats(
        hp: 760,
        maxHp: 760,
        armor: 32,
        cargo: (sum.intermediateCount * 40 + sum.finalCount * 120).toDouble(),
        maxCargo: math.max(400, (sum.intermediateCount * 50 + sum.finalCount * 150)).toDouble(),
        powerDelta: -35,
        kills: sum.intermediateCount + sum.finalCount,
      ),
    ));

    // War Factory (Vehicles / Tanks / Artillery / Harvesters)
    buildings.add(RtsEntity(
      id: factoryId,
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.warFactory,
      label: '战车工厂',
      subtitle: '命令 ${sum.cmdOps} · 施工 ${sum.writeOps}',
      detail: '集结并出动主战坦克、自行火炮与采矿车执行实战操作。',
      x: 480,
      y: 695,
      radius: 38,
      teamColor: army.hostColor,
      active: army.isFighting || sum.activeBgCount > 0,
      showLabel: true,
      labelPriority: 68,
      stats: RtsStats(
        hp: 820,
        maxHp: 820,
        armor: 36,
        powerDelta: -40,
        kills: sum.cmdOps,
      ),
    ));

    // Barracks (Infantry & Engineers)
    buildings.add(RtsEntity(
      id: barracksId,
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.barracks,
      label: '兵营',
      subtitle: '突击与工程编制',
      detail: '训练突击步兵小队与战地工程师，前往前线巡逻与抢修施工。',
      x: 205,
      y: 745,
      radius: 30,
      teamColor: army.hostColor,
      active: true,
      showLabel: false,
      stats: RtsStats(
        hp: 540,
        maxHp: 540,
        armor: 24,
        powerDelta: -20,
        kills: army.satellites.length,
      ),
    ));

    // Helipad (Final Deliverable Air Extraction)
    buildings.add(RtsEntity(
      id: helipadId,
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.helipad,
      label: '空军停机坪',
      subtitle: '交付 ${sum.finalCount} · 直升机出击',
      detail: '侦察无人机与武装直升机起降坪，负责远程侦察与最终产物核验。',
      x: 345,
      y: 790,
      radius: 34,
      teamColor: army.hostColor,
      active: army.isFighting || sum.finalCount > 0,
      showLabel: true,
      labelPriority: 66,
      stats: RtsStats(
        hp: 560,
        maxHp: 560,
        armor: 24,
        powerDelta: -20,
        kills: sum.finalCount,
      ),
    ));

    // Two Defense Turrets guarding base approaches
    buildings.add(RtsEntity(
      id: 'bld:turret-n',
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.turret,
      label: '北门哨戒炮',
      subtitle: '自动防卫警戒',
      detail: '监视北翼通道与野外目标，异常/告警时开火拦截。',
      x: 565,
      y: 445,
      radius: 20,
      teamColor: army.hostColor,
      active: true,
      stats: RtsStats(
        hp: 380,
        maxHp: 380,
        armor: 28,
        attack: 36,
        range: 250,
        ammo: 120,
        maxAmmo: 120,
        powerDelta: -15,
        fireRate: 1.4,
      ),
    ));
    buildings.add(RtsEntity(
      id: 'bld:sam-s',
      category: RtsEntityCategory.building,
      faction: RtsFaction.allied,
      buildingKind: RtsBuildingKind.samSite,
      label: '南翼防空阵地',
      subtitle: army.hasPendingPrompt ? '警戒：等待指令' : '空域防护',
      detail: '拦截异常/战损警报，监控挂起指令。',
      x: 575,
      y: 830,
      radius: 21,
      teamColor: army.hostColor,
      active: army.hasPendingPrompt || army.isFighting,
      hasPendingPrompt: army.hasPendingPrompt,
      stats: RtsStats(
        hp: 400,
        maxHp: 400,
        armor: 30,
        attack: 52,
        range: 290,
        ammo: 16,
        maxAmmo: 16,
        powerDelta: -20,
        fireRate: 2.2,
      ),
    ));

    // ---- 2. Natural Open Terrain: Water, Ridges, Dirt Roads ----
    waterBodies.addAll([
      const RtsWaterBody(center: Offset(1040, 1080), rx: 220, ry: 95, rotation: -0.14),
      const RtsWaterBody(center: Offset(1640, 130), rx: 170, ry: 110, rotation: 0.25),
      const RtsWaterBody(center: Offset(140, 1080), rx: 150, ry: 90, rotation: 0.1),
    ]);
    ridges.addAll([
      const RtsRidge(rect: Rect.fromLTWH(760, 120, 210, 82), seed: 11),
      const RtsRidge(rect: Rect.fromLTWH(1420, 620, 220, 90), seed: 23),
      const RtsRidge(rect: Rect.fromLTWH(690, 930, 190, 74), seed: 37),
    ]);

    roads.addAll([
      // Main east highway from base across central valley to final extraction ridge
      const RtsRoad(
        width: 34,
        points: [
          Offset(510, 660),
          Offset(720, 640),
          Offset(980, 580),
          Offset(1240, 520),
          Offset(1460, 420),
        ],
      ),
      // North road to intel ridge & intermediate ore
      const RtsRoad(
        width: 26,
        points: [
          Offset(510, 540),
          Offset(690, 400),
          Offset(920, 310),
          Offset(1230, 280),
        ],
      ),
      // South mining road to ore valley
      const RtsRoad(
        width: 26,
        points: [
          Offset(520, 740),
          Offset(760, 780),
          Offset(1030, 830),
          Offset(1310, 860),
        ],
      ),
    ]);

    // ---- 3. Scatter Real Artifacts & Targets Organically Across the Open Map ----
    final interArtifacts = arena.allArtifacts
        .where((a) => a.tier == ArtifactTier.intermediate)
        .take(10)
        .toList();
    final finalArtifacts = arena.allArtifacts
        .where((a) => a.tier == ArtifactTier.finalProduct)
        .take(10)
        .toList();
    final readOps = arena.allOps
        .where((o) => o.kind == TacticalOpKind.read || o.kind == TacticalOpKind.reasoning)
        .take(6)
        .toList();
    final writeOps = arena.allOps
        .where((o) => o.kind == TacticalOpKind.write || o.kind == TacticalOpKind.edit)
        .take(6)
        .toList();
    final cmdOps = arena.allOps
        .where((o) =>
            o.kind == TacticalOpKind.command ||
            o.kind == TacticalOpKind.subagent ||
            o.kind == TacticalOpKind.plan ||
            o.kind == TacticalOpKind.error)
        .take(8)
        .toList();

    final usedPositions = <Offset>[
      for (final b in buildings) b.position,
    ];

    Offset pickClearSpot(double minX, double maxX, double minY, double maxY, double minDist) {
      for (var attempt = 0; attempt < 40; attempt++) {
        final px = rng.range(minX, maxX);
        final py = rng.range(minY, maxY);
        final candidate = Offset(px, py);
        if (baseRect.inflate(36).contains(candidate)) continue;
        var ok = true;
        for (final w in waterBodies) {
          final dx = (px - w.center.dx) / (w.rx + 28);
          final dy = (py - w.center.dy) / (w.ry + 28);
          if (dx * dx + dy * dy < 1.0) {
            ok = false;
            break;
          }
        }
        if (!ok) continue;
        for (final p in usedPositions) {
          if ((p - candidate).distance < minDist) {
            ok = false;
            break;
          }
        }
        if (ok) {
          usedPositions.add(candidate);
          return candidate;
        }
      }
      final fallback = Offset(rng.range(minX, maxX), rng.range(minY, maxY));
      usedPositions.add(fallback);
      return fallback;
    }

    // Intermediate Ore Fields (South & Central)
    final oreEntities = <RtsEntity>[];
    if (interArtifacts.isEmpty) {
      final p = pickClearSpot(720, 1080, 680, 910, 95);
      orePatches.add(RtsOrePatch(center: p, radius: 66, isGem: false, seed: 1));
      final ore = RtsEntity(
        id: 'res:ore-default',
        category: RtsEntityCategory.resource,
        faction: RtsFaction.neutral,
        resourceKind: RtsResourceKind.oreIntermediate,
        label: '临时矿脉',
        subtitle: '等待采矿车开采',
        detail: '对话尚未产生中间产物文件，矿脉保持储备状态。',
        x: p.dx,
        y: p.dy,
        radius: 26,
        teamColor: const Color(0xFFFBBF24),
        stats: RtsStats(hp: 500, maxHp: 500, cargo: 500, maxCargo: 500),
      );
      oreEntities.add(ore);
      resources.add(ore);
    } else {
      for (var i = 0; i < interArtifacts.length; i++) {
        final a = interArtifacts[i];
        final p = pickClearSpot(700, 1260, 560, 950, 98);
        if (i < 3) {
          orePatches.add(RtsOrePatch(center: p, radius: 62, isGem: false, seed: i + 10));
        }
        final yieldAmt = 240.0 + a.hits * 90.0 + a.additions * 2.0;
        final ent = RtsEntity(
          id: 'res:inter-$i',
          category: RtsEntityCategory.resource,
          faction: RtsFaction.neutral,
          resourceKind: RtsResourceKind.oreIntermediate,
          label: a.label,
          subtitle: '中间产物 · 命中 ${a.hits} 次',
          detail: '${a.path}\n(+${a.additions}/-${a.deletions})',
          x: p.dx,
          y: p.dy,
          radius: 24,
          teamColor: const Color(0xFFFBBF24),
          active: a.active,
          artifactRef: a,
          showLabel: i < 4 || a.active,
          labelPriority: a.active ? 55 : 35,
          stats: RtsStats(
            hp: yieldAmt,
            maxHp: yieldAmt,
            cargo: yieldAmt,
            maxCargo: yieldAmt,
            additions: a.additions,
            deletions: a.deletions,
            kills: a.hits,
          ),
        );
        oreEntities.add(ent);
        resources.add(ent);
      }
    }

    // Final Deliverable Gem Fields (East & North-East valley)
    final gemEntities = <RtsEntity>[];
    if (finalArtifacts.isEmpty) {
      final p = pickClearSpot(1260, 1580, 290, 560, 100);
      orePatches.add(RtsOrePatch(center: p, radius: 68, isGem: true, seed: 99));
      final gem = RtsEntity(
        id: 'res:gem-default',
        category: RtsEntityCategory.resource,
        faction: RtsFaction.objective,
        resourceKind: RtsResourceKind.gemFinal,
        label: '交付金矿',
        subtitle: '待最终产物成型',
        detail: '代码变更或构建产物完成后将转化为高价值交付金矿。',
        x: p.dx,
        y: p.dy,
        radius: 26,
        teamColor: const Color(0xFF34D399),
        isFinal: true,
        stats: RtsStats(hp: 650, maxHp: 650, cargo: 650, maxCargo: 650),
      );
      gemEntities.add(gem);
      resources.add(gem);
    } else {
      for (var i = 0; i < finalArtifacts.length; i++) {
        final a = finalArtifacts[i];
        final p = pickClearSpot(1180, 1630, 260, 860, 102);
        if (i < 4) {
          orePatches.add(RtsOrePatch(center: p, radius: 64, isGem: true, seed: i + 50));
        }
        final val = 380.0 + a.hits * 110.0 + a.additions * 4.0 + a.deletions * 2.0;
        final ent = RtsEntity(
          id: 'res:final-$i',
          category: RtsEntityCategory.resource,
          faction: RtsFaction.objective,
          resourceKind: RtsResourceKind.gemFinal,
          label: a.label,
          subtitle: '最终产物 +${a.additions}/-${a.deletions}',
          detail: '${a.path}\n命中 ${a.hits} 次',
          x: p.dx,
          y: p.dy,
          radius: 26,
          teamColor: const Color(0xFF34D399),
          active: a.active,
          isFinal: true,
          artifactRef: a,
          showLabel: i < 5 || a.active,
          labelPriority: a.active ? 64 : 46,
          stats: RtsStats(
            hp: val,
            maxHp: val,
            armor: 18,
            cargo: val,
            maxCargo: val,
            additions: a.additions,
            deletions: a.deletions,
            kills: a.hits,
          ),
        );
        gemEntities.add(ent);
        resources.add(ent);
      }
    }

    // READ Intel Beacons (North & Central ridges)
    final intelEntities = <RtsEntity>[];
    final readCount = math.max(1, math.min(5, readOps.length));
    for (var i = 0; i < readCount; i++) {
      final op = i < readOps.length ? readOps[i] : null;
      final p = pickClearSpot(720, 1460, 180, 440, 105);
      final ent = RtsEntity(
        id: 'res:intel-$i',
        category: RtsEntityCategory.resource,
        faction: RtsFaction.objective,
        resourceKind: RtsResourceKind.intelBeacon,
        label: op?.label ?? '侦察信标',
        subtitle: op != null ? op.kind.label : '情报待采集',
        detail: op?.command ?? '等待无人机飞抵扫描。',
        x: p.dx,
        y: p.dy,
        radius: 22,
        teamColor: const Color(0xFF38BDF8),
        active: op?.active ?? army.isFighting,
        opRef: op,
        showLabel: i < 3 || (op?.active ?? false),
        labelPriority: (op?.active ?? false) ? 60 : 32,
        stats: RtsStats(
          hp: 300,
          maxHp: 300,
          armor: 12,
          kills: 1,
        ),
      );
      intelEntities.add(ent);
      resources.add(ent);
    }

    // WRITE/EDIT Construction Sites (Central / East frontline)
    final buildSites = <RtsEntity>[];
    final writeCount = math.max(1, math.min(5, writeOps.length));
    for (var i = 0; i < writeCount; i++) {
      final op = i < writeOps.length ? writeOps[i] : null;
      final p = pickClearSpot(760, 1340, 420, 740, 110);
      final progress = op == null ? 1.0 : (op.active ? 0.45 : 0.92);
      final maxHp = 450.0 + (op?.additions ?? 0) * 3.0;
      final ent = RtsEntity(
        id: 'res:site-$i',
        category: RtsEntityCategory.resource,
        faction: RtsFaction.objective,
        resourceKind: RtsResourceKind.constructionSite,
        label: op?.label ?? '前线工地',
        subtitle: op != null ? '+${op.additions}/-${op.deletions}' : '施工整备',
        detail: op?.command ?? '工程师抢修与代码写入目标。',
        x: p.dx,
        y: p.dy,
        radius: 26,
        teamColor: const Color(0xFFFB923C),
        active: op?.active ?? army.isFighting,
        opRef: op,
        showLabel: i < 3 || (op?.active ?? false),
        labelPriority: (op?.active ?? false) ? 62 : 40,
        stats: RtsStats(
          hp: maxHp * progress,
          maxHp: maxHp,
          armor: 24,
          buildProgress: progress,
          additions: op?.additions ?? 0,
          deletions: op?.deletions ?? 0,
        ),
      );
      buildSites.add(ent);
      resources.add(ent);
    }

    // ---- 4. Spawn Real Independent Mobile RTS Units! ----
    // 2-3 Harvesters actively cycling between Ore/Gem fields & Refinery
    final harvesterCount = (1 + (interArtifacts.length + finalArtifacts.length) ~/ 4).clamp(2, 4);
    for (var i = 0; i < harvesterCount; i++) {
      final target = i.isEven
          ? oreEntities[i % oreEntities.length]
          : gemEntities[i % gemEntities.length];
      final sx = 540.0 + (i % 2) * 34;
      final sy = 530.0 + i * 38;
      units.add(RtsEntity(
        id: 'unit:harv-$i',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: RtsUnitKind.harvester,
        label: '采矿车 #${i + 1}',
        subtitle: target.isFinal ? '采集交付金矿' : '开采中间产物',
        detail: '自动往返矿石精炼厂与野外矿脉，实时采掘并结算产值。',
        x: sx,
        y: sy,
        radius: 17,
        teamColor: army.hostColor,
        homeEntityId: refineryId,
        targetEntityId: target.id,
        order: RtsOrderKind.harvest,
        active: true,
        seed: i * 17 + 3,
        stats: RtsStats(
          hp: 340,
          maxHp: 340,
          armor: 28,
          speed: 58,
          cargo: rng.range(10, 60),
          maxCargo: 160,
          kills: 0,
        ),
      ));
    }

    // MCV Lead Vehicle representing the conversation's main Harness
    units.add(RtsEntity(
      id: 'unit:mcv-lead',
      category: RtsEntityCategory.unit,
      faction: RtsFaction.allied,
      unitKind: army.unitClass == UnitClass.commandVec
          ? RtsUnitKind.mcv
          : RtsUnitKind.apocalypse,
      label: army.unitClass == UnitClass.commandVec ? '机动指挥车' : '旗舰天启重坦',
      subtitle: '${army.unitClass.harnessLabel} 主战核心',
      detail: '主导本场对话战役的旗舰单位，随活跃战况向前线推进并护卫基地。',
      x: 615,
      y: 635,
      radius: 20,
      teamColor: army.hostColor,
      homeEntityId: hqId,
      targetEntityId: buildSites.first.id,
      order: army.isFighting ? RtsOrderKind.attack : RtsOrderKind.patrol,
      patrolCenterX: 740,
      patrolCenterY: 620,
      patrolRadius: 150,
      active: true,
      showLabel: false,
      armyRef: army,
      seed: 101,
      stats: RtsStats(
        hp: 620 + army.powerLevel * 80.0,
        maxHp: 620 + army.powerLevel * 80.0,
        armor: 44,
        attack: 68 + army.powerLevel * 12,
        range: 205,
        speed: 44,
        ammo: 80,
        maxAmmo: 80,
        rank: (army.powerLevel - 1).clamp(0, 3),
        kills: army.cachedTools,
        fireRate: 1.5,
      ),
    ));

    // Tanks & Artillery for CMD / Exec operations
    final armorCount = (2 + cmdOps.length).clamp(3, 8);
    for (var i = 0; i < armorCount; i++) {
      final op = i < cmdOps.length ? cmdOps[i] : null;
      final isArtillery = i % 3 == 1;
      final isHeavy = !isArtillery && (op?.active ?? false);
      final kind = isArtillery
          ? RtsUnitKind.artillery
          : (isHeavy ? RtsUnitKind.apocalypse : RtsUnitKind.tank);
      final target = (buildSites.isNotEmpty && i.isEven)
          ? buildSites[i % buildSites.length]
          : gemEntities[i % gemEntities.length];
      final angle = rng.range(0, math.pi * 2);
      final sx = 630.0 + math.cos(angle) * 65 + (i % 3) * 32;
      final sy = 560.0 + math.sin(angle) * 90 + (i ~/ 3) * 42;
      units.add(RtsEntity(
        id: 'unit:armor-$i',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: kind,
        label: op?.label ?? '${kind.label} #${i + 1}',
        subtitle: op != null ? op.kind.label : '前线机动装甲',
        detail: op?.command ?? '负责前线火力压制与命令行执行。',
        x: sx.clamp(220, 1500),
        y: sy.clamp(200, 980),
        radius: isHeavy ? 18 : 16,
        teamColor: army.hostColor,
        homeEntityId: factoryId,
        targetEntityId: target.id,
        order: (op?.active ?? army.isFighting)
            ? RtsOrderKind.attack
            : RtsOrderKind.patrol,
        patrolCenterX: target.x - (isArtillery ? 170 : 90),
        patrolCenterY: target.y,
        patrolRadius: isArtillery ? 110 : 140,
        active: op?.active ?? army.isFighting,
        opRef: op,
        seed: 200 + i * 19,
        stats: RtsStats(
          hp: isArtillery ? 220 : (isHeavy ? 460 : 310),
          maxHp: isArtillery ? 220 : (isHeavy ? 460 : 310),
          armor: isArtillery ? 12 : (isHeavy ? 38 : 26),
          attack: isArtillery ? 78 : (isHeavy ? 56 : 42),
          range: isArtillery ? 305 : (isHeavy ? 185 : 165),
          speed: isArtillery ? 46 : (isHeavy ? 48 : 66),
          ammo: isArtillery ? 24 : 60,
          maxAmmo: isArtillery ? 24 : 60,
          fireRate: isArtillery ? 2.6 : 1.35,
          rank: (op?.active ?? false) ? 2 : (i % 2),
          kills: op == null ? i : 1,
        ),
      ));
    }

    // Engineers rushing to WRITE/EDIT Construction Sites
    final engCount = buildSites.length.clamp(2, 4);
    for (var i = 0; i < engCount; i++) {
      final site = buildSites[i % buildSites.length];
      units.add(RtsEntity(
        id: 'unit:eng-$i',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: RtsUnitKind.engineer,
        label: '战地工程师 #${i + 1}',
        subtitle: '施工 ${site.label}',
        detail: '前往代码修改/写入目标点，进行抢修与建造焊接。',
        x: 340.0 + i * 28,
        y: 710.0 + (i % 2) * 28,
        radius: 12,
        teamColor: const Color(0xFFFDE047),
        homeEntityId: barracksId,
        targetEntityId: site.id,
        order: RtsOrderKind.repair,
        active: site.active || army.isFighting,
        seed: 300 + i * 11,
        stats: RtsStats(
          hp: 130,
          maxHp: 130,
          armor: 8,
          attack: 18, // repair rate
          range: 46,
          speed: 74,
          kills: 1,
        ),
      ));
    }

    // Recon Drones & Attack Choppers scanning READ Intel Beacons
    final airCount = (2 + readOps.length).clamp(3, 6);
    for (var i = 0; i < airCount; i++) {
      final isChopper = i.isEven;
      final beacon = intelEntities[i % intelEntities.length];
      units.add(RtsEntity(
        id: 'unit:air-$i',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: isChopper ? RtsUnitKind.chopper : RtsUnitKind.drone,
        label: isChopper ? '武装直升机 #${i ~/ 2 + 1}' : '侦察无人机 #${i ~/ 2 + 1}',
        subtitle: '扫描 ${beacon.label}',
        detail: isChopper
            ? '低空武装巡逻与前线火力支援。'
            : '绕飞情报信标，发射蓝光侦察扫描弧。',
        x: 380.0 + i * 35,
        y: 770.0 - i * 40,
        radius: 15,
        teamColor: isChopper ? const Color(0xFF22D3EE) : const Color(0xFF34D399),
        homeEntityId: helipadId,
        targetEntityId: beacon.id,
        order: isChopper ? RtsOrderKind.patrol : RtsOrderKind.recon,
        patrolCenterX: beacon.x,
        patrolCenterY: beacon.y,
        patrolRadius: isChopper ? 130 : 88,
        active: true,
        seed: 400 + i * 23,
        stats: RtsStats(
          hp: isChopper ? 240 : 120,
          maxHp: isChopper ? 240 : 120,
          armor: isChopper ? 14 : 6,
          attack: isChopper ? 38 : 10,
          range: isChopper ? 180 : 130,
          speed: isChopper ? 105 : 128,
          ammo: isChopper ? 60 : 99,
          maxAmmo: isChopper ? 60 : 99,
          fireRate: isChopper ? 0.95 : 1.7,
        ),
      ));
    }

    // Loose Infantry Squad ("一堆小人") marching between base & front
    final infantryCount = (6 + army.satellites.length * 2).clamp(6, 12);
    for (var i = 0; i < infantryCount; i++) {
      final anchor = i < infantryCount ~/ 2
          ? Offset(680.0 + (i % 4) * 44, 520.0 + (i % 3) * 62)
          : Offset(940.0 + (i % 4) * 46, 560.0 + (i % 3) * 58);
      final target = i % 2 == 0
          ? buildSites[i % buildSites.length]
          : oreEntities[i % oreEntities.length];
      units.add(RtsEntity(
        id: 'unit:inf-$i',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: RtsUnitKind.infantry,
        label: '突击步兵 #${i + 1}',
        subtitle: '步兵作战小队',
        detail: '协同坦克、火炮推进前线并执行警戒搜索。',
        x: anchor.dx,
        y: anchor.dy,
        radius: 9,
        teamColor: army.hostColor,
        homeEntityId: barracksId,
        targetEntityId: target.id,
        order: army.isFighting ? RtsOrderKind.attack : RtsOrderKind.patrol,
        patrolCenterX: anchor.dx + rng.range(-30, 50),
        patrolCenterY: anchor.dy + rng.range(-30, 30),
        patrolRadius: 95,
        active: army.isFighting || i < 4,
        squadSize: 2,
        seed: 500 + i * 7,
        stats: RtsStats(
          hp: 95,
          maxHp: 95,
          armor: 5,
          attack: 14,
          range: 115,
          speed: 52,
          ammo: 90,
          maxAmmo: 90,
          fireRate: 0.78,
        ),
      ));
    }

    // ---- 5. Organic Pine Groves Around Map Edges & Ridges ----
    for (var i = 0; i < 68; i++) {
      final p = pickClearSpot(55, 1745, 65, 1140, 42);
      if ((p - const Offset(510, 650)).distance < 210) continue;
      trees.add(RtsTreeProp(
        x: p.dx,
        y: p.dy,
        scale: rng.range(0.85, 1.45),
        seed: i,
      ));
    }

    final totalCredits = 1200 +
        sum.intermediateCount * 120 +
        sum.finalCount * 350 +
        army.cachedDiffAdd * 3;

    return RtsWorld(
      isSkirmish: true,
      title: army.title,
      bounds: bounds,
      terrainSignature: Object.hash(army.key, arena.allOps.length, arena.allArtifacts.length),
      biome: BiomeType.oliveBase,
      buildings: buildings,
      units: units,
      resources: resources,
      basePads: basePads,
      roads: roads,
      waterBodies: waterBodies,
      ridges: ridges,
      orePatches: orePatches,
      trees: trees,
      powerProduced: powerProduced,
      powerUsed: powerUsed,
      credits: totalCredits,
      focusArmy: army,
      arenaSnapshot: arena,
      totalProjectCount: 1,
      totalLegionCount: 1,
    );
  }

  /// Build an open continental **Red Alert Global Theater** map from a compiled
  /// [BattleWorldSnapshot] (strictly preserving T3 ↔ Codex deduplication!).
  /// Every project = a real Red Alert base complex; every conversation = an
  /// independent mobile multi-unit battalion ("一堆小人") patrolling, skirmishing,
  /// and harvesting ore across open terrain.
  static RtsWorld buildTheater(BattleWorldSnapshot snapshot) {
    final rng = _RtsRng(snapshot.terrainSignature ^ 0x2468ace);
    final buildings = <RtsEntity>[];
    final units = <RtsEntity>[];
    final resources = <RtsEntity>[];
    final basePads = <RtsBasePad>[];
    final roads = <RtsRoad>[];
    final waterBodies = <RtsWaterBody>[];
    final ridges = <RtsRidge>[];
    final orePatches = <RtsOrePatch>[];
    final trees = <RtsTreeProp>[];

    final bounds = snapshot.worldBounds.inflate(140);
    var powerProduced = 0;
    var powerUsed = 0;
    var totalCredits = 0;

    // 1. Project Base Complexes (organic open-map Red Alert pads, NOT cramped boxes!)
    final hqByTownId = <String, String>{};
    final refByTownId = <String, String>{};

    // Group towns per island to connect them with curving dirt roads.
    for (final island in snapshot.islands) {
      final islandTowns = snapshot.towns
          .where((t) => t.islandId == island.id)
          .toList()
        ..sort((a, b) => b.armyCount.compareTo(a.armyCount));

      // Place a couple of natural lakes near island corners
      waterBodies.add(RtsWaterBody(
        center: Offset(
          island.bounds.left + 95,
          island.bounds.bottom - 95,
        ),
        rx: 110,
        ry: 64,
        rotation: -0.2,
      ));
      ridges.add(RtsRidge(
        rect: Rect.fromLTWH(
          island.bounds.right - 210,
          island.bounds.top + 60,
          160,
          62,
        ),
        seed: stableHash32(island.id),
      ));

      // Connect top towns with curving dirt highways
      for (var i = 0; i + 1 < islandTowns.length && i < 16; i++) {
        final a = Offset(islandTowns[i].x, islandTowns[i].y);
        final b = Offset(islandTowns[i + 1].x, islandTowns[i + 1].y);
        final mid = Offset(
          (a.dx + b.dx) * 0.5 + rng.range(-45, 45),
          (a.dy + b.dy) * 0.5 + rng.range(-45, 45),
        );
        roads.add(RtsRoad(points: [a, mid, b], width: 24));
      }

      for (final town in islandTowns) {
        final isMajor = town.armyCount >= 6 || town.activeCount > 0 || town.pinned;
        final padW = math.min(town.bayRect.width * 0.88, isMajor ? 280.0 : 185.0);
        final padH = math.min(town.bayRect.height * 0.84, isMajor ? 210.0 : 145.0);
        final cx = town.bayRect.center.dx;
        final cy = town.bayRect.center.dy;
        final padRect = Rect.fromCenter(
          center: Offset(cx, cy),
          width: padW,
          height: padH,
        );

        basePads.add(RtsBasePad(
          rect: padRect,
          accent: town.accent,
          biome: town.biome,
          label: town.label,
          online: island.online,
        ));

        final hqId = 'hq:${town.id}';
        final refId = 'ref:${town.id}';
        hqByTownId[town.id] = hqId;
        refByTownId[town.id] = refId;

        final maxHp = 1000.0 + town.armyCount * 45.0;
        buildings.add(RtsEntity(
          id: hqId,
          category: RtsEntityCategory.building,
          faction: RtsFaction.allied,
          buildingKind: RtsBuildingKind.hqYard,
          label: town.label,
          subtitle: '集团军基地 · ${town.armyCount} 个下级军团',
          detail: '项目集团军：${town.label}\n活跃激战 ${town.activeCount} · 未读 ${town.unreadCount}',
          x: cx - 24,
          y: cy - 8,
          radius: 34,
          teamColor: town.accent,
          active: town.activeCount > 0,
          pinned: town.pinned,
          showLabel: true,
          labelPriority: town.activeCount > 0 ? 96 : (town.armyCount >= 5 ? 78 : 52),
          townRef: town,
          seed: stableHash32(town.id),
          stats: RtsStats(
            hp: maxHp,
            maxHp: maxHp,
            armor: 45,
            powerDelta: 60 + town.armyCount * 4,
            rank: (town.armyCount ~/ 12).clamp(0, 3),
            kills: town.armyCount,
          ),
        ));
        powerProduced += 80 + town.armyCount * 5;
        powerUsed += 20 + town.activeCount * 18 + town.armyCount * 2;
        totalCredits += town.armyCount * 180;

        if (isMajor) {
          buildings.add(RtsEntity(
            id: refId,
            category: RtsEntityCategory.building,
            faction: RtsFaction.allied,
            buildingKind: RtsBuildingKind.refinery,
            label: '${town.label} 精炼厂',
            subtitle: '补给与产物精炼',
            x: cx + padW * 0.28,
            y: cy - padH * 0.22,
            radius: 26,
            teamColor: town.accent,
            active: town.activeCount > 0,
            townRef: town,
            stats: RtsStats(
              hp: 640,
              maxHp: 640,
              armor: 30,
              powerDelta: -20,
              cargo: town.armyCount * 35.0,
              maxCargo: math.max(300.0, town.armyCount * 50.0),
              kills: town.armyCount,
            ),
          ));
          buildings.add(RtsEntity(
            id: 'rad:${town.id}',
            category: RtsEntityCategory.building,
            faction: RtsFaction.allied,
            buildingKind: RtsBuildingKind.radarDome,
            label: '${town.label} 雷达',
            subtitle: '战区情报扫描',
            x: cx - padW * 0.30,
            y: cy - padH * 0.26,
            radius: 22,
            teamColor: town.accent,
            active: town.activeCount > 0 || island.online,
            townRef: town,
            stats: RtsStats(
              hp: 420,
              maxHp: 420,
              armor: 18,
              range: 260,
              powerDelta: -15,
              kills: town.activeCount,
            ),
          ));

          // Nearby ore field for this major base's harvester!
          final orePos = Offset(
            cx + padW * 0.56 + rng.range(12, 46),
            cy + rng.range(-36, 48),
          );
          final oreId = 'ore:${town.id}';
          orePatches.add(RtsOrePatch(
            center: orePos,
            radius: 44,
            isGem: town.pinned || town.activeCount > 0,
            seed: stableHash32(oreId),
          ));
          resources.add(RtsEntity(
            id: oreId,
            category: RtsEntityCategory.resource,
            faction: town.pinned ? RtsFaction.objective : RtsFaction.neutral,
            resourceKind: town.pinned
                ? RtsResourceKind.gemFinal
                : RtsResourceKind.oreIntermediate,
            label: '${town.label} 矿脉',
            subtitle: '战区资源储备',
            x: orePos.dx,
            y: orePos.dy,
            radius: 20,
            teamColor: town.pinned
                ? const Color(0xFF34D399)
                : const Color(0xFFFBBF24),
            isFinal: town.pinned,
            stats: RtsStats(hp: 600, maxHp: 600, cargo: 600, maxCargo: 600),
          ));

          // Spawn a roving harvester between this ore field and the refinery
          units.add(RtsEntity(
            id: 'harv:${town.id}',
            category: RtsEntityCategory.unit,
            faction: RtsFaction.allied,
            unitKind: RtsUnitKind.harvester,
            label: '${town.label} 采矿车',
            subtitle: '自动往返采掘',
            x: (cx + orePos.dx) * 0.5,
            y: (cy + orePos.dy) * 0.5,
            radius: 15,
            teamColor: town.accent,
            homeEntityId: refId,
            targetEntityId: oreId,
            order: RtsOrderKind.harvest,
            active: town.activeCount > 0,
            townRef: town,
            stats: RtsStats(
              hp: 320,
              maxHp: 320,
              armor: 26,
              speed: 52,
              cargo: 40,
              maxCargo: 160,
            ),
          ));
        }
      }

      // Perimeter trees around island outskirts
      for (var i = 0; i < 16; i++) {
        final onEdge = i % 4;
        final tx = onEdge == 0
            ? island.bounds.left + rng.range(18, 65)
            : (onEdge == 1
                ? island.bounds.right - rng.range(18, 65)
                : rng.range(island.bounds.left + 40, island.bounds.right - 40));
        final ty = onEdge == 2
            ? island.bounds.top + rng.range(18, 65)
            : (onEdge == 3
                ? island.bounds.bottom - rng.range(18, 65)
                : rng.range(island.bounds.top + 40, island.bounds.bottom - 40));
        trees.add(RtsTreeProp(
          x: tx,
          y: ty,
          scale: rng.range(0.85, 1.35),
          seed: i + stableHash32(island.id),
        ));
      }
    }

    // 2. Every Conversation Sub-Legion -> Independent Mobile Multi-Unit Battalion ("一堆小人")
    final maxFullEscorts = snapshot.armies.length > 180 ? 120 : snapshot.armies.length;
    for (var i = 0; i < snapshot.armies.length; i++) {
      final army = snapshot.armies[i];
      final hqId = hqByTownId[army.townId];
      final baseKind = RtsUnitKind.fromUnitClass(army.unitClass);
      final leadKind = army.powerLevel >= 4 && baseKind == RtsUnitKind.tank
          ? RtsUnitKind.apocalypse
          : baseKind;
      final isHot = army.isActiveVisual || army.unread || army.pinned;
      final spawnEscorts = i < maxFullEscorts || isHot;
      final squadCount = army.isFighting
          ? (3 + army.satellites.length).clamp(3, 6)
          : (army.pinned || army.unread ? 2 : (spawnEscorts ? 2 : 1));

      final leadHp = 220.0 + army.powerLevel * 85.0 + army.cachedTurns * 8.0;
      final leadAtk = 28 + army.powerLevel * 12 + army.cachedTools ~/ 3;
      final patrolR = army.isFighting ? 115.0 : (army.isReserve ? 48.0 : 76.0);

      units.add(RtsEntity(
        id: 'army:${army.key}',
        category: RtsEntityCategory.unit,
        faction: RtsFaction.allied,
        unitKind: leadKind,
        label: army.title,
        subtitle: '${army.projectLabel} · ${army.stance.label}',
        detail: '${army.rawTitle}\n兵种 ${army.unitClass.className} · 战果 ${army.cachedTools} · +${army.cachedDiffAdd}/-${army.cachedDiffDel}',
        x: army.x,
        y: army.y,
        radius: isHot ? 16 : 13,
        teamColor: army.hostColor,
        homeEntityId: hqId,
        order: army.isFighting
            ? RtsOrderKind.attack
            : (army.hasPendingPrompt ? RtsOrderKind.guard : RtsOrderKind.patrol),
        patrolCenterX: army.x,
        patrolCenterY: army.y,
        patrolRadius: patrolR,
        active: army.isActiveVisual,
        pinned: army.pinned,
        unread: army.unread,
        hasPendingPrompt: army.hasPendingPrompt,
        showLabel: army.isActiveVisual || army.pinned || army.unread || army.powerLevel >= 3,
        labelPriority: army.isFighting
            ? 92
            : (army.hasPendingPrompt ? 88 : (army.unread ? 76 : (army.pinned ? 68 : 28))),
        armyRef: army,
        squadSize: squadCount,
        seed: army.seed,
        stats: RtsStats(
          hp: leadHp,
          maxHp: leadHp,
          armor: 16 + army.powerLevel * 6,
          attack: leadAtk,
          range: leadKind == RtsUnitKind.chopper || leadKind == RtsUnitKind.drone ? 155 : 135,
          speed: leadKind.isAir ? 78 : (army.isFighting ? 56 : 36),
          ammo: 60,
          maxAmmo: 60,
          rank: (army.powerLevel - 1).clamp(0, 3),
          kills: army.cachedTools + army.cachedTurns,
          additions: army.cachedDiffAdd,
          deletions: army.cachedDiffDel,
          fireRate: army.isFighting ? 1.15 : 2.1,
        ),
      ));

      // Add real satellite escort units for active/pinned/T3-wrapped sub-legions!
      if (isHot && (army.satellites.isNotEmpty || army.isFighting)) {
        final escorts = army.satellites.isNotEmpty
            ? army.satellites.take(3).toList()
            : null;
        final extraN = escorts != null ? escorts.length : (army.isFighting ? 2 : 0);
        for (var e = 0; e < extraN; e++) {
          final ang = (e / math.max(1, extraN)) * math.pi * 2;
          final ek = escorts != null
              ? RtsUnitKind.fromUnitClass(escorts[e].unitClass)
              : RtsUnitKind.infantry;
          units.add(RtsEntity(
            id: 'escort:${army.key}:$e',
            category: RtsEntityCategory.unit,
            faction: RtsFaction.allied,
            unitKind: ek,
            label: escorts != null ? escorts[e].label : '${army.title} 步兵班',
            subtitle: '隶属 ${army.title}',
            x: army.x + math.cos(ang) * 28,
            y: army.y + math.sin(ang) * 28,
            radius: ek == RtsUnitKind.infantry ? 9 : 12,
            teamColor: army.hostColor,
            homeEntityId: 'army:${army.key}',
            order: RtsOrderKind.patrol,
            patrolCenterX: army.x,
            patrolCenterY: army.y,
            patrolRadius: 56,
            active: army.isActiveVisual,
            armyRef: army,
            seed: army.seed + e * 31,
            stats: RtsStats(
              hp: ek == RtsUnitKind.infantry ? 90 : 180,
              maxHp: ek == RtsUnitKind.infantry ? 90 : 180,
              armor: 10,
              attack: 16,
              range: 110,
              speed: ek.isAir ? 92 : 62,
              fireRate: 1.3,
            ),
          ));
        }
      }
    }

    return RtsWorld(
      isSkirmish: false,
      title: '全局战区',
      bounds: bounds,
      terrainSignature: snapshot.terrainSignature,
      biome: BiomeType.oliveBase,
      buildings: buildings,
      units: units,
      resources: resources,
      basePads: basePads,
      roads: roads,
      waterBodies: waterBodies,
      ridges: ridges,
      orePatches: orePatches,
      trees: trees,
      powerProduced: math.max(100, powerProduced),
      powerUsed: powerUsed,
      credits: totalCredits,
      deduplicatedCount: snapshot.stats.deduplicatedCount,
      totalProjectCount: snapshot.stats.towns,
      totalLegionCount: snapshot.stats.armies,
    );
  }
}
