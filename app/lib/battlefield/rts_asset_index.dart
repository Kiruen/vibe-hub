import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/codex_models.dart';
import 'battlefield_artifacts.dart';
import 'battlefield_models.dart';
import 'rts_asset_sqlite.dart';
import 'rts_enemy_extractor.dart';
import 'rts_models.dart';
import 'rts_recorder.dart';

/// Relational row for table `threads` inside [RtsAssetIndex].
class RtsIndexedThread {
  const RtsIndexedThread({
    required this.armyKey,
    required this.hostId,
    required this.threadId,
    required this.title,
    required this.projectId,
    required this.projectLabel,
    required this.stance,
    this.phase = '',
    this.isLiveActive = false,
    this.hasPendingPrompt = false,
    this.isArchived = false,
    this.updatedAtMs = 0,
    this.itemCount = 0,
    this.worldX,
    this.worldY,
    this.lastEventVerb = '',
    this.lastEventSummary = '',
    this.lastEventTs = 0,
    required this.searchHaystack,
  });

  final String armyKey;
  final String hostId;
  final String threadId;
  final String title;
  final String projectId;
  final String projectLabel;
  final String stance;
  final String phase;
  final bool isLiveActive;
  final bool hasPendingPrompt;
  final bool isArchived;
  final int updatedAtMs;
  final int itemCount;
  final double? worldX;
  final double? worldY;
  final String lastEventVerb;
  final String lastEventSummary;
  final int lastEventTs;
  final String searchHaystack;

  RtsIndexedThread copyWith({
    String? title,
    String? projectLabel,
    String? stance,
    String? phase,
    bool? isLiveActive,
    bool? hasPendingPrompt,
    bool? isArchived,
    int? updatedAtMs,
    int? itemCount,
    double? worldX,
    double? worldY,
    String? lastEventVerb,
    String? lastEventSummary,
    int? lastEventTs,
  }) {
    final t = title ?? this.title;
    final p = projectLabel ?? this.projectLabel;
    final s = lastEventSummary ?? this.lastEventSummary;
    final ph = phase ?? this.phase;
    return RtsIndexedThread(
      armyKey: armyKey,
      hostId: hostId,
      threadId: threadId,
      title: t,
      projectId: projectId,
      projectLabel: p,
      stance: stance ?? this.stance,
      phase: ph,
      isLiveActive: isLiveActive ?? this.isLiveActive,
      hasPendingPrompt: hasPendingPrompt ?? this.hasPendingPrompt,
      isArchived: isArchived ?? this.isArchived,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      itemCount: itemCount ?? this.itemCount,
      worldX: worldX ?? this.worldX,
      worldY: worldY ?? this.worldY,
      lastEventVerb: lastEventVerb ?? this.lastEventVerb,
      lastEventSummary: s,
      lastEventTs: lastEventTs ?? this.lastEventTs,
      searchHaystack: '$t $p $armyKey $ph $s'.toLowerCase(),
    );
  }

  Map<String, dynamic> toJson() => {
        'k': armyKey,
        'h': hostId,
        't': threadId,
        'ti': title,
        'pid': projectId,
        'pl': projectLabel,
        'st': stance,
        if (phase.isNotEmpty) 'ph': phase,
        if (isLiveActive) 'lv': 1,
        if (hasPendingPrompt) 'pp': 1,
        if (isArchived) 'ar': 1,
        'ts': updatedAtMs,
        if (itemCount > 0) 'ic': itemCount,
        if (worldX != null) 'x': double.parse(worldX!.toStringAsFixed(1)),
        if (worldY != null) 'y': double.parse(worldY!.toStringAsFixed(1)),
        if (lastEventVerb.isNotEmpty) 'ev': lastEventVerb,
        if (lastEventSummary.isNotEmpty) 'es': lastEventSummary,
        if (lastEventTs > 0) 'et': lastEventTs,
      };

  static RtsIndexedThread? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final key = raw['k']?.toString() ?? '';
    if (key.isEmpty) return null;
    final title = raw['ti']?.toString() ?? key;
    final projectLabel = raw['pl']?.toString() ?? '';
    final phase = raw['ph']?.toString() ?? '';
    final summary = raw['es']?.toString() ?? '';
    return RtsIndexedThread(
      armyKey: key,
      hostId: raw['h']?.toString() ?? '',
      threadId: raw['t']?.toString() ?? '',
      title: title,
      projectId: raw['pid']?.toString() ?? '',
      projectLabel: projectLabel,
      stance: raw['st']?.toString() ?? '',
      phase: phase,
      isLiveActive: raw['lv'] == 1,
      hasPendingPrompt: raw['pp'] == 1,
      isArchived: raw['ar'] == 1,
      updatedAtMs: (raw['ts'] as num?)?.toInt() ?? 0,
      itemCount: (raw['ic'] as num?)?.toInt() ?? 0,
      worldX: (raw['x'] as num?)?.toDouble(),
      worldY: (raw['y'] as num?)?.toDouble(),
      lastEventVerb: raw['ev']?.toString() ?? '',
      lastEventSummary: summary,
      lastEventTs: (raw['et'] as num?)?.toInt() ?? 0,
      searchHaystack: '$title $projectLabel $key $phase $summary'.toLowerCase(),
    );
  }
}

/// Relational row for table `files` inside [RtsAssetIndex].
class RtsIndexedFile {
  const RtsIndexedFile({
    required this.fileKey,
    required this.displayName,
    required this.fullPath,
    this.isShared = false,
    this.isFinal = false,
    this.isLiveActive = false,
    this.threadCount = 0,
    this.readCount = 0,
    this.writeCount = 0,
    this.diffAdded = 0,
    this.diffRemoved = 0,
    this.lastTouchedTs = 0,
    this.worldX,
    this.worldY,
    this.entityId,
    required this.searchHaystack,
  });

  final String fileKey;
  final String displayName;
  final String fullPath;
  final bool isShared;
  final bool isFinal;
  final bool isLiveActive;
  final int threadCount;
  final int readCount;
  final int writeCount;
  final int diffAdded;
  final int diffRemoved;
  final int lastTouchedTs;
  final double? worldX;
  final double? worldY;
  final String? entityId;
  final String searchHaystack;

  int get totalTouchCount => readCount + writeCount;

  Map<String, dynamic> toJson() => {
        'k': fileKey,
        'n': displayName,
        'p': fullPath,
        if (isShared) 'sh': 1,
        if (isFinal) 'fn': 1,
        if (isLiveActive) 'lv': 1,
        'tc': threadCount,
        if (readCount > 0) 'rc': readCount,
        if (writeCount > 0) 'wc': writeCount,
        if (diffAdded > 0) 'da': diffAdded,
        if (diffRemoved > 0) 'dr': diffRemoved,
        if (lastTouchedTs > 0) 'ts': lastTouchedTs,
        if (worldX != null) 'x': double.parse(worldX!.toStringAsFixed(1)),
        if (worldY != null) 'y': double.parse(worldY!.toStringAsFixed(1)),
        if (entityId != null && entityId!.isNotEmpty) 'eid': entityId,
      };

  static RtsIndexedFile? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final key = raw['k']?.toString() ?? '';
    if (key.isEmpty) return null;
    final name = raw['n']?.toString() ?? key;
    final path = raw['p']?.toString() ?? name;
    return RtsIndexedFile(
      fileKey: key,
      displayName: name,
      fullPath: path,
      isShared: raw['sh'] == 1,
      isFinal: raw['fn'] == 1,
      isLiveActive: raw['lv'] == 1,
      threadCount: (raw['tc'] as num?)?.toInt() ?? 0,
      readCount: (raw['rc'] as num?)?.toInt() ?? 0,
      writeCount: (raw['wc'] as num?)?.toInt() ?? 0,
      diffAdded: (raw['da'] as num?)?.toInt() ?? 0,
      diffRemoved: (raw['dr'] as num?)?.toInt() ?? 0,
      lastTouchedTs: (raw['ts'] as num?)?.toInt() ?? 0,
      worldX: (raw['x'] as num?)?.toDouble(),
      worldY: (raw['y'] as num?)?.toDouble(),
      entityId: raw['eid']?.toString(),
      searchHaystack: '$name $path $key'.toLowerCase(),
    );
  }
}

/// Many-to-many join row for table `thread_files` inside [RtsAssetIndex].
class RtsThreadFileLink {
  const RtsThreadFileLink({
    required this.armyKey,
    required this.fileKey,
    this.readCount = 0,
    this.writeCount = 0,
    this.diffAdded = 0,
    this.diffRemoved = 0,
    this.isFinal = false,
    this.isLiveActive = false,
    this.lastItemId,
    this.lastTouchedTs = 0,
  });

  final String armyKey;
  final String fileKey;
  final int readCount;
  final int writeCount;
  final int diffAdded;
  final int diffRemoved;
  final bool isFinal;
  final bool isLiveActive;
  final String? lastItemId;
  final int lastTouchedTs;

  int get totalTouchCount => readCount + writeCount;

  Map<String, dynamic> toJson() => {
        'a': armyKey,
        'f': fileKey,
        if (readCount > 0) 'rc': readCount,
        if (writeCount > 0) 'wc': writeCount,
        if (diffAdded > 0) 'da': diffAdded,
        if (diffRemoved > 0) 'dr': diffRemoved,
        if (isFinal) 'fn': 1,
        if (isLiveActive) 'lv': 1,
        if (lastItemId != null && lastItemId!.isNotEmpty) 'iid': lastItemId,
        if (lastTouchedTs > 0) 'ts': lastTouchedTs,
      };

