import 'dart:math' as math;
import 'dart:ui';
import 'battlefield_models.dart';

/// Broad category of an independent RTS world object.
enum RtsEntityCategory { building, unit, resource }

/// Active AI / player order executing on an RTS unit or building.
enum RtsOrderKind {
  idle('待命'),
  move('机动转移'),
  attack('交火攻击'),
  harvest('采集矿石'),
  returnCargo('返航精炼'),
  repair('抢修建造'),
  build('生产施工'),
  patrol('巡逻警戒'),
  recon('侦察扫描'),
  extract('护送交付'),
  guard('定点警戒');

  const RtsOrderKind(this.label);
  final String label;
}

/// Iconic Command & Conquer: Red Alert base structures.
enum RtsBuildingKind {
  hqYard('建造厂', Color(0xFFF59E0B)),
  powerPlant('发电厂', Color(0xFF38BDF8)),
  radarDome('雷达站', Color(0xFFA78BFA)),
  warFactory('战车工厂', Color(0xFFFB923C)),
  barracks('兵营', Color(0xFF4ADE80)),
  refinery('矿石精炼厂', Color(0xFFFBBF24)),
  turret('哨戒炮', Color(0xFFF87171)),
  samSite('防空阵地', Color(0xFFEF4444)),
  helipad('空军停机坪', Color(0xFF2DD4BF));

  const RtsBuildingKind(this.label, this.accent);
  final String label;
  final Color accent;
}

/// Independent mobile RTS unit classes.
enum RtsUnitKind {
  mcv('机动基地车', Color(0xFFA78BFA)),
  apocalypse('天启重坦', Color(0xFFFB923C)),
  tank('主战坦克', Color(0xFF38BDF8)),
  artillery('自行火炮', Color(0xFFF87171)),
  harvester('采矿车', Color(0xFFFBBF24)),
  chopper('武装直升机', Color(0xFF22D3EE)),
  drone('侦察无人机', Color(0xFF34D399)),
  engineer('战地工程师', Color(0xFFFDE047)),
  infantry('突击步兵', Color(0xFF4ADE80)),
  samVehicle('防空导弹车', Color(0xFF60A5FA));

  const RtsUnitKind(this.label, this.accent);
  final String label;
  final Color accent;

  bool get isAir =>
      this == RtsUnitKind.chopper || this == RtsUnitKind.drone;

  bool get hasTurret =>
      this == RtsUnitKind.tank ||
      this == RtsUnitKind.apocalypse ||
      this == RtsUnitKind.artillery ||
      this == RtsUnitKind.samVehicle;

  static RtsUnitKind fromUnitClass(UnitClass cls) {
    return switch (cls) {
      UnitClass.commandVec => RtsUnitKind.mcv,
      UnitClass.tank => RtsUnitKind.tank,
      UnitClass.chopper => RtsUnitKind.chopper,
      UnitClass.drone => RtsUnitKind.drone,
      UnitClass.samRadar => RtsUnitKind.samVehicle,
      UnitClass.specOps => RtsUnitKind.infantry,
    };
  }
}

/// Open-terrain resource veins, supply crates, intel beacons & build sites.
enum RtsResourceKind {
  oreIntermediate('中间产物矿脉', Color(0xFFFBBF24)),
  gemFinal('最终交付金矿', Color(0xFF34D399)),
  intelBeacon('侦察情报信标', Color(0xFF38BDF8)),
  constructionSite('前线施工目标', Color(0xFFFB923C));

  const RtsResourceKind(this.label, this.accent);
  final String label;
  final Color accent;
}

/// Faction alignment on the open battlefield.
enum RtsFaction { allied, objective, neutral }

/// Independent numeric stats owned by every single building, unit, or resource.
class RtsStats {
  RtsStats({
    required this.hp,
    required this.maxHp,
    this.armor = 10,
    this.shield = 0,
    this.maxShield = 0,
    this.attack = 0,
    this.range = 0,
    this.speed = 0,
    this.ammo = 0,
    this.maxAmmo = 0,
    this.cargo = 0,
    this.maxCargo = 0,
    this.powerDelta = 0,
    this.xp = 0,
    this.rank = 0,
    this.kills = 0,
    this.buildProgress = 1.0,
    this.fireRate = 1.1,
    this.additions = 0,
    this.deletions = 0,
  });

