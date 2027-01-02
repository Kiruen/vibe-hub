import 'dart:math' as math;
import 'dart:ui';
import 'battlefield_models.dart';

/// Broad category of an independent RTS world object.
enum RtsEntityCategory { building, unit, resource }

/// Synchronized clock mode for the battlefield.
enum RtsSessionMode {
  live('实时', '与对话实时状态严格同步：结束即停火待命'),
  replay('回放', '按时间轴逐步重演整场战役建造与交火');

  const RtsSessionMode(this.label, this.subtitle);
  final String label;
  final String subtitle;
}

/// Real-world operational state synchronized from conversation & items.
enum RtsLiveState {
  fighting('激战中', Color(0xFF4ADE80)),
  waiting('待令警戒', Color(0xFFFBBF24)),
  ceasefire('已停火·待命', Color(0xFF94A3B8)),
  errorAlert('战损告警', Color(0xFFEF4444));

  const RtsLiveState(this.label, this.color);
  final String label;
  final Color color;
}

/// Active AI / player order executing on an RTS unit or building.
enum RtsOrderKind {
  idle('驻防待命'),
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

/// Iconic Command & Conquer: Red Alert 2 base structures mapped 1:1 to real
/// conversation infrastructure.
enum RtsBuildingKind {
  hqYard('建造厂', Color(0xFFF59E0B)),
  powerPlant('磁能发电厂', Color(0xFF38BDF8)),
  radarDome('雷达站', Color(0xFFA78BFA)),
  battleLab('作战实验室', Color(0xFFE879F9)),
  warFactory('战车工厂', Color(0xFFFB923C)),
  barracks('兵营', Color(0xFF4ADE80)),
  refinery('矿石精炼厂', Color(0xFFFBBF24)),
  navalYard('海军船坞', Color(0xFF0EA5E9)),
  turret('哨戒炮', Color(0xFFF87171)),
  samSite('防空阵地', Color(0xFFEF4444)),
  helipad('空军停机坪', Color(0xFF2DD4BF)),
  monument('交付纪念碑', Color(0xFFFDE047));

  const RtsBuildingKind(this.label, this.accent);
  final String label;
  final Color accent;
}

/// Independent mobile RTS unit classes mapped cleanly from semantic operations
/// and Harness engines.
enum RtsUnitKind {
  mcv('机动基地车', Color(0xFFA78BFA)),
  apocalypse('天启重坦', Color(0xFFFB923C)),
  tank('犀牛坦克', Color(0xFF38BDF8)),
  artillery('V3火箭车', Color(0xFFF87171)),
  harvester('武装采矿车', Color(0xFFFBBF24)),
  chopper('武装直升机', Color(0xFF22D3EE)),
  drone('火箭飞行兵', Color(0xFF34D399)),
  engineer('战地工程师', Color(0xFFFDE047)),
  infantry('突击步兵', Color(0xFF4ADE80)),
  samVehicle('防空履带车', Color(0xFF60A5FA)),
  destroyer('宙斯盾驱逐舰', Color(0xFF0EA5E9)),
  submarine('攻击潜艇', Color(0xFF0284C7));

  const RtsUnitKind(this.label, this.accent);
  final String label;
  final Color accent;

  bool get isAir =>
      this == RtsUnitKind.chopper || this == RtsUnitKind.drone;

  bool get isNaval =>
      this == RtsUnitKind.destroyer || this == RtsUnitKind.submarine;

  bool get hasTurret =>
      this == RtsUnitKind.tank ||
      this == RtsUnitKind.apocalypse ||
      this == RtsUnitKind.artillery ||
      this == RtsUnitKind.samVehicle ||
      this == RtsUnitKind.destroyer;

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

/// Open-terrain resource veins, intel beacons, construction & hostile targets.
enum RtsResourceKind {
  oreIntermediate('中间产物矿脉', Color(0xFFFBBF24)),
  gemFinal('最终交付金矿', Color(0xFF34D399)),
  intelBeacon('侦察情报信标', Color(0xFF38BDF8)),
  constructionSite('代码施工目标', Color(0xFFFB923C)),
  hostileTarget('演习/异常靶标', Color(0xFFEF4444));

  const RtsResourceKind(this.label, this.accent);
  final String label;
  final Color accent;
}

/// Faction alignment on the open battlefield.
enum RtsFaction { allied, objective, neutral, enemy }

/// Explicit entity lifecycle state derived from durability & build progress.
enum RtsEntityLifecycle {
  spawning('建造中', Color(0xFF38BDF8)),
  active('服役中', Color(0xFF4ADE80)),
  degraded('受损', Color(0xFFFBBF24)),
  critical('危急', Color(0xFFEF4444)),
  destroyed('已摧毁', Color(0xFF64748B));

  const RtsEntityLifecycle(this.label, this.color);
  final String label;
  final Color color;
}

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
  int rank; // 0..N veterancy stars (1..3: ★..★★★, 4+: N⭐)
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

