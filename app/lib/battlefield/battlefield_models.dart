import 'dart:math' as math;
import 'dart:ui';

/// Top-level rendering perspective inside the Battlefield screen.
enum BattleViewMode {
  globalTheater('全局战区', '总览所有主机战区、集团军与下级军团'),
  arenaDiorama('单场激战', '放大单个对话的现代战争战术沙盘');

  const BattleViewMode(this.label, this.subtitle);
  final String label;
  final String subtitle;
}

/// How conversations are organized into territorial formations on the map.
enum BattleLayoutMode {
  project('战区 · 集团军', '按主机划战区，项目建集团军，对话为下级军团'),
  aiCategory('情报领地', '按 AI 分类树划分作战扇区'),
  harness('兵种编制', '按 Harness 六大现代兵种编队'),
  status('战备态势', '按激战 / 置顶 / 待命 / 离线四线布阵');

  const BattleLayoutMode(this.label, this.subtitle);
  final String label;
  final String subtitle;
}

/// Atmospheric lighting preset inspired by modern tactical ops displays.
enum BattleTimeOfDay {
  auto('随时间'),
  morning('白昼'),
  dusk('警戒'),
  night('夜视');

  const BattleTimeOfDay(this.label);
  final String label;

  /// Resolve `auto` to a concrete time of day based on local clock hour.
  BattleTimeOfDay resolve(DateTime now) {
    if (this != BattleTimeOfDay.auto) return this;
    final h = now.hour;
    if (h >= 6 && h < 17) return BattleTimeOfDay.morning;
    if (h >= 17 && h < 20) return BattleTimeOfDay.dusk;
    return BattleTimeOfDay.night;
  }
}

/// Rendering fidelity / resource budget preset.
enum BattleQuality {
  eco('节能', maxParticlesCap: 40, ambientScale: 0.4, terrainScale: 0.75),
  balanced('均衡', maxParticlesCap: 96, ambientScale: 0.8, terrainScale: 1.0),
  ultra('极致', maxParticlesCap: 180, ambientScale: 1.0, terrainScale: 1.0);

  const BattleQuality(
    this.label, {
    required this.maxParticlesCap,
    required this.ambientScale,
    required this.terrainScale,
  });
  final String label;
  final int maxParticlesCap;
  final double ambientScale;
  final double terrainScale;
}

/// Label visibility rule to reduce visual clutter and text rasterization cost.
enum BattleLabelDensity {
  minimal('精简'),
  auto('智能'),
  all('全部');

  const BattleLabelDensity(this.label);
  final String label;
}

/// Camera Level-of-Detail tier driven by zoom factor.
enum BattleLod {
  strategic,
  tactical,
  closeup,
}

/// Distinct modern-warfare terrain sectors mapped to hosts, projects, or realms.
enum BiomeType {
  oliveBase, // olive drab tactical base
  desertOps, // arid desert forward operating base
  urbanGrid, // slate asphalt command district
  alpineRadar, // cool highland radar site
  coastalPort, // teal coastal naval/logistics port
  frozenReserve, // cold twilight reserve / offline sector
}

/// Modern-warfare unit class mapped from Harness engine.
enum UnitClass {
  tank('主战坦克', 'Codex', Color(0xFF38BDF8)),
  chopper('武装直升机', 'Antigravity', Color(0xFF22D3EE)),
  commandVec('装甲指挥车', 'T3', Color(0xFFA78BFA)),
  drone('侦察无人机', 'ChatGPT', Color(0xFF34D399)),
  samRadar('防空雷达站', 'Gemini', Color(0xFF60A5FA)),
  specOps('特种突击队', 'Gemini CLI', Color(0xFF4ADE80));

  const UnitClass(this.className, this.harnessLabel, this.color);
  final String className;
  final String harnessLabel;
  final Color color;

  static UnitClass fromHarnessId(String id) {
    switch (id.toLowerCase()) {
      case 'antigravity':
        return UnitClass.chopper;
      case 't3':
        return UnitClass.commandVec;
      case 'chatgpt':
        return UnitClass.drone;
      case 'gemini':
        return UnitClass.samRadar;
      case 'gemini-cli':
        return UnitClass.specOps;
      case 'codex':
      default:
        return UnitClass.tank;
    }
  }
}