  double hp;
  double maxHp;
  int armor;
  double shield;
  double maxShield;
  int attack;
  double range;
  double speed;
  int ammo;
  int maxAmmo;
  double cargo;
  double maxCargo;
  int powerDelta; // positive = generated, negative = consumed
  int xp;
  int rank; // 0..3 veterancy chevrons
  int kills; // ops completed / deliveries made
  double buildProgress; // 0..1
  double fireRate; // seconds between shots
  int additions;
  int deletions;

  double get hpRatio => maxHp <= 0 ? 0 : (hp / maxHp).clamp(0.0, 1.0);
  double get cargoRatio =>
      maxCargo <= 0 ? 0 : (cargo / maxCargo).clamp(0.0, 1.0);
  double get shieldRatio =>
      maxShield <= 0 ? 0 : (shield / maxShield).clamp(0.0, 1.0);

  void gainXp(int amount) {
    xp += amount;
    final nextRank = xp >= 180
        ? 3
        : xp >= 90
            ? 2
            : xp >= 35
                ? 1
                : 0;
    if (nextRank > rank) rank = nextRank;
  }
}

/// An independent RTS entity (building, mobile unit, or open-terrain resource).
class RtsEntity {
  RtsEntity({
    required this.id,
    required this.category,
    required this.faction,
    required this.label,
    required this.subtitle,
    required this.x,
    required this.y,
    required this.radius,
    required this.teamColor,
    required this.stats,
    this.buildingKind,
    this.unitKind,
    this.resourceKind,
    this.detail = '',
    this.sourceId,
    this.heading = 0,
    this.turretAngle = 0,
    this.order = RtsOrderKind.idle,
    this.targetEntityId,
    this.homeEntityId,
    this.goalX,
    this.goalY,
    this.patrolCenterX,
    this.patrolCenterY,
    this.patrolRadius = 90,
    this.active = false,
    this.pinned = false,
    this.unread = false,
    this.hasPendingPrompt = false,
    this.isFinal = false,
    this.showLabel = false,
    this.labelPriority = 0,
    this.seed = 0,
    this.armyRef,
    this.townRef,
    this.artifactRef,
    this.opRef,
    this.squadSize = 1,
    this.baseScale = 1.0,
    this.isPlayerOrdered = false,
  }) {
    patrolCenterX ??= x;
    patrolCenterY ??= y;
  }

  final String id;
  final RtsEntityCategory category;
  final RtsFaction faction;
  final String label;
  final String subtitle;
  final String detail;
  final String? sourceId;

  final RtsBuildingKind? buildingKind;
  final RtsUnitKind? unitKind;
  final RtsResourceKind? resourceKind;

  double x;
  double y;
  double vx = 0;
  double vy = 0;
  double heading;
  double turretAngle;
  final double radius;
  final Color teamColor;
  final RtsStats stats;

  RtsOrderKind order;
  String? targetEntityId;
  String? homeEntityId;
  double? goalX;
  double? goalY;
  double? patrolCenterX;
  double? patrolCenterY;
  final double patrolRadius;

  bool active;
  final bool pinned;
  final bool unread;
  final bool hasPendingPrompt;
  final bool isFinal;
  final bool showLabel;
  final int labelPriority;
  final int seed;
  final int squadSize;
  final double baseScale;

  // Dynamic runtime animation states (updated every simulation tick)
  double cooldown = 0;
  double hitFlash = 0;
  double recoil = 0;
  double animPhase = 0;
  double orbitAngle = 0;
  double taskTimer = 0;
  double trailTimer = 0;
  bool isPlayerOrdered;

  // Domain references for deep inspection / navigation
  final BattleArmy? armyRef;
  final BattleTown? townRef;
  final BattleArtifactNode? artifactRef;
  final BattleOpDetail? opRef;

  bool get isBuilding => category == RtsEntityCategory.building;
  bool get isUnit => category == RtsEntityCategory.unit;
  bool get isResource => category == RtsEntityCategory.resource;
  bool get isAir => unitKind?.isAir ?? false;