  /// Compact human-readable star badge:
  /// `0 -> ''`, `1..3 -> '★' * rank`, `4+ -> '${rank}⭐'` (e.g. `5⭐`).
  static String formatRankStars(int rank) {
    if (rank <= 0) return '';
    if (rank <= 3) return '★' * rank;
    return '$rank⭐';
  }

  String get rankStars => formatRankStars(rank);

  void gainXp(int amount) {
    xp += amount;
    final int nextRank;
    if (xp < 35) {
      nextRank = 0;
    } else if (xp < 90) {
      nextRank = 1;
    } else if (xp < 180) {
      nextRank = 2;
    } else if (xp < 300) {
      nextRank = 3;
    } else if (xp < 450) {
      nextRank = 4;
    } else {
      nextRank = 5 + ((xp - 450) ~/ 200);
    }
    if (nextRank > rank) rank = nextRank;
  }
}

/// Chronological replay beat mapped strictly from a real conversation turn/op.
class RtsReplayEvent {
  const RtsReplayEvent({
    required this.step,
    required this.entityId,
    required this.label,
    required this.kindLabel,
    required this.accent,
    this.isBuild = false,
    this.failed = false,
  });

  final int step;
  final String entityId;
  final String label;
  final String kindLabel;
  final Color accent;
  final bool isBuild;
  final bool failed;
}

/// A strictly **unique** independent RTS entity (no clones/duplicates!).
class RtsEntity {
  RtsEntity({
    required this.id,
    required this.canonicalKey,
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
    this.filePath,
    this.fullName,
    this.resolutionKey,
    this.sourceQuote,
    this.enemySourceType,
    this.heading = 0,
    this.turretAngle = 0,
    this.order = RtsOrderKind.idle,
    this.defaultOrder = RtsOrderKind.idle,
    this.targetEntityId,
    this.homeEntityId,
    this.goalX,
    this.goalY,
    this.patrolCenterX,
    this.patrolCenterY,
    this.patrolRadius = 90,
    this.isLiveActive = false,
    this.isCompleted = true,
    this.isFailed = false,
    this.stackCount = 1,
    this.spawnOrder = 0,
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
    this.hasSavedPose = false,
    this.ttlSeconds,
    this.isEphemeral = false,
    this.deployProgress = 1.0,
  }) {
    homeX = x;
    homeY = y;
    patrolCenterX ??= x;
    patrolCenterY ??= y;
  }

  final String id;

  /// Guaranteed unique semantic identity across the world (no duplicate clones).
  final String canonicalKey;
  final RtsEntityCategory category;
  final RtsFaction faction;
  final String label;
  String subtitle;
  final String detail;
  final String? sourceId;

  /// Optional real filesystem path on the owning host so shared files &
  /// artifact nodes can open directly in the rich file preview sheet.
  final String? filePath;

  /// Best host file path associated with this entity (explicit [filePath] or
  /// recovered from the first line of [detail] when it looks like a path).
  String? get resolvedFilePath {
    final explicit = filePath?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final first = detail.split('\n').first.trim();
    if (first.isNotEmpty &&
        !first.startsWith('跨对话') &&
        !first.startsWith('【') &&
        (first.contains('/') || first.contains('\\'))) {
      return first;
    }
    return null;
  }

  /// Optional untruncated display name (prevents `ActiveAudioApp...` clipping
  /// in the inspector marquee, long-press menu, and Super Detail Sheet).
  final String? fullName;

  /// Canonical key used to automatically resolve/destroy real enemies once a
  /// later `[x]` checklist item or passing test/analyze/build clears them.
  final String? resolutionKey;

  /// Verbatim source excerpt that justified spawning this real enemy.
  final String? sourceQuote;

  /// `'plan' | 'test_fail' | 'compile_error' | 'runtime_error' | 'llm_verified'`
  final String? enemySourceType;

  /// Best untruncated display name for UI inspection surfaces.
  String get displayFullName {
    final explicit = fullName?.trim();
    if (explicit != null &&
        explicit.isNotEmpty &&
        !explicit.contains('…') &&
        !explicit.contains('...')) {
      return explicit;
    }
    final clipped = label.contains('…') || label.contains('...');
    if (!clipped) return (explicit != null && explicit.isNotEmpty) ? explicit : label;
    if (id.startsWith('army:') && armyRef != null) {
      final rawTitle = armyRef!.rawTitle.trim();
      if (rawTitle.isNotEmpty) return rawTitle;
      final title = armyRef!.title.trim();
      if (title.isNotEmpty) return title;
    }
    // Recover infix-truncated town/project building names like `bilibili-ex... 电厂`.
    final town = townRef;
    if (town != null && town.displayFullLabel != town.label) {
      if (label == town.label) return town.displayFullLabel;
      if (label.startsWith(town.label)) {
        return '${town.displayFullLabel}${label.substring(town.label.length)}';
      }
    }
    if (detail.trim().isNotEmpty) {
      final firstLine = detail.split('\n').first.trim();
      if (firstLine.isNotEmpty &&
          !firstLine.startsWith('跨对话') &&
          !firstLine.startsWith('【') &&
          firstLine.length <= 200) {
        final norm = firstLine.replaceAll('\\', '/');
        final seg = norm.split('/').where((p) => p.isNotEmpty).lastOrNull;
        if (seg != null && seg.contains('.') && seg.length > label.length) {
          return seg;
        }
      }
    }
    if (canonicalKey.startsWith('gfile:')) {
      final tail = canonicalKey.substring(6).split('/').lastOrNull;
      if (tail != null && tail.isNotEmpty) return tail;
    }
    return (explicit != null && explicit.isNotEmpty) ? explicit : label;
  }