/// Operational stance of a conversation legion.
enum ArmyStance {
  fighting('激战中'),
  waiting('待指令'),
  paused('已暂停'),
  stopped('已撤防'),
  offline('失联'),
  camping('待命中'),
  archived('封存库');

  const ArmyStance(this.label);
  final String label;
}

/// Concrete tactical operation type synthesized from tool calls & turns.
enum TacticalOpKind {
  read('侦察·读', Color(0xFF38BDF8)),
  write('施工·写', Color(0xFFFB923C)),
  edit('改装·改', Color(0xFFF59E0B)),
  command('炮火·令', Color(0xFFF87171)),
  reasoning('雷达·算', Color(0xFFC084FC)),
  plan('作战·图', Color(0xFF2DD4BF)),
  subagent('空降·援', Color(0xFF818CF8)),
  prompt('电令', Color(0xFFFDE047)),
  error('战损', Color(0xFFEF4444));

  const TacticalOpKind(this.label, this.color);
  final String label;
  final Color color;
}

/// Whether a file/artifact produced during conversation is intermediate or final.
enum ArtifactTier {
  intermediate('中间产物', Color(0xFFFBBF24)),
  finalProduct('最终产物', Color(0xFF34D399));

  const ArtifactTier(this.label, this.color);
  final String label;
  final Color color;
}

/// Aggregated file/artifact node rendered inside the Single-Conversation Arena.
class BattleArtifactNode {
  const BattleArtifactNode({
    required this.id,
    required this.label,
    required this.path,
    required this.isRead,
    required this.isWrite,
    required this.tier,
    required this.additions,
    required this.deletions,
    required this.hits,
    required this.active,
  });

  final String id;
  final String label;
  final String path;
  final bool isRead;
  final bool isWrite;
  final ArtifactTier tier;
  final int additions;
  final int deletions;
  final int hits;
  final bool active;
}

/// Active or recent combat action slot in the center frontline of an arena.
class BattleOpSlot {
  const BattleOpSlot({
    required this.id,
    required this.kind,
    required this.label,
    required this.detail,
    required this.active,
    required this.failed,
    required this.x,
    required this.y,
    this.targetId,
    this.additions = 0,
    this.deletions = 0,
  });

  final String id;
  final TacticalOpKind kind;
  final String label;
  final String detail;
  final bool active;
  final bool failed;
  final double x;
  final double y;
  final String? targetId;
  final int additions;
  final int deletions;
}

/// Positioned artifact node inside a single-conversation Battle Arena.
class BattleArenaArtifact {
  const BattleArenaArtifact({
    required this.node,
    required this.zone, // 'read' | 'write' | 'intermediate' | 'final'
    required this.x,
    required this.y,
  });

  final BattleArtifactNode node;
  final String zone;
  final double x;
  final double y;
}

/// Animated combat beam / supply link inside the Arena Diorama.
class BattleArenaLink {
  const BattleArenaLink({
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    required this.kind,
    required this.active,
    this.isFinal = false,
  });

  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final TacticalOpKind kind;
  final bool active;
  final bool isFinal;
}

/// Compact summary counts of cached operations & artifacts on a conversation.
class BattleArtifactSummary {
  const BattleArtifactSummary({
    this.readOps = 0,
    this.writeOps = 0,
    this.cmdOps = 0,
    this.reasoningOps = 0,
    this.intermediateCount = 0,
    this.finalCount = 0,
    this.activeBgCount = 0,
  });

  final int readOps;
  final int writeOps;
  final int cmdOps;
  final int reasoningOps;
  final int intermediateCount;
  final int finalCount;
  final int activeBgCount;
}

/// Full operation detail record for inspecting a sub-legion's concrete
/// combat actions (commands, reads, writes, diffs, reasoning, subagents).
class BattleOpDetail {
  const BattleOpDetail({
    required this.id,
    required this.kind,
    required this.label,
    required this.command,
    required this.detail,
    required this.status,
    required this.active,
    required this.failed,
    required this.additions,
    required this.deletions,
    required this.changedFiles,
    required this.order,
    this.fromChildLabel,
  });

