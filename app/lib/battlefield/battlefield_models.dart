import 'dart:math' as math;
import 'dart:ui';

/// How conversations are organized into territorial formations on the map.
enum BattleLayoutMode {
  project('大陆 · 集团军', '按主机分岛，项目建集团军，对话为下级军团'),
  aiCategory('AI 领地', '按 AI 分类树划分生态行省'),
  harness('军种阵营', '按 Harness 六大军团方阵'),
  status('战况态势', '按激战 / 置顶 / 待命 / 离线四线布阵');

  const BattleLayoutMode(this.label, this.subtitle);
  final String label;
  final String subtitle;
}

/// Atmospheric lighting preset inspired by Stardew Valley's day cycle.
enum BattleTimeOfDay {
  auto('随时间'),
  morning('晨昼'),
  dusk('黄昏'),
  night('篝火夜');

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
  strategic, // zoomed out: islands, castles, banners, dot squads
  tactical, // medium: full armies, labels, supply lines, campfires
  closeup, // zoomed in: satellites, detailed soldier animations, badges
}

/// Distinct visual biomes mapped to hosts, projects, or AI categories.
enum BiomeType {
  meadow, // warm Stardew emerald grass
  harvest, // golden wheat/farmland
  autumn, // cozy amber/maple forest
  highland, // cool pine/stone ridge
  wetland, // teal moss/pond marsh
  frost, // twilight slate/snow (offline / archive)
}

/// Unit class mapped from Harness engine.
enum UnitClass {
  knight('骑士团', 'Codex', Color(0xFF3B82F6)),
  airship('天青空骑', 'Antigravity', Color(0xFF0EA5E9)),
  strategist('紫曜参谋', 'T3', Color(0xFFA78BFA)),
  scholar('翡翠学者', 'ChatGPT', Color(0xFF10B981)),
  astrologer('蔚蓝星师', 'Gemini', Color(0xFF60A5FA)),
  ranger('翠林游侠', 'Gemini CLI', Color(0xFF34D399));

  const UnitClass(this.className, this.harnessLabel, this.color);
  final String className;
  final String harnessLabel;
  final Color color;

  static UnitClass fromHarnessId(String id) {
    switch (id.toLowerCase()) {
      case 'antigravity':
        return UnitClass.airship;
      case 't3':
        return UnitClass.strategist;
      case 'chatgpt':
        return UnitClass.scholar;
      case 'gemini':
        return UnitClass.astrologer;
      case 'gemini-cli':
        return UnitClass.ranger;
      case 'codex':
      default:
        return UnitClass.knight;
    }
  }
}

/// Operational stance of a conversation army.
enum ArmyStance {
  fighting('激战中'),
  waiting('待确认'),
  paused('已暂停'),
  stopped('已收兵'),
  offline('失联'),
  camping('休整中'),
  archived('退役营');

  const ArmyStance(this.label);
  final String label;
}

/// Real-time battlefield event types synthesized from thread activity.
enum BattleEventKind {
  userOrder, // user prompt -> cavalry horn
  reasoning, // thinking -> purple rune pulse
  plan, // plan update -> pennant flag
  toolStrike, // tool/command -> anvil spark & sword clash
  fileDiff, // file changes -> hammer build +green/-red
  assistantReply, // assistant output -> carrier pigeon & emerald wave
  promptAlert, // interactive prompt -> golden flare
  turnStart, // battle horn start
  turnComplete, // victory chime
  error, // red smoke warning
}

/// Synthesized retro 8/16-bit SFX triggers.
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
}

/// Static decorative prop baked into the terrain cache.
enum DecoKind {
  oakTree,
  pineTree,
  autumnTree,
  flower,
  bush,
  rock,
  fence,
  lighthouse,
  windmill,
  dock,
  signpost,
  pond,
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

/// Island landmass representing a Host (or a top-level AI/Harness/Status realm).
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
    this.subtitle,
  });

  final String id;
  final String label;
  final String? hostId;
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

/// Citadel / town representing a Project (or sub-category / group camp).
class BattleTown {
  const BattleTown({
    required this.id,
    required this.islandId,
    required this.label,
    required this.x,
    required this.y,
    required this.radius,
    required this.accent,
    required this.pinned,
    required this.hasNote,
    required this.hasScheduled,
    required this.armyCount,
    required this.activeCount,
    required this.unreadCount,
    this.hostId,
    this.projectId,
    this.subtitle,
    this.biome = BiomeType.meadow,
  });

  final String id;
  final String islandId;
  final String label;
  final double x;
  final double y;
  final double radius;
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

/// Satellite squad orbiting a T3 commander camp (represents wrapped native thread).
class BattleSatellite {
  const BattleSatellite({
    required this.threadId,
    required this.label,
    required this.unitClass,
    required this.active,
    required this.orbitAngle,
    required this.orbitRadius,
  });

  final String threadId;
  final String label;
  final UnitClass unitClass;
  final bool active;
  final double orbitAngle;
  final double orbitRadius;
}

/// Conversation mapped to a pixel Army Corps camped near its Town.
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
  final int powerLevel; // 1..4 visual formation rank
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

  bool get isFighting => stance == ArmyStance.fighting;
  bool get isActiveVisual =>
      stance == ArmyStance.fighting || stance == ArmyStance.waiting;
  Offset get position => Offset(x, y);
}

/// Supply / bloodline trail linking a forked army back to its parent army.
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
    final candidates = queryRect(Rect.fromCircle(center: Offset(wx, wy), radius: radius));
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

/// Complete immutable compiled snapshot of the 2D battlefield world.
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

  final Map<String, int> armyIndexByKey;
  final SpatialArmyGrid spatialGrid;

  BattleArmy? armyByKey(String? key) {
    if (key == null) return null;
    final idx = armyIndexByKey[key];
    return idx != null ? armies[idx] : null;
  }

  double get fitScaleHint {
    final w = math.max(1.0, worldBounds.width);
    final h = math.max(1.0, worldBounds.height);
    return math.min(1.0, 900.0 / math.max(w, h));
  }
}