  final RtsBuildingKind? buildingKind;
  final RtsUnitKind? unitKind;
  final RtsResourceKind? resourceKind;

  late final double homeX;
  late final double homeY;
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
  final RtsOrderKind defaultOrder;
  String? targetEntityId;
  String? homeEntityId;
  double? goalX;
  double? goalY;
  double? patrolCenterX;
  double? patrolCenterY;
  double patrolRadius;

  /// Strictly true ONLY when the underlying thread/item is actually running!
  bool isLiveActive;
  bool isCompleted;
  bool isFailed;

  /// How many repeated operations/hits folded into this single unique entity.
  final int stackCount;

  /// Chronological step index for Replay mode (`0..totalReplaySteps`).
  final int spawnOrder;

  final bool pinned;
  final bool unread;
  bool hasPendingPrompt;
  final bool isFinal;
  final bool showLabel;
  final int labelPriority;
  final int seed;
  final int squadSize;
  final double baseScale;

  // Dynamic runtime animation states
  double cooldown = 0;
  double hitFlash = 0;
  double lastHitTime = -99;
  double recoil = 0;
  double animPhase = 0;
  double orbitAngle = 0;
  double taskTimer = 0;
  double trailTimer = 0;
  double smokeTimer = 0;
  bool isPlayerOrdered;
  bool hasSavedPose;

  /// Optional lifetime in seconds for ephemeral summons / error raiders.
  double? ttlSeconds;
  double ageSeconds = 0;
  final bool isEphemeral;

  /// Smooth entrance/rollout progress (`0.0 -> 1.0`) so entities never pop in.
  double deployProgress;

  // Spatial-grid incremental tracking (avoids full 3,800-entity rebuilds).
  bool hasSpatialCell = false;
  int spatialCellKey = 0;

  // Zero-regex lazy-cached squad ownership & gfile reference keys.
  bool _squadKeyResolved = false;
  String? _cachedSquadKey;

  static const _inlMarkers = <String>[
    ':op:',
    ':art:',
    ':tgt:',
    ':enemy:',
    ':mon:',
    ':unit:',
    ':bldg:',
    ':res:',
  ];

  /// Fast zero-RegExp owning conversation squad key (memoized once per entity).
  String? get cachedSquadKey {
    if (_squadKeyResolved) return _cachedSquadKey;
    _squadKeyResolved = true;
    final refKey = armyRef?.key;
    if (refKey != null && refKey.isNotEmpty) {
      return _cachedSquadKey = refKey;
    }
    if (id.startsWith('army:')) {
      final tail = id.substring(5);
      return _cachedSquadKey = tail.isEmpty ? null : tail;
    }
    if (id.startsWith('inl:')) {
      final body = id.substring(4);
      var bestIdx = -1;
      for (var i = 0; i < _inlMarkers.length; i++) {
        final idx = body.indexOf(_inlMarkers[i]);
        if (idx > 0 && (bestIdx < 0 || idx < bestIdx)) bestIdx = idx;
      }
      if (bestIdx > 0) {
        return _cachedSquadKey = body.substring(0, bestIdx);
      }
      final sep = body.lastIndexOf(':');
      if (sep > 0) {
        return _cachedSquadKey = body.substring(0, sep);
      }
      return _cachedSquadKey = body.isEmpty ? null : body;
    }
    return _cachedSquadKey = null;
  }

  /// True when this `gfile:` shared node references [squadKey] (fast substring).
  @pragma('vm:prefer-inline')
  bool gfileMentionsSquad(String squadKey) =>
      id.startsWith('gfile:') && detail.contains(squadKey);

  /// Smooth exit/retreat state before an ephemeral unit leaves the map edge.
  bool isRetreating = false;
  double retreatElapsed = 0;

  /// Brief wreckage smoke/fade timer (`> 0` while dying) before removal.
  double deathTimer = 0;

  // Domain references for deep inspection / navigation
  final BattleArmy? armyRef;
  final BattleTown? townRef;
  final BattleArtifactNode? artifactRef;
  final BattleOpDetail? opRef;