  static RtsThreadFileLink? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final a = raw['a']?.toString() ?? '';
    final f = raw['f']?.toString() ?? '';
    if (a.isEmpty || f.isEmpty) return null;
    return RtsThreadFileLink(
      armyKey: a,
      fileKey: f,
      readCount: (raw['rc'] as num?)?.toInt() ?? 0,
      writeCount: (raw['wc'] as num?)?.toInt() ?? 0,
      diffAdded: (raw['da'] as num?)?.toInt() ?? 0,
      diffRemoved: (raw['dr'] as num?)?.toInt() ?? 0,
      isFinal: raw['fn'] == 1,
      isLiveActive: raw['lv'] == 1,
      lastItemId: raw['iid']?.toString(),
      lastTouchedTs: (raw['ts'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Relational row for table `artifacts` (APK builds, reports, final files).
class RtsIndexedArtifact {
  const RtsIndexedArtifact({
    required this.artifactKey,
    required this.displayName,
    required this.fullPath,
    required this.kind,
    required this.armyKey,
    required this.armyTitle,
    this.isFinal = false,
    this.isMonument = false,
    this.entityId,
    this.sourceItemId,
    this.updatedAtMs = 0,
    required this.searchHaystack,
  });

  final String artifactKey;
  final String displayName;
  final String fullPath;
  final String kind; // 'apk' | 'monument' | 'report' | 'file' | 'build'
  final String armyKey;
  final String armyTitle;
  final bool isFinal;
  final bool isMonument;
  final String? entityId;
  final String? sourceItemId;
  final int updatedAtMs;
  final String searchHaystack;

  Map<String, dynamic> toJson() => {
        'k': artifactKey,
        'n': displayName,
        'p': fullPath,
        'kd': kind,
        'a': armyKey,
        'at': armyTitle,
        if (isFinal) 'fn': 1,
        if (isMonument) 'mn': 1,
        if (entityId != null && entityId!.isNotEmpty) 'eid': entityId,
        if (sourceItemId != null && sourceItemId!.isNotEmpty) 'iid': sourceItemId,
        if (updatedAtMs > 0) 'ts': updatedAtMs,
      };

  static RtsIndexedArtifact? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final key = raw['k']?.toString() ?? '';
    if (key.isEmpty) return null;
    final name = raw['n']?.toString() ?? key;
    final path = raw['p']?.toString() ?? name;
    final kind = raw['kd']?.toString() ?? 'file';
    final armyTitle = raw['at']?.toString() ?? '';
    return RtsIndexedArtifact(
      artifactKey: key,
      displayName: name,
      fullPath: path,
      kind: kind,
      armyKey: raw['a']?.toString() ?? '',
      armyTitle: armyTitle,
      isFinal: raw['fn'] == 1,
      isMonument: raw['mn'] == 1,
      entityId: raw['eid']?.toString(),
      sourceItemId: raw['iid']?.toString(),
      updatedAtMs: (raw['ts'] as num?)?.toInt() ?? 0,
      searchHaystack: '$name $path $kind $armyTitle'.toLowerCase(),
    );
  }
}

/// Relational row for table `issues` (real causal enemies with evidence quotes).
class RtsIndexedIssue {
  const RtsIndexedIssue({
    required this.issueKey,
    required this.armyKey,
    required this.armyTitle,
    required this.label,
    required this.fullName,
    required this.sourceType,
    required this.sourceQuote,
    this.resolutionKey = '',
    this.causeDetail = '',
    this.resolved = false,
    this.resolvedByQuote,
    this.sourceItemId,
    this.entityId,
    this.updatedAtMs = 0,
    required this.searchHaystack,
  });

  final String issueKey;
  final String armyKey;
  final String armyTitle;
  final String label;
  final String fullName;
  final String sourceType;
  final String sourceQuote;
  final String resolutionKey;
  final String causeDetail;
  final bool resolved;
  final String? resolvedByQuote;
  final String? sourceItemId;
  final String? entityId;
  final int updatedAtMs;
  final String searchHaystack;

  Map<String, dynamic> toJson() => {
        'k': issueKey,
        'a': armyKey,
        'at': armyTitle,
        'lb': label,
        'fn': fullName,
        'st': sourceType,
        'sq': sourceQuote,
        if (resolutionKey.isNotEmpty) 'rk': resolutionKey,
        if (causeDetail.isNotEmpty) 'cd': causeDetail,
        if (resolved) 'rs': 1,
        if (resolvedByQuote != null && resolvedByQuote!.isNotEmpty)
          'rq': resolvedByQuote,
        if (sourceItemId != null && sourceItemId!.isNotEmpty) 'iid': sourceItemId,
        if (entityId != null && entityId!.isNotEmpty) 'eid': entityId,
        if (updatedAtMs > 0) 'ts': updatedAtMs,
      };

  static RtsIndexedIssue? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final key = raw['k']?.toString() ?? '';
    if (key.isEmpty) return null;
    final label = raw['lb']?.toString() ?? key;
    final fullName = raw['fn']?.toString() ?? label;
    final quote = raw['sq']?.toString() ?? '';
    final sourceType = raw['st']?.toString() ?? '';
    final armyTitle = raw['at']?.toString() ?? '';
    final resKey = raw['rk']?.toString() ?? '';
    return RtsIndexedIssue(
      issueKey: key,
      armyKey: raw['a']?.toString() ?? '',
      armyTitle: armyTitle,
      label: label,
      fullName: fullName,
      sourceType: sourceType,
      sourceQuote: quote,
      resolutionKey: resKey,
      causeDetail: raw['cd']?.toString() ?? '',
      resolved: raw['rs'] == 1,
      resolvedByQuote: raw['rq']?.toString(),
      sourceItemId: raw['iid']?.toString(),
      entityId: raw['eid']?.toString(),
      updatedAtMs: (raw['ts'] as num?)?.toInt() ?? 0,
      searchHaystack:
          '$fullName $label $quote $sourceType $resKey $armyTitle'.toLowerCase(),
    );
  }
}

/// Resolved thread-file reference combining join metadata and thread header.
class RtsFileThreadRef {
  const RtsFileThreadRef({
    required this.link,
    required this.thread,
  });

  final RtsThreadFileLink link;
  final RtsIndexedThread? thread;

  String get displayTitle => thread?.title ?? link.armyKey;
}

class RtsAssetSearchResult {
  const RtsAssetSearchResult({
    required this.query,
    required this.threads,
    required this.files,
    required this.artifacts,
    required this.issues,
    required this.elapsedMicros,
  });

  final String query;
  final List<RtsIndexedThread> threads;
  final List<RtsIndexedFile> files;
  final List<RtsIndexedArtifact> artifacts;
  final List<RtsIndexedIssue> issues;
  final int elapsedMicros;

  int get totalCount =>
      threads.length + files.length + artifacts.length + issues.length;
}

class RtsAssetIndexStats {
  const RtsAssetIndexStats({
    required this.threadCount,
    required this.fileCount,
    required this.sharedFileCount,
    required this.linkCount,
    required this.artifactCount,
    required this.monumentCount,
    required this.issueCount,
    required this.unresolvedIssueCount,
    required this.lastSyncMs,
    required this.lastQueryMicros,
    this.sqliteEnabled = false,
    this.sqliteSizeBytes = 0,
    this.sqlitePath = '',
  });

  final int threadCount;
  final int fileCount;
  final int sharedFileCount;
  final int linkCount;
  final int artifactCount;
  final int monumentCount;
  final int issueCount;
  final int unresolvedIssueCount;
  final int lastSyncMs;
  final int lastQueryMicros;
  final bool sqliteEnabled;
  final int sqliteSizeBytes;
  final String sqlitePath;

  /// Total directed typed graph edges derivable across the 4 tables.
  int get graphEdgeCount => linkCount + artifactCount + issueCount;
}

/// Typed graph relation kind derived directly from the 4 normalized tables
/// (zero duplicated edge storage, zero stale links).
enum RtsGraphEdgeKind {
  reads('读取'),
  writes('写入'),
  readWrite('读写'),
  produces('产出'),
  blockedBy('受阻于'),
  resolvedIssue('已消解');

  const RtsGraphEdgeKind(this.label);
  final String label;
}

/// Directed typed graph edge connecting canonical node IDs:
/// - `t:<armyKey>` (thread/conversation)
/// - `f:<fileKey>` (normalized file)
/// - `a:<artifactKey>` (deliverable/APK/monument)
/// - `i:<issueKey>` (real causal issue/enemy)
class RtsGraphEdge {
  const RtsGraphEdge({
    required this.fromId,
    required this.toId,
    required this.kind,
    this.weight = 1,
    this.active = false,
  });

  final String fromId;
  final String toId;
  final RtsGraphEdgeKind kind;
  final int weight;
  final bool active;
}

/// Shortest causal path returned by [RtsAssetIndex.shortestPath].
class RtsGraphPath {
  const RtsGraphPath({
    required this.nodeIds,
    required this.edges,
    required this.elapsedMicros,
  });

  final List<String> nodeIds;
  final List<RtsGraphEdge> edges;
  final int elapsedMicros;
}

/// Ultra-fast, zero-dependency, **rebuildable 4-table relational asset index**
/// mirroring the exact normalized schema:
/// - `threads`
/// - `files` + `thread_files` (bidirectional O(1) many-to-many join)
/// - `artifacts` (APK builds, monuments, reports, final files)
/// - `issues` (real causal enemies + verbatim evidence quotes)
///
/// Runs 100% in pure Dart RAM with pre-lowercased search haystacks and O(1)
/// hash joins (**sub-millisecond queries**, zero JNI/SQLite method-channel
/// overhead on frame loops), **and** incrementally mirrors every change into a
/// durable WAL SQLite database (`asset_index.db`, including materialized
/// `graph_edges`). Falls back to atomic `asset_index_v1.json` if SQLite cannot
/// open in a restricted environment.
class RtsAssetIndex extends ChangeNotifier {
  RtsAssetIndex({
    this.flushDelay = const Duration(milliseconds: 1500),
  });

  static const int schemaVersion = 1;
  static const String fileName = 'asset_index_v1.json';
  static final RtsAssetIndex shared = RtsAssetIndex();

  final Duration flushDelay;

  final Map<String, RtsIndexedThread> _threads = {};
  final Map<String, RtsIndexedFile> _files = {};
  final Map<String, Map<String, RtsThreadFileLink>> _fileToThreads = {};
  final Map<String, Set<String>> _threadToFiles = {};
  final Map<String, RtsIndexedArtifact> _artifacts = {};
  final Map<String, Set<String>> _threadToArtifacts = {};
  final Map<String, RtsIndexedIssue> _issues = {};
  final Map<String, Set<String>> _threadToIssues = {};

  int _lastSyncMs = 0;
  int _lastQueryMicros = 0;
  int _unresolvedIssueCount = 0;
  int _sharedFileCount = 0;
  int _monumentCount = 0;
  int _linkCount = 0;
  bool _dirty = false;
  bool _loaded = false;
  final RtsAssetSqliteStore _sqlite = RtsAssetSqliteStore();
  bool _sqliteEnabled = false;
  int _sqliteSizeBytes = 0;
  bool _fullSqliteResync = false;
  final Set<String> _dirtyThreads = {};
  final Set<String> _dirtyFiles = {};
  final Set<String> _deletedFiles = {};
  final Set<(String, String)> _dirtyLinks = {};
  final Set<(String, String)> _deletedLinks = {};
  final Set<String> _dirtyArtifacts = {};
  final Set<String> _dirtyIssues = {};
  Timer? _flushTimer;
  Future<void>? _flushInFlight;
  Directory? _overrideDir;
  RtsBlackboxRecorder? _attachedRecorder;
  VoidCallback? _recorderListener;
  int _lastIngestedBlackboxSeq = 0;

  bool get isLoaded => _loaded;
  bool get sqliteEnabled => _sqliteEnabled;
  String get sqlitePath => _sqlite.dbPath ?? '';
  int get sqliteSizeBytes => _sqliteSizeBytes;
  int get unresolvedIssueCount => _unresolvedIssueCount;
  int get sharedFileCount => _sharedFileCount;

  RtsAssetIndexStats get stats => RtsAssetIndexStats(
        threadCount: _threads.length,
        fileCount: _files.length,
        sharedFileCount: _sharedFileCount,
        linkCount: _linkCount,
        artifactCount: _artifacts.length,
        monumentCount: _monumentCount,
        issueCount: _issues.length,
        unresolvedIssueCount: _unresolvedIssueCount,
        lastSyncMs: _lastSyncMs,
        lastQueryMicros: _lastQueryMicros,
        sqliteEnabled: _sqliteEnabled,
        sqliteSizeBytes: _sqliteSizeBytes,
        sqlitePath: _sqlite.dbPath ?? '',
      );

  /// Run a direct read-only SQL query against the synchronized `asset_index.db`.
  Future<List<Map<String, Object?>>> querySqlite(
    String sql, [
    List<Object?>? args,
  ]) async {
    if (!_sqlite.isOpen) {
      final dir = await _resolveDir();
      await _sqlite.open(dir);
      _sqliteEnabled = _sqlite.isOpen;
    }
    return _sqlite.rawQuery(sql, args);
  }

  /// Close the underlying SQLite connection (used by teardown/tests).
  Future<void> closeDatabase() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    await _sqlite.close();
  }

  /// Normalize any local/remote file path into a canonical case-insensitive key.
  static String normalizeFileKey(String rawPath) {
    final cleaned = rawPath.trim().replaceAll('\\', '/');
    if (cleaned.isEmpty) return '';
    final stripped = cleaned.replaceFirst(RegExp(r'^[a-zA-Z]:/'), '');
    final parts = stripped.split('/').where((s) => s.isNotEmpty).toList();
    if (parts.isEmpty) return '';
    final tail = parts.length >= 2
        ? '${parts[parts.length - 2]}/${parts.last}'
        : parts.last;
    return tail.toLowerCase();
  }

  static String _baseName(String rawPath) {
    final norm = rawPath.trim().replaceAll('\\', '/');
    final idx = norm.lastIndexOf('/');
    final base = idx >= 0 && idx + 1 < norm.length ? norm.substring(idx + 1) : norm;
    return base.isEmpty ? norm : base;
  }

  static String _classifyArtifactKind(String path, {bool isMonument = false}) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.apk') || lower.endsWith('.aab')) return 'apk';
    if (isMonument) return 'monument';
    if (lower.endsWith('.md') || lower.endsWith('.pdf') || lower.endsWith('.html')) {
      return 'report';
    }
    if (lower.endsWith('.exe') ||
        lower.endsWith('.zip') ||
        lower.endsWith('.tar.gz') ||
        lower.endsWith('.ipa')) {
      return 'build';
    }
    return 'file';
  }