  final String id;
  final TacticalOpKind kind;
  final String label;
  final String command;
  final String detail;
  final String status;
  final bool active;
  final bool failed;
  final int additions;
  final int deletions;
  final List<String> changedFiles;
  final int order;
  final String? fromChildLabel;
}

/// Complete single-conversation Modern Warfare Tactical Battle Arena diorama.
class BattleArenaSnapshot {
  const BattleArenaSnapshot({
    required this.army,
    required this.bounds,
    required this.hqPos,
    required this.radarPos,
    required this.helipadPos,
    required this.ops,
    required this.artifacts,
    required this.links,
    required this.summary,
    this.allOps = const [],
    this.allArtifacts = const [],
    this.sourceCount = 1,
    this.hasRealData = false,
  });

  final BattleArmy army;
  final Rect bounds;
  final Offset hqPos;
  final Offset radarPos;
  final Offset helipadPos;
  final List<BattleOpSlot> ops;
  final List<BattleArenaArtifact> artifacts;
  final List<BattleArenaLink> links;
  final BattleArtifactSummary summary;

  /// Uncapped recent concrete combat operations for the Arena detail inspector.
  final List<BattleOpDetail> allOps;

  /// Complete deduplicated intermediate & final artifacts for the inspector.
  final List<BattleArtifactNode> allArtifacts;

  /// Number of snapshots contributing (1 primary + merged native Codex children).
  final int sourceCount;

  /// Whether at least one real snapshot with items populated this diorama.
  final bool hasRealData;
}

/// Real-time battlefield event types synthesized from thread activity.
enum BattleEventKind {
  userOrder, // user prompt -> radio command pulse
  reasoning, // thinking -> purple radar sweep
  plan, // plan update -> tactical waypoint
  toolStrike, // command/tool -> artillery tracer & blast
  fileDiff, // file write/edit -> welding beam +add/-del
  assistantReply, // assistant output -> intel transmission
  promptAlert, // interactive prompt -> amber flare
  turnStart, // battle horn / scramble
  turnComplete, // mission accomplished chime
  error, // red damage warning
}

/// Synthesized retro 8/16-bit modern-tactical & Red Alert RTS SFX triggers.
enum BattleSfxKind {
  tap,
  confirm,
  switchMode,
  horn,
  sword,
  magic,
  hammer,
  pigeon,
  alert,
  victory,
  error,
  selectUnit,
  orderMove,
  oreDump,
  radarPing,
  buildComplete,
}

/// Static modern-warfare decorative prop baked into the terrain cache.
enum DecoKind {
  pineTree,
  scrub,
  radarTower,
  helipad,
  sandbag,
  watchtower,
  ammoCrate,
  fuelTank,
  bunkerSmall,
  crater,
  dockPier,
  barricade,
}

class BattleDeco {
  const BattleDeco({
    required this.kind,
    required this.x,
    required this.y,
    this.scale = 1.0,
    this.tint,
    this.seed = 0,
  });

  final DecoKind kind;
  final double x;
  final double y;
  final double scale;
  final Color? tint;
  final int seed;
}

/// Theater landmass representing a Host (or AI/Harness/Status realm).
class BattleIsland {
  const BattleIsland({
    required this.id,
    required this.label,
    required this.hostId,
    required this.bounds,
    required this.biome,
    required this.accent,
    required this.online,
    required this.transportKind,
    required this.armyCount,
    required this.activeCount,
    required this.messageCount,
    required this.decos,
    this.fullLabel,
    this.subtitle,
  });

  final String id;
  final String label;
  final String? fullLabel;
  final String? hostId;

  String get displayFullLabel =>
      (fullLabel != null && fullLabel!.trim().isNotEmpty) ? fullLabel! : label;
  final Rect bounds;
  final BiomeType biome;
  final Color accent;
  final bool online;
  final String transportKind; // 'direct' | 'relay' | 'offline' | 'mixed'
  final int armyCount;
  final int activeCount;
  final int messageCount;
  final List<BattleDeco> decos;
  final String? subtitle;
}