  bool get isDying => deathTimer > 0;
  bool get active => !isDying && (isLiveActive || isPlayerOrdered || isEnemy || isRetreating);
  bool get isEnemy => faction == RtsFaction.enemy;
  bool get isBuilding => category == RtsEntityCategory.building;
  bool get isUnit => category == RtsEntityCategory.unit;
  bool get isResource => category == RtsEntityCategory.resource;
  bool get isAir => unitKind?.isAir ?? false;
  bool get isNaval => unitKind?.isNaval ?? false;

  RtsEntityLifecycle get lifecycle {
    if (stats.hp <= 0 || isDying) return RtsEntityLifecycle.destroyed;
    if (stats.buildProgress < 0.99 || deployProgress < 0.95) {
      return RtsEntityLifecycle.spawning;
    }
    final r = stats.hpRatio;
    if (r < 0.25) return RtsEntityLifecycle.critical;
    if (r < 0.50) return RtsEntityLifecycle.degraded;
    return RtsEntityLifecycle.active;
  }

  String get typeLabel {
    if (buildingKind != null) return buildingKind!.label;
    if (unitKind != null) return unitKind!.label;
    if (resourceKind != null) return resourceKind!.label;
    return '目标';
  }

  Color get accentColor {
    if (isEnemy) return const Color(0xFFF43F5E);
    if (isFailed) return const Color(0xFFEF4444);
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
  RtsCrater({
    required this.x,
    required this.y,
    required this.radius,
    this.alpha = 0.55,
  });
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
    this.drawPerimeterWalls = false,
  });
  final Rect rect;
  final Color accent;
  final BiomeType biome;
  final String label;
  final bool online;
  final bool drawPerimeterWalls;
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

/// Spatial hash grid providing O(1) hit-testing, zero-allocation rect queries,
/// and O(local-radius) nearest-target searches even with 3,000+ entities.
class RtsSpatialGrid {
  RtsSpatialGrid({required this.cellSize});

  final double cellSize;
  final Map<int, List<RtsEntity>> _buckets = {};
  final List<List<RtsEntity>> _pool = [];

  int _cell(double v) => (v / cellSize).floor();
  int _pack(int cx, int cy) => ((cx + 32768) << 16) ^ (cy + 32768);

  void _clearAndPool() {
    for (final list in _buckets.values) {
      for (var i = 0; i < list.length; i++) {
        list[i].hasSpatialCell = false;
      }
      list.clear();
      _pool.add(list);
    }
    _buckets.clear();
  }

  void _insertAtKey(RtsEntity e, int k) {
    var bucket = _buckets[k];
    if (bucket == null) {
      bucket = _pool.isNotEmpty ? _pool.removeLast() : <RtsEntity>[];
      _buckets[k] = bucket;
    }
    bucket.add(e);
    e.hasSpatialCell = true;
    e.spatialCellKey = k;
  }

  void _insert(RtsEntity e) {
    _insertAtKey(e, _pack(_cell(e.x), _cell(e.y)));
  }

  /// Insert a single newly added entity in O(1) without rebuilding the grid.
  void insert(RtsEntity e) {
    remove(e);
    _insert(e);
  }

  /// Remove a single entity from its current spatial bucket in O(1).
  void remove(RtsEntity e) {
    if (!e.hasSpatialCell) return;
    final oldBucket = _buckets[e.spatialCellKey];
    if (oldBucket != null) {
      final idx = oldBucket.indexOf(e);
      if (idx >= 0) {
        final last = oldBucket.removeLast();
        if (idx < oldBucket.length) oldBucket[idx] = last;
      }
      if (oldBucket.isEmpty) {
        _buckets.remove(e.spatialCellKey);
        _pool.add(oldBucket);
      }
    }
    e.hasSpatialCell = false;
  }

  /// Incrementally update [e]'s bucket when it moves. Returns `true` iff it
  /// crossed a cell boundary (zero work when moving within the same cell!).
  bool moveEntity(RtsEntity e) {
    final newKey = _pack(_cell(e.x), _cell(e.y));
    if (e.hasSpatialCell && e.spatialCellKey == newKey) return false;
    remove(e);
    _insertAtKey(e, newKey);
    return true;
  }

  void rebuild(Iterable<RtsEntity> entities) {
    _clearAndPool();
    for (final e in entities) {
      _insert(e);
    }
  }

  void rebuildLists(
    List<RtsEntity> buildings,
    List<RtsEntity> resources,
    List<RtsEntity> units,
  ) {
    _clearAndPool();
    for (var i = 0; i < buildings.length; i++) {
      _insert(buildings[i]);
    }
    for (var i = 0; i < resources.length; i++) {
      _insert(resources[i]);
    }
    for (var i = 0; i < units.length; i++) {
      _insert(units[i]);
    }
  }

  void queryRectInto(Rect rect, List<RtsEntity> out) {
    out.clear();
    final minX = _cell(rect.left);
    final maxX = _cell(rect.right);
    final minY = _cell(rect.top);
    final maxY = _cell(rect.bottom);
    for (var cy = minY; cy <= maxY; cy++) {
      for (var cx = minX; cx <= maxX; cx++) {
        final b = _buckets[_pack(cx, cy)];
        if (b != null) out.addAll(b);
      }
    }
  }