  static bool _isDeliverablePath(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.apk') ||
        lower.endsWith('.aab') ||
        lower.endsWith('.ipa') ||
        lower.endsWith('.exe') ||
        lower.endsWith('.zip') ||
        lower.endsWith('.pdf') ||
        lower.endsWith('.html') ||
        lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.mp4');
  }

  /// Clear all tables in memory (and optionally delete the persisted SQLite/JSON files).
  Future<void> clear({bool deleteDisk = false, Directory? directory}) async {
    _clearMemory();
    _clearDirtyTracking();
    _dirty = false;
    _flushTimer?.cancel();
    _flushTimer = null;
    if (deleteDisk) {
      try {
        await _sqlite.clear(deleteFile: true);
        _sqliteEnabled = false;
        _sqliteSizeBytes = 0;
        final dir = directory ?? await _resolveDir();
        for (final name in [
          fileName,
          RtsAssetSqliteStore.dbFileName,
          '${RtsAssetSqliteStore.dbFileName}-wal',
          '${RtsAssetSqliteStore.dbFileName}-shm',
        ]) {
          final f = File('${dir.path}/$name');
          if (await f.exists()) {
            await f.delete();
          }
        }
      } catch (_) {}
    } else {
      _fullSqliteResync = true;
    }
    notifyListeners();
  }

  void _clearMemory() {
    _threads.clear();
    _files.clear();
    _fileToThreads.clear();
    _threadToFiles.clear();
    _artifacts.clear();
    _threadToArtifacts.clear();
    _issues.clear();
    _threadToIssues.clear();
    _unresolvedIssueCount = 0;
    _sharedFileCount = 0;
    _monumentCount = 0;
    _linkCount = 0;
    _lastSyncMs = 0;
    _lastIngestedBlackboxSeq = 0;
  }

  void _clearDirtyTracking() {
    _fullSqliteResync = false;
    _dirtyThreads.clear();
    _dirtyFiles.clear();
    _deletedFiles.clear();
    _dirtyLinks.clear();
    _deletedLinks.clear();
    _dirtyArtifacts.clear();
    _dirtyIssues.clear();
  }

  /// Attach to [RtsBlackboxRecorder] so new events incrementally update the
  /// matching thread row's latest verb/summary in O(1) without rebuilding.
  void attachBlackbox(RtsBlackboxRecorder recorder) {
    if (_attachedRecorder == recorder) return;
    detachBlackbox();
    _attachedRecorder = recorder;
    _recorderListener = () {
      final entries = recorder.recentEntries(limit: 120);
      if (entries.isEmpty) return;
      var changed = false;
      for (final entry in entries) {
        if (entry.seq <= _lastIngestedBlackboxSeq) continue;
        if (syncBlackboxEntry(entry, notify: false)) {
          changed = true;
        }
        if (entry.seq > _lastIngestedBlackboxSeq) {
          _lastIngestedBlackboxSeq = entry.seq;
        }
      }
      if (changed) {
        _markDirtyAndScheduleFlush();
        notifyListeners();
      }
    };
    recorder.addListener(_recorderListener!);
  }

  void detachBlackbox() {
    if (_attachedRecorder != null && _recorderListener != null) {
      _attachedRecorder!.removeListener(_recorderListener!);
    }
    _attachedRecorder = null;
    _recorderListener = null;
  }

  /// Full atomic rebuild from live [RtsWorld], optional conversation snapshots,
  /// [RtsBlackboxRecorder] entries, and optional verified AI enemies.
  void rebuildFrom({
    required RtsWorld world,
    Iterable<BattleArmy> armies = const [],
    Iterable<RtsBlackboxEntry> blackbox = const [],
    Map<String, ThreadSnapshotData>? snapshotsByArmyKey,
    Map<String, List<RealEnemySpec>>? verifiedEnemiesByArmyKey,
    bool persist = true,
  }) {
    _clearMemory();
    _clearDirtyTracking();
    _fullSqliteResync = true;
    syncWorld(world, armies: armies, notify: false, persist: false);

    if (snapshotsByArmyKey != null) {
      final armyMap = <String, BattleArmy>{
        for (final a in armies) a.key: a,
      };
      for (final entry in snapshotsByArmyKey.entries) {
        final army = armyMap[entry.key] ?? world.entityById('army:${entry.key}')?.armyRef;
        if (army == null) continue;
        syncConversation(
          army: army,
          snapshot: entry.value,
          verifiedAiEnemies: verifiedEnemiesByArmyKey?[entry.key] ?? const [],
          world: world,
          notify: false,
          persist: false,
        );
      }
    }

    for (final ev in blackbox) {
      syncBlackboxEntry(ev, notify: false);
      if (ev.seq > _lastIngestedBlackboxSeq) {
        _lastIngestedBlackboxSeq = ev.seq;
      }
    }

    _recomputeCounters();
    _lastSyncMs = DateTime.now().millisecondsSinceEpoch;
    _loaded = true;
    if (persist) _markDirtyAndScheduleFlush();
    notifyListeners();
  }