/// Army Group HQ base (rectangular concrete bay) representing a Project.
class BattleTown {
  const BattleTown({
    required this.id,
    required this.islandId,
    required this.label,
    required this.x,
    required this.y,
    required this.radius,
    required this.bayRect,
    required this.accent,
    required this.pinned,
    required this.hasNote,
    required this.hasScheduled,
    required this.armyCount,
    required this.activeCount,
    required this.unreadCount,
    this.fullLabel,
    this.hostId,
    this.projectId,
    this.subtitle,
    this.biome = BiomeType.oliveBase,
  });

  final String id;
  final String islandId;
  final String label;
  final String? fullLabel;

  String get displayFullLabel =>
      (fullLabel != null && fullLabel!.trim().isNotEmpty) ? fullLabel! : label;
  final double x;
  final double y;
  final double radius;
  final Rect bayRect;
  final Color accent;
  final bool pinned;
  final bool hasNote;
  final bool hasScheduled;
  final int armyCount;
  final int activeCount;
  final int unreadCount;
  final String? hostId;
  final String? projectId;
  final String? subtitle;
  final BiomeType biome;
}

/// Satellite escort squad orbiting a T3 command vehicle (wrapped native thread).
class BattleSatellite {
  const BattleSatellite({
    required this.threadId,
    required this.label,
    required this.unitClass,
    required this.active,
    required this.orbitAngle,
    required this.orbitRadius,
    this.fullLabel,
  });

  final String threadId;
  final String label;
  final String? fullLabel;
  final UnitClass unitClass;
  final bool active;
  final double orbitAngle;
  final double orbitRadius;

  String get displayFullLabel =>
      (fullLabel != null && fullLabel!.trim().isNotEmpty) ? fullLabel! : label;
}

/// Conversation mapped to a modern-warfare legion stationed inside its HQ bay.
class BattleArmy {
  const BattleArmy({
    required this.key,
    required this.hostId,
    required this.threadId,
    required this.islandId,
    required this.townId,
    required this.title,
    required this.rawTitle,
    required this.x,
    required this.y,
    required this.unitClass,
    required this.stance,
    required this.hostColor,
    required this.hostLabel,
    required this.projectLabel,
    required this.aiCategory,
    required this.tags,
    required this.pinned,
    required this.unread,
    required this.hidden,
    required this.archived,
    required this.hasDraft,
    required this.hasNote,
    required this.isFavorite,
    required this.hasPendingPrompt,
    required this.updatedAtMs,
    required this.activeSinceSec,
    required this.recencyScore,
    required this.powerLevel,
    required this.cachedTurns,
    required this.cachedTools,
    required this.cachedReasonings,
    required this.cachedDiffAdd,
    required this.cachedDiffDel,
    required this.cachedContextPct,
    required this.scheduledCount,
    required this.forkParentKey,
    required this.satellites,
    required this.seed,
    this.isReserve = false,
    this.artifactSummary = const BattleArtifactSummary(),
  });

  final String key; // hostId::threadId
  final String hostId;
  final String threadId;
  final String islandId;
  final String townId;
  final String title;
  final String rawTitle;
  final double x;
  final double y;
  final UnitClass unitClass;
  final ArmyStance stance;
  final Color hostColor;
  final String hostLabel;
  final String projectLabel;
  final String? aiCategory;
  final List<String> tags;
  final bool pinned;
  final bool unread;
  final bool hidden;
  final bool archived;
  final bool hasDraft;
  final bool hasNote;
  final bool isFavorite;
  final bool hasPendingPrompt;
  final int updatedAtMs;
  final int? activeSinceSec;
  final double recencyScore; // 0..1 (1 = just updated)
  final int powerLevel; // 1..4 visual rank
  final int cachedTurns;
  final int cachedTools;
  final int cachedReasonings;
  final int cachedDiffAdd;
  final int cachedDiffDel;
  final int cachedContextPct;
  final int scheduledCount;
  final String? forkParentKey;
  final List<BattleSatellite> satellites;
  final int seed;
  final bool isReserve;
  final BattleArtifactSummary artifactSummary;