  List<RtsEntity> queryRect(Rect rect) {
    final out = <RtsEntity>[];
    queryRectInto(rect, out);
    return out;
  }

  RtsEntity? nearestMatching(
    double x,
    double y,
    bool Function(RtsEntity e) test, {
    required double maxDist,
  }) {
    if (maxDist <= 0) return null;
    // Expand concentric square rings outward so close matches finish in O(local)
    // while guaranteeing mathematically exact Euclidean nearest-neighbor results.
    final step = cellSize * 3.0;
    RtsEntity? best;
    var bestD2 = maxDist * maxDist;
    var prevMinX = 0;
    var prevMaxX = -1;
    var prevMinY = 0;
    var prevMaxY = -1;
    var radius = step < maxDist ? step : maxDist;
    while (true) {
      final minX = _cell(x - radius);
      final maxX = _cell(x + radius);
      final minY = _cell(y - radius);
      final maxY = _cell(y + radius);
      for (var cy = minY; cy <= maxY; cy++) {
        final inInnerY = cy >= prevMinY && cy <= prevMaxY;
        for (var cx = minX; cx <= maxX; cx++) {
          if (inInnerY && cx >= prevMinX && cx <= prevMaxX) continue;
          final b = _buckets[_pack(cx, cy)];
          if (b == null) continue;
          for (var i = 0; i < b.length; i++) {
            final e = b[i];
            final dx = e.x - x;
            final dy = e.y - y;
            final d2 = dx * dx + dy * dy;
            if (d2 >= bestD2) continue;
            if (!test(e)) continue;
            bestD2 = d2;
            best = e;
          }
        }
      }
      if (best != null && bestD2 <= radius * radius) {
        return best;
      }
      if (radius >= maxDist) {
        return best;
      }
      prevMinX = minX;
      prevMaxX = maxX;
      prevMinY = minY;
      prevMaxY = maxY;
      final limit = best != null ? math.min(maxDist, math.sqrt(bestD2)) : maxDist;
      if (limit <= radius) return best;
      final next = radius + step;
      radius = next < limit ? next : limit;
    }
  }

  RtsEntity? hitTest(
    double wx,
    double wy, {
    double extraPadding = 12,
    bool Function(RtsEntity e)? visibleFilter,
  }) {
    final probe = Rect.fromCircle(
      center: Offset(wx, wy),
      radius: 48 + extraPadding,
    );
    final candidates = queryRect(probe);
    RtsEntity? best;
    var bestScore = double.infinity;
    for (final e in candidates) {
      if (visibleFilter != null && !visibleFilter(e)) continue;
      final d = (Offset(e.x, e.y) - Offset(wx, wy)).distance;
      final hitR = e.radius + extraPadding;
      if (d > hitR) continue;
      final categoryBias = e.isUnit ? 0.0 : (e.isResource ? 4.0 : 8.0);
      final score = d + categoryBias;
      if (score < bestScore) {
        bestScore = score;
        best = e;
      }
    }
    return best;
  }
}

/// High-level semantic task stage inferred from a conversation's real items.
enum RtsTaskPhase {
  planning('方案规划', '规划', Color(0xFF93C5FD)),
  recon('情报侦察', '侦察', Color(0xFF38BDF8)),
  editing('代码施工', '施工', Color(0xFFFBBF24)),
  building('总装构建', '构建', Color(0xFFA78BFA)),
  testing('实弹测试', '测试', Color(0xFFFB923C)),
  debugging('异常排障', '排障', Color(0xFFEF4444)),
  shipping('推送部署', '交付', Color(0xFF34D399)),
  waiting('等待确认', '待令', Color(0xFFFDE047)),
  completed('已完工停火', '完工', Color(0xFF94A3B8));

  const RtsTaskPhase(this.label, this.shortLabel, this.color);
  final String label;
  final String shortLabel;
  final Color color;
}

/// Concise task-phase & live-action summary attached to each conversation.
class RtsConversationPhaseInfo {
  const RtsConversationPhaseInfo({
    required this.armyKey,
    required this.armyTitle,
    required this.phase,
    required this.progress,
    required this.currentAction,
    this.recentActions = const [],
    this.completedSteps = 0,
    this.totalSteps = 0,
    this.turnCount = 0,
    this.updatedAtMs = 0,
  });

