import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/services/attachment_drafts.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/services/notes_sync.dart';
import 'package:vibe_hub/services/thread_notes.dart';
import 'dart:io';

class _FakeBridge {
  int rev = 0;
  final Map<String, Map<String, dynamic>> rows = {};
  final Map<String, List<Map<String, dynamic>>> media = {};
  int upsertCalls = 0;

  static String _k(Map<String, dynamic> r) =>
      '${r['kind'] ?? 'note'}\u0000${r['scopeKey']}\u0000${r['id']}';

  static int _ts(Map<String, dynamic> r) {
    final u = r['updatedAt'] is num ? (r['updatedAt'] as num).toInt() : 0;
    final d = r['deletedAt'] is num ? (r['deletedAt'] as num).toInt() : 0;
    return d > u ? d : u;
  }

  Map<String, dynamic> apply(List<dynamic> incoming) {
    var applied = 0;
    for (final raw in incoming.whereType<Map>()) {
      final rec = Map<String, dynamic>.from(raw);
      final k = _k(rec);
      final ex = rows[k];
      final incDel = rec['deletedAt'] is num && (rec['deletedAt'] as num) > 0;
      final exDel = ex != null && ex['deletedAt'] is num && (ex['deletedAt'] as num) > 0;
      final wins = ex == null ||
          _ts(rec) > _ts(ex) ||
          (_ts(rec) == _ts(ex) && incDel && !exDel);
      if (!wins) continue;
      if (ex != null &&
          ex['text'] == rec['text'] &&
          ex['updatedAt'] == rec['updatedAt'] &&
          ex['deletedAt'] == rec['deletedAt']) {
        continue;
      }
      rev++;
      rows[k] = {...rec, 'rev': rev};
      applied++;
    }
    return {'rev': rev, 'applied': applied};
  }

  Map<String, dynamic> handle(String method, Map<String, dynamic> params) {
    if (method == 'notes.sync') {
      final items = params['items'] is List ? params['items'] as List : const [];
      final res = apply(items);
      final since = params['sinceRev'] is num ? (params['sinceRev'] as num).toInt() : 0;
      final out = rows.values
          .where((r) => since <= 0 || ((r['rev'] as num).toInt() > since))
          .toList();
      return {'rev': res['rev'], 'applied': res['applied'], 'items': out};
    }
    if (method == 'notes.upsert') {
      upsertCalls++;
      final items = params['items'] is List ? params['items'] as List : const [];
      return apply(items);
    }
    if (method == 'notes.media.put') {
      media[params['mediaKey'].toString()] =
          (params['items'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      return {'count': media[params['mediaKey'].toString()]!.length};
    }
    if (method == 'notes.media.get') {
      return {'mediaKey': params['mediaKey'], 'items': media[params['mediaKey'].toString()]};
    }
    throw StateError('Unexpected method $method');
  }
}

class _FakeClient extends CodexClient {
  final Map<String, _FakeBridge> bridges = {};

  @override
  Future<Map<String, dynamic>> request(
    String hostId,
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 25),
    void Function(String status)? onStatus,
  }) async {
    return bridges[hostId]!.handle(method, params);
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('notes_sync_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('ThreadNotesStore LWW merge, tombstones, and lazy media load', () async {
    final media = AttachmentDrafts(root: tempDir.path);
    final store = ThreadNotesStore(kind: NoteKind.note, media: media);

    store.remoteMediaLoader = (key) async => [
          PendingAttachment(
            kind: 'image',
            name: 'pic.png',
            mime: 'image/png',
            bytes: utf8.encode('hello-img'),
          ),
        ];

    // Remote insert
    final added = await store.applyRemoteRecords([
      {
        'kind': 'note',
        'scopeKey': NoteKind.note.globalKey,
        'id': 'r1',
        'text': 'from pc',
        'createdAt': 1000,
        'updatedAt': 1000,
        'mediaKey': 'note_remote_1',
        'attachmentCount': 1,
      },
    ]);
    expect(added, 1);

    final list1 = await store.list(NoteKind.note.globalKey);
    expect(list1.single.text, 'from pc');

    // Lazy remote media fetch caches locally
    final atts = await store.attachments(list1.single);
    expect(atts.length, 1);
    expect(utf8.decode(atts.single.bytes), 'hello-img');

    // Stale update ignored
    final stale = await store.applyRemoteRecords([
      {
        'kind': 'note',
        'scopeKey': NoteKind.note.globalKey,
        'id': 'r1',
        'text': 'stale',
        'createdAt': 1000,
        'updatedAt': 900,
      },
    ]);
    expect(stale, 0);
    expect((await store.list(NoteKind.note.globalKey)).single.text, 'from pc');

    // Tombstone with same updatedAt beats live row and blocks resurrection
    final deleted = await store.applyRemoteRecords([
      {
        'kind': 'note',
        'scopeKey': NoteKind.note.globalKey,
        'id': 'r1',
        'text': '',
        'createdAt': 1000,
        'updatedAt': 1000,
        'deletedAt': 1000,
      },
    ]);
    expect(deleted, 1);
    expect(await store.list(NoteKind.note.globalKey), isEmpty);

    // Older live row cannot resurrect deleted note
    final resurrect = await store.applyRemoteRecords([
      {
        'kind': 'note',
        'scopeKey': NoteKind.note.globalKey,
        'id': 'r1',
        'text': 'zombie',
        'createdAt': 1000,
        'updatedAt': 1000,
      },
    ]);
    expect(resurrect, 0);
    expect(await store.list(NoteKind.note.globalKey), isEmpty);
  });