  /// Incremental sync from [RtsWorld] entities (`army:`, `gfile:`, `art:`,
  /// `mon:`, `enemy:`). Safe and fast; skips terrain/decorations/particles.
  void syncWorld(
    RtsWorld world, {
    Iterable<BattleArmy> armies = const [],
    bool notify = true,
    bool persist = true,
  }) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    // 1. Upsert threads from BattleArmy headers + world phase metadata
    for (final a in armies) {
      final prev = _threads[a.key];
      final anchor = world.entityById('army:${a.key}');
      final phaseInfo = world.phaseByArmyKey[a.key];
      final title = a.title.isNotEmpty ? a.title : a.key;
      final projectLabel = a.projectLabel;
      final phaseLabel = phaseInfo?.phase.shortLabel ?? prev?.phase ?? '';
      final summary = prev?.lastEventSummary ?? '';
      _threads[a.key] = RtsIndexedThread(
        armyKey: a.key,
        hostId: a.hostId,
        threadId: a.threadId,
        title: title,
        projectId: a.townId,
        projectLabel: projectLabel,
        stance: a.stance.label,
        phase: phaseLabel,
        isLiveActive: a.stance == ArmyStance.fighting,
        hasPendingPrompt: a.hasPendingPrompt,
        isArchived: a.stance == ArmyStance.archived,
        updatedAtMs: a.updatedAtMs > 0 ? a.updatedAtMs : (prev?.updatedAtMs ?? nowMs),
        itemCount: prev?.itemCount ?? a.cachedTurns,
        worldX: anchor?.x ?? prev?.worldX,
        worldY: anchor?.y ?? prev?.worldY,
        lastEventVerb: prev?.lastEventVerb ?? '',
        lastEventSummary: summary,
        lastEventTs: prev?.lastEventTs ?? 0,
        searchHaystack: '$title $projectLabel ${a.key} $phaseLabel $summary'.toLowerCase(),
      );
      _dirtyThreads.add(a.key);
    }

    // 2. Scan world entities once to capture anchors, shared files, monuments, enemies
    for (final e in world.allEntities) {
      if (e.isDying) continue;
      if (e.id.startsWith('army:') && e.armyRef != null) {
        final a = e.armyRef!;
        final prev = _threads[a.key];
        final phaseInfo = world.phaseByArmyKey[a.key];
        final phaseLabel = phaseInfo?.phase.shortLabel ?? prev?.phase ?? '';
        final summary = prev?.lastEventSummary ?? '';
        _threads[a.key] = RtsIndexedThread(
          armyKey: a.key,
          hostId: a.hostId,
          threadId: a.threadId,
          title: a.title.isNotEmpty ? a.title : a.key,
          projectId: a.townId,
          projectLabel: a.projectLabel,
          stance: a.stance.label,
          phase: phaseLabel,
          isLiveActive: e.isLiveActive || a.stance == ArmyStance.fighting,
          hasPendingPrompt: e.hasPendingPrompt || a.hasPendingPrompt,
          isArchived: a.stance == ArmyStance.archived,
          updatedAtMs: a.updatedAtMs > 0 ? a.updatedAtMs : (prev?.updatedAtMs ?? nowMs),
          itemCount: prev?.itemCount ?? a.cachedTurns,
          worldX: e.x,
          worldY: e.y,
          lastEventVerb: prev?.lastEventVerb ?? '',
          lastEventSummary: summary,
          lastEventTs: prev?.lastEventTs ?? 0,
          searchHaystack:
              '${a.title} ${a.projectLabel} ${a.key} $phaseLabel $summary'.toLowerCase(),
        );
        _dirtyThreads.add(a.key);
      } else if (e.id.startsWith('gfile:')) {
        final rawPath = e.resolvedFilePath ?? e.displayFullName;
        final fKey = e.id.substring(6).toLowerCase();
        if (fKey.isEmpty) continue;
        final name = e.displayFullName;
        final prevFile = _files[fKey];
        final linkedKeys = _extractArmyKeysFromDetail(e.detail);
        final armyCount = linkedKeys.isNotEmpty
            ? linkedKeys.length
            : (e.stackCount > 0 ? e.stackCount : (prevFile?.threadCount ?? 1));
        for (final ak in linkedKeys) {
          _upsertLinkInternal(
            RtsThreadFileLink(
              armyKey: ak,
              fileKey: fKey,
              readCount: _fileToThreads[fKey]?[ak]?.readCount ?? (e.isFinal ? 0 : 1),
              writeCount: _fileToThreads[fKey]?[ak]?.writeCount ?? (e.isFinal ? 1 : 0),
              isFinal: e.isFinal || (_fileToThreads[fKey]?[ak]?.isFinal ?? false),
              isLiveActive: e.isLiveActive,
              lastItemId: e.sourceId ?? _fileToThreads[fKey]?[ak]?.lastItemId,
              lastTouchedTs: nowMs,
            ),
            markDirty: true,
          );
        }
        final totalLinks = _fileToThreads[fKey]?.length ?? armyCount;
        final nextFile = RtsIndexedFile(
          fileKey: fKey,
          displayName: name,
          fullPath: rawPath,
          isShared: totalLinks >= 2 || e.stackCount >= 2,
          isFinal: e.isFinal || (prevFile?.isFinal ?? false),
          isLiveActive: e.isLiveActive,
          threadCount: totalLinks > armyCount ? totalLinks : armyCount,
          readCount: _sumReads(fKey, fallback: prevFile?.readCount ?? 0),
          writeCount: _sumWrites(fKey, fallback: prevFile?.writeCount ?? 0),
          diffAdded: e.stats.additions > (prevFile?.diffAdded ?? 0)
              ? e.stats.additions
              : (prevFile?.diffAdded ?? 0),
          diffRemoved: e.stats.deletions > (prevFile?.diffRemoved ?? 0)
              ? e.stats.deletions
              : (prevFile?.diffRemoved ?? 0),
          lastTouchedTs: prevFile?.lastTouchedTs ?? nowMs,
          worldX: e.x,
          worldY: e.y,
          entityId: e.id,
          searchHaystack: '$name $rawPath $fKey'.toLowerCase(),
        );
        _files[fKey] = nextFile;
        _deletedFiles.remove(fKey);
        _dirtyFiles.add(fKey);
      } else if (e.isBuilding &&
          e.buildingKind == RtsBuildingKind.monument &&
          e.armyRef != null) {
        final fullPath = e.resolvedFilePath ?? e.displayFullName;
        final artKey = 'mon::${e.id}';
        final kind = _classifyArtifactKind(fullPath, isMonument: true);
        _upsertArtifactInternal(
          RtsIndexedArtifact(
            artifactKey: artKey,
            displayName: e.displayFullName,
            fullPath: fullPath,
            kind: kind,
            armyKey: e.armyRef!.key,
            armyTitle: e.armyRef!.title,
            isFinal: true,
            isMonument: true,
            entityId: e.id,
            sourceItemId: e.sourceId,
            updatedAtMs: _artifacts[artKey]?.updatedAtMs ?? nowMs,
            searchHaystack:
                '${e.displayFullName} $fullPath $kind ${e.armyRef!.title}'.toLowerCase(),
          ),
          markDirty: true,
        );
      } else if (e.isEnemy &&
          e.armyRef != null &&
          e.sourceQuote != null &&
          e.sourceQuote!.isNotEmpty) {
        final issueKey = '${e.armyRef!.key}::${e.resolutionKey ?? e.id}';
        final prev = _issues[issueKey];
        _upsertIssueInternal(
          RtsIndexedIssue(
            issueKey: issueKey,
            armyKey: e.armyRef!.key,
            armyTitle: e.armyRef!.title,
            label: e.label,
            fullName: e.displayFullName,
            sourceType: e.enemySourceType ?? prev?.sourceType ?? 'runtime',
            sourceQuote: e.sourceQuote!,
            resolutionKey: e.resolutionKey ?? prev?.resolutionKey ?? '',
            causeDetail: e.detail.isNotEmpty ? e.detail : (prev?.causeDetail ?? ''),
            resolved: prev?.resolved ?? false,
            resolvedByQuote: prev?.resolvedByQuote,
            sourceItemId: e.sourceId ?? prev?.sourceItemId,
            entityId: e.id,
            updatedAtMs: prev?.updatedAtMs ?? nowMs,
            searchHaystack:
                '${e.displayFullName} ${e.label} ${e.sourceQuote} ${e.enemySourceType ?? ''} ${e.resolutionKey ?? ''} ${e.armyRef!.title}'
                    .toLowerCase(),
          ),
          markDirty: true,
        );
      }
    }