  final String armyKey;
  final String armyTitle;
  final RtsTaskPhase phase;
  final double progress;
  final String currentAction;
  final List<String> recentActions;
  final int completedSteps;
  final int totalSteps;
  final int turnCount;
  final int updatedAtMs;
}

/// Complete open-map Red Alert 2 RTS world snapshot.
class RtsWorld {
  RtsWorld({
    required this.isSkirmish,
    required this.title,
    required this.bounds,
    required this.terrainSignature,
    required this.biome,
    required this.liveState,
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
    this.replayTimeline = const [],
    this.focusArmy,
    this.arenaSnapshot,
    this.deduplicatedCount = 0,
    this.mergedOpCount = 0,
    this.totalProjectCount = 0,
    this.totalLegionCount = 0,
    this.activeRunningCount = 0,
    this.failedCount = 0,
  }) : _spatial = RtsSpatialGrid(cellSize: 120) {
    rebuildIndex();
  }

  final bool isSkirmish;
  final String title;
  final Rect bounds;
  final int terrainSignature;
  final BiomeType biome;

  /// Strictly reflects real-time conversation/theater status!
  final RtsLiveState liveState;

  final List<RtsEntity> buildings;
  final List<RtsEntity> units;
  final List<RtsEntity> resources;

  final List<RtsBasePad> basePads;
  final List<RtsRoad> roads;
  final List<RtsWaterBody> waterBodies;
  final List<RtsRidge> ridges;
  final List<RtsOrePatch> orePatches;
  final List<RtsTreeProp> trees;

  /// Chronological replay timeline (real conversation sequence).
  List<RtsReplayEvent> replayTimeline;

  int powerProduced;
  int powerUsed;
  int credits;

  BattleArmy? focusArmy;
  BattleArenaSnapshot? arenaSnapshot;
  final int deduplicatedCount;
  int mergedOpCount;
  final int totalProjectCount;
  final int totalLegionCount;
  final int activeRunningCount;
  final int failedCount;

  /// Latest inferred task phase & concrete action snippet per conversation key.
  final Map<String, RtsConversationPhaseInfo> phaseByArmyKey = {};

  /// Conversations whose local battlefield has been expanded at full scale.
  /// Once expanded, background refreshes never shrink them back to compact mode.
  final Set<String> expandedArmyKeys = {};

  final Map<String, RtsEntity> _byId = {};
  final Map<String, Set<String>> _inlineIdsByArmyKey = {};
  final Map<String, Set<String>> _squadUnitIdsByArmyKey = {};
  final RtsSpatialGrid _spatial;
  bool spatialDirty = false;
  int enemyCount = 0;
  int enemyUnitCount = 0;
  int sharedFileCount = 0;

  static String? _inlineArmyKeyOf(RtsEntity entity) {
    final id = entity.id;
    if (!id.startsWith('inl:')) return null;
    final refKey = entity.armyRef?.key;
    if (refKey != null && id.startsWith('inl:$refKey:')) {
      return refKey;
    }
    // `army.key` is normally `<hostId>::<threadId>`, while the local suffix may
    // also contain colons (e.g. `inl:h1::t1:cmd:git_push`). Skip `::` first.
    final dbl = id.indexOf('::', 4);
    final sep = id.indexOf(':', dbl >= 0 ? dbl + 2 : 4);
    return sep > 4 ? id.substring(4, sep) : null;
  }

  void _trackEntity(RtsEntity entity) {
    final inlKey = _inlineArmyKeyOf(entity);
    if (inlKey != null) {
      (_inlineIdsByArmyKey[inlKey] ??= <String>{}).add(entity.id);
    }
    if (entity.isUnit && !entity.isEnemy && entity.armyRef != null) {
      (_squadUnitIdsByArmyKey[entity.armyRef!.key] ??= <String>{}).add(entity.id);
    }
  }

  void _untrackEntity(RtsEntity entity) {
    final inlKey = _inlineArmyKeyOf(entity);
    if (inlKey != null) {
      final bucket = _inlineIdsByArmyKey[inlKey];
      if (bucket != null) {
        bucket.remove(entity.id);
        if (bucket.isEmpty) _inlineIdsByArmyKey.remove(inlKey);
      }
    }
    if (entity.isUnit && !entity.isEnemy && entity.armyRef != null) {
      final bucket = _squadUnitIdsByArmyKey[entity.armyRef!.key];
      if (bucket != null) {
        bucket.remove(entity.id);
        if (bucket.isEmpty) _squadUnitIdsByArmyKey.remove(entity.armyRef!.key);
      }
    }
  }

  /// O(local army size) lookup of inline entities (`inl:<armyKey>:*`).
  Iterable<RtsEntity> inlineEntitiesOf(String armyKey) sync* {
    final ids = _inlineIdsByArmyKey[armyKey];
    if (ids == null || ids.isEmpty) return;
    for (final id in ids) {
      final e = _byId[id];
      if (e != null) yield e;
    }
  }

  /// Snapshot list of inline entity IDs (`inl:<armyKey>:*`) safe for mutation.
  List<String> inlineIdsOf(String armyKey) {
    final ids = _inlineIdsByArmyKey[armyKey];
    if (ids == null || ids.isEmpty) return const <String>[];
    return ids.toList(growable: false);
  }

