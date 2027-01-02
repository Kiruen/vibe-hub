import 'dart:io';
import 'package:sqflite/sqflite.dart';
import 'rts_asset_index.dart';

/// Loaded rows from the durable SQLite mirror (`asset_index.db`).
class RtsAssetSqliteSnapshot {
  const RtsAssetSqliteSnapshot({
    required this.threads,
    required this.files,
    required this.links,
    required this.artifacts,
    required this.issues,
    required this.lastSyncMs,
    required this.lastBlackboxSeq,
    required this.dbPath,
    required this.sizeBytes,
  });

  final List<RtsIndexedThread> threads;
  final List<RtsIndexedFile> files;
  final List<RtsThreadFileLink> links;
  final List<RtsIndexedArtifact> artifacts;
  final List<RtsIndexedIssue> issues;
  final int lastSyncMs;
  final int lastBlackboxSeq;
  final String dbPath;
  final int sizeBytes;

  bool get isEmpty =>
      threads.isEmpty &&
      files.isEmpty &&
      links.isEmpty &&
      artifacts.isEmpty &&
      issues.isEmpty;
}

/// Durable **SQLite (WAL)** mirror backing [RtsAssetIndex].
///
/// Architecture:
/// - **Reads / UI / Search / Graph traversal**: served at O(1) speed directly
///   from [RtsAssetIndex]'s in-RAM hash maps (`<0.5ms`, zero JNI latency).
/// - **Writes**: batched incrementally into a single WAL SQLite transaction
///   (`applyDelta`) so only modified threads/files/links/artifacts/issues/edges
///   touch disk — never rewriting the full database on each event.
/// - **Materialized `graph_edges` table**: allows external SQL inspection
///   tools (DB Browser, Python, MCP) to query the full conversation↔file↔
///   artifact↔issue graph directly from `asset_index.db`.
class RtsAssetSqliteStore {
  static const int dbVersion = 1;
  static const String dbFileName = 'asset_index.db';

  Database? _db;
  String? _dbPath;

  bool get isOpen => _db != null && _db!.isOpen;
  String? get dbPath => _dbPath;