  bool get isFighting => stance == ArmyStance.fighting;
  bool get isActiveVisual =>
      stance == ArmyStance.fighting || stance == ArmyStance.waiting;
  Offset get position => Offset(x, y);
}

/// Supply / command line linking a forked army back to its parent HQ.
class BattleSupplyLine {
  const BattleSupplyLine({
    required this.fromKey,
    required this.toKey,
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    required this.active,
  });

  final String fromKey;
  final String toKey;
  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final bool active;
}

/// Aggregate KPI summary for the top HUD strip.
class BattleStats {
  const BattleStats({
    required this.islands,
    required this.onlineIslands,
    required this.towns,
    required this.armies,
    required this.fighting,
    required this.waiting,
    required this.unread,
    required this.pinned,
    required this.satellites,
    required this.supplyLines,
    this.deduplicatedCount = 0,
  });

  final int islands;
  final int onlineIslands;
  final int towns;
  final int armies;
  final int fighting;
  final int waiting;
  final int unread;
  final int pinned;
  final int satellites;
  final int supplyLines;
  final int deduplicatedCount;
}

/// Active filter selection for spotlighting armies.
class BattleFilter {
  const BattleFilter({
    this.onlyFighting = false,
    this.onlyUnread = false,
    this.onlyPinned = false,
    this.hostId,
    this.tag,
    this.unitClass,
    this.query = '',
  });

  final bool onlyFighting;
  final bool onlyUnread;
  final bool onlyPinned;
  final String? hostId;
  final String? tag;
  final UnitClass? unitClass;
  final String query;

  bool get isActive =>
      onlyFighting ||
      onlyUnread ||
      onlyPinned ||
      hostId != null ||
      tag != null ||
      unitClass != null ||
      query.trim().isNotEmpty;

  bool matches(BattleArmy army) {
    if (onlyFighting && !army.isActiveVisual) return false;
    if (onlyUnread && !army.unread) return false;
    if (onlyPinned && !army.pinned) return false;
    if (hostId != null && army.hostId != hostId) return false;
    if (tag != null && !army.tags.contains(tag)) return false;
    if (unitClass != null && army.unitClass != unitClass) return false;
    final q = query.trim().toLowerCase();
    if (q.isNotEmpty) {
      final hit = army.title.toLowerCase().contains(q) ||
          army.rawTitle.toLowerCase().contains(q) ||
          army.projectLabel.toLowerCase().contains(q) ||
          army.hostLabel.toLowerCase().contains(q) ||
          (army.aiCategory?.toLowerCase().contains(q) ?? false) ||
          army.tags.any((t) => t.toLowerCase().contains(q));
      if (!hit) return false;
    }
    return true;
  }

  BattleFilter copyWith({
    bool? onlyFighting,
    bool? onlyUnread,
    bool? onlyPinned,
    String? hostId,
    bool clearHost = false,
    String? tag,
    bool clearTag = false,
    UnitClass? unitClass,
    bool clearUnitClass = false,
    String? query,
  }) {
    return BattleFilter(
      onlyFighting: onlyFighting ?? this.onlyFighting,
      onlyUnread: onlyUnread ?? this.onlyUnread,
      onlyPinned: onlyPinned ?? this.onlyPinned,
      hostId: clearHost ? null : (hostId ?? this.hostId),
      tag: clearTag ? null : (tag ?? this.tag),
      unitClass: clearUnitClass ? null : (unitClass ?? this.unitClass),
      query: query ?? this.query,
    );
  }
}

/// Recent live battle ticker entry shown in the inspector/HUD.
class BattleLiveLog {
  const BattleLiveLog({
    required this.armyKey,
    required this.armyTitle,
    required this.kind,
    required this.label,
    required this.timestampMs,
  });

  final String armyKey;
  final String armyTitle;
  final BattleEventKind kind;
  final String label;
  final int timestampMs;
}

