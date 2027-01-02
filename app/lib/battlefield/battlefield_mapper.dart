import 'dart:math' as math;
import 'dart:ui';
import '../models/codex_models.dart';
import '../models/harness_spec.dart';
import '../models/meta_models.dart';
import '../services/active_thread_runs.dart';
import '../services/codex_client.dart';
import '../services/thread_ai_categories.dart';
import 'battlefield_models.dart';

/// Deterministic FNV-1a 32-bit string hash for stable world placement.
int stableHash32(String input) {
  var hash = 0x811c9dc5;
  for (var i = 0; i < input.length; i++) {
    hash ^= input.codeUnitAt(i);
    hash = (hash * 0x01000193) & 0x7fffffff;
  }
  return hash;
}

/// Tiny zero-allocation deterministic PRNG.
class _Mulberry32 {
  _Mulberry32(int seed) : _s = seed & 0xffffffff;
  int _s;

  double nextDouble() {
    _s = (_s + 0x6d2b79f5) & 0xffffffff;
    var t = _s;
    t = (((t ^ (t >> 15)) * (t | 1)) & 0xffffffff);
    t = (t ^ (t + (((t ^ (t >> 7)) * (t | 61)) & 0xffffffff))) & 0xffffffff;
    final out = (t ^ (t >> 14)) & 0x7fffffff;
    return out / 0x7fffffff;
  }
}

/// Read-only abstraction over data sources so the mapper can be unit-tested
/// with zero Flutter/network dependencies.
class BattlefieldInput {
  const BattlefieldInput({
    required this.hosts,
    required this.threadMeta,
    required this.projectMeta,
    required this.hostMeta,
    required this.isHostAvailable,
    required this.isThreadUnread,
    required this.getCachedSnapshot,
    required this.favoriteKeys,
    required this.draftKeys,
    required this.noteKeys,
    required this.hostShortLabel,
    required this.hostColor,
    required this.transportKindForHost,
  });

  final Iterable<CodexHost> hosts;
  final ThreadMeta Function(String hostId, String threadId) threadMeta;
  final ProjectMeta Function(String hostId, String projectId) projectMeta;
  final HostMeta? Function(String hostId) hostMeta;
  final bool Function(String hostId) isHostAvailable;
  final bool Function(CodexThread thread) isThreadUnread;
  final ThreadSnapshotData? Function(String hostId, String threadId)
      getCachedSnapshot;
  final Set<String> favoriteKeys;
  final Set<String> draftKeys;
  final Set<String> noteKeys;
  final String Function(String hostId) hostShortLabel;
  final Color Function(String hostId) hostColor;
  final String Function(String hostId) transportKindForHost;

  factory BattlefieldInput.fromClient(
    CodexClient client, {
    Set<String> favoriteKeys = const {},
    Set<String> draftKeys = const {},
    Set<String> noteKeys = const {},
  }) {
    return BattlefieldInput(
      hosts: client.hosts.values,
      threadMeta: client.getThreadMeta,
      projectMeta: client.getProjectMeta,
      hostMeta: (hostId) => client.hostMeta[hostId],
      isHostAvailable: (hostId) =>
          client.transportForHost(hostId) != ActiveTransport.disconnected,
      isThreadUnread: client.isThreadUnread,
      getCachedSnapshot: client.getCachedSnapshot,
      favoriteKeys: favoriteKeys,
      draftKeys: draftKeys,
      noteKeys: noteKeys,
      hostShortLabel: client.hostShortLabel,
      hostColor: client.hostColor,
      transportKindForHost: (hostId) {
        switch (client.transportForHost(hostId)) {
          case ActiveTransport.direct:
            return 'direct';
          case ActiveTransport.relay:
            return 'relay';
          case ActiveTransport.connecting:
          case ActiveTransport.disconnected:
            return 'offline';
        }
      },
    );
  }
}

class _DraftArmy {
  _DraftArmy({
    required this.thread,
    required this.meta,
    required this.unitClass,
    required this.stance,
    required this.hostLabel,
    required this.hostColor,
    required this.projectLabel,
    required this.islandId,
    required this.islandLabel,
    required this.islandBiome,
    required this.islandAccent,
    required this.islandHostId,
    required this.islandOnline,
    required this.islandTransport,
    required this.townId,
    required this.townLabel,
    required this.townPinned,
    required this.townHasNote,
    required this.townHostId,
    required this.townProjectId,
    required this.townSubtitle,
    required this.townBiome,
    required this.unread,
    required this.pinned,
    required this.hasDraft,
    required this.hasNote,
    required this.isFavorite,
    required this.snap,
    required this.satellites,
    required this.updatedAtMs,
    required this.recencyScore,
    required this.seed,
  });

