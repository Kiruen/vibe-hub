import 'dart:math' as math;
import 'dart:ui';
import '../models/codex_models.dart';
import '../models/harness_spec.dart';
import '../models/meta_models.dart';
import '../services/active_thread_runs.dart';
import '../services/codex_client.dart';
import '../services/thread_ai_categories.dart';
import 'battlefield_artifacts.dart';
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

/// Canonical deduplication result folding bound native threads (e.g. Codex)
/// into their owning T3 command conversation so each logical conversation
/// counts strictly ONCE.
class CanonicalThreadIndex {
  CanonicalThreadIndex({
    required this.absorbedNativeKeys,
    required this.aliasToOwnerKey,
    required this.ownerToChildren,
  });

  final Set<String> absorbedNativeKeys;
  final Map<String, String> aliasToOwnerKey;
  final Map<String, List<CodexThread>> ownerToChildren;

  int get deduplicatedCount => absorbedNativeKeys.length;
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
    this.islandFullLabel,
    required this.islandBiome,
    required this.islandAccent,
    required this.islandHostId,
    required this.islandOnline,
    required this.islandTransport,
    required this.townId,
    required this.townLabel,
    this.townFullLabel,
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
    required this.boundChildren,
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
  final String? islandFullLabel;
  final BiomeType islandBiome;
  final Color islandAccent;
  final String? islandHostId;
  final bool islandOnline;
  final String islandTransport;
  final String townId;
  final String townLabel;
  final String? townFullLabel;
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
  final List<CodexThread> boundChildren;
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
    this.fullLabel,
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
  final String? fullLabel;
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
    this.fullLabel,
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
  final String? fullLabel;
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
/// spacious Modern Warfare pixel-grid battlefield snapshot.
class BattlefieldMapper {
  static int _millis(int ts) => ts > 1000000000000 ? ts : ts * 1000;

  static BiomeType _biomeForKey(String key, {bool offline = false}) {
    if (offline) return BiomeType.frozenReserve;
    const pool = [
      BiomeType.oliveBase,
      BiomeType.urbanGrid,
      BiomeType.desertOps,
      BiomeType.alpineRadar,
      BiomeType.coastalPort,
    ];
    final lower = key.toLowerCase();
    if (lower.contains('126') || lower.contains('siubtc')) {
      return BiomeType.oliveBase;
    }
    if (lower.contains('168') || lower.contains('kiruen')) {
      return BiomeType.urbanGrid;
    }
    return pool[stableHash32(key) % pool.length];
  }

  static String _shortTitle(String raw, [int maxRunes = 14]) {
    final trimmed = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (trimmed.isEmpty) return '未命名单位';
    final runes = trimmed.runes;
    if (runes.length <= maxRunes) return trimmed;
    return '${String.fromCharCodes(runes.take(maxRunes - 1))}…';
  }