  String get typeLabel {
    if (buildingKind != null) return buildingKind!.label;
    if (unitKind != null) return unitKind!.label;
    if (resourceKind != null) return resourceKind!.label;
    return '目标';
  }

  Color get accentColor {
    if (buildingKind != null) return buildingKind!.accent;
    if (unitKind != null) return unitKind!.accent;
    if (resourceKind != null) return resourceKind!.accent;
    return teamColor;
  }

  Offset get position => Offset(x, y);
}

enum RtsProjectileKind {
  tracer,
  shell,
  rocket,
  laserWeld,
  reconPing,
  samMissile,
}

class RtsProjectile {
  RtsProjectile({
    required this.kind,
    required this.x,
    required this.y,
    required this.startX,
    required this.startY,
    required this.tx,
    required this.ty,
    required this.speed,
    required this.color,
    required this.damage,
    required this.sourceId,
    this.targetId,
    this.arcHeight = 0,
  });

  RtsProjectileKind kind;
  double x;
  double y;
  double startX;
  double startY;
  double tx;
  double ty;
  double speed;
  Color color;
  double damage;
  String sourceId;
  String? targetId;
  double arcHeight;
  double progress = 0;
  bool alive = true;
}

class RtsCrater {
  RtsCrater({required this.x, required this.y, required this.radius, this.alpha = 0.55});
  double x;
  double y;
  double radius;
  double alpha;
}

class RtsTrackMark {
  RtsTrackMark({
    required this.x,
    required this.y,
    required this.angle,
    required this.life,
  });
  double x;
  double y;
  double angle;
  double life;
}

class RtsGroundPulse {
  RtsGroundPulse({
    required this.x,
    required this.y,
    required this.color,
    this.isAttack = false,
  });
  double x;
  double y;
  Color color;
  bool isAttack;
  double age = 0;
  static const double duration = 0.72;
}

/// Terrain authoring primitives rendered once into the pre-baked `ui.Image`.
class RtsBasePad {
  const RtsBasePad({
    required this.rect,
    required this.accent,
    required this.biome,
    required this.label,
    this.online = true,
  });
  final Rect rect;
  final Color accent;
  final BiomeType biome;
  final String label;
  final bool online;
}

class RtsRoad {
  const RtsRoad({required this.points, this.width = 28});
  final List<Offset> points;
  final double width;
}

class RtsWaterBody {
  const RtsWaterBody({
    required this.center,
    required this.rx,
    required this.ry,
    this.rotation = 0,
  });
  final Offset center;
  final double rx;
  final double ry;
  final double rotation;
}

class RtsRidge {
  const RtsRidge({required this.rect, required this.seed});
  final Rect rect;
  final int seed;
}

class RtsOrePatch {
  const RtsOrePatch({
    required this.center,
    required this.radius,
    required this.isGem,
    required this.seed,
  });
  final Offset center;
  final double radius;
  final bool isGem;
  final int seed;
}

class RtsTreeProp {
  const RtsTreeProp({
    required this.x,
    required this.y,
    required this.scale,
    required this.seed,
  });
  final double x;
  final double y;
  final double scale;
  final int seed;
}

/// Spatial hash grid providing O(1) hit-testing & nearest-target queries.
class RtsSpatialGrid {
  RtsSpatialGrid({required this.cellSize});

  final double cellSize;
  final Map<int, List<RtsEntity>> _buckets = {};

  int _cell(double v) => (v / cellSize).floor();
  int _pack(int cx, int cy) => ((cx + 32768) << 16) ^ (cy + 32768);

  void rebuild(Iterable<RtsEntity> entities) {
    _buckets.clear();
    for (final e in entities) {
      final k = _pack(_cell(e.x), _cell(e.y));
      (_buckets[k] ??= <RtsEntity>[]).add(e);
    }
  }

  List<RtsEntity> queryRect(Rect rect) {
    final minX = _cell(rect.left);
    final maxX = _cell(rect.right);
    final minY = _cell(rect.top);
    final maxY = _cell(rect.bottom);
    final out = <RtsEntity>[];
    for (var cy = minY; cy <= maxY; cy++) {
      for (var cx = minX; cx <= maxX; cx++) {
        final b = _buckets[_pack(cx, cy)];
        if (b != null) out.addAll(b);
      }
    }
    return out;
  }

