import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/codex_models.dart';
import 'attachment_drafts.dart';
import 'codex_client.dart';
import 'thread_notes.dart';

enum NotesSyncStatus {
  idle,
  syncing,
  synced,
  offline,
  error,
}

/// Coordinates multi-device synchronization of [ThreadNotesStore.shared] and
/// [ThreadNotesStore.favorites] using desktop Bridges as the unified store.
class NotesSyncService {
  NotesSyncService(
    this.client, {
    ThreadNotesStore? noteStore,
    ThreadNotesStore? favStore,
  })  : _noteStore = noteStore ?? ThreadNotesStore.shared,
        _favStore = favStore ?? ThreadNotesStore.favorites;

  static const _kRevMap = 'vibe_notes_sync_rev_v1';
  static const _kPendingMedia = 'vibe_notes_sync_media_v1';
  static const _kLastSyncedAt = 'vibe_notes_sync_last_at_v1';

  final CodexClient client;
  final ThreadNotesStore _noteStore;
  final ThreadNotesStore _favStore;

  final ValueNotifier<NotesSyncStatus> status =
      ValueNotifier<NotesSyncStatus>(NotesSyncStatus.idle);
  DateTime? lastSyncedAt;
  String? lastError;
  String? lastHostLabel;
  int syncedHostCount = 0;

  bool _attached = false;
  bool _disposed = false;
  bool _syncing = false;
  bool _pendingResync = false;
  bool _pendingFullPush = false;
  Timer? _debounce;
  final Set<String> _sessionSyncedHosts = {};
  final Set<String> _pendingMediaKeys = {};
  final Map<String, Map<String, dynamic>> _pendingRecords = {};
  Map<String, int> _revByHost = {};
  bool _prefsLoaded = false;

  void attach() {
    if (_attached || _disposed) return;
    _attached = true;
    _noteStore.onLocalMutation = _onLocalMutation;
    _favStore.onLocalMutation = _onLocalMutation;
    _noteStore.remoteMediaLoader = fetchAndCacheMedia;
    _favStore.remoteMediaLoader = fetchAndCacheMedia;
    unawaited(_loadPrefs());
  }

  void detach() {
    if (!_attached) return;
    _attached = false;
    _debounce?.cancel();
    _debounce = null;
    if (_noteStore.onLocalMutation == _onLocalMutation) {
      _noteStore.onLocalMutation = null;
    }
    if (_favStore.onLocalMutation == _onLocalMutation) {
      _favStore.onLocalMutation = null;
    }
    if (_noteStore.remoteMediaLoader == fetchAndCacheMedia) {
      _noteStore.remoteMediaLoader = null;
    }
    if (_favStore.remoteMediaLoader == fetchAndCacheMedia) {
      _favStore.remoteMediaLoader = null;
    }
  }

  void dispose() {
    _disposed = true;
    detach();
    status.dispose();
  }