    _recomputeCounters();
    _lastSyncMs = nowMs;
    _loaded = true;
    if (persist) _markDirtyAndScheduleFlush();
    if (notify) notifyListeners();
  }

  /// Fast incremental sync for a single deployed conversation snapshot:
  /// extracts read/write file edges, final artifacts/APKs, and real issues
  /// (via [RtsEnemyExtractor.extractLocalEnemies] + verified AI enemies).
  void syncConversation({
    required BattleArmy army,
    required ThreadSnapshotData snapshot,
    List<RealEnemySpec> verifiedAiEnemies = const [],
    RtsWorld? world,
    bool notify = true,
    bool persist = true,
  }) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final prevThread = _threads[army.key];
    final anchor = world?.entityById('army:${army.key}');
    final phaseInfo = world?.phaseByArmyKey[army.key];
    final phaseLabel = phaseInfo?.phase.shortLabel ?? prevThread?.phase ?? '';
    final summary = prevThread?.lastEventSummary ?? '';

    _threads[army.key] = RtsIndexedThread(
      armyKey: army.key,
      hostId: army.hostId,
      threadId: army.threadId,
      title: army.title.isNotEmpty ? army.title : army.key,
      projectId: army.townId,
      projectLabel: army.projectLabel,
      stance: army.stance.label,
      phase: phaseLabel,
      isLiveActive: army.stance == ArmyStance.fighting,
      hasPendingPrompt: army.hasPendingPrompt,
      isArchived: army.stance == ArmyStance.archived,
      updatedAtMs: army.updatedAtMs > 0 ? army.updatedAtMs : nowMs,
      itemCount: snapshot.items.length,
      worldX: anchor?.x ?? prevThread?.worldX,
      worldY: anchor?.y ?? prevThread?.worldY,
      lastEventVerb: prevThread?.lastEventVerb ?? '',
      lastEventSummary: summary,
      lastEventTs: prevThread?.lastEventTs ?? 0,
      searchHaystack:
          '${army.title} ${army.projectLabel} ${army.key} $phaseLabel $summary'
              .toLowerCase(),
    );
    _dirtyThreads.add(army.key);

    // Extract files + deliverables from ChatItems using existing classifier!
    final fileReadAccum = <String, int>{};
    final fileWriteAccum = <String, int>{};
    final fileAddAccum = <String, int>{};
    final fileDelAccum = <String, int>{};
    final fileDisplay = <String, String>{};
    final fileFull = <String, String>{};
    final fileFinal = <String, bool>{};
    final fileItemId = <String, String>{};
    final fileActive = <String, bool>{};

    void recordTouch(
      String rawPath, {
      required bool isWrite,
      required bool isFinal,
      required bool isActive,
      required String itemId,
      int added = 0,
      int removed = 0,
    }) {
      final fKey = normalizeFileKey(rawPath);
      if (fKey.isEmpty) return;
      final name = _baseName(rawPath);
      fileDisplay.putIfAbsent(fKey, () => name);
      if (rawPath.length > (fileFull[fKey]?.length ?? 0)) {
        fileFull[fKey] = rawPath;
      }
      if (isWrite) {
        fileWriteAccum[fKey] = (fileWriteAccum[fKey] ?? 0) + 1;
      } else {
        fileReadAccum[fKey] = (fileReadAccum[fKey] ?? 0) + 1;
      }
      if (added > 0) fileAddAccum[fKey] = (fileAddAccum[fKey] ?? 0) + added;
      if (removed > 0) fileDelAccum[fKey] = (fileDelAccum[fKey] ?? 0) + removed;
      if (isFinal) fileFinal[fKey] = true;
      if (isActive) fileActive[fKey] = true;
      fileItemId[fKey] = itemId;

      if (isFinal || _isDeliverablePath(rawPath)) {
        final kind = _classifyArtifactKind(rawPath, isMonument: rawPath.toLowerCase().endsWith('.apk'));
        final artKey = 'art::${army.key}::$fKey';
        final entityId = world?.entityById('gfile:$fKey')?.id ??
            world?.entityById('mon:${army.key}:$fKey')?.id;
        _upsertArtifactInternal(
          RtsIndexedArtifact(
            artifactKey: artKey,
            displayName: name,
            fullPath: rawPath,
            kind: kind,
            armyKey: army.key,
            armyTitle: army.title,
            isFinal: isFinal || kind == 'apk' || kind == 'build',
            isMonument: kind == 'apk',
            entityId: entityId,
            sourceItemId: itemId,
            updatedAtMs: nowMs,
            searchHaystack: '$name $rawPath $kind ${army.title}'.toLowerCase(),
          ),
          markDirty: true,
        );
      }
    }

    final pathRx = RegExp(
      r'(?:文件:\s*)?([A-Za-z]:[\\/][^\s"<>|\r\n]+|/(?:[\w.\-]+/)+[\w.\-]+|(?:[\w.\-]+[\\/])+[\w.\-]+\.[\w]+)',
    );
    for (final it in snapshot.items) {
      final isActive = it.isRunning;
      for (final fc in it.changes) {
        final fullPath = fc.path.isNotEmpty ? fc.path : fc.name;
        recordTouch(
          fullPath,
          isWrite: true,
          isFinal: _isDeliverablePath(fullPath),
          isActive: isActive,
          itemId: it.id,
          added: fc.additions,
          removed: fc.deletions,
        );
      }
      final opKind = BattlefieldArtifacts.classifyItem(it);
      if (it.changes.isEmpty &&
          (opKind == TacticalOpKind.read ||
              opKind == TacticalOpKind.write ||
              opKind == TacticalOpKind.edit ||
              opKind == TacticalOpKind.command)) {
        final blob = '${it.title ?? ''}\n${it.detail ?? ''}\n${it.text}';
        final match = pathRx.firstMatch(blob);
        if (match != null) {
          final path = match.group(1) ?? '';
          if (path.isNotEmpty) {
            final isWrite = opKind == TacticalOpKind.write ||
                opKind == TacticalOpKind.edit;
            recordTouch(
              path,
              isWrite: isWrite,
              isFinal: BattlefieldArtifacts.classifyArtifactTier(path) ==
                  ArtifactTier.finalProduct,
              isActive: isActive,
              itemId: it.id,
            );
          }
        }
      }
    }

    // Replace previous file edges for this thread cleanly (no stale counts!)
    final oldKeys = _threadToFiles[army.key]?.toList() ?? const <String>[];
    for (final fk in oldKeys) {
      if (!fileDisplay.containsKey(fk)) {
        _fileToThreads[fk]?.remove(army.key);
        _threadToFiles[army.key]?.remove(fk);
        _dirtyLinks.remove((army.key, fk));
        _deletedLinks.add((army.key, fk));
        _refreshFileRow(fk, nowMs);
      }
    }
    for (final fk in fileDisplay.keys) {
      _upsertLinkInternal(
        RtsThreadFileLink(
          armyKey: army.key,
          fileKey: fk,
          readCount: fileReadAccum[fk] ?? 0,
          writeCount: fileWriteAccum[fk] ?? 0,
          diffAdded: fileAddAccum[fk] ?? 0,
          diffRemoved: fileDelAccum[fk] ?? 0,
          isFinal: fileFinal[fk] ?? false,
          isLiveActive: fileActive[fk] ?? false,
          lastItemId: fileItemId[fk],
          lastTouchedTs: nowMs,
        ),
        markDirty: true,
      );
      final worldEntity = world?.entityById('gfile:$fk');
      final prevFile = _files[fk];
      final linkMap = _fileToThreads[fk] ?? const {};
      final reads = _sumReads(fk);
      final writes = _sumWrites(fk);
      var sumAdd = 0;
      var sumDel = 0;
      var anyFinal = false;
      var anyLive = false;
      for (final lk in linkMap.values) {
        sumAdd += lk.diffAdded;
        sumDel += lk.diffRemoved;
        if (lk.isFinal) anyFinal = true;
        if (lk.isLiveActive) anyLive = true;
      }
      final fullPath = fileFull[fk] ?? prevFile?.fullPath ?? fileDisplay[fk]!;
      final displayName = fileDisplay[fk] ?? prevFile?.displayName ?? fk;
      _files[fk] = RtsIndexedFile(
        fileKey: fk,
        displayName: displayName,
        fullPath: fullPath,
        isShared: linkMap.length >= 2,
        isFinal: anyFinal,
        isLiveActive: anyLive,
        threadCount: linkMap.length,
        readCount: reads,
        writeCount: writes,
        diffAdded: sumAdd,
        diffRemoved: sumDel,
        lastTouchedTs: nowMs,
        worldX: worldEntity?.x ?? prevFile?.worldX,
        worldY: worldEntity?.y ?? prevFile?.worldY,
        entityId: worldEntity?.id ?? prevFile?.entityId,
        searchHaystack: '$displayName $fullPath $fk'.toLowerCase(),
      );
      _deletedFiles.remove(fk);
      _dirtyFiles.add(fk);
    }

    // Sync real causal issues via Phase 1 RtsEnemyExtractor + Phase 2 verified AI
    final localEnemies = RtsEnemyExtractor.extractLocalEnemies(snapshot.items);
    final combined = <String, RealEnemySpec>{
      for (final e in localEnemies.enemies) e.resolutionKey: e,
    };
    for (final e in verifiedAiEnemies) {
      combined.putIfAbsent(e.resolutionKey, () => e);
    }
    for (final spec in combined.values) {
      final issueKey = '${army.key}::${spec.resolutionKey}';
      final prev = _issues[issueKey];
      _upsertIssueInternal(
        RtsIndexedIssue(
          issueKey: issueKey,
          armyKey: army.key,
          armyTitle: army.title,
          label: spec.label,
          fullName: spec.fullName,
          sourceType: spec.sourceType,
          sourceQuote: spec.sourceQuote,
          resolutionKey: spec.resolutionKey,
          causeDetail: spec.causeDetail,
          resolved: spec.resolved,
          resolvedByQuote: spec.resolvedByQuote,
          sourceItemId: spec.sourceItemId,
          entityId: prev?.entityId ?? 'inl:${army.key}:enemy:${spec.id}',
          updatedAtMs: nowMs,
          searchHaystack:
              '${spec.fullName} ${spec.label} ${spec.sourceQuote} ${spec.sourceType} ${spec.resolutionKey} ${army.title}'
                  .toLowerCase(),
        ),
        markDirty: true,
      );
    }

    _recomputeCounters();
    _lastSyncMs = nowMs;
    _loaded = true;
    if (persist) _markDirtyAndScheduleFlush();
    if (notify) notifyListeners();
  }

  /// O(1) incremental ingestion of a single [RtsBlackboxEntry].
  bool syncBlackboxEntry(RtsBlackboxEntry entry, {bool notify = true}) {
    final h = entry.hostId;
    final t = entry.threadId;
    if (h == null || h.isEmpty || t == null || t.isEmpty) return false;
    final key = '$h::$t';
    final existing = _threads[key];
    if (existing == null) return false;
    if (entry.ts < existing.lastEventTs) return false;
    _threads[key] = existing.copyWith(
      lastEventVerb: entry.verb,
      lastEventSummary: entry.summary,
      lastEventTs: entry.ts,
      updatedAtMs: entry.ts > existing.updatedAtMs ? entry.ts : existing.updatedAtMs,
    );
    _dirtyThreads.add(key);
    if (notify) {
      _markDirtyAndScheduleFlush();
      notifyListeners();
    }
    return true;
  }

  /// Reverse O(1) lookup: ALL conversations touching [fileKey].
  List<RtsFileThreadRef> threadsForFile(String fileKey) {
    final norm = fileKey.toLowerCase();
    final map = _fileToThreads[norm];
    if (map == null || map.isEmpty) return const [];
    final out = [
      for (final lk in map.values)
        RtsFileThreadRef(link: lk, thread: _threads[lk.armyKey]),
    ];
    out.sort((a, b) {
      if (a.link.isLiveActive != b.link.isLiveActive) {
        return a.link.isLiveActive ? -1 : 1;
      }
      final ta = a.link.lastTouchedTs;
      final tb = b.link.lastTouchedTs;
      if (ta != tb) return tb.compareTo(ta);
      return b.link.totalTouchCount.compareTo(a.link.totalTouchCount);
    });
    return out;
  }

  /// Forward O(1) lookup: ALL files touched by conversation [armyKey].
  List<RtsIndexedFile> filesForThread(String armyKey) {
    final keys = _threadToFiles[armyKey];
    if (keys == null || keys.isEmpty) return const [];
    final out = <RtsIndexedFile>[];
    for (final fk in keys) {
      final f = _files[fk];
      if (f != null) out.add(f);
    }
    out.sort((a, b) => b.totalTouchCount.compareTo(a.totalTouchCount));
    return out;
  }

  List<RtsIndexedThread> listThreads({
    String query = '',
    bool activeOnly = false,
    int limit = 200,
  }) {
    final sw = Stopwatch()..start();
    final q = query.trim().toLowerCase();
    final out = <RtsIndexedThread>[];
    for (final row in _threads.values) {
      if (activeOnly && !row.isLiveActive && !row.hasPendingPrompt) continue;
      if (q.isNotEmpty && !row.searchHaystack.contains(q)) continue;
      out.add(row);
    }
    out.sort((a, b) {
      if (a.isLiveActive != b.isLiveActive) return a.isLiveActive ? -1 : 1;
      if (a.hasPendingPrompt != b.hasPendingPrompt) {
        return a.hasPendingPrompt ? -1 : 1;
      }
      return b.updatedAtMs.compareTo(a.updatedAtMs);
    });
    sw.stop();
    _lastQueryMicros = sw.elapsedMicroseconds;
    return out.length > limit ? out.sublist(0, limit) : out;
  }

  List<RtsIndexedFile> listFiles({
    String query = '',
    bool sharedOnly = false,
    bool activeOnly = false,
    int limit = 200,
  }) {
    final sw = Stopwatch()..start();
    final q = query.trim().toLowerCase();
    final out = <RtsIndexedFile>[];
    for (final row in _files.values) {
      if (sharedOnly && !row.isShared) continue;
      if (activeOnly && !row.isLiveActive) continue;
      if (q.isNotEmpty && !row.searchHaystack.contains(q)) continue;
      out.add(row);
    }
    out.sort((a, b) {
      if (a.isShared != b.isShared) return a.isShared ? -1 : 1;
      if (a.threadCount != b.threadCount) {
        return b.threadCount.compareTo(a.threadCount);
      }
      if (a.isLiveActive != b.isLiveActive) return a.isLiveActive ? -1 : 1;
      return b.totalTouchCount.compareTo(a.totalTouchCount);
    });
    sw.stop();
    _lastQueryMicros = sw.elapsedMicroseconds;
    return out.length > limit ? out.sublist(0, limit) : out;
  }

  List<RtsIndexedArtifact> listArtifacts({
    String query = '',
    bool monumentsOnly = false,
    bool finalOnly = false,
    String? armyKey,
    int limit = 200,
  }) {
    final sw = Stopwatch()..start();
    final q = query.trim().toLowerCase();
    final source = armyKey != null
        ? (_threadToArtifacts[armyKey]
                ?.map((k) => _artifacts[k])
                .whereType<RtsIndexedArtifact>() ??
            const <RtsIndexedArtifact>[])
        : _artifacts.values;
    final out = <RtsIndexedArtifact>[];
    for (final row in source) {
      if (monumentsOnly && !row.isMonument) continue;
      if (finalOnly && !row.isFinal) continue;
      if (q.isNotEmpty && !row.searchHaystack.contains(q)) continue;
      out.add(row);
    }
    out.sort((a, b) {
      if (a.isMonument != b.isMonument) return a.isMonument ? -1 : 1;
      if (a.isFinal != b.isFinal) return a.isFinal ? -1 : 1;
      return b.updatedAtMs.compareTo(a.updatedAtMs);
    });
    sw.stop();
    _lastQueryMicros = sw.elapsedMicroseconds;
    return out.length > limit ? out.sublist(0, limit) : out;
  }

  List<RtsIndexedIssue> listIssues({
    String query = '',
    bool unresolvedOnly = true,
    String? armyKey,
    int limit = 200,
  }) {
    final sw = Stopwatch()..start();
    final q = query.trim().toLowerCase();
    final source = armyKey != null
        ? (_threadToIssues[armyKey]
                ?.map((k) => _issues[k])
                .whereType<RtsIndexedIssue>() ??
            const <RtsIndexedIssue>[])
        : _issues.values;
    final out = <RtsIndexedIssue>[];
    for (final row in source) {
      if (unresolvedOnly && row.resolved) continue;
      if (q.isNotEmpty && !row.searchHaystack.contains(q)) continue;
      out.add(row);
    }
    out.sort((a, b) {
      if (a.resolved != b.resolved) return a.resolved ? 1 : -1;
      return b.updatedAtMs.compareTo(a.updatedAtMs);
    });
    sw.stop();
    _lastQueryMicros = sw.elapsedMicroseconds;
    return out.length > limit ? out.sublist(0, limit) : out;
  }

  /// Single-pass multi-table global search with microsecond latency readout.
  RtsAssetSearchResult searchAll(
    String query, {
    int limitPerSection = 30,
  }) {
    final sw = Stopwatch()..start();
    final threads = listThreads(query: query, limit: limitPerSection);
    final files = listFiles(query: query, limit: limitPerSection);
    final artifacts = listArtifacts(query: query, limit: limitPerSection);
    final issues = listIssues(
      query: query,
      unresolvedOnly: query.trim().isEmpty,
      limit: limitPerSection,
    );
    sw.stop();
    _lastQueryMicros = sw.elapsedMicroseconds;
    return RtsAssetSearchResult(
      query: query.trim(),
      threads: threads,
      files: files,
      artifacts: artifacts,
      issues: issues,
      elapsedMicros: sw.elapsedMicroseconds,
    );
  }

  /// O(degree) typed graph edges incident to [nodeId] (`t:`, `f:`, `a:`, `i:`).
  List<RtsGraphEdge> edgesOf(String nodeId) {
    final out = <RtsGraphEdge>[];
    if (nodeId.startsWith('t:')) {
      final armyKey = nodeId.substring(2);
      final fKeys = _threadToFiles[armyKey];
      if (fKeys != null) {
        for (final fk in fKeys) {
          final lk = _fileToThreads[fk]?[armyKey];
          if (lk == null) continue;
          final kind = lk.readCount > 0 && lk.writeCount > 0
              ? RtsGraphEdgeKind.readWrite
              : (lk.writeCount > 0
                  ? RtsGraphEdgeKind.writes
                  : RtsGraphEdgeKind.reads);
          out.add(RtsGraphEdge(
            fromId: nodeId,
            toId: 'f:$fk',
            kind: kind,
            weight: lk.totalTouchCount > 0 ? lk.totalTouchCount : 1,
            active: lk.isLiveActive,
          ));
        }
      }
      final aKeys = _threadToArtifacts[armyKey];
      if (aKeys != null) {
        for (final ak in aKeys) {
          out.add(RtsGraphEdge(
            fromId: nodeId,
            toId: 'a:$ak',
            kind: RtsGraphEdgeKind.produces,
            active: false,
          ));
        }
      }
      final iKeys = _threadToIssues[armyKey];
      if (iKeys != null) {
        for (final ik in iKeys) {
          final issue = _issues[ik];
          if (issue == null) continue;
          out.add(RtsGraphEdge(
            fromId: nodeId,
            toId: 'i:$ik',
            kind: issue.resolved
                ? RtsGraphEdgeKind.resolvedIssue
                : RtsGraphEdgeKind.blockedBy,
            active: !issue.resolved,
          ));
        }
      }
    } else if (nodeId.startsWith('f:')) {
      final fKey = nodeId.substring(2).toLowerCase();
      final map = _fileToThreads[fKey];
      if (map != null) {
        for (final lk in map.values) {
          final kind = lk.readCount > 0 && lk.writeCount > 0
              ? RtsGraphEdgeKind.readWrite
              : (lk.writeCount > 0
                  ? RtsGraphEdgeKind.writes
                  : RtsGraphEdgeKind.reads);
          out.add(RtsGraphEdge(
            fromId: 't:${lk.armyKey}',
            toId: 'f:$fKey',
            kind: kind,
            weight: lk.totalTouchCount > 0 ? lk.totalTouchCount : 1,
            active: lk.isLiveActive,
          ));
        }
      }
    } else if (nodeId.startsWith('a:')) {
      final art = _artifacts[nodeId.substring(2)];
      if (art != null && art.armyKey.isNotEmpty) {
        out.add(RtsGraphEdge(
          fromId: 't:${art.armyKey}',
          toId: nodeId,
          kind: RtsGraphEdgeKind.produces,
        ));
      }
    } else if (nodeId.startsWith('i:')) {
      final issue = _issues[nodeId.substring(2)];
      if (issue != null && issue.armyKey.isNotEmpty) {
        out.add(RtsGraphEdge(
          fromId: 't:${issue.armyKey}',
          toId: nodeId,
          kind: issue.resolved
              ? RtsGraphEdgeKind.resolvedIssue
              : RtsGraphEdgeKind.blockedBy,
          active: !issue.resolved,
        ));
      }
    }
    return out;
  }

  /// Multi-hop undirected BFS neighborhood from [startNodeId] (e.g., find all
  /// conversations indirectly coupled through shared files within 2 hops!).
  Set<String> relatedNodes(
    String startNodeId, {
    int maxHops = 2,
    int maxNodes = 80,
  }) {
    final visited = <String>{startNodeId};
    final queue = ListQueue<({String id, int depth})>()
      ..add((id: startNodeId, depth: 0));
    while (queue.isNotEmpty && visited.length < maxNodes) {
      final cur = queue.removeFirst();
      if (cur.depth >= maxHops) continue;
      for (final edge in edgesOf(cur.id)) {
        final next = edge.fromId == cur.id ? edge.toId : edge.fromId;
        if (visited.add(next)) {
          queue.add((id: next, depth: cur.depth + 1));
          if (visited.length >= maxNodes) break;
        }
      }
    }
    return visited;
  }

  /// Shortest causal BFS path between two nodes across threads, files,
  /// artifacts, and issues (`t:`, `f:`, `a:`, `i:`).
  RtsGraphPath? shortestPath(
    String fromNodeId,
    String toNodeId, {
    int maxHops = 6,
  }) {
    final sw = Stopwatch()..start();
    if (fromNodeId == toNodeId) {
      sw.stop();
      return RtsGraphPath(
        nodeIds: [fromNodeId],
        edges: const [],
        elapsedMicros: sw.elapsedMicroseconds,
      );
    }
    final parentNode = <String, String>{};
    final parentEdge = <String, RtsGraphEdge>{};
    final visited = <String>{fromNodeId};
    final queue = ListQueue<({String id, int depth})>()
      ..add((id: fromNodeId, depth: 0));

    while (queue.isNotEmpty) {
      final cur = queue.removeFirst();
      if (cur.depth >= maxHops) continue;
      for (final edge in edgesOf(cur.id)) {
        final next = edge.fromId == cur.id ? edge.toId : edge.fromId;
        if (!visited.add(next)) continue;
        parentNode[next] = cur.id;
        parentEdge[next] = edge;
        if (next == toNodeId) {
          final nodes = <String>[toNodeId];
          final pathEdges = <RtsGraphEdge>[];
          var step = toNodeId;
          while (step != fromNodeId) {
            final pe = parentEdge[step]!;
            pathEdges.add(pe);
            step = parentNode[step]!;
            nodes.add(step);
          }
          sw.stop();
          _lastQueryMicros = sw.elapsedMicroseconds;
          return RtsGraphPath(
            nodeIds: nodes.reversed.toList(),
            edges: pathEdges.reversed.toList(),
            elapsedMicros: sw.elapsedMicroseconds,
          );
        }
        queue.add((id: next, depth: cur.depth + 1));
      }
    }
    sw.stop();
    _lastQueryMicros = sw.elapsedMicroseconds;
    return null;
  }

  /// Load durable SQLite mirror (`asset_index.db`) into RAM tables.
  ///
  /// If SQLite is empty and a legacy `asset_index_v1.json` snapshot exists,
  /// transparently migrates the legacy JSON into SQLite once.
  Future<bool> loadFromDisk({Directory? directory}) async {
    if (directory != null) _overrideDir = directory;
    try {
      final dir = directory ?? await _resolveDir();
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      try {
        await _sqlite.open(dir);
        _sqliteEnabled = _sqlite.isOpen;
      } catch (_) {
        _sqliteEnabled = false;
      }

      if (_sqlite.isOpen) {
        final snap = await _sqlite.loadAll();
        if (!snap.isEmpty) {
          _clearMemory();
          for (final row in snap.threads) {
            _threads[row.armyKey] = row;
          }
          for (final row in snap.files) {
            _files[row.fileKey] = row;
          }
          for (final row in snap.links) {
            _upsertLinkInternal(row);
          }
          for (final row in snap.artifacts) {
            _upsertArtifactInternal(row);
          }
          for (final row in snap.issues) {
            _upsertIssueInternal(row);
          }
          _lastSyncMs = snap.lastSyncMs;
          _lastIngestedBlackboxSeq = snap.lastBlackboxSeq;
          _sqliteSizeBytes = snap.sizeBytes;
          _clearDirtyTracking();
          _recomputeCounters();
          _loaded = true;
          notifyListeners();
          return true;
        }
      }

      // One-time migration from legacy JSON snapshot (or fallback if SQLite unavailable)
      final f = File('${dir.path}/$fileName');
      if (!await f.exists()) {
        _loaded = true;
        return false;
      }
      final raw = await f.readAsString();
      if (raw.isEmpty) {
        _loaded = true;
        return false;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['v'] != schemaVersion) {
        _loaded = true;
        return false;
      }
      _clearMemory();
      final thList = decoded['threads'];
      if (thList is List) {
        for (final item in thList) {
          final row = RtsIndexedThread.fromJson(item);
          if (row != null) _threads[row.armyKey] = row;
        }
      }
      final fList = decoded['files'];
      if (fList is List) {
        for (final item in fList) {
          final row = RtsIndexedFile.fromJson(item);
          if (row != null) _files[row.fileKey] = row;
        }
      }
      final lkList = decoded['links'];
      if (lkList is List) {
        for (final item in lkList) {
          final row = RtsThreadFileLink.fromJson(item);
          if (row != null) _upsertLinkInternal(row);
        }
      }
      final artList = decoded['artifacts'];
      if (artList is List) {
        for (final item in artList) {
          final row = RtsIndexedArtifact.fromJson(item);
          if (row != null) _upsertArtifactInternal(row);
        }
      }
      final isList = decoded['issues'];
      if (isList is List) {
        for (final item in isList) {
          final row = RtsIndexedIssue.fromJson(item);
          if (row != null) _upsertIssueInternal(row);
        }
      }
      _lastSyncMs = (decoded['syncMs'] as num?)?.toInt() ?? 0;
      _recomputeCounters();

      if (_sqlite.isOpen) {
        await _sqlite.replaceAll(
          threads: _threads.values,
          files: _files.values,
          links: _allLinks(),
          artifacts: _artifacts.values,
          issues: _issues.values,
          lastSyncMs: _lastSyncMs,
          lastBlackboxSeq: _lastIngestedBlackboxSeq,
        );
        _sqliteSizeBytes = await _sqlite.fileSizeBytes();
      }
      _clearDirtyTracking();
      _loaded = true;
      notifyListeners();
      return true;
    } catch (_) {
      _loaded = true;
      return false;
    }
  }

  Iterable<RtsThreadFileLink> _allLinks() sync* {
    for (final map in _fileToThreads.values) {
      yield* map.values;
    }
  }

  bool get _hasPendingSqliteDelta =>
      _dirtyThreads.isNotEmpty ||
      _dirtyFiles.isNotEmpty ||
      _deletedFiles.isNotEmpty ||
      _dirtyLinks.isNotEmpty ||
      _deletedLinks.isNotEmpty ||
      _dirtyArtifacts.isNotEmpty ||
      _dirtyIssues.isNotEmpty;

  /// Persist incrementally into WAL SQLite (`asset_index.db`), with atomic
  /// JSON fallback if SQLite cannot open in the current environment.
  Future<void> flushToDisk({Directory? directory}) async {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (directory != null) _overrideDir = directory;
    if (_flushInFlight != null) {
      await _flushInFlight;
      if (!_dirty && !_fullSqliteResync && !_hasPendingSqliteDelta) return;
    }
    final completer = Completer<void>();
    _flushInFlight = completer.future;
    try {
      final dir = directory ?? await _resolveDir();
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }

      if (!_sqlite.isOpen) {
        try {
          await _sqlite.open(dir);
          _sqliteEnabled = _sqlite.isOpen;
        } catch (_) {
          _sqliteEnabled = false;
        }
      }

      if (_sqlite.isOpen) {
        final doFull = _fullSqliteResync;
        final snapThreads = _dirtyThreads.toList(growable: false);
        final snapFiles = _dirtyFiles.toList(growable: false);
        final snapDelFiles = _deletedFiles.toList(growable: false);
        final snapLinks = _dirtyLinks.toList(growable: false);
        final snapDelLinks = _deletedLinks.toList(growable: false);
        final snapArtifacts = _dirtyArtifacts.toList(growable: false);
        final snapIssues = _dirtyIssues.toList(growable: false);
        final syncMs = _lastSyncMs;
        final seq = _lastIngestedBlackboxSeq;
        final hasDelta = snapThreads.isNotEmpty ||
            snapFiles.isNotEmpty ||
            snapDelFiles.isNotEmpty ||
            snapLinks.isNotEmpty ||
            snapDelLinks.isNotEmpty ||
            snapArtifacts.isNotEmpty ||
            snapIssues.isNotEmpty;

        // If first flush after opening an empty DB with in-memory rows, do a full sync.
        final needBootstrap = !doFull &&
            !hasDelta &&
            _dirty &&
            (_threads.isNotEmpty ||
                _files.isNotEmpty ||
                _artifacts.isNotEmpty ||
                _issues.isNotEmpty);

        if (doFull || needBootstrap) {
          _clearDirtyTracking();
          try {
            await _sqlite.replaceAll(
              threads: _threads.values.toList(growable: false),
              files: _files.values.toList(growable: false),
              links: _allLinks().toList(growable: false),
              artifacts: _artifacts.values.toList(growable: false),
              issues: _issues.values.toList(growable: false),
              lastSyncMs: syncMs,
              lastBlackboxSeq: seq,
            );
          } catch (_) {
            _fullSqliteResync = true;
            _dirty = true;
            rethrow;
          }
        } else if (hasDelta) {
          _clearDirtyTracking();
          final upsertThreads = <RtsIndexedThread>[
            for (final k in snapThreads)
              if (_threads[k] != null) _threads[k]!,
          ];
          final upsertFiles = <RtsIndexedFile>[
            for (final k in snapFiles)
              if (_files[k] != null) _files[k]!,
          ];
          final upsertLinks = <RtsThreadFileLink>[
            for (final lk in snapLinks)
              if (_fileToThreads[lk.$2]?[lk.$1] != null)
                _fileToThreads[lk.$2]![lk.$1]!,
          ];
          final upsertArtifacts = <RtsIndexedArtifact>[
            for (final k in snapArtifacts)
              if (_artifacts[k] != null) _artifacts[k]!,
          ];
          final upsertIssues = <RtsIndexedIssue>[
            for (final k in snapIssues)
              if (_issues[k] != null) _issues[k]!,
          ];
          try {
            await _sqlite.applyDelta(
              upsertThreads: upsertThreads,
              upsertFiles: upsertFiles,
              deleteFileKeys: snapDelFiles,
              upsertLinks: upsertLinks,
              deleteLinks: snapDelLinks,
              upsertArtifacts: upsertArtifacts,
              upsertIssues: upsertIssues,
              lastSyncMs: syncMs,
              lastBlackboxSeq: seq,
            );
          } catch (_) {
            _dirtyThreads.addAll(snapThreads);
            _dirtyFiles.addAll(snapFiles);
            _deletedFiles.addAll(snapDelFiles);
            _dirtyLinks.addAll(snapLinks);
            _deletedLinks.addAll(snapDelLinks);
            _dirtyArtifacts.addAll(snapArtifacts);
            _dirtyIssues.addAll(snapIssues);
            _dirty = true;
            rethrow;
          }
        }

        _sqliteSizeBytes = await _sqlite.fileSizeBytes();
        _sqliteEnabled = true;
        _dirty = _fullSqliteResync || _hasPendingSqliteDelta;
        notifyListeners();
        return;
      }

      // Fallback: atomic JSON snapshot when SQLite is unavailable
      final links = <Map<String, dynamic>>[];
      for (final map in _fileToThreads.values) {
        for (final lk in map.values) {
          links.add(lk.toJson());
        }
      }
      final payload = jsonEncode({
        'v': schemaVersion,
        'syncMs': _lastSyncMs,
        'threads': _threads.values.map((e) => e.toJson()).toList(),
        'files': _files.values.map((e) => e.toJson()).toList(),
        'links': links,
        'artifacts': _artifacts.values.map((e) => e.toJson()).toList(),
        'issues': _issues.values.map((e) => e.toJson()).toList(),
      });
      final tmp = File('${dir.path}/$fileName.tmp');
      final dst = File('${dir.path}/$fileName');
      await tmp.writeAsString(payload, flush: true);
      await tmp.rename(dst.path);
      _clearDirtyTracking();
      _dirty = false;
    } catch (_) {
      // Never crash gameplay/rendering on background disk hiccups.
    } finally {
      _flushInFlight = null;
      completer.complete();
    }
  }

  void _markDirtyAndScheduleFlush() {
    _dirty = true;
    _flushTimer?.cancel();
    _flushTimer = Timer(flushDelay, () {
      unawaited(flushToDisk());
    });
  }

  Future<Directory> _resolveDir() async {
    if (_overrideDir != null) return _overrideDir!;
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/battlefield');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  void _upsertLinkInternal(RtsThreadFileLink link, {bool markDirty = false}) {
    final map = _fileToThreads.putIfAbsent(link.fileKey, () => {});
    map[link.armyKey] = link;
    final rev = _threadToFiles.putIfAbsent(link.armyKey, () => {});
    rev.add(link.fileKey);
    if (markDirty) {
      _deletedLinks.remove((link.armyKey, link.fileKey));
      _dirtyLinks.add((link.armyKey, link.fileKey));
    }
  }

  void _upsertArtifactInternal(RtsIndexedArtifact art, {bool markDirty = false}) {
    _artifacts[art.artifactKey] = art;
    if (art.armyKey.isNotEmpty) {
      _threadToArtifacts.putIfAbsent(art.armyKey, () => {}).add(art.artifactKey);
    }
    if (markDirty) {
      _dirtyArtifacts.add(art.artifactKey);
    }
  }

  void _upsertIssueInternal(RtsIndexedIssue issue, {bool markDirty = false}) {
    _issues[issue.issueKey] = issue;
    if (issue.armyKey.isNotEmpty) {
      _threadToIssues.putIfAbsent(issue.armyKey, () => {}).add(issue.issueKey);
    }
    if (markDirty) {
      _dirtyIssues.add(issue.issueKey);
    }
  }

  void _refreshFileRow(String fKey, int nowMs) {
    final prev = _files[fKey];
    final map = _fileToThreads[fKey];
    if (map == null || map.isEmpty) {
      _fileToThreads.remove(fKey);
      _files.remove(fKey);
      _dirtyFiles.remove(fKey);
      _deletedFiles.add(fKey);
      return;
    }
    if (prev == null) return;
    _files[fKey] = RtsIndexedFile(
      fileKey: prev.fileKey,
      displayName: prev.displayName,
      fullPath: prev.fullPath,
      isShared: map.length >= 2,
      isFinal: map.values.any((l) => l.isFinal),
      isLiveActive: map.values.any((l) => l.isLiveActive),
      threadCount: map.length,
      readCount: _sumReads(fKey),
      writeCount: _sumWrites(fKey),
      diffAdded: map.values.fold(0, (s, l) => s + l.diffAdded),
      diffRemoved: map.values.fold(0, (s, l) => s + l.diffRemoved),
      lastTouchedTs: nowMs,
      worldX: prev.worldX,
      worldY: prev.worldY,
      entityId: prev.entityId,
      searchHaystack: prev.searchHaystack,
    );
    _deletedFiles.remove(fKey);
    _dirtyFiles.add(fKey);
  }

  int _sumReads(String fKey, {int fallback = 0}) {
    final map = _fileToThreads[fKey];
    if (map == null || map.isEmpty) return fallback;
    var s = 0;
    for (final lk in map.values) {
      s += lk.readCount;
    }
    return s;
  }

  int _sumWrites(String fKey, {int fallback = 0}) {
    final map = _fileToThreads[fKey];
    if (map == null || map.isEmpty) return fallback;
    var s = 0;
    for (final lk in map.values) {
      s += lk.writeCount;
    }
    return s;
  }

  void _recomputeCounters() {
    var shared = 0;
    for (final f in _files.values) {
      if (f.isShared) shared++;
    }
    var links = 0;
    for (final m in _fileToThreads.values) {
      links += m.length;
    }
    var mons = 0;
    for (final a in _artifacts.values) {
      if (a.isMonument) mons++;
    }
    var unres = 0;
    for (final i in _issues.values) {
      if (!i.resolved) unres++;
    }
    _sharedFileCount = shared;
    _linkCount = links;
    _monumentCount = mons;
    _unresolvedIssueCount = unres;
  }

  static final RegExp _detailArmyKeyPattern = RegExp(r'\(([^()\s]+::[^()\s]+)\)');

  static Set<String> _extractArmyKeysFromDetail(String detail) {
    final out = <String>{};
    for (final m in _detailArmyKeyPattern.allMatches(detail)) {
      final k = m.group(1);
      if (k != null && k.isNotEmpty) out.add(k);
    }
    return out;
  }
}