  RtsEntity? hitTest(double wx, double wy, {double extraPadding = 12}) {
    final probe = Rect.fromCircle(
      center: Offset(wx, wy),
      radius: 46 + extraPadding,
    );
    final candidates = queryRect(probe);
    RtsEntity? best;
    var bestScore = double.infinity;
    for (final e in candidates) {
      final d = (Offset(e.x, e.y) - Offset(wx, wy)).distance;
      final hitR = e.radius + extraPadding;
      if (d > hitR) continue;
      // Favor units slightly over huge HQ pads when clicking directly on top.
      final categoryBias = e.isUnit
          ? 0.0
          : (e.isResource ? 4.0 : 8.0);
      final score = d + categoryBias;
      if (score < bestScore) {
        bestScore = score;
        best = e;
      }
    }
    return best;
  }
}

/// Complete open-map Red Alert RTS world snapshot (used for BOTH Global
/// Theater and Single-Conversation Skirmish — one unified engine!).
class RtsWorld {
  RtsWorld({
    required this.isSkirmish,
    required this.title,
    required this.bounds,
    required this.terrainSignature,
    required this.biome,
    required this.buildings,
    required this.units,
    required this.resources,
    required this.basePads,
    required this.roads,
    required this.waterBodies,
    required this.ridges,
    required this.orePatches,
    required this.trees,
    required this.powerProduced,
    required this.powerUsed,
    required this.credits,
    this.focusArmy,
    this.arenaSnapshot,
    this.deduplicatedCount = 0,
    this.totalProjectCount = 0,
    this.totalLegionCount = 0,
  }) : _spatial = RtsSpatialGrid(cellSize: 120) {
    rebuildIndex();
  }

  final bool isSkirmish;
  final String title;
  final Rect bounds;
  final int terrainSignature;
  final BiomeType biome;

  final List<RtsEntity> buildings;
  final List<RtsEntity> units;
  final List<RtsEntity> resources;

  // Terrain decoration primitives baked into `RtsTerrainCache`
  final List<RtsBasePad> basePads;
  final List<RtsRoad> roads;
  final List<RtsWaterBody> waterBodies;
  final List<RtsRidge> ridges;
  final List<RtsOrePatch> orePatches;
  final List<RtsTreeProp> trees;

  int powerProduced;
  int powerUsed;
  int credits;

  final BattleArmy? focusArmy;
  final BattleArenaSnapshot? arenaSnapshot;
  final int deduplicatedCount;
  final int totalProjectCount;
  final int totalLegionCount;

  final Map<String, RtsEntity> _byId = {};
  final RtsSpatialGrid _spatial;

  bool get isLowPower => powerUsed > powerProduced;
  double get powerRatio => powerProduced <= 0
      ? 1.0
      : (powerProduced / math.max(1, powerUsed)).clamp(0.0, 2.0);

  void rebuildIndex() {
    _byId.clear();
    for (final b in buildings) {
      _byId[b.id] = b;
    }
    for (final u in units) {
      _byId[u.id] = u;
    }
    for (final r in resources) {
      _byId[r.id] = r;
    }
    rebuildSpatial();
  }

  void rebuildSpatial() {
    _spatial.rebuild(allEntities);
  }

  Iterable<RtsEntity> get allEntities sync* {
    yield* buildings;
    yield* resources;
    yield* units;
  }

  RtsEntity? entityById(String? id) => id == null ? null : _byId[id];

  RtsEntity? hitTest(double wx, double wy, {double extraPadding = 12}) =>
      _spatial.hitTest(wx, wy, extraPadding: extraPadding);

  List<RtsEntity> queryRect(Rect rect) => _spatial.queryRect(rect);

  RtsEntity? nearestMatching(
    double x,
    double y,
    bool Function(RtsEntity e) test, {
    double maxDist = 2000,
  }) {
    RtsEntity? best;
    var bestD2 = maxDist * maxDist;
    for (final e in allEntities) {
      if (!test(e)) continue;
      final dx = e.x - x;
      final dy = e.y - y;
      final d2 = dx * dx + dy * dy;
      if (d2 < bestD2) {
        bestD2 = d2;
        best = e;
      }
    }
    return best;
  }
}
