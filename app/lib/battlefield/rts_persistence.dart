import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui';
import 'package:shared_preferences/shared_preferences.dart';
import 'rts_models.dart';

/// Persisted world transform & accumulated combat attributes for a single
/// unique [RtsEntity] (keyed by [RtsEntity.canonicalKey]).
class SavedRtsEntityState {
  const SavedRtsEntityState({
    required this.x,
    required this.y,
    this.heading = 0,
    this.hp,
    this.shield,
    this.xp = 0,
    this.rank = 0,
    this.kills = 0,
    this.pinned = false,
  });

  final double x;
  final double y;
  final double heading;
  final double? hp;
  final double? shield;
  final int xp;
  final int rank;
  final int kills;
  final bool pinned;

  Map<String, dynamic> toJson() => {
        'x': double.parse(x.toStringAsFixed(1)),
        'y': double.parse(y.toStringAsFixed(1)),
        'h': double.parse(heading.toStringAsFixed(3)),
        if (hp != null) 'hp': double.parse(hp!.toStringAsFixed(1)),
        if (shield != null && shield! > 0)
          'sh': double.parse(shield!.toStringAsFixed(1)),
        if (xp > 0) 'xp': xp,
        if (rank > 0) 'rk': rank,
        if (kills > 0) 'kl': kills,
        if (pinned) 'p': 1,
      };

  static SavedRtsEntityState? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final x = (raw['x'] as num?)?.toDouble();
    final y = (raw['y'] as num?)?.toDouble();
    if (x == null || y == null) return null;
    return SavedRtsEntityState(
      x: x,
      y: y,
      heading: (raw['h'] as num?)?.toDouble() ?? 0,
      hp: (raw['hp'] as num?)?.toDouble(),
      shield: (raw['sh'] as num?)?.toDouble(),
      xp: (raw['xp'] as num?)?.toInt() ?? 0,
      rank: (raw['rk'] as num?)?.toInt() ?? 0,
      kills: (raw['kl'] as num?)?.toInt() ?? 0,
      pinned: raw['p'] == 1,
    );
  }
}

/// Pure top-level encoder safe to execute inside `Isolate.run` so persisting
/// large (10k+ entity) worlds never blocks the UI thread.
String _encodeSavedScope(List<String> keys, List<SavedRtsEntityState> states) {
  final out = <String, Map<String, dynamic>>{};
  for (var i = 0; i < keys.length; i++) {
    out[keys[i]] = states[i].toJson();
  }
  return jsonEncode(out);
}

/// Built-in tactical auto-arrangement formations for peacetime base/fleet layout.
enum RtsFormationPreset {
  perimeter('扇形防线'),
  parade('检阅方阵'),
  reset('还原默认');

  const RtsFormationPreset(this.label);
  final String label;
}

/// Lightweight JSON persistence store backed by `SharedPreferences`.
///
/// Saves entity positions, facing angles, and accumulated veterancy (`xp`,
/// `rank`, `kills`) keyed by `(scopeKey, entity.canonicalKey)` so arrangements
/// survive live data refreshes and app restarts without duplicating entities.
class RtsPersistence {
  static const String _keyPrefix = 'vibe_hub_rts_layout_v1::';

  /// Process-wide singleton so exiting & immediately re-entering
  /// `BattlefieldScreen` shares a **single authoritative battle state** in 0ms
  /// while still flushing through to `SharedPreferences` across restarts.
  static final RtsPersistence shared = RtsPersistence();

  final Map<String, Map<String, SavedRtsEntityState>> _cache = {};
  final Map<String, Timer> _pendingTimers = {};

  static String scopeForWorld(RtsWorld world) {
    if (world.isSkirmish && world.focusArmy != null) {
      return 'skirmish::${world.focusArmy!.key}';
    }
    return 'theater';
  }