  /// Open (or create/upgrade) `asset_index.db` inside [directory].
  Future<void> open(Directory directory) async {
    final targetPath = '${directory.path}${Platform.pathSeparator}$dbFileName';
    if (_db != null && _db!.isOpen && _dbPath == targetPath) return;
    if (_db != null && _db!.isOpen) {
      await _db!.close();
    }
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    _dbPath = targetPath;
    _db = await openDatabase(
      targetPath,
      version: dbVersion,
      onConfigure: (db) async {
        // WAL gives concurrent reads + ultra-fast crash-safe incremental commits.
        await db.rawQuery('PRAGMA journal_mode = WAL');
        await db.execute('PRAGMA synchronous = NORMAL');
        await db.execute('PRAGMA temp_store = MEMORY');
      },
      onCreate: (db, version) async {
        await _createSchema(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        await _createSchema(db);
      },
    );
  }

  static Future<void> _createSchema(Database db) async {
    final batch = db.batch();
    batch.execute('''
      CREATE TABLE IF NOT EXISTS meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
    batch.execute('''
      CREATE TABLE IF NOT EXISTS threads (
        army_key TEXT PRIMARY KEY,
        host_id TEXT NOT NULL,
        thread_id TEXT NOT NULL,
        title TEXT NOT NULL,
        project_id TEXT NOT NULL,
        project_label TEXT NOT NULL,
        stance TEXT NOT NULL,
        phase TEXT NOT NULL DEFAULT '',
        is_live_active INTEGER NOT NULL DEFAULT 0,
        has_pending_prompt INTEGER NOT NULL DEFAULT 0,
        is_archived INTEGER NOT NULL DEFAULT 0,
        updated_at_ms INTEGER NOT NULL DEFAULT 0,
        item_count INTEGER NOT NULL DEFAULT 0,
        world_x REAL,
        world_y REAL,
        last_event_verb TEXT NOT NULL DEFAULT '',
        last_event_summary TEXT NOT NULL DEFAULT '',
        last_event_ts INTEGER NOT NULL DEFAULT 0
      )
    ''');
    batch.execute('''
      CREATE TABLE IF NOT EXISTS files (
        file_key TEXT PRIMARY KEY,
        display_name TEXT NOT NULL,
        full_path TEXT NOT NULL,
        is_shared INTEGER NOT NULL DEFAULT 0,
        is_final INTEGER NOT NULL DEFAULT 0,
        is_live_active INTEGER NOT NULL DEFAULT 0,
        thread_count INTEGER NOT NULL DEFAULT 0,
        read_count INTEGER NOT NULL DEFAULT 0,
        write_count INTEGER NOT NULL DEFAULT 0,
        diff_added INTEGER NOT NULL DEFAULT 0,
        diff_removed INTEGER NOT NULL DEFAULT 0,
        last_touched_ts INTEGER NOT NULL DEFAULT 0,
        world_x REAL,
        world_y REAL,
        entity_id TEXT
      )
    ''');
    batch.execute('''
      CREATE TABLE IF NOT EXISTS thread_files (
        army_key TEXT NOT NULL,
        file_key TEXT NOT NULL,
        read_count INTEGER NOT NULL DEFAULT 0,
        write_count INTEGER NOT NULL DEFAULT 0,
        diff_added INTEGER NOT NULL DEFAULT 0,
        diff_removed INTEGER NOT NULL DEFAULT 0,
        is_final INTEGER NOT NULL DEFAULT 0,
        is_live_active INTEGER NOT NULL DEFAULT 0,
        last_item_id TEXT,
        last_touched_ts INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (army_key, file_key)
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_tf_file ON thread_files(file_key)',
    );
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_tf_army ON thread_files(army_key)',
    );
    batch.execute('''
      CREATE TABLE IF NOT EXISTS artifacts (
        artifact_key TEXT PRIMARY KEY,
        display_name TEXT NOT NULL,
        full_path TEXT NOT NULL,
        kind TEXT NOT NULL,
        army_key TEXT NOT NULL,
        army_title TEXT NOT NULL,
        is_final INTEGER NOT NULL DEFAULT 0,
        is_monument INTEGER NOT NULL DEFAULT 0,
        entity_id TEXT,
        source_item_id TEXT,
        updated_at_ms INTEGER NOT NULL DEFAULT 0
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_art_army ON artifacts(army_key)',
    );
    batch.execute('''
      CREATE TABLE IF NOT EXISTS issues (
        issue_key TEXT PRIMARY KEY,
        army_key TEXT NOT NULL,
        army_title TEXT NOT NULL,
        label TEXT NOT NULL,
        full_name TEXT NOT NULL,
        source_type TEXT NOT NULL,
        source_quote TEXT NOT NULL,
        resolution_key TEXT NOT NULL DEFAULT '',
        cause_detail TEXT NOT NULL DEFAULT '',
        resolved INTEGER NOT NULL DEFAULT 0,
        resolved_by_quote TEXT,
        source_item_id TEXT,
        entity_id TEXT,
        updated_at_ms INTEGER NOT NULL DEFAULT 0
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_iss_army_res ON issues(army_key, resolved)',
    );
    batch.execute('''
      CREATE TABLE IF NOT EXISTS graph_edges (
        from_id TEXT NOT NULL,
        to_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        weight INTEGER NOT NULL DEFAULT 1,
        active INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (from_id, to_id, kind)
      )
    ''');
    batch.execute(
      'CREATE INDEX IF NOT EXISTS idx_ge_to ON graph_edges(to_id)',
    );
    await batch.commit(noResult: true);
  }

  /// Return combined disk size of `asset_index.db` (+ WAL sidecar when active).
  Future<int> fileSizeBytes() async {
    final p = _dbPath;
    if (p == null) return 0;
    var total = 0;
    for (final path in [p, '$p-wal']) {
      final f = File(path);
      if (await f.exists()) {
        total += await f.length();
      }
    }
    return total;
  }

  /// Bulk-load every table into memory on startup.
  Future<RtsAssetSqliteSnapshot> loadAll() async {
    final db = _requireDb();
    final metaRows = await db.query('meta');
    var lastSyncMs = 0;
    var lastSeq = 0;
    for (final r in metaRows) {
      final k = r['key']?.toString();
      final v = r['value']?.toString() ?? '';
      if (k == 'last_sync_ms') lastSyncMs = int.tryParse(v) ?? 0;
      if (k == 'last_blackbox_seq') lastSeq = int.tryParse(v) ?? 0;
    }

    final thRows = await db.query('threads');
    final threads = thRows.map(_threadFromRow).toList(growable: false);

    final fRows = await db.query('files');
    final files = fRows.map(_fileFromRow).toList(growable: false);

    final lkRows = await db.query('thread_files');
    final links = lkRows.map(_linkFromRow).toList(growable: false);

    final aRows = await db.query('artifacts');
    final artifacts = aRows.map(_artifactFromRow).toList(growable: false);

    final iRows = await db.query('issues');
    final issues = iRows.map(_issueFromRow).toList(growable: false);

    return RtsAssetSqliteSnapshot(
      threads: threads,
      files: files,
      links: links,
      artifacts: artifacts,
      issues: issues,
      lastSyncMs: lastSyncMs,
      lastBlackboxSeq: lastSeq,
      dbPath: _dbPath ?? '',
      sizeBytes: await fileSizeBytes(),
    );
  }

  /// Atomically replace all tables and materialized `graph_edges`.
  Future<void> replaceAll({
    required Iterable<RtsIndexedThread> threads,
    required Iterable<RtsIndexedFile> files,
    required Iterable<RtsThreadFileLink> links,
    required Iterable<RtsIndexedArtifact> artifacts,
    required Iterable<RtsIndexedIssue> issues,
    required int lastSyncMs,
    required int lastBlackboxSeq,
  }) async {
    final db = _requireDb();
    await db.transaction((txn) async {
      final b = txn.batch();
      b.delete('threads');
      b.delete('files');
      b.delete('thread_files');
      b.delete('artifacts');
      b.delete('issues');
      b.delete('graph_edges');

      for (final t in threads) {
        b.insert('threads', _threadToRow(t),
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final f in files) {
        b.insert('files', _fileToRow(f),
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final lk in links) {
        b.insert('thread_files', _linkToRow(lk),
            conflictAlgorithm: ConflictAlgorithm.replace);
        _insertLinkEdge(b, lk);
      }
      for (final a in artifacts) {
        b.insert('artifacts', _artifactToRow(a),
            conflictAlgorithm: ConflictAlgorithm.replace);
        _insertArtifactEdge(b, a);
      }
      for (final iss in issues) {
        b.insert('issues', _issueToRow(iss),
            conflictAlgorithm: ConflictAlgorithm.replace);
        _insertIssueEdge(b, iss);
      }
      _putMeta(b, lastSyncMs, lastBlackboxSeq);
      await b.commit(noResult: true);
    });
  }

  /// Apply incremental upserts & deletes in ONE fast WAL transaction.
  Future<void> applyDelta({
    Iterable<RtsIndexedThread> upsertThreads = const [],
    Iterable<RtsIndexedFile> upsertFiles = const [],
    Iterable<String> deleteFileKeys = const [],
    Iterable<RtsThreadFileLink> upsertLinks = const [],
    Iterable<(String armyKey, String fileKey)> deleteLinks = const [],
    Iterable<RtsIndexedArtifact> upsertArtifacts = const [],
    Iterable<RtsIndexedIssue> upsertIssues = const [],
    required int lastSyncMs,
    required int lastBlackboxSeq,
  }) async {
    final db = _requireDb();
    await db.transaction((txn) async {
      final b = txn.batch();
      for (final t in upsertThreads) {
        b.insert('threads', _threadToRow(t),
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final fk in deleteFileKeys) {
        b.delete('files', where: 'file_key = ?', whereArgs: [fk]);
      }
      for (final f in upsertFiles) {
        b.insert('files', _fileToRow(f),
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final dl in deleteLinks) {
        b.delete(
          'thread_files',
          where: 'army_key = ? AND file_key = ?',
          whereArgs: [dl.$1, dl.$2],
        );
        b.delete(
          'graph_edges',
          where: 'from_id = ? AND to_id = ?',
          whereArgs: ['t:${dl.$1}', 'f:${dl.$2}'],
        );
      }
      for (final lk in upsertLinks) {
        b.insert('thread_files', _linkToRow(lk),
            conflictAlgorithm: ConflictAlgorithm.replace);
        // Replace any previous edge kind between same (t, f) pair.
        b.delete(
          'graph_edges',
          where: 'from_id = ? AND to_id = ?',
          whereArgs: ['t:${lk.armyKey}', 'f:${lk.fileKey}'],
        );
        _insertLinkEdge(b, lk);
      }
      for (final a in upsertArtifacts) {
        b.insert('artifacts', _artifactToRow(a),
            conflictAlgorithm: ConflictAlgorithm.replace);
        b.delete(
          'graph_edges',
          where: 'from_id = ? AND to_id = ?',
          whereArgs: ['t:${a.armyKey}', 'a:${a.artifactKey}'],
        );
        _insertArtifactEdge(b, a);
      }
      for (final iss in upsertIssues) {
        b.insert('issues', _issueToRow(iss),
            conflictAlgorithm: ConflictAlgorithm.replace);
        b.delete(
          'graph_edges',
          where: 'from_id = ? AND to_id = ?',
          whereArgs: ['t:${iss.armyKey}', 'i:${iss.issueKey}'],
        );
        _insertIssueEdge(b, iss);
      }
      _putMeta(b, lastSyncMs, lastBlackboxSeq);
      await b.commit(noResult: true);
    });
  }

  /// Run a direct read-only SQL query against `asset_index.db`.
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? args,
  ]) {
    final db = _requireDb();
    return db.rawQuery(sql, args);
  }

  /// Close database cleanly and optionally delete `.db` / `-wal` / `-shm`.
  Future<void> clear({bool deleteFile = false}) async {
    final path = _dbPath;
    if (_db != null && _db!.isOpen) {
      if (!deleteFile) {
        await _db!.transaction((txn) async {
          final b = txn.batch();
          b.delete('threads');
          b.delete('files');
          b.delete('thread_files');
          b.delete('artifacts');
          b.delete('issues');
          b.delete('graph_edges');
          b.delete('meta');
          await b.commit(noResult: true);
        });
        return;
      }
      await _db!.close();
    }
    _db = null;
    if (deleteFile && path != null) {
      for (final p in [path, '$path-wal', '$path-shm']) {
        final f = File(p);
        if (await f.exists()) {
          await f.delete();
        }
      }
      _dbPath = null;
    }
  }

  Future<void> close() async {
    if (_db != null && _db!.isOpen) {
      await _db!.close();
    }
    _db = null;
  }

  Database _requireDb() {
    final db = _db;
    if (db == null || !db.isOpen) {
      throw StateError('RtsAssetSqliteStore is not open');
    }
    return db;
  }

  static void _putMeta(Batch b, int lastSyncMs, int lastBlackboxSeq) {
    b.insert(
      'meta',
      {'key': 'schema_version', 'value': '$dbVersion'},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    b.insert(
      'meta',
      {'key': 'last_sync_ms', 'value': '$lastSyncMs'},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    b.insert(
      'meta',
      {'key': 'last_blackbox_seq', 'value': '$lastBlackboxSeq'},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static void _insertLinkEdge(Batch b, RtsThreadFileLink lk) {
    final kind = lk.readCount > 0 && lk.writeCount > 0
        ? RtsGraphEdgeKind.readWrite.name
        : (lk.writeCount > 0
            ? RtsGraphEdgeKind.writes.name
            : RtsGraphEdgeKind.reads.name);
    b.insert(
      'graph_edges',
      {
        'from_id': 't:${lk.armyKey}',
        'to_id': 'f:${lk.fileKey}',
        'kind': kind,
        'weight': lk.totalTouchCount > 0 ? lk.totalTouchCount : 1,
        'active': lk.isLiveActive ? 1 : 0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static void _insertArtifactEdge(Batch b, RtsIndexedArtifact a) {
    if (a.armyKey.isEmpty) return;
    b.insert(
      'graph_edges',
      {
        'from_id': 't:${a.armyKey}',
        'to_id': 'a:${a.artifactKey}',
        'kind': RtsGraphEdgeKind.produces.name,
        'weight': 1,
        'active': 0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static void _insertIssueEdge(Batch b, RtsIndexedIssue iss) {
    if (iss.armyKey.isEmpty) return;
    b.insert(
      'graph_edges',
      {
        'from_id': 't:${iss.armyKey}',
        'to_id': 'i:${iss.issueKey}',
        'kind': (iss.resolved
                ? RtsGraphEdgeKind.resolvedIssue
                : RtsGraphEdgeKind.blockedBy)
            .name,
        'weight': 1,
        'active': iss.resolved ? 0 : 1,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static Map<String, Object?> _threadToRow(RtsIndexedThread t) => {
        'army_key': t.armyKey,
        'host_id': t.hostId,
        'thread_id': t.threadId,
        'title': t.title,
        'project_id': t.projectId,
        'project_label': t.projectLabel,
        'stance': t.stance,
        'phase': t.phase,
        'is_live_active': t.isLiveActive ? 1 : 0,
        'has_pending_prompt': t.hasPendingPrompt ? 1 : 0,
        'is_archived': t.isArchived ? 1 : 0,
        'updated_at_ms': t.updatedAtMs,
        'item_count': t.itemCount,
        'world_x': t.worldX,
        'world_y': t.worldY,
        'last_event_verb': t.lastEventVerb,
        'last_event_summary': t.lastEventSummary,
        'last_event_ts': t.lastEventTs,
      };

  static RtsIndexedThread _threadFromRow(Map<String, Object?> r) {
    final armyKey = r['army_key']?.toString() ?? '';
    final title = r['title']?.toString() ?? armyKey;
    final projectLabel = r['project_label']?.toString() ?? '';
    final phase = r['phase']?.toString() ?? '';
    final summary = r['last_event_summary']?.toString() ?? '';
    return RtsIndexedThread(
      armyKey: armyKey,
      hostId: r['host_id']?.toString() ?? '',
      threadId: r['thread_id']?.toString() ?? '',
      title: title,
      projectId: r['project_id']?.toString() ?? '',
      projectLabel: projectLabel,
      stance: r['stance']?.toString() ?? '',
      phase: phase,
      isLiveActive: r['is_live_active'] == 1,
      hasPendingPrompt: r['has_pending_prompt'] == 1,
      isArchived: r['is_archived'] == 1,
      updatedAtMs: (r['updated_at_ms'] as num?)?.toInt() ?? 0,
      itemCount: (r['item_count'] as num?)?.toInt() ?? 0,
      worldX: (r['world_x'] as num?)?.toDouble(),
      worldY: (r['world_y'] as num?)?.toDouble(),
      lastEventVerb: r['last_event_verb']?.toString() ?? '',
      lastEventSummary: summary,
      lastEventTs: (r['last_event_ts'] as num?)?.toInt() ?? 0,
      searchHaystack: '$title $projectLabel $armyKey $phase $summary'.toLowerCase(),
    );
  }

  static Map<String, Object?> _fileToRow(RtsIndexedFile f) => {
        'file_key': f.fileKey,
        'display_name': f.displayName,
        'full_path': f.fullPath,
        'is_shared': f.isShared ? 1 : 0,
        'is_final': f.isFinal ? 1 : 0,
        'is_live_active': f.isLiveActive ? 1 : 0,
        'thread_count': f.threadCount,
        'read_count': f.readCount,
        'write_count': f.writeCount,
        'diff_added': f.diffAdded,
        'diff_removed': f.diffRemoved,
        'last_touched_ts': f.lastTouchedTs,
        'world_x': f.worldX,
        'world_y': f.worldY,
        'entity_id': f.entityId,
      };

  static RtsIndexedFile _fileFromRow(Map<String, Object?> r) {
    final key = r['file_key']?.toString() ?? '';
    final name = r['display_name']?.toString() ?? key;
    final path = r['full_path']?.toString() ?? name;
    return RtsIndexedFile(
      fileKey: key,
      displayName: name,
      fullPath: path,
      isShared: r['is_shared'] == 1,
      isFinal: r['is_final'] == 1,
      isLiveActive: r['is_live_active'] == 1,
      threadCount: (r['thread_count'] as num?)?.toInt() ?? 0,
      readCount: (r['read_count'] as num?)?.toInt() ?? 0,
      writeCount: (r['write_count'] as num?)?.toInt() ?? 0,
      diffAdded: (r['diff_added'] as num?)?.toInt() ?? 0,
      diffRemoved: (r['diff_removed'] as num?)?.toInt() ?? 0,
      lastTouchedTs: (r['last_touched_ts'] as num?)?.toInt() ?? 0,
      worldX: (r['world_x'] as num?)?.toDouble(),
      worldY: (r['world_y'] as num?)?.toDouble(),
      entityId: r['entity_id']?.toString(),
      searchHaystack: '$name $path $key'.toLowerCase(),
    );
  }

  static Map<String, Object?> _linkToRow(RtsThreadFileLink lk) => {
        'army_key': lk.armyKey,
        'file_key': lk.fileKey,
        'read_count': lk.readCount,
        'write_count': lk.writeCount,
        'diff_added': lk.diffAdded,
        'diff_removed': lk.diffRemoved,
        'is_final': lk.isFinal ? 1 : 0,
        'is_live_active': lk.isLiveActive ? 1 : 0,
        'last_item_id': lk.lastItemId,
        'last_touched_ts': lk.lastTouchedTs,
      };

  static RtsThreadFileLink _linkFromRow(Map<String, Object?> r) =>
      RtsThreadFileLink(
        armyKey: r['army_key']?.toString() ?? '',
        fileKey: r['file_key']?.toString() ?? '',
        readCount: (r['read_count'] as num?)?.toInt() ?? 0,
        writeCount: (r['write_count'] as num?)?.toInt() ?? 0,
        diffAdded: (r['diff_added'] as num?)?.toInt() ?? 0,
        diffRemoved: (r['diff_removed'] as num?)?.toInt() ?? 0,
        isFinal: r['is_final'] == 1,
        isLiveActive: r['is_live_active'] == 1,
        lastItemId: r['last_item_id']?.toString(),
        lastTouchedTs: (r['last_touched_ts'] as num?)?.toInt() ?? 0,
      );

  static Map<String, Object?> _artifactToRow(RtsIndexedArtifact a) => {
        'artifact_key': a.artifactKey,
        'display_name': a.displayName,
        'full_path': a.fullPath,
        'kind': a.kind,
        'army_key': a.armyKey,
        'army_title': a.armyTitle,
        'is_final': a.isFinal ? 1 : 0,
        'is_monument': a.isMonument ? 1 : 0,
        'entity_id': a.entityId,
        'source_item_id': a.sourceItemId,
        'updated_at_ms': a.updatedAtMs,
      };

  static RtsIndexedArtifact _artifactFromRow(Map<String, Object?> r) {
    final key = r['artifact_key']?.toString() ?? '';
    final name = r['display_name']?.toString() ?? key;
    final path = r['full_path']?.toString() ?? name;
    final kind = r['kind']?.toString() ?? 'file';
    final armyTitle = r['army_title']?.toString() ?? '';
    return RtsIndexedArtifact(
      artifactKey: key,
      displayName: name,
      fullPath: path,
      kind: kind,
      armyKey: r['army_key']?.toString() ?? '',
      armyTitle: armyTitle,
      isFinal: r['is_final'] == 1,
      isMonument: r['is_monument'] == 1,
      entityId: r['entity_id']?.toString(),
      sourceItemId: r['source_item_id']?.toString(),
      updatedAtMs: (r['updated_at_ms'] as num?)?.toInt() ?? 0,
      searchHaystack: '$name $path $kind $armyTitle'.toLowerCase(),
    );
  }

  static Map<String, Object?> _issueToRow(RtsIndexedIssue iss) => {
        'issue_key': iss.issueKey,
        'army_key': iss.armyKey,
        'army_title': iss.armyTitle,
        'label': iss.label,
        'full_name': iss.fullName,
        'source_type': iss.sourceType,
        'source_quote': iss.sourceQuote,
        'resolution_key': iss.resolutionKey,
        'cause_detail': iss.causeDetail,
        'resolved': iss.resolved ? 1 : 0,
        'resolved_by_quote': iss.resolvedByQuote,
        'source_item_id': iss.sourceItemId,
        'entity_id': iss.entityId,
        'updated_at_ms': iss.updatedAtMs,
      };

  static RtsIndexedIssue _issueFromRow(Map<String, Object?> r) {
    final key = r['issue_key']?.toString() ?? '';
    final label = r['label']?.toString() ?? key;
    final fullName = r['full_name']?.toString() ?? label;
    final quote = r['source_quote']?.toString() ?? '';
    final sourceType = r['source_type']?.toString() ?? '';
    final armyTitle = r['army_title']?.toString() ?? '';
    final resKey = r['resolution_key']?.toString() ?? '';
    return RtsIndexedIssue(
      issueKey: key,
      armyKey: r['army_key']?.toString() ?? '',
      armyTitle: armyTitle,
      label: label,
      fullName: fullName,
      sourceType: sourceType,
      sourceQuote: quote,
      resolutionKey: resKey,
      causeDetail: r['cause_detail']?.toString() ?? '',
      resolved: r['resolved'] == 1,
      resolvedByQuote: r['resolved_by_quote']?.toString(),
      sourceItemId: r['source_item_id']?.toString(),
      entityId: r['entity_id']?.toString(),
      updatedAtMs: (r['updated_at_ms'] as num?)?.toInt() ?? 0,
      searchHaystack:
          '$fullName $label $quote $sourceType $resKey $armyTitle'.toLowerCase(),
    );
  }
}