  final CodexThread thread;
  final ThreadMeta meta;
  final UnitClass unitClass;
  final ArmyStance stance;
  final String hostLabel;
  final Color hostColor;
  final String projectLabel;
  final String islandId;
  final String islandLabel;
  final BiomeType islandBiome;
  final Color islandAccent;
  final String? islandHostId;
  final bool islandOnline;
  final String islandTransport;
  final String townId;
  final String townLabel;
  final bool townPinned;
  final bool townHasNote;
  final String? townHostId;
  final String? townProjectId;
  final String? townSubtitle;
  final BiomeType townBiome;
  final bool unread;
  final bool pinned;
  final bool hasDraft;
  final bool hasNote;
  final bool isFavorite;
  final ThreadSnapshotData? snap;
  final List<BattleSatellite> satellites;
  final int updatedAtMs;
  final double recencyScore;
  final int seed;

  String get key => '${thread.hostId}::${thread.id}';
}

class _IslandBucket {
  _IslandBucket({
    required this.id,
    required this.label,
    required this.biome,
    required this.accent,
    required this.hostId,
    required this.online,
    required this.transportKind,
    this.messageCount = 0,
    this.subtitle,
  });

  final String id;
  final String label;
  final BiomeType biome;
  final Color accent;
  final String? hostId;
  final bool online;
  final String transportKind;
  final int messageCount;
  final String? subtitle;
  final Map<String, _TownBucket> towns = {};
}

class _TownBucket {
  _TownBucket({
    required this.id,
    required this.label,
    required this.accent,
    required this.pinned,
    required this.hasNote,
    required this.biome,
    this.hostId,
    this.projectId,
    this.subtitle,
  });

  final String id;
  final String label;
  final Color accent;
  final bool pinned;
  final bool hasNote;
  final BiomeType biome;
  final String? hostId;
  final String? projectId;
  final String? subtitle;
  final List<_DraftArmy> armies = [];
}

/// Pure deterministic compiler transforming VibeHub domain state into a
/// pixel-grid battlefield snapshot. Performs zero RPC calls.
class BattlefieldMapper {
  static int _millis(int ts) => ts > 1000000000000 ? ts : ts * 1000;

  static BiomeType _biomeForKey(String key, {bool offline = false}) {
    if (offline) return BiomeType.frost;
    const pool = [
      BiomeType.meadow,
      BiomeType.autumn,
      BiomeType.harvest,
      BiomeType.highland,
      BiomeType.wetland,
    ];
    final lower = key.toLowerCase();
    if (lower.contains('126') || lower.contains('siubtc')) return BiomeType.meadow;
    if (lower.contains('168') || lower.contains('kiruen')) return BiomeType.autumn;
    return pool[stableHash32(key) % pool.length];
  }

  static String _shortTitle(String raw, [int maxRunes = 14]) {
    final trimmed = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (trimmed.isEmpty) return '无名军团';
    final runes = trimmed.runes;
    if (runes.length <= maxRunes) return trimmed;
    return '${String.fromCharCodes(runes.take(maxRunes - 1))}…';
  }