  /// Load saved states for [scopeKey] into memory.
  Future<Map<String, SavedRtsEntityState>> loadScope(String scopeKey) async {
    final existing = _cache[scopeKey];
    if (existing != null) return existing;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_keyPrefix$scopeKey');
    final parsed = <String, SavedRtsEntityState>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final st = SavedRtsEntityState.fromJson(entry.value);
            if (st != null) {
              parsed[entry.key.toString()] = st;
            }
          }
        }
      } catch (_) {
        // Ignore corrupted entries and start fresh cleanly.
      }
    }
    _cache[scopeKey] = parsed;
    return parsed;
  }

  /// Synchronous cache lookup for tests/immediate UI rebuilds.
  Map<String, SavedRtsEntityState> cachedScope(String scopeKey) =>
      _cache[scopeKey] ?? const {};

  /// Apply any previously saved transforms & veterancy attributes to [world].
  /// Returns the number of entities restored.
  int applyToWorld(RtsWorld world, String scopeKey) {
    final saved = _cache[scopeKey];
    if (saved == null || saved.isEmpty) return 0;
    var restored = 0;
    for (final e in world.allEntities) {
      if (_applyOne(world, e, saved[e.canonicalKey])) {
        restored++;
      }
    }
    if (restored > 0) {
      world.rebuildSpatial();
    }
    return restored;
  }

  /// Apply saved positions/combat stats to newly deployed entities of one
  /// conversation (`inl:<armyKey>:*`, including enemy escorts!) without
  /// overwriting entities that are already moving live on screen.
  int applyToArmyEntities(
    RtsWorld world,
    String scopeKey,
    String armyKey, {
    Set<String>? skipIds,
  }) {
    final saved = _cache[scopeKey];
    if (saved == null || saved.isEmpty) return 0;
    final prefix = 'inl:$armyKey:';
    var restored = 0;
    for (final e in world.allEntities) {
      if (!e.id.startsWith(prefix)) continue;
      if (skipIds != null && skipIds.contains(e.id)) continue;
      if (_applyOne(world, e, saved[e.canonicalKey])) {
        restored++;
      }
    }
    if (restored > 0) {
      world.rebuildSpatial();
    }
    return restored;
  }

  bool _applyOne(RtsWorld world, RtsEntity e, SavedRtsEntityState? st) {
    if (e.isDying || st == null) return false;
    e.x = st.x.clamp(world.bounds.left + 24, world.bounds.right - 24);
    e.y = st.y.clamp(world.bounds.top + 24, world.bounds.bottom - 24);
    e.patrolCenterX = e.x;
    e.patrolCenterY = e.y;
    e.heading = st.heading;
    if (st.hp != null && st.hp! > 0) {
      e.stats.hp = st.hp!.clamp(1.0, e.stats.maxHp);
    }
    if (st.shield != null && e.stats.maxShield > 0) {
      e.stats.shield = st.shield!.clamp(0.0, e.stats.maxShield);
    }
    if (st.xp > e.stats.xp) e.stats.xp = st.xp;
    if (st.rank > e.stats.rank) e.stats.rank = st.rank;
    if (st.kills > e.stats.kills) e.stats.kills = st.kills;
    e.hasSavedPose = true;
    return true;
  }

  /// Record a single entity's new position & attributes and schedule flush.
  void saveEntity(
    RtsWorld world,
    String scopeKey,
    RtsEntity entity, {
    bool immediate = false,
  }) {
    final map = _cache.putIfAbsent(scopeKey, () => <String, SavedRtsEntityState>{});
    map[entity.canonicalKey] = SavedRtsEntityState(
      x: entity.x,
      y: entity.y,
      heading: entity.heading,
      hp: entity.stats.hp,
      shield: entity.stats.shield,
      xp: entity.stats.xp,
      rank: entity.stats.rank,
      kills: entity.stats.kills,
      pinned: true,
    );
    entity.hasSavedPose = true;
    if (immediate) {
      _flushScope(scopeKey);
    } else {
      _scheduleFlush(scopeKey);
    }
  }

  /// Snapshot all live entities in [world] (including moving enemy escorts,
  /// squadmates, and permanent monuments!) and persist to storage.
  Future<void> saveWorld(RtsWorld world, String scopeKey) async {
    _captureWorldIntoCache(world, scopeKey);
    await _flushScope(scopeKey);
  }

  /// Synchronous snapshot into memory cache + fire-and-forget flush safe to
  /// invoke from `State.dispose()` right before leaving the battlefield.
  void saveWorldNow(RtsWorld world, String scopeKey) {
    _captureWorldIntoCache(world, scopeKey);
    unawaited(_flushScope(scopeKey));
  }

  void _captureWorldIntoCache(RtsWorld world, String scopeKey) {
    final map = _cache.putIfAbsent(scopeKey, () => <String, SavedRtsEntityState>{});
    for (final e in world.allEntities) {
      if (e.isDying || e.isEphemeral) continue;
      map[e.canonicalKey] = SavedRtsEntityState(
        x: e.x,
        y: e.y,
        heading: e.heading,
        hp: e.stats.hp,
        shield: e.stats.shield,
        xp: e.stats.xp,
        rank: e.stats.rank,
        kills: e.stats.kills,
        pinned: true,
      );
      e.hasSavedPose = true;
    }
  }

  /// Clear all saved layout overrides for [scopeKey].
  Future<void> clearScope(String scopeKey) async {
    _pendingTimers.remove(scopeKey)?.cancel();
    _cache.remove(scopeKey);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_keyPrefix$scopeKey');
  }

  final Map<String, Future<void>> _activeFlushes = {};
  final Set<String> _dirtyScopes = {};

  void _scheduleFlush(String scopeKey) {
    _pendingTimers[scopeKey]?.cancel();
    _pendingTimers[scopeKey] = Timer(const Duration(milliseconds: 800), () {
      unawaited(_flushScope(scopeKey));
    });
  }

  Future<void> _flushScope(String scopeKey) {
    _pendingTimers.remove(scopeKey)?.cancel();
    final inflight = _activeFlushes[scopeKey];
    if (inflight != null) {
      _dirtyScopes.add(scopeKey);
      return inflight;
    }
    final future = _runFlushLoop(scopeKey);
    _activeFlushes[scopeKey] = future;
    return future;
  }

  Future<void> _runFlushLoop(String scopeKey) async {
    try {
      do {
        _dirtyScopes.remove(scopeKey);
        final map = _cache[scopeKey];
        if (map == null) return;
        // Snapshot into flat growable:false lists before awaiting so live edits
        // never throw ConcurrentModificationError and isolate transfer is tiny.
        final keys = map.keys.toList(growable: false);
        final states = map.values.toList(growable: false);
        final String encoded = keys.length >= 256
            ? await Isolate.run(() => _encodeSavedScope(keys, states))
            : _encodeSavedScope(keys, states);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('$_keyPrefix$scopeKey', encoded);
      } while (_dirtyScopes.contains(scopeKey));
    } finally {
      _activeFlushes.remove(scopeKey);
    }
  }

  void dispose() {
    for (final t in _pendingTimers.values) {
      t.cancel();
    }
    _pendingTimers.clear();
  }

  /// Compute & apply a clean automatic formation across [world] units without
  /// boxing or overlap. Caller persists via [saveWorld] or [saveEntity].
  static void applyAutoFormation(
    RtsWorld world,
    RtsFormationPreset preset, {
    bool animate = false,
  }) {
    if (preset == RtsFormationPreset.reset) return;
    final units = world.units.where((u) => !u.isNaval && !u.isEnemy).toList();
    if (units.isEmpty) return;

    // Anchor around HQ in Skirmish, or world center / main base in Theater.
    final hq = world.entityById('bld:hq') ??
        (world.buildings.isNotEmpty ? world.buildings.first : null);
    final anchor = hq != null ? Offset(hq.x, hq.y) : world.bounds.center;

    // Sort units by tactical class for neat iconic formations!
    int classOrder(RtsUnitKind? k) => switch (k) {
          RtsUnitKind.mcv => 0,
          RtsUnitKind.apocalypse => 1,
          RtsUnitKind.tank => 2,
          RtsUnitKind.artillery => 3,
          RtsUnitKind.samVehicle => 4,
          RtsUnitKind.chopper => 5,
          RtsUnitKind.drone => 6,
          RtsUnitKind.engineer => 7,
          RtsUnitKind.infantry => 8,
          RtsUnitKind.harvester => 9,
          RtsUnitKind.destroyer => 10,
          RtsUnitKind.submarine => 11,
          null => 12,
        };

    final ordered = [...units]
      ..sort((a, b) => classOrder(a.unitKind).compareTo(classOrder(b.unitKind)));

    if (preset == RtsFormationPreset.parade) {
      final cols = math.max(3, math.min(7, math.sqrt(ordered.length * 1.4).ceil()));
      const spacingX = 64.0;
      const spacingY = 66.0;
      final startX = (anchor.dx + (world.isSkirmish ? 350.0 : -((cols - 1) * spacingX * 0.5)))
          .clamp(world.bounds.left + 80, world.bounds.right - cols * spacingX - 40);
      final rows = (ordered.length / cols).ceil();
      final startY = (anchor.dy - (rows - 1) * spacingY * 0.5)
          .clamp(world.bounds.top + 80, world.bounds.bottom - rows * spacingY - 40);
      for (var i = 0; i < ordered.length; i++) {
        final col = i % cols;
        final row = i ~/ cols;
        final u = ordered[i];
        final tx = startX + col * spacingX;
        final ty = startY + row * spacingY;
        if (animate) {
          u.goalX = tx;
          u.goalY = ty;
          u.order = RtsOrderKind.move;
          u.isPlayerOrdered = true;
          u.patrolCenterX = tx;
          u.patrolCenterY = ty;
        } else {
          u.x = tx;
          u.y = ty;
          u.goalX = null;
          u.goalY = null;
          u.heading = 0;
          u.turretAngle = 0;
          u.patrolCenterX = u.x;
          u.patrolCenterY = u.y;
          u.order = u.isLiveActive ? u.defaultOrder : RtsOrderKind.idle;
        }
        u.hasSavedPose = true;
      }
    } else {
      // Classic Red Alert 2 perimeter shield arc facing eastward!
      final ringBase = world.isSkirmish ? 375.0 : 210.0;
      const perRing = 9;
      for (var i = 0; i < ordered.length; i++) {
        final ring = i ~/ perRing;
        final idxInRing = i % perRing;
        final countInRing = math.min(perRing, ordered.length - ring * perRing);
        final spread = world.isSkirmish ? math.pi * 0.68 : math.pi * 1.85;
        final startAngle = world.isSkirmish ? -spread * 0.5 : 0.0;
        final frac = countInRing <= 1 ? 0.5 : idxInRing / (countInRing - 1);
        final ang = startAngle + frac * spread;
        final rad = ringBase + ring * 78.0;
        final u = ordered[i];
        final tx = (anchor.dx + math.cos(ang) * rad)
            .clamp(world.bounds.left + 48, world.bounds.right - 48);
        final ty = (anchor.dy + math.sin(ang) * rad * (world.isSkirmish ? 0.85 : 0.72))
            .clamp(world.bounds.top + 48, world.bounds.bottom - 48);
        if (animate) {
          u.goalX = tx;
          u.goalY = ty;
          u.order = RtsOrderKind.move;
          u.isPlayerOrdered = true;
          u.patrolCenterX = tx;
          u.patrolCenterY = ty;
        } else {
          u.x = tx;
          u.y = ty;
          u.goalX = null;
          u.goalY = null;
          u.heading = ang;
          u.turretAngle = ang;
          u.patrolCenterX = u.x;
          u.patrolCenterY = u.y;
          u.order = u.isLiveActive ? u.defaultOrder : RtsOrderKind.idle;
        }
        u.hasSavedPose = true;
      }
    }

    world.rebuildSpatial();
  }
}