  /// O(local army size) count of inline units (`inl:<armyKey>:*`).
  int inlineUnitCountOf(String armyKey) {
    final ids = _inlineIdsByArmyKey[armyKey];
    if (ids == null || ids.isEmpty) return 0;
    var count = 0;
    for (final id in ids) {
      final e = _byId[id];
      if (e != null && e.isUnit) count++;
    }
    return count;
  }

  /// O(squad size) lookup of allied units belonging to [armyKey] (including
  /// `army:<key>`, `inl:<key>:*`, and any unit referencing `armyRef.key`).
  List<RtsEntity> squadUnitsOf(String armyKey) {
    final out = <RtsEntity>[];
    final seen = <String>{};
    final squadIds = _squadUnitIdsByArmyKey[armyKey];
    if (squadIds != null) {
      for (final id in squadIds) {
        final e = _byId[id];
        if (e != null && e.isUnit && !e.isEnemy && seen.add(id)) {
          out.add(e);
        }
      }
    }
    final inlIds = _inlineIdsByArmyKey[armyKey];
    if (inlIds != null) {
      for (final id in inlIds) {
        if (!seen.add(id)) continue;
        final e = _byId[id];
        if (e != null && e.isUnit && !e.isEnemy) {
          out.add(e);
        }
      }
    }
    final leader = _byId['army:$armyKey'];
    if (leader != null && leader.isUnit && !leader.isEnemy && seen.add(leader.id)) {
      out.add(leader);
    }
    return out;
  }

  bool get isLowPower => powerUsed > powerProduced;
  double get powerRatio => powerProduced <= 0
      ? 1.0
      : (powerProduced / math.max(1, powerUsed)).clamp(0.0, 2.0);
  int get maxReplayStep =>
      replayTimeline.isEmpty ? 0 : replayTimeline.last.step;

  /// Incrementally relocate [entity] in the spatial hash grid in O(1).
  bool moveEntityInSpatial(RtsEntity entity) {
    if (spatialDirty) return false;
    return _spatial.moveEntity(entity);
  }

  /// Dynamically add a new unique entity (used by `RtsCommandApi` & inline op deployment).
  /// Pass `rebuild: false` during batch inserts and call [rebuildSpatial] once at the end.
  void addEntity(RtsEntity entity, {bool rebuild = true}) {
    if (_byId.containsKey(entity.id)) {
      removeEntity(entity.id, rebuild: rebuild, reclaimPower: false);
    }
    if (entity.isBuilding) {
      buildings.add(entity);
    } else if (entity.isResource) {
      resources.add(entity);
    } else {
      units.add(entity);
    }
    _byId[entity.id] = entity;
    _trackEntity(entity);
    if (rebuild) {
      if (spatialDirty) {
        rebuildSpatial();
      } else {
        _spatial.insert(entity);
        if (entity.isEnemy && entity.stats.hp > 0) {
          enemyCount++;
          if (entity.isUnit) enemyUnitCount++;
        }
        if (entity.id.startsWith('gfile:') && entity.stackCount >= 2) {
          sharedFileCount++;
        }
      }
    } else {
      spatialDirty = true;
    }
  }

  /// Dynamically remove an entity by id (used by `destroy_structure` / `destroy_unit`).
  /// Reclaims allied building `powerDelta` automatically unless [reclaimPower] is false.
  RtsEntity? removeEntity(
    String id, {
    bool rebuild = true,
    bool reclaimPower = true,
  }) {
    final removed = _byId.remove(id);
    if (removed == null) return null;
    _untrackEntity(removed);
    if (removed.isBuilding) {
      buildings.removeWhere((e) => e.id == id);
    } else if (removed.isResource) {
      resources.removeWhere((e) => e.id == id);
    } else {
      units.removeWhere((e) => e.id == id);
    }
    if (reclaimPower && removed.isBuilding && !removed.isEnemy) {
      final pd = removed.stats.powerDelta;
      if (pd > 0) {
        powerProduced = math.max(0, powerProduced - pd);
      } else if (pd < 0) {
        powerUsed = math.max(0, powerUsed + pd);
      }
    }
    if (rebuild) {
      if (spatialDirty) {
        rebuildSpatial();
      } else {
        _spatial.remove(removed);
        if (removed.isEnemy && removed.stats.hp > 0) {
          enemyCount = math.max(0, enemyCount - 1);
          if (removed.isUnit) enemyUnitCount = math.max(0, enemyUnitCount - 1);
        }
        if (removed.id.startsWith('gfile:') && removed.stackCount >= 2) {
          sharedFileCount = math.max(0, sharedFileCount - 1);
        }
      }
    } else {
      spatialDirty = true;
    }
    return removed;
  }