  static BattleWorldSnapshot build(
    BattlefieldInput input, {
    required BattleLayoutMode layoutMode,
    required int version,
    bool showHidden = false,
    bool showArchived = false,
    bool groupT3Satellites = true,
    DateTime? now,
  }) {
    final clock = now ?? DateTime.now();
    final nowMs = clock.millisecondsSinceEpoch;
    final hosts = input.hosts.toList()
      ..sort((a, b) => a.id.compareTo(b.id));

    final allThreads = <CodexThread>[];
    final projectByKey = <String, CodexProject>{};
    final hostById = <String, CodexHost>{};
    for (final h in hosts) {
      hostById[h.id] = h;
      for (final p in h.projects) {
        projectByKey['${h.id}::${p.id}'] = p;
      }
      allThreads.addAll(h.threads.values);
    }

    final runs = ActiveThreadRuns(
      allThreads,
      isHostAvailable: input.isHostAvailable,
    );

    // Build native thread ownership map for T3 satellite grouping.
    final nativeByKey = <String, CodexThread>{
      for (final t in allThreads) '${t.hostId}::${t.id}': t,
    };
    final ownedNativeKeys = <String>{};
    final t3Children = <String, List<CodexThread>>{};
    if (groupT3Satellites) {
      final ownerCounts = <String, int>{};
      for (final t in allThreads) {
        if (!t.id.startsWith('t3:') || t.isArchived || t.nativeThreadIds.isEmpty) {
          continue;
        }
        for (final nid in t.nativeThreadIds.toSet()) {
          if (nid.isEmpty || nid == t.id) continue;
          final nk = '${t.hostId}::$nid';
          ownerCounts[nk] = (ownerCounts[nk] ?? 0) + 1;
        }
      }
      for (final t in allThreads) {
        if (!t.id.startsWith('t3:') || t.isArchived || t.nativeThreadIds.isEmpty) {
          continue;
        }
        final children = <CodexThread>[];
        for (final nid in t.nativeThreadIds.toSet()) {
          if (nid.isEmpty || nid == t.id) continue;
          final nk = '${t.hostId}::$nid';
          if (ownerCounts[nk] == 1 && nativeByKey.containsKey(nk)) {
            ownedNativeKeys.add(nk);
            children.add(nativeByKey[nk]!);
          }
        }
        if (children.isNotEmpty) {
          t3Children['${t.hostId}::${t.id}'] = children;
        }
      }
    }

    final allTagsSet = <String>{};
    final draftArmies = <_DraftArmy>[];

    for (final thread in allThreads) {
      final key = '${thread.hostId}::${thread.id}';
      // Hide wrapped native threads when grouped under their T3 commander.
      if (groupT3Satellites && ownedNativeKeys.contains(key)) continue;

      final meta = input.threadMeta(thread.hostId, thread.id);
      if (!showHidden && meta.hidden) continue;
      if (!showArchived && thread.isArchived) continue;

      final localKey = '${thread.hostId}_${thread.id}';
      final host = hostById[thread.hostId];
      final hostLabel = input.hostShortLabel(thread.hostId);
      final hostColor = input.hostColor(thread.hostId);
      final hostOnline = host?.online ?? false;
      final transport = input.transportKindForHost(thread.hostId);

      final projKey = '${thread.hostId}::${thread.projectId ?? '__none__'}';
      final project = projectByKey[projKey];
      final projMeta = thread.projectId != null
          ? input.projectMeta(thread.hostId, thread.projectId!)
          : const ProjectMeta();
      final projectLabel = projMeta.alias?.trim().isNotEmpty == true
          ? projMeta.alias!.trim()
          : (project?.name.trim().isNotEmpty == true
              ? project!.name.trim()
              : '未归类营地');
      final projectPinned = projMeta.pinned ?? project?.pinned ?? false;
      final projectHasNote = projMeta.note?.trim().isNotEmpty ?? false;

      final spec = HarnessRegistry.classifyThread(
        threadId: thread.id,
        provider: thread.provider,
        cwd: thread.cwd,
      );
      final unitClass = UnitClass.fromHarnessId(spec.id);
      final snap = input.getCachedSnapshot(thread.hostId, thread.id);
      final hasPendingPrompt = snap?.prompts.isNotEmpty ?? false;
      final running = runs.isRunning(thread);

      final stance = thread.isArchived
          ? ArmyStance.archived
          : hasPendingPrompt
              ? ArmyStance.waiting
              : running
                  ? ArmyStance.fighting
                  : thread.isActive
                      ? ArmyStance.offline
                      : thread.status == 'paused'
                          ? ArmyStance.paused
                          : thread.status == 'stopped'
                              ? ArmyStance.stopped
                              : ArmyStance.camping;

      final updatedMs = _millis(thread.updatedAt);
      final ageHours = math.max(0.0, (nowMs - updatedMs) / 3600000.0);
      final recencyScore =
          (1.0 / (1.0 + ageHours / 24.0)).clamp(0.0, 1.0);

      for (final tag in meta.tags) {
        if (tag.isNotEmpty) allTagsSet.add(tag);
      }

      // Build satellite squads for T3 commanders.
      final childThreads = t3Children[key] ?? const [];
      final satellites = <BattleSatellite>[];
      for (var i = 0; i < childThreads.length && i < 6; i++) {
        final ct = childThreads[i];
        final cSpec = HarnessRegistry.classifyThread(
          threadId: ct.id,
          provider: ct.provider,
          cwd: ct.cwd,
        );
        satellites.add(BattleSatellite(
          threadId: ct.id,
          label: _shortTitle(ct.title, 10),
          unitClass: UnitClass.fromHarnessId(cSpec.id),
          active: runs.isRunning(ct),
          orbitAngle: (i / math.max(1, math.min(6, childThreads.length))) *
              math.pi *
              2,
          orbitRadius: 22.0 + (i.isEven ? 0.0 : 4.0),
        ));
      }

      final segs = aiCategorySegments(meta.aiCategory);
      final pinned = meta.pinned ?? thread.pinned;

      // Determine territorial grouping based on layoutMode.
      late final String islandId;
      late final String islandLabel;
      late final BiomeType islandBiome;
      late final Color islandAccent;
      String? islandHostId;
      var islandOnline = hostOnline;
      var islandTransport = transport;

      late final String townId;
      late final String townLabel;
      var townPinned = false;
      var townHasNote = false;
      String? townHostId;
      String? townProjectId;
      String? townSubtitle;
      late final BiomeType townBiome;

      switch (layoutMode) {
        case BattleLayoutMode.project:
          islandId = 'host:${thread.hostId}';
          islandLabel = hostLabel;
          islandHostId = thread.hostId;
          islandAccent = hostColor;
          islandBiome = _biomeForKey(thread.hostId, offline: !hostOnline);
          townId = 'proj:$projKey';
          townLabel = _shortTitle(projectLabel, 12);
          townPinned = projectPinned;
          townHasNote = projectHasNote;
          townHostId = thread.hostId;
          townProjectId = thread.projectId;
          townSubtitle = projMeta.note;
          townBiome = segs.isNotEmpty
              ? _biomeForKey(segs.first, offline: !hostOnline)
              : islandBiome;

        case BattleLayoutMode.aiCategory:
          final top = segs.isNotEmpty ? segs.first : '荒野未分类';
          final sub = segs.length > 1 ? segs[1] : (segs.isNotEmpty ? '主营' : '散兵');
          islandId = 'ai:$top';
          islandLabel = _shortTitle(top, 12);
          islandAccent = Color.fromARGB(
            255,
            80 + (stableHash32(top) % 150),
            120 + (stableHash32('$top:g') % 110),
            90 + (stableHash32('$top:b') % 140),
          );
          islandBiome = segs.isNotEmpty
              ? _biomeForKey(top)
              : BiomeType.wetland;
          islandOnline = true;
          islandTransport = 'mixed';
          townId = 'ai:$top/$sub';
          townLabel = _shortTitle(sub, 12);
          townSubtitle = segs.length > 2 ? segs.sublist(2).join(' › ') : null;
          townBiome = islandBiome;

        case BattleLayoutMode.harness:
          islandId = 'harness:${spec.id}';
          islandLabel = '${unitClass.className} · ${unitClass.harnessLabel}';
          islandAccent = unitClass.color;
          islandBiome = switch (unitClass) {
            UnitClass.knight => BiomeType.meadow,
            UnitClass.airship => BiomeType.highland,
            UnitClass.strategist => BiomeType.autumn,
            UnitClass.scholar => BiomeType.wetland,
            UnitClass.astrologer => BiomeType.harvest,
            UnitClass.ranger => BiomeType.meadow,
          };
          islandOnline = true;
          islandTransport = 'mixed';
          townId = 'harness:${spec.id}:$hostLabel';
          townLabel = '$hostLabel 分部';
          townHostId = thread.hostId;
          townBiome = islandBiome;

        case BattleLayoutMode.status:
          if (stance == ArmyStance.fighting || stance == ArmyStance.waiting) {
            islandId = 'status:front';
            islandLabel = '激战前线';
            islandAccent = const Color(0xFFEF4444);
            islandBiome = BiomeType.autumn;
          } else if (pinned) {
            islandId = 'status:royal';
            islandLabel = '御林要塞';
            islandAccent = const Color(0xFFFBBF24);
            islandBiome = BiomeType.harvest;
          } else if (stance == ArmyStance.offline ||
              stance == ArmyStance.paused ||
              stance == ArmyStance.stopped ||
              stance == ArmyStance.archived) {
            islandId = 'status:fog';
            islandLabel = '休整迷雾';
            islandAccent = const Color(0xFF94A3B8);
            islandBiome = BiomeType.frost;
            islandOnline = false;
            islandTransport = 'offline';
          } else {
            islandId = 'status:camp';
            islandLabel = '大本营';
            islandAccent = const Color(0xFF34D399);
            islandBiome = BiomeType.meadow;
          }
          islandOnline = islandId != 'status:fog';
          islandTransport = islandId == 'status:fog' ? 'offline' : 'mixed';
          townId = '$islandId:${spec.id}';
          townLabel = unitClass.className;
          townBiome = islandBiome;
      }

      draftArmies.add(_DraftArmy(
        thread: thread,
        meta: meta,
        unitClass: unitClass,
        stance: stance,
        hostLabel: hostLabel,
        hostColor: hostColor,
        projectLabel: projectLabel,
        islandId: islandId,
        islandLabel: islandLabel,
        islandBiome: islandBiome,
        islandAccent: islandAccent,
        islandHostId: islandHostId,
        islandOnline: islandOnline,
        islandTransport: islandTransport,
        townId: townId,
        townLabel: townLabel,
        townPinned: townPinned,
        townHasNote: townHasNote,
        townHostId: townHostId,
        townProjectId: townProjectId,
        townSubtitle: townSubtitle,
        townBiome: townBiome,
        unread: input.isThreadUnread(thread),
        pinned: pinned,
        hasDraft: input.draftKeys.contains(localKey),
        hasNote: input.noteKeys.contains(localKey) ||
            (meta.note?.trim().isNotEmpty ?? false),
        isFavorite: input.favoriteKeys.contains(localKey),
        snap: snap,
        satellites: satellites,
        updatedAtMs: updatedMs,
        recencyScore: recencyScore,
        seed: stableHash32(key),
      ));
    }

    // Group into islands -> towns -> armies.
    final islandMap = <String, _IslandBucket>{};
    // Ensure online hosts appear even with 0 visible threads in project mode.
    if (layoutMode == BattleLayoutMode.project) {
      for (final h in hosts) {
        final id = 'host:${h.id}';
        islandMap[id] = _IslandBucket(
          id: id,
          label: input.hostShortLabel(h.id),
          biome: _biomeForKey(h.id, offline: !h.online),
          accent: input.hostColor(h.id),
          hostId: h.id,
          online: h.online,
          transportKind: input.transportKindForHost(h.id),
          messageCount: h.messageCount,
          subtitle: h.defaultModel.isNotEmpty ? h.defaultModel : null,
        );
      }
    }

    for (final da in draftArmies) {
      final island = islandMap.putIfAbsent(
        da.islandId,
        () => _IslandBucket(
          id: da.islandId,
          label: da.islandLabel,
          biome: da.islandBiome,
          accent: da.islandAccent,
          hostId: da.islandHostId,
          online: da.islandOnline,
          transportKind: da.islandTransport,
          messageCount: da.islandHostId != null
              ? (hostById[da.islandHostId!]?.messageCount ?? 0)
              : 0,
        ),
      );
      final town = island.towns.putIfAbsent(
        da.townId,
        () => _TownBucket(
          id: da.townId,
          label: da.townLabel,
          accent: da.islandAccent,
          pinned: da.townPinned,
          hasNote: da.townHasNote,
          biome: da.townBiome,
          hostId: da.townHostId,
          projectId: da.townProjectId,
          subtitle: da.townSubtitle,
        ),
      );
      town.armies.add(da);
    }

    // Deterministic ordering of islands & towns.
    final orderedIslands = islandMap.values.toList()
      ..sort((a, b) {
        if (layoutMode == BattleLayoutMode.status) {
          const rank = {
            'status:front': 0,
            'status:royal': 1,
            'status:camp': 2,
            'status:fog': 3,
          };
          final c = (rank[a.id] ?? 9).compareTo(rank[b.id] ?? 9);
          if (c != 0) return c;
        }
        final aCount = a.towns.values.fold<int>(0, (s, t) => s + t.armies.length);
        final bCount = b.towns.values.fold<int>(0, (s, t) => s + t.armies.length);
        if (aCount != bCount) return bCount.compareTo(aCount);
        return a.id.compareTo(b.id);
      });

    // Layout islands in a balanced grid with generous ocean channels.
    final finalIslands = <BattleIsland>[];
    final finalTowns = <BattleTown>[];
    final finalArmies = <BattleArmy>[];

    final islandSizes = <String, Size>{};
    final townLayouts = <String, List<({
      _TownBucket bucket,
      double cx,
      double cy,
      double radius,
    })>>{};

    for (final isl in orderedIslands) {
      final towns = isl.towns.values.toList()
        ..sort((a, b) {
          if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
          final ac = a.armies.length;
          final bc = b.armies.length;
          if (ac != bc) return bc.compareTo(ac);
          return a.id.compareTo(b.id);
        });

      if (towns.isEmpty) {
        islandSizes[isl.id] = const Size(360, 260);
        townLayouts[isl.id] = const [];
        continue;
      }

      // Compute each town's footprint based on its army count.
      final radii = towns.map((t) {
        final n = t.armies.length;
        // Pack armies in concentric rings around town center.
        final rings = math.sqrt(math.max(1, n) / 2.2);
        return (86.0 + rings * 54.0).clamp(112.0, 290.0);
      }).toList();

      final cols = math.max(1, math.min(4, math.sqrt(towns.length * 1.35).ceil()));
      final placed = <({
        _TownBucket bucket,
        double cx,
        double cy,
        double radius,
      })>[];

      const pad = 64.0;
      const townGap = 48.0;
      var cursorY = pad + 44.0; // leave header band for island banner/lighthouse
      var maxWidth = 0.0;
      var i = 0;
      while (i < towns.length) {
        final end = math.min(towns.length, i + cols);
        var rowHeight = 0.0;
        var rowWidth = pad;
        for (var j = i; j < end; j++) {
          rowHeight = math.max(rowHeight, radii[j] * 2);
          rowWidth += radii[j] * 2 + (j > i ? townGap : 0);
        }
        rowWidth += pad;
        maxWidth = math.max(maxWidth, rowWidth);

        var cursorX = pad;
        final rowCy = cursorY + rowHeight * 0.5;
        for (var j = i; j < end; j++) {
          final r = radii[j];
          final cx = cursorX + r;
          final rng = _Mulberry32(stableHash32(towns[j].id));
          final jitterY = (rng.nextDouble() - 0.5) * 18.0;
          placed.add((
            bucket: towns[j],
            cx: cx,
            cy: rowCy + jitterY,
            radius: r,
          ));
          cursorX += r * 2 + townGap;
        }
        cursorY += rowHeight + townGap * 0.85;
        i = end;
      }

      final totalW = math.max(380.0, maxWidth);
      final totalH = math.max(280.0, cursorY + pad - townGap * 0.35);
      islandSizes[isl.id] = Size(totalW, totalH);
      townLayouts[isl.id] = placed;
    }

    // Place islands across the ocean.
    final islandCols = orderedIslands.length <= 2
        ? math.max(1, orderedIslands.length)
        : orderedIslands.length <= 4
            ? 2
            : 3;
    const oceanGapX = 140.0;
    const oceanGapY = 128.0;
    var islY = 80.0;
    var worldMinX = 0.0;
    var worldMinY = 0.0;
    var worldMaxX = 640.0;
    var worldMaxY = 480.0;
    var firstBounds = true;

    var idx = 0;
    while (idx < orderedIslands.length) {
      final end = math.min(orderedIslands.length, idx + islandCols);
      var rowH = 0.0;
      var totalRowW = 0.0;
      for (var j = idx; j < end; j++) {
        final sz = islandSizes[orderedIslands[j].id]!;
        rowH = math.max(rowH, sz.height);
        totalRowW += sz.width + (j > idx ? oceanGapX : 0);
      }

      var islX = 80.0;
      if (idx == 0) {
        worldMaxX = math.max(worldMaxX, islX + totalRowW + 80.0);
      }
      for (var j = idx; j < end; j++) {
        final isl = orderedIslands[j];
        final sz = islandSizes[isl.id]!;
        final rect = Rect.fromLTWH(
          islX,
          islY + (rowH - sz.height) * 0.5,
          sz.width,
          sz.height,
        );
        if (firstBounds) {
          worldMinX = rect.left - 120;
          worldMinY = rect.top - 120;
          worldMaxX = rect.right + 120;
          worldMaxY = rect.bottom + 120;
          firstBounds = false;
        } else {
          worldMinX = math.min(worldMinX, rect.left - 120);
          worldMinY = math.min(worldMinY, rect.top - 120);
          worldMaxX = math.max(worldMaxX, rect.right + 120);
          worldMaxY = math.max(worldMaxY, rect.bottom + 120);
        }

        final decos = _generateIslandDecos(isl, rect, townLayouts[isl.id]!);
        var islArmyCount = 0;
        var islActiveCount = 0;

        for (final tl in townLayouts[isl.id]!) {
          final tb = tl.bucket;
          final tx = rect.left + tl.cx;
          final ty = rect.top + tl.cy;

          // Sort armies: fighting/waiting innermost, pinned next, then recent.
          final sortedArmies = List<_DraftArmy>.from(tb.armies)
            ..sort((a, b) {
              int rank(_DraftArmy d) => d.stance == ArmyStance.fighting ||
                      d.stance == ArmyStance.waiting
                  ? 0
                  : d.pinned
                      ? 1
                      : 2;
              final rc = rank(a).compareTo(rank(b));
              if (rc != 0) return rc;
              final uc = b.updatedAtMs.compareTo(a.updatedAtMs);
              return uc != 0 ? uc : a.key.compareTo(b.key);
            });

          var townUnread = 0;
          var townActive = 0;
          var townScheduled = 0;

          // Place armies in golden-angle phyllotaxis rings outside the citadel walls.
          final maxArmyR = tl.radius - 26.0;
          for (var ai = 0; ai < sortedArmies.length; ai++) {
            final da = sortedArmies[ai];
            final ringT = sortedArmies.length <= 1
                ? 0.0
                : math.sqrt((ai + 0.65) / sortedArmies.length);
            final dist = (58.0 + ringT * math.max(16.0, maxArmyR - 58.0))
                .clamp(56.0, math.max(58.0, maxArmyR));
            final angle = ai * 2.399963229728653 + // golden angle
                ((da.seed % 100) / 100.0) * 0.22;
            final ax = tx + math.cos(angle) * dist;
            final ay = ty + math.sin(angle) * dist * 0.88; // slight 2.5D top-down squash

            // Compute cached combat metrics (0 network calls).
            var turns = 0;
            var tools = 0;
            var reasonings = 0;
            var diffAdd = 0;
            var diffDel = 0;
            var ctxPct = 0;
            var schedCount = 0;
            if (da.snap != null) {
              ctxPct = da.snap!.contextUsage?.percent ?? 0;
              schedCount = da.snap!.scheduledTasks.length;
              for (final item in da.snap!.items) {
                if (item.kind == 'user') turns++;
                if (item.kind == 'tool' || item.kind == 'plan') tools++;
                if (item.kind == 'reasoning') reasonings++;
                for (final ch in item.changes) {
                  diffAdd += ch.additions;
                  diffDel += ch.deletions;
                }
              }
            }
            townScheduled += schedCount;
            if (da.unread) townUnread++;
            if (da.stance == ArmyStance.fighting ||
                da.stance == ArmyStance.waiting) {
              townActive++;
            }

            final powerScore = (da.pinned ? 1 : 0) +
                (da.stance == ArmyStance.fighting ? 1 : 0) +
                (da.satellites.isNotEmpty ? 1 : 0) +
                (turns >= 5 || tools >= 8 ? 1 : 0);
            final powerLevel = (1 + powerScore).clamp(1, 4);

            final forkParentKey = da.thread.forkedFrom != null
                ? '${da.thread.hostId}::${da.thread.forkedFrom!.threadId}'
                : null;

            finalArmies.add(BattleArmy(
              key: da.key,
              hostId: da.thread.hostId,
              threadId: da.thread.id,
              islandId: isl.id,
              townId: tb.id,
              title: _shortTitle(da.meta.alias?.trim().isNotEmpty == true
                  ? da.meta.alias!
                  : da.thread.title),
              rawTitle: da.thread.title,
              x: ax,
              y: ay,
              unitClass: da.unitClass,
              stance: da.stance,
              hostColor: da.hostColor,
              hostLabel: da.hostLabel,
              projectLabel: da.projectLabel,
              aiCategory: da.meta.aiCategory,
              tags: da.meta.tags,
              pinned: da.pinned,
              unread: da.unread,
              hidden: da.meta.hidden,
              archived: da.thread.isArchived,
              hasDraft: da.hasDraft,
              hasNote: da.hasNote,
              isFavorite: da.isFavorite,
              hasPendingPrompt: da.stance == ArmyStance.waiting,
              updatedAtMs: da.updatedAtMs,
              activeSinceSec: da.thread.activeSince,
              recencyScore: da.recencyScore,
              powerLevel: powerLevel,
              cachedTurns: turns,
              cachedTools: tools,
              cachedReasonings: reasonings,
              cachedDiffAdd: diffAdd,
              cachedDiffDel: diffDel,
              cachedContextPct: ctxPct,
              scheduledCount: schedCount,
              forkParentKey: forkParentKey,
              satellites: da.satellites,
              seed: da.seed,
            ));
          }

          islArmyCount += sortedArmies.length;
          islActiveCount += townActive;

          finalTowns.add(BattleTown(
            id: tb.id,
            islandId: isl.id,
            label: tb.label,
            x: tx,
            y: ty,
            radius: tl.radius,
            accent: tb.accent,
            pinned: tb.pinned,
            hasNote: tb.hasNote,
            hasScheduled: townScheduled > 0,
            armyCount: sortedArmies.length,
            activeCount: townActive,
            unreadCount: townUnread,
            hostId: tb.hostId,
            projectId: tb.projectId,
            subtitle: tb.subtitle,
            biome: tb.biome,
          ));
        }

        finalIslands.add(BattleIsland(
          id: isl.id,
          label: isl.label,
          hostId: isl.hostId,
          bounds: rect,
          biome: isl.biome,
          accent: isl.accent,
          online: isl.online,
          transportKind: isl.transportKind,
          armyCount: islArmyCount,
          activeCount: islActiveCount,
          messageCount: isl.messageCount,
          decos: decos,
          subtitle: isl.subtitle,
        ));

        islX += sz.width + oceanGapX;
      }
      islY += rowH + oceanGapY;
      idx = end;
    }

    // Connect forked armies with supply trails.
    final armyByKey = <String, BattleArmy>{
      for (final a in finalArmies) a.key: a,
    };
    final supplyLines = <BattleSupplyLine>[];
    for (final a in finalArmies) {
      final parentKey = a.forkParentKey;
      if (parentKey == null) continue;
      final parent = armyByKey[parentKey];
      if (parent == null) continue;
      supplyLines.add(BattleSupplyLine(
        fromKey: parent.key,
        toKey: a.key,
        x1: parent.x,
        y1: parent.y,
        x2: a.x,
        y2: a.y,
        active: a.isActiveVisual || parent.isActiveVisual,
      ));
    }

    final stats = BattleStats(
      islands: finalIslands.length,
      onlineIslands: finalIslands.where((i) => i.online).length,
      towns: finalTowns.length,
      armies: finalArmies.length,
      fighting: finalArmies.where((a) => a.stance == ArmyStance.fighting).length,
      waiting: finalArmies.where((a) => a.stance == ArmyStance.waiting).length,
      unread: finalArmies.where((a) => a.unread).length,
      pinned: finalArmies.where((a) => a.pinned).length,
      satellites: finalArmies.fold<int>(0, (s, a) => s + a.satellites.length),
      supplyLines: supplyLines.length,
    );

    final terrainSig = Object.hash(
      layoutMode,
      Object.hashAll(finalIslands.map((i) => Object.hash(
          i.id, i.bounds.left.round(), i.bounds.top.round(),
          i.bounds.width.round(), i.bounds.height.round(), i.biome, i.online))),
      Object.hashAll(finalTowns.map((t) => Object.hash(
          t.id, t.x.round(), t.y.round(), t.radius.round(), t.pinned))),
    );

    final allTags = allTagsSet.toList()..sort();
    final allHosts = hosts
        .map((h) => (
              id: h.id,
              label: input.hostShortLabel(h.id),
              color: input.hostColor(h.id),
              online: h.online,
            ))
        .toList();

    return BattleWorldSnapshot(
      version: version,
      layoutMode: layoutMode,
      worldBounds: Rect.fromLTRB(worldMinX, worldMinY, worldMaxX, worldMaxY),
      islands: finalIslands,
      towns: finalTowns,
      armies: finalArmies,
      supplyLines: supplyLines,
      stats: stats,
      allTags: allTags,
      allHosts: allHosts,
      terrainSignature: terrainSig,
    );
  }