/// Fixed spatial hash grid for O(1) hit-testing and fast viewport lookup.
class SpatialArmyGrid {
  SpatialArmyGrid({
    required this.cellSize,
    required List<BattleArmy> armies,
  }) {
    for (var i = 0; i < armies.length; i++) {
      final a = armies[i];
      final k = _pack(_cell(a.x), _cell(a.y));
      (_buckets[k] ??= <int>[]).add(i);
    }
  }

  final double cellSize;
  final Map<int, List<int>> _buckets = {};

  int _cell(double v) => (v / cellSize).floor();
  int _pack(int cx, int cy) => ((cx + 32768) << 16) ^ (cy + 32768);

  /// Returns indices of armies within [rect].
  List<int> queryRect(Rect rect) {
    final minX = _cell(rect.left);
    final maxX = _cell(rect.right);
    final minY = _cell(rect.top);
    final maxY = _cell(rect.bottom);
    final out = <int>[];
    for (var cy = minY; cy <= maxY; cy++) {
      for (var cx = minX; cx <= maxX; cx++) {
        final b = _buckets[_pack(cx, cy)];
        if (b != null) out.addAll(b);
      }
    }
    return out;
  }

  /// Find nearest army index within [radius] of ([wx], [wy]).
  int? hitTest(List<BattleArmy> armies, double wx, double wy, double radius) {
    final r2 = radius * radius;
    final candidates =
        queryRect(Rect.fromCircle(center: Offset(wx, wy), radius: radius));
    int? bestIdx;
    var bestD2 = r2;
    for (final idx in candidates) {
      final a = armies[idx];
      final dx = a.x - wx;
      final dy = a.y - wy;
      final d2 = dx * dx + dy * dy;
      if (d2 <= bestD2) {
        bestD2 = d2;
        bestIdx = idx;
      }
    }
    return bestIdx;
  }
}

/// Complete immutable compiled snapshot of the 2D modern-warfare battlefield.
class BattleWorldSnapshot {
  BattleWorldSnapshot({
    required this.version,
    required this.layoutMode,
    required this.worldBounds,
    required this.islands,
    required this.towns,
    required this.armies,
    required this.supplyLines,
    required this.stats,
    required this.allTags,
    required this.allHosts,
    required this.terrainSignature,
    this.aliasToCanonicalKey = const {},
  })  : armyIndexByKey = {
          for (var i = 0; i < armies.length; i++) armies[i].key: i,
        },
        spatialGrid = SpatialArmyGrid(cellSize: 128, armies: armies);

  final int version;
  final BattleLayoutMode layoutMode;
  final Rect worldBounds;
  final List<BattleIsland> islands;
  final List<BattleTown> towns;
  final List<BattleArmy> armies;
  final List<BattleSupplyLine> supplyLines;
  final BattleStats stats;
  final List<String> allTags;
  final List<({String id, String label, Color color, bool online})> allHosts;
  final int terrainSignature;

  /// Maps deduplicated bound native thread keys (`hostId::codexId`) back to
  /// their owning canonical T3 legion key (`hostId::t3:...`).
  final Map<String, String> aliasToCanonicalKey;

  final Map<String, int> armyIndexByKey;
  final SpatialArmyGrid spatialGrid;

  BattleArmy? armyByKey(String? key) {
    if (key == null) return null;
    final direct = armyIndexByKey[key];
    if (direct != null) return armies[direct];
    final canonical = aliasToCanonicalKey[key];
    if (canonical != null) {
      final idx = armyIndexByKey[canonical];
      if (idx != null) return armies[idx];
    }
    return null;
  }

  /// Return deduplicated native child thread keys folded into [canonicalKey].
  List<String> boundChildKeysOf(String canonicalKey) {
    final out = <String>[];
    aliasToCanonicalKey.forEach((alias, owner) {
      if (owner == canonicalKey) out.add(alias);
    });
    out.sort();
    return out;
  }

  double get fitScaleHint {
    final w = math.max(1.0, worldBounds.width);
    final h = math.max(1.0, worldBounds.height);
    return math.min(1.0, 900.0 / math.max(w, h));
  }
}