  /// Batch-remove multiple entities in a single pass per affected category
  /// instead of N full-list scans.
  int removeEntities(
    Set<String> ids, {
    bool rebuild = true,
    bool reclaimPower = true,
  }) {
    if (ids.isEmpty) return 0;
    final removedIds = <String>{};
    var hasBld = false;
    var hasRes = false;
    var hasUnit = false;
    for (final id in ids) {
      final removed = _byId.remove(id);
      if (removed == null) continue;
      removedIds.add(id);
      _untrackEntity(removed);
      if (removed.isBuilding) {
        hasBld = true;
        if (reclaimPower && !removed.isEnemy) {
          final pd = removed.stats.powerDelta;
          if (pd > 0) {
            powerProduced = math.max(0, powerProduced - pd);
          } else if (pd < 0) {
            powerUsed = math.max(0, powerUsed + pd);
          }
        }
      } else if (removed.isResource) {
        hasRes = true;
      } else {
        hasUnit = true;
      }
      if (rebuild && !spatialDirty) {
        _spatial.remove(removed);
        if (removed.isEnemy && removed.stats.hp > 0) {
          enemyCount = math.max(0, enemyCount - 1);
          if (removed.isUnit) enemyUnitCount = math.max(0, enemyUnitCount - 1);
        }
        if (removed.id.startsWith('gfile:') && removed.stackCount >= 2) {
          sharedFileCount = math.max(0, sharedFileCount - 1);
        }
      } else {
        spatialDirty = true;
      }
    }
    if (hasBld) buildings.removeWhere((e) => removedIds.contains(e.id));
    if (hasRes) resources.removeWhere((e) => removedIds.contains(e.id));
    if (hasUnit) units.removeWhere((e) => removedIds.contains(e.id));
    if (rebuild && spatialDirty) rebuildSpatial();
    return removedIds.length;
  }

  void rebuildIndex() {
    _byId.clear();
    _inlineIdsByArmyKey.clear();
    _squadUnitIdsByArmyKey.clear();
    for (var i = 0; i < buildings.length; i++) {
      final e = buildings[i];
      _byId[e.id] = e;
      _trackEntity(e);
    }
    for (var i = 0; i < units.length; i++) {
      final e = units[i];
      _byId[e.id] = e;
      _trackEntity(e);
    }
    for (var i = 0; i < resources.length; i++) {
      final e = resources[i];
      _byId[e.id] = e;
      _trackEntity(e);
    }
    rebuildSpatial();
  }

  void rebuildSpatial() {
    _spatial.rebuildLists(buildings, resources, units);
    var enemies = 0;
    var enemyUnits = 0;
    for (var i = 0; i < buildings.length; i++) {
      if (buildings[i].isEnemy && buildings[i].stats.hp > 0) enemies++;
    }
    for (var i = 0; i < units.length; i++) {
      if (units[i].isEnemy && units[i].stats.hp > 0) {
        enemies++;
        enemyUnits++;
      }
    }
    var shared = 0;
    for (var i = 0; i < resources.length; i++) {
      final r = resources[i];
      if (r.id.startsWith('gfile:') && r.stackCount >= 2) shared++;
    }
    enemyCount = enemies;
    enemyUnitCount = enemyUnits;
    sharedFileCount = shared;
    spatialDirty = false;
  }

  Iterable<RtsEntity> get allEntities sync* {
    yield* buildings;
    yield* resources;
    yield* units;
  }

  RtsEntity? entityById(String? id) => id == null ? null : _byId[id];

  RtsEntity? hitTest(
    double wx,
    double wy, {
    double extraPadding = 12,
    bool Function(RtsEntity e)? visibleFilter,
  }) =>
      _spatial.hitTest(
        wx,
        wy,
        extraPadding: extraPadding,
        visibleFilter: visibleFilter,
      );

  List<RtsEntity> queryRect(Rect rect) => _spatial.queryRect(rect);

  void queryRectInto(Rect rect, List<RtsEntity> out) =>
      _spatial.queryRectInto(rect, out);

  RtsEntity? nearestMatching(
    double x,
    double y,
    bool Function(RtsEntity e) test, {
    double maxDist = 2000,
  }) {
    if (!spatialDirty) {
      return _spatial.nearestMatching(x, y, test, maxDist: maxDist);
    }
    RtsEntity? best;
    var bestD2 = maxDist * maxDist;
    for (var i = 0; i < units.length; i++) {
      final e = units[i];
      final dx = e.x - x;
      final dy = e.y - y;
      final d2 = dx * dx + dy * dy;
      if (d2 >= bestD2 || !test(e)) continue;
      bestD2 = d2;
      best = e;
    }
    for (var i = 0; i < buildings.length; i++) {
      final e = buildings[i];
      final dx = e.x - x;
      final dy = e.y - y;
      final d2 = dx * dx + dy * dy;
      if (d2 >= bestD2 || !test(e)) continue;
      bestD2 = d2;
      best = e;
    }
    for (var i = 0; i < resources.length; i++) {
      final e = resources[i];
      final dx = e.x - x;
      final dy = e.y - y;
      final d2 = dx * dx + dy * dy;
      if (d2 >= bestD2 || !test(e)) continue;
      bestD2 = d2;
      best = e;
    }
    return best;
  }
}