  /// Scatter charming Stardew-style trees, flowers, rocks, lighthouse & dock
  /// outside town footprints so the island feels alive and hand-crafted.
  static List<BattleDeco> _generateIslandDecos(
    _IslandBucket island,
    Rect rect,
    List<({
      _TownBucket bucket,
      double cx,
      double cy,
      double radius,
    })> towns,
  ) {
    final rng = _Mulberry32(stableHash32('deco:${island.id}'));
    final decos = <BattleDeco>[];

    // Coastal lighthouse at top-left edge + wooden dock at bottom center.
    decos.add(BattleDeco(
      kind: DecoKind.lighthouse,
      x: rect.left + 42,
      y: rect.top + 38,
      scale: 1.15,
      tint: island.online
          ? (island.transportKind == 'direct'
              ? const Color(0xFF34D399)
              : const Color(0xFFFBBF24))
          : const Color(0xFF64748B),
    ));
    decos.add(BattleDeco(
      kind: DecoKind.dock,
      x: rect.center.dx,
      y: rect.bottom - 2,
      scale: 1.0,
    ));

    // Perimeter trees & props avoiding town circles.
    final density = ((rect.width * rect.height) / 14000).round().clamp(14, 72);
    for (var i = 0; i < density; i++) {
      final lx = 26 + rng.nextDouble() * math.max(10, rect.width - 52);
      final ly = 48 + rng.nextDouble() * math.max(10, rect.height - 76);
      final wx = rect.left + lx;
      final wy = rect.top + ly;

      var insideTown = false;
      for (final tl in towns) {
        final dx = lx - tl.cx;
        final dy = ly - tl.cy;
        final clearR = tl.radius + 12;
        if (dx * dx + dy * dy < clearR * clearR) {
          insideTown = true;
          break;
        }
      }
      if (insideTown) continue;

      final roll = rng.nextDouble();
      final kind = roll < 0.34
          ? (island.biome == BiomeType.autumn
              ? DecoKind.autumnTree
              : island.biome == BiomeType.highland ||
                      island.biome == BiomeType.frost
                  ? DecoKind.pineTree
                  : DecoKind.oakTree)
          : roll < 0.56
              ? DecoKind.flower
              : roll < 0.72
                  ? DecoKind.bush
                  : roll < 0.86
                      ? DecoKind.rock
                      : DecoKind.signpost;

      decos.add(BattleDeco(
        kind: kind,
        x: wx,
        y: wy,
        scale: 0.85 + rng.nextDouble() * 0.38,
        seed: (rng.nextDouble() * 1000).round(),
      ));
    }

    return decos;
  }
}