  /// Build canonical deduplication mapping so bound Codex/native threads and
  /// their owning T3 thread ALWAYS count as a single conversation legion.
  ///
  /// When multiple T3 threads reference the same native thread (e.g. a fork
  /// plus the original), selects a single deterministic primary owner:
  /// non-archived > active > most recently updated > lexical ID.
  static CanonicalThreadIndex canonicalizeThreads(List<CodexThread> allThreads) {
    final nativeByKey = <String, CodexThread>{
      for (final t in allThreads) '${t.hostId}::${t.id}': t,
    };

    // Collect every candidate T3 owner for each native key.
    final candidatesByNative = <String, List<CodexThread>>{};
    for (final t in allThreads) {
      if (!t.id.startsWith('t3:') || t.nativeThreadIds.isEmpty) continue;
      for (final nid in t.nativeThreadIds.toSet()) {
        if (nid.isEmpty || nid == t.id || nid.startsWith('t3:')) continue;
        final nk = '${t.hostId}::$nid';
        if (!nativeByKey.containsKey(nk)) continue;
        (candidatesByNative[nk] ??= <CodexThread>[]).add(t);
      }
    }

    int ownerRank(CodexThread a, CodexThread b) {
      if (a.isArchived != b.isArchived) return a.isArchived ? 1 : -1;
      if (a.isActive != b.isActive) return a.isActive ? -1 : 1;
      final uc = _millis(b.updatedAt).compareTo(_millis(a.updatedAt));
      if (uc != 0) return uc;
      return a.id.compareTo(b.id);
    }

    final absorbedNativeKeys = <String>{};
    final aliasToOwnerKey = <String, String>{};
    final ownerToChildren = <String, List<CodexThread>>{};

    candidatesByNative.forEach((nk, owners) {
      owners.sort(ownerRank);
      final primary = owners.first;
      // Never hide a live native thread solely under an archived T3 shell.
      final native = nativeByKey[nk]!;
      if (primary.isArchived && !native.isArchived) return;
      final ownerKey = '${primary.hostId}::${primary.id}';
      absorbedNativeKeys.add(nk);
      aliasToOwnerKey[nk] = ownerKey;
      (ownerToChildren[ownerKey] ??= <CodexThread>[]).add(native);
    });

    return CanonicalThreadIndex(
      absorbedNativeKeys: absorbedNativeKeys,
      aliasToOwnerKey: aliasToOwnerKey,
      ownerToChildren: ownerToChildren,
    );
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
    final hosts = input.hosts.toList()..sort((a, b) => a.id.compareTo(b.id));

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

    // STRICT deduplication: ALWAYS merge bound native Codex threads into their
    // canonical owning T3 thread so they only count as ONE conversation!
    final canon = canonicalizeThreads(allThreads);

    final allTagsSet = <String>{};
    final draftArmies = <_DraftArmy>[];

    for (final thread in allThreads) {
      final key = '${thread.hostId}::${thread.id}';
      if (canon.absorbedNativeKeys.contains(key)) continue;

      final meta = input.threadMeta(thread.hostId, thread.id);
      if (!showHidden && meta.hidden) continue;
      if (!showArchived && thread.isArchived) continue;

      final boundChildren = canon.ownerToChildren[key] ?? const <CodexThread>[];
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
              : '直属驻地');
      final projectPinned = projMeta.pinned ?? project?.pinned ?? false;
      final projectHasNote = projMeta.note?.trim().isNotEmpty ?? false;

      final spec = HarnessRegistry.classifyThread(
        threadId: thread.id,
        provider: thread.provider,
        cwd: thread.cwd,
      );
      final unitClass = UnitClass.fromHarnessId(spec.id);
      final snap = input.getCachedSnapshot(thread.hostId, thread.id);

      // Fold bound native child state so deduplication never hides live status/unread/prompts.
      final anyChildRunning = boundChildren.any(runs.isRunning);
      final anyChildUnread = boundChildren.any(input.isThreadUnread);
      final anyChildPinned = boundChildren.any((c) {
        final cm = input.threadMeta(c.hostId, c.id);
        return cm.pinned ?? c.pinned;
      });
      final anyChildDraft = boundChildren.any(
        (c) => input.draftKeys.contains('${c.hostId}_${c.id}'),
      );
      final anyChildNote = boundChildren.any((c) {
        final cm = input.threadMeta(c.hostId, c.id);
        return input.noteKeys.contains('${c.hostId}_${c.id}') ||
            (cm.note?.trim().isNotEmpty ?? false);
      });
      final anyChildFav = boundChildren.any(
        (c) => input.favoriteKeys.contains('${c.hostId}_${c.id}'),
      );
      final anyChildPrompt = boundChildren.any(
        (c) => input.getCachedSnapshot(c.hostId, c.id)?.prompts.isNotEmpty ?? false,
      );
      final hasPendingPrompt =
          (snap?.prompts.isNotEmpty ?? false) || anyChildPrompt;
      final running = runs.isRunning(thread) || anyChildRunning;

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

      var updatedMs = _millis(thread.updatedAt);
      for (final c in boundChildren) {
        updatedMs = math.max(updatedMs, _millis(c.updatedAt));
      }
      final ageHours = math.max(0.0, (nowMs - updatedMs) / 3600000.0);
      final recencyScore = (1.0 / (1.0 + ageHours / 24.0)).clamp(0.0, 1.0);

      for (final tag in meta.tags) {
        if (tag.isNotEmpty) allTagsSet.add(tag);
      }

      // Escort satellites visually indicate bound native Codex sub-threads
      // without double-counting them as separate legions.
      final satellites = <BattleSatellite>[];
      if (groupT3Satellites) {
        for (var i = 0; i < boundChildren.length && i < 6; i++) {
          final ct = boundChildren[i];
          final cSpec = HarnessRegistry.classifyThread(
            threadId: ct.id,
            provider: ct.provider,
            cwd: ct.cwd,
          );
          satellites.add(BattleSatellite(
            threadId: ct.id,
            label: _shortTitle(ct.title, 10),
            fullLabel: ct.title.trim().isNotEmpty ? ct.title.trim() : null,
            unitClass: UnitClass.fromHarnessId(cSpec.id),
            active: runs.isRunning(ct),
            orbitAngle:
                (i / math.max(1, math.min(6, boundChildren.length))) *
                    math.pi *
                    2,
            orbitRadius: 24.0 + (i.isEven ? 0.0 : 4.0),
          ));
        }
      }

      final segs = aiCategorySegments(meta.aiCategory);
      final pinned = (meta.pinned ?? thread.pinned) || anyChildPinned;

      late final String islandId;
      late final String islandLabel;
      String? islandFullLabel;
      late final BiomeType islandBiome;
      late final Color islandAccent;
      String? islandHostId;
      var islandOnline = hostOnline;
      var islandTransport = transport;

      late final String townId;
      late final String townLabel;
      String? townFullLabel;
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
          islandFullLabel = hostLabel;
          islandHostId = thread.hostId;
          islandAccent = hostColor;
          islandBiome = _biomeForKey(thread.hostId, offline: !hostOnline);
          townId = 'proj:$projKey';
          townLabel = _shortTitle(projectLabel, 12);
          townFullLabel = projectLabel;
          townPinned = projectPinned;
          townHasNote = projectHasNote;
          townHostId = thread.hostId;
          townProjectId = thread.projectId;
          townSubtitle = projMeta.note;
          townBiome = segs.isNotEmpty
              ? _biomeForKey(segs.first, offline: !hostOnline)
              : islandBiome;

        case BattleLayoutMode.aiCategory:
          final top = segs.isNotEmpty ? segs.first : '未分类战区';
          final sub =
              segs.length > 1 ? segs[1] : (segs.isNotEmpty ? '主力营' : '预备役');
          islandId = 'ai:$top';
          islandLabel = _shortTitle(top, 12);
          islandFullLabel = top;
          islandAccent = Color.fromARGB(
            255,
            80 + (stableHash32(top) % 150),
            120 + (stableHash32('$top:g') % 110),
            90 + (stableHash32('$top:b') % 140),
          );
          islandBiome =
              segs.isNotEmpty ? _biomeForKey(top) : BiomeType.coastalPort;
          islandOnline = true;
          islandTransport = 'mixed';
          townId = 'ai:$top/$sub';
          townLabel = _shortTitle(sub, 12);
          townFullLabel = sub;
          townSubtitle = segs.length > 2 ? segs.sublist(2).join(' › ') : null;
          townBiome = islandBiome;

        case BattleLayoutMode.harness:
          islandId = 'harness:${spec.id}';
          islandLabel = '${unitClass.className} · ${unitClass.harnessLabel}';
          islandAccent = unitClass.color;
          islandBiome = switch (unitClass) {
            UnitClass.tank => BiomeType.oliveBase,
            UnitClass.chopper => BiomeType.alpineRadar,
            UnitClass.commandVec => BiomeType.urbanGrid,
            UnitClass.drone => BiomeType.coastalPort,
            UnitClass.samRadar => BiomeType.desertOps,
            UnitClass.specOps => BiomeType.oliveBase,
          };
          islandOnline = true;
          islandTransport = 'mixed';
          townId = 'harness:${spec.id}:$hostLabel';
          townLabel = '$hostLabel 编队';
          townHostId = thread.hostId;
          townBiome = islandBiome;

        case BattleLayoutMode.status:
          if (stance == ArmyStance.fighting || stance == ArmyStance.waiting) {
            islandId = 'status:front';
            islandLabel = '激战前线';
            islandAccent = const Color(0xFFEF4444);
            islandBiome = BiomeType.desertOps;
          } else if (pinned) {
            islandId = 'status:royal';
            islandLabel = '主力指挥部';
            islandAccent = const Color(0xFFFACC15);
            islandBiome = BiomeType.urbanGrid;
          } else if (stance == ArmyStance.offline ||
              stance == ArmyStance.paused ||
              stance == ArmyStance.stopped ||
              stance == ArmyStance.archived) {
            islandId = 'status:fog';
            islandLabel = '预备封存区';
            islandAccent = const Color(0xFF94A3B8);
            islandBiome = BiomeType.frozenReserve;
            islandOnline = false;
            islandTransport = 'offline';
          } else {
            islandId = 'status:camp';
            islandLabel = '待命基地';
            islandAccent = const Color(0xFF34D399);
            islandBiome = BiomeType.oliveBase;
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
        islandFullLabel: islandFullLabel ?? islandLabel,
        islandBiome: islandBiome,
        islandAccent: islandAccent,
        islandHostId: islandHostId,
        islandOnline: islandOnline,
        islandTransport: islandTransport,
        townId: townId,
        townLabel: townLabel,
        townFullLabel: townFullLabel ?? townLabel,
        townPinned: townPinned,
        townHasNote: townHasNote,
        townHostId: townHostId,
        townProjectId: townProjectId,
        townSubtitle: townSubtitle,
        townBiome: townBiome,
        unread: input.isThreadUnread(thread) || anyChildUnread,
        pinned: pinned,
        hasDraft: input.draftKeys.contains(localKey) || anyChildDraft,
        hasNote: input.noteKeys.contains(localKey) ||
            (meta.note?.trim().isNotEmpty ?? false) ||
            anyChildNote,
        isFavorite: input.favoriteKeys.contains(localKey) || anyChildFav,
        snap: snap,
        boundChildren: boundChildren,
        satellites: satellites,
        updatedAtMs: updatedMs,
        recencyScore: recencyScore,
        seed: stableHash32(key),
      ));
    }