  Future<void> _loadPrefs() async {
    if (_prefsLoaded) return;
    _prefsLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final revRaw = prefs.getString(_kRevMap);
      if (revRaw != null && revRaw.isNotEmpty) {
        final decoded = jsonDecode(revRaw);
        if (decoded is Map) {
          _revByHost = {
            for (final e in decoded.entries)
              if (e.key is String && e.value is num)
                e.key as String: (e.value as num).toInt(),
          };
        }
      }
      final mediaList = prefs.getStringList(_kPendingMedia);
      if (mediaList != null) {
        _pendingMediaKeys.addAll(mediaList.where((k) => k.isNotEmpty));
      }
      final lastMs = prefs.getInt(_kLastSyncedAt);
      if (lastMs != null && lastMs > 0) {
        lastSyncedAt = DateTime.fromMillisecondsSinceEpoch(lastMs);
      }
    } catch (_) {}
  }

  Future<void> _savePrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kRevMap, jsonEncode(_revByHost));
      if (_pendingMediaKeys.isEmpty) {
        await prefs.remove(_kPendingMedia);
      } else {
        await prefs.setStringList(_kPendingMedia, _pendingMediaKeys.toList());
      }
      if (lastSyncedAt != null) {
        await prefs.setInt(_kLastSyncedAt, lastSyncedAt!.millisecondsSinceEpoch);
      }
    } catch (_) {}
  }

  static String _recordKey(Map<String, dynamic> r) =>
      '${r['kind'] ?? 'note'}\u0000${r['scopeKey'] ?? ''}\u0000${r['id'] ?? ''}';

  void _onLocalMutation(
    Map<String, dynamic> record,
    List<PendingAttachment>? attachments,
  ) {
    if (_disposed || client.demoMode) return;
    _pendingRecords[_recordKey(record)] = record;
    final mediaKey = record['mediaKey'];
    if (mediaKey is String &&
        mediaKey.isNotEmpty &&
        attachments != null &&
        attachments.isNotEmpty) {
      _pendingMediaKeys.add(mediaKey);
      unawaited(_savePrefs());
    }
    scheduleSync(delay: const Duration(milliseconds: 180));
  }

  /// Called when a Bridge broadcasts `notes.updated` over a direct WebSocket.
  void onRemoteUpdated(String hostId, int rev) {
    if (_disposed || client.demoMode) return;
    final known = _revByHost[hostId] ?? 0;
    if (rev > 0 && rev <= known) return;
    scheduleSync(delay: const Duration(milliseconds: 220));
  }

  void scheduleSync({
    Duration delay = const Duration(milliseconds: 400),
    bool fullPush = false,
  }) {
    if (_disposed || client.demoMode) return;
    if (fullPush) _pendingFullPush = true;
    _debounce?.cancel();
    _debounce = Timer(delay, () {
      _debounce = null;
      if (!_disposed) {
        unawaited(syncNow(forceFull: _pendingFullPush));
      }
    });
  }

  Future<List<Map<String, dynamic>>> _exportAllLocal() async {
    final notes = await _noteStore.exportAllRecords();
    final favs = await _favStore.exportAllRecords();
    return [...notes, ...favs];
  }

  static int _recordTs(Map<String, dynamic> r) {
    final u = r['updatedAt'] is num ? (r['updatedAt'] as num).toInt() : 0;
    final d = r['deletedAt'] is num ? (r['deletedAt'] as num).toInt() : 0;
    return d > u ? d : u;
  }

  static Map<String, dynamic> _pickWinner(
    Map<String, dynamic> a,
    Map<String, dynamic> b,
  ) {
    final tsA = _recordTs(a);
    final tsB = _recordTs(b);
    if (tsB > tsA) return b;
    if (tsB < tsA) return a;
    final delB = b['deletedAt'] is num && (b['deletedAt'] as num) > 0;
    final delA = a['deletedAt'] is num && (a['deletedAt'] as num) > 0;
    if (delB && !delA) return b;
    return a;
  }

  Future<void> _uploadPendingMedia(List<CodexHost> onlineHosts) async {
    if (_pendingMediaKeys.isEmpty || onlineHosts.isEmpty) return;
    final keys = _pendingMediaKeys.toList();
    var dirty = false;
    for (final mediaKey in keys) {
      final files = await AttachmentDrafts.shared.load(mediaKey);
      if (files.isEmpty) {
        _pendingMediaKeys.remove(mediaKey);
        dirty = true;
        continue;
      }
      final payload = files
          .map((f) => {
                'kind': f.kind,
                'name': f.name,
                'mime': f.mime,
                'dataBase64': base64Encode(f.bytes),
              })
          .toList();
      var anyOk = false;
      for (final h in onlineHosts) {
        try {
          await client.request(
            h.id,
            'notes.media.put',
            {'mediaKey': mediaKey, 'items': payload},
            timeout: const Duration(seconds: 20),
          );
          anyOk = true;
        } catch (_) {}
      }
      if (anyOk) {
        _pendingMediaKeys.remove(mediaKey);
        dirty = true;
      }
    }
    if (dirty) await _savePrefs();
  }

  Future<List<PendingAttachment>> fetchAndCacheMedia(String mediaKey) async {
    if (mediaKey.isEmpty || client.demoMode) return const [];
    final onlineHosts = client.hostList.where((h) => h.online).toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    for (final h in onlineHosts) {
      try {
        final res = await client.request(
          h.id,
          'notes.media.get',
          {'mediaKey': mediaKey},
          timeout: const Duration(seconds: 20),
        );
        final rawItems = res['items'];
        if (rawItems is! List || rawItems.isEmpty) continue;
        final files = <PendingAttachment>[];
        for (final entry in rawItems) {
          if (entry is! Map) continue;
          final b64 = entry['dataBase64'];
          if (b64 is! String || b64.isEmpty) continue;
          files.add(
            PendingAttachment(
              kind: (entry['kind'] ?? 'file').toString(),
              name: (entry['name'] ?? 'attachment').toString(),
              mime: (entry['mime'] ?? 'application/octet-stream').toString(),
              bytes: base64Decode(b64),
            ),
          );
        }
        if (files.isNotEmpty) return files;
      } catch (_) {}
    }
    return const [];
  }

  /// Synchronizes notes and favorites across all online desktop Bridges.
  Future<bool> syncNow({bool forceFull = false}) async {
    if (_disposed || client.demoMode) return false;
    await _loadPrefs();
    if (_syncing) {
      _pendingResync = true;
      if (forceFull) _pendingFullPush = true;
      return false;
    }

    final onlineHosts = client.hostList.where((h) => h.online).toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    if (onlineHosts.isEmpty) {
      syncedHostCount = 0;
      status.value = NotesSyncStatus.offline;
      return false;
    }

    _syncing = true;
    _pendingFullPush = false;
    status.value = NotesSyncStatus.syncing;

    try {
      await _uploadPendingMedia(onlineHosts);

      final snapshotPending = Map<String, Map<String, dynamic>>.from(_pendingRecords);
      List<Map<String, dynamic>>? cachedAllLocal;
      Future<List<Map<String, dynamic>>> getAllLocal() async =>
          cachedAllLocal ??= await _exportAllLocal();

      final unionRecords = <String, Map<String, dynamic>>{};
      final hostRecordTs = <String, Map<String, int>>{};
      final succeededHosts = <CodexHost>[];
      String? firstError;

      for (final h in onlineHosts) {
        final needsFull =
            forceFull || (_revByHost[h.id] ?? 0) <= 0 || !_sessionSyncedHosts.contains(h.id);
        final itemsToSend = needsFull
            ? await getAllLocal()
            : snapshotPending.values.toList();
        final sinceRev = needsFull ? 0 : (_revByHost[h.id] ?? 0);

        try {
          final res = await client.request(
            h.id,
            'notes.sync',
            {
              'sinceRev': sinceRev,
              if (itemsToSend.isNotEmpty) 'items': itemsToSend,
            },
            timeout: const Duration(seconds: 10),
          );
          final nextRev = res['rev'] is num ? (res['rev'] as num).toInt() : 0;
          if (nextRev >= 0) _revByHost[h.id] = nextRev;
          _sessionSyncedHosts.add(h.id);
          succeededHosts.add(h);

          final rawItems = res['items'];
          final tsForHost = <String, int>{};
          if (rawItems is List) {
            for (final raw in rawItems) {
              if (raw is! Map) continue;
              final rec = Map<String, dynamic>.from(raw);
              final k = _recordKey(rec);
              tsForHost[k] = _recordTs(rec);
              final prev = unionRecords[k];
              unionRecords[k] = prev == null ? rec : _pickWinner(prev, rec);
            }
          }
          hostRecordTs[h.id] = tsForHost;
        } catch (e) {
          firstError ??= e.toString().replaceFirst('Exception: ', '');
        }
      }

      if (succeededHosts.isEmpty) {
        lastError = firstError ?? '同步失败';
        syncedHostCount = 0;
        status.value = NotesSyncStatus.error;
        return false;
      }

      final allIncoming = unionRecords.values.toList();
      if (allIncoming.isNotEmpty) {
        await _noteStore.applyRemoteRecords(allIncoming);
        await _favStore.applyRemoteRecords(allIncoming);
      }

      // Cross-PC convergence: if multiple Bridges are online and any host was
      // missing or older than a winning record from another host, push the diff.
      if (succeededHosts.length > 1 && allIncoming.isNotEmpty) {
        for (final h in succeededHosts) {
          final seenTs = hostRecordTs[h.id] ?? const <String, int>{};
          final missingOrStale = <Map<String, dynamic>>[];
          for (final entry in unionRecords.entries) {
            final hostTs = seenTs[entry.key];
            if (hostTs == null || hostTs < _recordTs(entry.value)) {
              missingOrStale.add(entry.value);
            }
          }
          if (missingOrStale.isEmpty) continue;
          try {
            final res = await client.request(
              h.id,
              'notes.upsert',
              {'items': missingOrStale},
              timeout: const Duration(seconds: 10),
            );
            final nextRev = res['rev'] is num ? (res['rev'] as num).toInt() : 0;
            if (nextRev > (_revByHost[h.id] ?? 0)) _revByHost[h.id] = nextRev;
          } catch (_) {}
        }
      }

      // Remove acknowledged mutations (keeping any newer edit made mid-sync).
      if (succeededHosts.length == onlineHosts.length) {
        for (final e in snapshotPending.entries) {
          final cur = _pendingRecords[e.key];
          if (identical(cur, e.value)) _pendingRecords.remove(e.key);
        }
      }

      lastError = null;
      lastSyncedAt = DateTime.now();
      syncedHostCount = succeededHosts.length;
      lastHostLabel = succeededHosts.length == 1
          ? client.hostShortLabel(succeededHosts.first.id)
          : '${succeededHosts.length} 台电脑';
      await _savePrefs();
      status.value = NotesSyncStatus.synced;
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      status.value = NotesSyncStatus.error;
      return false;
    } finally {
      _syncing = false;
      if (_pendingResync && !_disposed) {
        _pendingResync = false;
        scheduleSync(
          delay: const Duration(milliseconds: 250),
          fullPush: _pendingFullPush,
        );
      }
    }
  }
}