  test('NotesSyncService converges two PC Bridges and merges local notes + favorites', () async {
    final media = AttachmentDrafts(root: tempDir.path);
    final noteStore = ThreadNotesStore(kind: NoteKind.note, media: media);
    final favStore = ThreadNotesStore(kind: NoteKind.favorite, media: media);
    final client = _FakeClient();
    final pc1 = _FakeBridge();
    final pc2 = _FakeBridge();
    client.bridges['pc1'] = pc1;
    client.bridges['pc2'] = pc2;
    client.hosts['pc1'] = CodexHost(id: 'pc1', name: 'PC1', online: true, projects: const [], threads: const {});
    client.hosts['pc2'] = CodexHost(id: 'pc2', name: 'PC2', online: true, projects: const [], threads: const {});

    // Pre-existing note on phone
    await noteStore.add(NoteKind.note.globalKey, 'phone-local-note');
    // Pre-existing newer edit on pc1, older copy on pc2
    pc1.apply([
      {
        'kind': 'favorite',
        'scopeKey': NoteKind.favorite.globalKey,
        'id': 'f1',
        'text': 'latest-fav-from-pc1',
        'createdAt': 1000,
        'updatedAt': 5000,
      },
    ]);
    pc2.apply([
      {
        'kind': 'favorite',
        'scopeKey': NoteKind.favorite.globalKey,
        'id': 'f1',
        'text': 'stale-fav-on-pc2',
        'createdAt': 1000,
        'updatedAt': 2000,
      },
    ]);

    final sync = NotesSyncService(client, noteStore: noteStore, favStore: favStore);
    sync.attach();
    addTearDown(sync.dispose);

    final ok = await sync.syncNow();
    expect(ok, isTrue);
    expect(sync.status.value, NotesSyncStatus.synced);
    expect(sync.syncedHostCount, 2);

    // Phone received pc1's newer favorite
    final favs = await favStore.list(NoteKind.favorite.globalKey);
    expect(favs.single.text, 'latest-fav-from-pc1');

    // Both PCs received phone's note
    expect(pc1.rows.values.any((r) => r['text'] == 'phone-local-note'), isTrue);
    expect(pc2.rows.values.any((r) => r['text'] == 'phone-local-note'), isTrue);

    // pc2 was converged to pc1's newer favorite
    final pc2Fav = pc2.rows.values.firstWhere((r) => r['id'] == 'f1');
    expect(pc2Fav['text'], 'latest-fav-from-pc1');
    expect(pc2.upsertCalls, 1);

    client.dispose();
  });
}