    // Group into theater sectors -> Army Group concrete bays -> Legions.
    final islandMap = <String, _IslandBucket>{};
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
          fullLabel: da.islandFullLabel,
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
          fullLabel: da.townFullLabel,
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
        final aCount =
            a.towns.values.fold<int>(0, (s, t) => s + t.armies.length);
        final bCount =
            b.towns.values.fold<int>(0, (s, t) => s + t.armies.length);
        if (aCount != bCount) return bCount.compareTo(aCount);
        return a.id.compareTo(b.id);
      });

    final finalIslands = <BattleIsland>[];
    final finalTowns = <BattleTown>[];
    final finalArmies = <BattleArmy>[];

    final islandSizes = <String, Size>{};
    final townLayouts = <String, List<_PlacedBay>>{};

    // Compute clean, spacious rectangular bay grids — ZERO phyllotaxis pileups!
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

      final bayMetrics = towns.map(_measureBay).toList();
      final cols = math.max(1, math.min(3, math.sqrt(towns.length * 1.25).ceil()));
      const pad = 54.0;
      const gapX = 46.0;
      const gapY = 44.0;

      final placed = <_PlacedBay>[];
      var cursorY = pad + 44.0;
      var maxWidth = 0.0;
      var i = 0;

      while (i < towns.length) {
        final end = math.min(towns.length, i + cols);
        var rowH = 0.0;
        var rowW = pad;
        for (var j = i; j < end; j++) {
          rowH = math.max(rowH, bayMetrics[j].height);
          rowW += bayMetrics[j].width + (j > i ? gapX : 0);
        }
        rowW += pad;
        maxWidth = math.max(maxWidth, rowW);

        var cursorX = pad;
        for (var j = i; j < end; j++) {
          final m = bayMetrics[j];
          final rect = Rect.fromLTWH(cursorX, cursorY, m.width, m.height);
          placed.add(_PlacedBay(bucket: towns[j], localRect: rect, metrics: m));
          cursorX += m.width + gapX;
        }
        cursorY += rowH + gapY;
        i = end;
      }

      islandSizes[isl.id] = Size(
        math.max(420.0, maxWidth),
        math.max(300.0, cursorY + pad - gapY * 0.4),
      );
      townLayouts[isl.id] = placed;
    }

    // Place theater sectors across tactical sea with generous channels.
    final islandCols = orderedIslands.length <= 2
        ? math.max(1, orderedIslands.length)
        : orderedIslands.length <= 4
            ? 2
            : 3;
    const seaGapX = 136.0;
    const seaGapY = 128.0;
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
      for (var j = idx; j < end; j++) {
        rowH = math.max(rowH, islandSizes[orderedIslands[j].id]!.height);
      }

      var islX = 80.0;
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

        final bays = townLayouts[isl.id]!;
        final decos = _generateSectorDecos(isl, rect, bays);
        var islArmyCount = 0;
        var islActiveCount = 0;

        for (final bay in bays) {
          final tb = bay.bucket;
          final worldBay = bay.localRect.shift(Offset(rect.left, rect.top));
          final hqX = worldBay.center.dx;
          final hqY = worldBay.top + 40.0;

          final sortedArmies = List<_DraftArmy>.from(tb.armies)
            ..sort((a, b) {
              int rank(_DraftArmy d) =>
                  d.stance == ArmyStance.fighting ||
                          d.stance == ArmyStance.waiting
                      ? 0
                      : d.pinned
                          ? 1
                          : d.unread
                              ? 2
                              : 3;
              final rc = rank(a).compareTo(rank(b));
              if (rc != 0) return rc;
              final uc = b.updatedAtMs.compareTo(a.updatedAtMs);
              return uc != 0 ? uc : a.key.compareTo(b.key);
            });

          final m = bay.metrics;
          final frontCount = math.min(sortedArmies.length, m.frontCap);
          var townUnread = 0;
          var townActive = 0;
          var townScheduled = 0;

          for (var ai = 0; ai < sortedArmies.length; ai++) {
            final da = sortedArmies[ai];
            final isReserve = ai >= frontCount;
            late final double ax;
            late final double ay;

            if (!isReserve) {
              final col = ai % m.frontCols;
              final row = ai ~/ m.frontCols;
              final rowItems = math.min(m.frontCols, frontCount - row * m.frontCols);
              final rowW = (rowItems - 1) * _frontStepX;
              ax = worldBay.center.dx - rowW * 0.5 + col * _frontStepX;
              ay = worldBay.top + _frontStartY + row * _frontStepY;
            } else {
              final ri = ai - frontCount;
              final col = ri % m.reserveCols;
              final row = ri ~/ m.reserveCols;
              final resTotal = sortedArmies.length - frontCount;
              final rowItems = math.min(m.reserveCols, resTotal - row * m.reserveCols);
              final rowW = (rowItems - 1) * _reserveStepX;
              ax = worldBay.center.dx - rowW * 0.5 + col * _reserveStepX;
              ay = worldBay.top + m.reserveStartY + row * _reserveStepY;
            }

            // Compute cached combat metrics & artifact counts (0 RPC calls).
            var turns = 0;
            var tools = 0;
            var reasonings = 0;
            var diffAdd = 0;
            var diffDel = 0;
            var ctxPct = 0;
            var schedCount = 0;
            final childSnaps = da.boundChildren
                .map((c) => input.getCachedSnapshot(c.hostId, c.id))
                .whereType<ThreadSnapshotData>();
            final mergedSnaps = <ThreadSnapshotData>[
              if (da.snap != null) da.snap!,
              ...childSnaps,
            ];
            final mergedSnap = mergedSnaps.firstOrNull;
            final artifactSummary =
                BattlefieldArtifacts.summarizeMerged(mergedSnaps);
            if (mergedSnaps.isNotEmpty) {
              ctxPct = mergedSnap?.contextUsage?.percent ?? 0;
              schedCount = mergedSnaps.fold<int>(
                0,
                (s, sn) => s + sn.scheduledTasks.length,
              );
              final seenIds = <String>{};
              for (final sn in mergedSnaps) {
                for (final item in sn.items) {
                  if (!seenIds.add(item.id)) continue;
                  if (item.kind == 'user') turns++;
                  if (item.kind == 'tool' ||
                      item.kind == 'plan' ||
                      item.kind == 'subagent') {
                    tools++;
                  }
                  if (item.kind == 'reasoning') reasonings++;
                  for (final ch in item.changes) {
                    diffAdd += ch.additions;
                    diffDel += ch.deletions;
                  }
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
                ? canon.aliasToOwnerKey[
                        '${da.thread.hostId}::${da.thread.forkedFrom!.threadId}'] ??
                    '${da.thread.hostId}::${da.thread.forkedFrom!.threadId}'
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
              isReserve: isReserve,
              artifactSummary: artifactSummary,
            ));
          }

          islArmyCount += sortedArmies.length;
          islActiveCount += townActive;

          finalTowns.add(BattleTown(
            id: tb.id,
            islandId: isl.id,
            label: tb.label,
            fullLabel: tb.fullLabel,
            x: hqX,
            y: hqY,
            radius: math.max(worldBay.width, worldBay.height) * 0.5,
            bayRect: worldBay,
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
          fullLabel: isl.fullLabel,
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

        islX += sz.width + seaGapX;
      }
      islY += rowH + seaGapY;
      idx = end;
    }

    // Connect forked armies with command/supply lines.
    final armyByKey = <String, BattleArmy>{
      for (final a in finalArmies) a.key: a,
    };
    final supplyLines = <BattleSupplyLine>[];
    for (final a in finalArmies) {
      final parentKey = a.forkParentKey;
      if (parentKey == null) continue;
      final parent = armyByKey[parentKey];
      if (parent == null || parent.key == a.key) continue;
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
      fighting:
          finalArmies.where((a) => a.stance == ArmyStance.fighting).length,
      waiting: finalArmies.where((a) => a.stance == ArmyStance.waiting).length,
      unread: finalArmies.where((a) => a.unread).length,
      pinned: finalArmies.where((a) => a.pinned).length,
      satellites: finalArmies.fold<int>(0, (s, a) => s + a.satellites.length),
      supplyLines: supplyLines.length,
      deduplicatedCount: canon.deduplicatedCount,
    );

    final terrainSig = Object.hash(
      layoutMode,
      Object.hashAll(finalIslands.map((i) => Object.hash(
          i.id,
          i.bounds.left.round(),
          i.bounds.top.round(),
          i.bounds.width.round(),
          i.bounds.height.round(),
          i.biome,
          i.online))),
      Object.hashAll(finalTowns.map((t) => Object.hash(
          t.id,
          t.bayRect.left.round(),
          t.bayRect.top.round(),
          t.bayRect.width.round(),
          t.bayRect.height.round(),
          t.pinned))),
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
      aliasToCanonicalKey: canon.aliasToOwnerKey,
    );
  }

  // ---- Rectangular Base Bay Layout Constants (sized for multi-unit squads) ----
  static const double _frontStepX = 98.0;
  static const double _frontStepY = 74.0;
  static const double _frontStartY = 112.0;
  static const double _reserveStepX = 46.0;
  static const double _reserveStepY = 38.0;

  static _BayMetrics _measureBay(_TownBucket tb) {
    final total = tb.armies.length;
    final priorityCount = tb.armies
        .where((d) =>
            d.stance == ArmyStance.fighting ||
            d.stance == ArmyStance.waiting ||
            d.pinned ||
            d.unread)
        .length;
    // Keep up to max(priority, 12) spacious frontline slots; overflow neatly into reserve grid.
    final frontCap = math.min(total, math.max(priorityCount, 12).clamp(1, 24));
    final reserveCount = math.max(0, total - frontCap);

    final frontCols = frontCap <= 3
        ? math.max(1, frontCap)
        : (frontCap <= 8 ? math.min(4, frontCap) : math.min(6, math.sqrt(frontCap * 1.6).ceil()));
    final frontRows = frontCap == 0 ? 0 : (frontCap / frontCols).ceil();

    final reserveCols = reserveCount == 0
        ? 0
        : math.min(18, math.max(6, (math.sqrt(reserveCount * 2.1)).ceil()));
    final reserveRows = reserveCount == 0 ? 0 : (reserveCount / reserveCols).ceil();

    final frontW = frontCols <= 1 ? 144.0 : (frontCols - 1) * _frontStepX + 118.0;
    final reserveW = reserveCols <= 1
        ? 0.0
        : (reserveCols - 1) * _reserveStepX + 78.0;
    final width = math.max(236.0, math.max(frontW, reserveW) + 34.0);

    final reserveStartY = _frontStartY + frontRows * _frontStepY + (reserveCount > 0 ? 18.0 : 0.0);
    final height = reserveCount > 0
        ? reserveStartY + (reserveRows - 1) * _reserveStepY + 46.0
        : _frontStartY + math.max(1, frontRows) * _frontStepY + 26.0;

    return _BayMetrics(
      width: width,
      height: height,
      frontCap: frontCap,
      frontCols: frontCols,
      reserveCols: reserveCols,
      reserveStartY: reserveStartY,
    );
  }

  /// Scatter crisp Modern Warfare props outside concrete base bays.
  static List<BattleDeco> _generateSectorDecos(
    _IslandBucket island,
    Rect rect,
    List<_PlacedBay> bays,
  ) {
    final rng = _Mulberry32(stableHash32('deco:${island.id}'));
    final decos = <BattleDeco>[];

    // Command radar tower at sector top-left + naval pier at bottom edge.
    decos.add(BattleDeco(
      kind: DecoKind.radarTower,
      x: rect.left + 36,
      y: rect.top + 38,
      scale: 1.15,
      tint: island.online
          ? (island.transportKind == 'direct'
              ? const Color(0xFF34D399)
              : const Color(0xFFFBBF24))
          : const Color(0xFF64748B),
    ));
    decos.add(BattleDeco(
      kind: DecoKind.dockPier,
      x: rect.center.dx,
      y: rect.bottom - 2,
      scale: 1.1,
    ));

    final density = ((rect.width * rect.height) / 20000).round().clamp(10, 48);
    for (var i = 0; i < density; i++) {
      final lx = 24 + rng.nextDouble() * math.max(10, rect.width - 48);
      final ly = 48 + rng.nextDouble() * math.max(10, rect.height - 72);

      var insideBay = false;
      for (final b in bays) {
        if (b.localRect.inflate(10).contains(Offset(lx, ly))) {
          insideBay = true;
          break;
        }
      }
      if (insideBay) continue;

      final roll = rng.nextDouble();
      final kind = roll < 0.25
          ? DecoKind.pineTree
          : roll < 0.42
              ? DecoKind.sandbag
              : roll < 0.56
                  ? DecoKind.fuelTank
                  : roll < 0.70
                      ? DecoKind.watchtower
                      : roll < 0.82
                          ? DecoKind.barricade
                          : roll < 0.92
                              ? DecoKind.scrub
                              : DecoKind.crater;

      decos.add(BattleDeco(
        kind: kind,
        x: rect.left + lx,
        y: rect.top + ly,
        scale: 0.85 + rng.nextDouble() * 0.28,
        seed: (rng.nextDouble() * 1000).round(),
      ));
    }
    return decos;
  }
}

class _BayMetrics {
  const _BayMetrics({
    required this.width,
    required this.height,
    required this.frontCap,
    required this.frontCols,
    required this.reserveCols,
    required this.reserveStartY,
  });

  final double width;
  final double height;
  final int frontCap;
  final int frontCols;
  final int reserveCols;
  final double reserveStartY;
}

class _PlacedBay {
  const _PlacedBay({
    required this.bucket,
    required this.localRect,
    required this.metrics,
  });

  final _TownBucket bucket;
  final Rect localRect;
  final _BayMetrics metrics;
}
