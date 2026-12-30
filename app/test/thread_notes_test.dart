import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/services/attachment_drafts.dart';
import 'package:vibe_hub/services/thread_notes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('project notes persist formatted text and attachments separately from machine notes', () async {
    SharedPreferences.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp('vibehub-note-test-');
    addTearDown(() => root.delete(recursive: true));
    final store = ThreadNotesStore(media: AttachmentDrafts(root: root.path));
    final project = NoteScope.project('host_168', 'project:example');
    final machine = NoteScope.machine('host_168');
    expect(NoteScope.fromKey(project.key, []), project);
    expect(NoteScope.fromKey(machine.key, []), machine);
    final note = (await store.add(project.key, '**重点** 🙂\n[[附件:1]]', attachments: [
      PendingAttachment(kind: 'file', name: 'sample.txt', mime: 'text/plain', bytes: [1, 2, 3]),
    ]))!;
    expect(await store.list(machine.key), isEmpty);
    final saved = (await store.list(project.key)).single;
    expect(saved.text, note.text);
    expect(saved.attachmentCount, 1);
    expect((await store.attachments(saved)).single.bytes, [1, 2, 3]);
    await store.update(project.key, note.id, 'edited');
    expect((await store.attachments((await store.list(project.key)).single)).single.name, 'sample.txt');
    await store.remove(project.key, note.id);
    expect(await store.attachments(note), isEmpty);
  });

  test(
    'scope round trips legacy global, underscored host and offline keys',
    () {
      const global = NoteScope.global();
      expect(global.key, 'vibe_notes__global');
      expect(NoteScope.fromKey(global.key, []).isGlobal, isTrue);
      final thread = NoteScope.thread('host_126', 'new_host_126_C:/Test_A');
      final restored = NoteScope.fromKey(thread.key, ['host_126', 'host']);
      expect(restored, thread);
      expect(restored.hostId, 'host_126');
      expect(restored.threadId, 'new_host_126_C:/Test_A');
      final offline = NoteScope.fromKey('vibe_notes_168_t3:deleted_id', [
        '126',
      ]);
      expect(offline.hostId, '168');
      expect(offline.threadId, 't3:deleted_id');
      expect(offline.isGlobal, isFalse);
      const unknown = 'vibe_notes_unknown';
      expect(NoteScope.fromKey(unknown, []).key, unknown);
      expect(NoteScope.fromKey(unknown, []).isGlobal, isFalse);
    },
  );

  test(
    'all local note buckets are available offline and global stays separate',
    () async {
      const global = NoteScope.global();
      final first = NoteScope.thread('126', 't3:one');
      final second = NoteScope.thread('168', 't3:one');
      SharedPreferences.setMockInitialValues({
        first.key: ['{"id":"n1","text":"离线记录"}'],
        second.key: ['{"id":"n2","text":"另一个主机"}'],
        global.key: ['{"id":"n3","text":"旧全局"}'],
        'draft': '草稿文本',
      });
      final store = ThreadNotesStore.shared;
      await store.add(global.key, '草稿文本');
      final all = await store.listAll();
      expect(all.keys, unorderedEquals([first.key, second.key, global.key]));
      expect(all[first.key]!.single.text, '离线记录');
      expect(all[second.key]!.single.text, '另一个主机');
      expect(all[global.key]!.map((n) => n.text), ['草稿文本', '旧全局']);
      expect(
        (await SharedPreferences.getInstance()).getString('draft'),
        '草稿文本',
      );
    },
  );

  test(
    'concurrent writes from both entry points do not overwrite notes',
    () async {
      SharedPreferences.setMockInitialValues({});
      final a = ThreadNotesStore.shared;
      final b = ThreadNotesStore();
      final key = NoteScope.thread('126', 'test').key;
      final notes = await Future.wait([
        for (int i = 0; i < 32; i++) (i.isEven ? a : b).add(key, '内容$i'),
      ]);
      await Future.wait([
        a.update(key, notes.first!.id, '已改'),
        b.remove(key, notes.last!.id),
      ]);
      final rows = await a.list(key);
      expect(rows.length, 31);
      expect(rows.last.text, '已改');
      expect(rows.first.text, '内容30');
    },
  );

  test('corrupt or unknown data is not erased on successful edits', () async {
    const key = ThreadNotesStore.globalKey;
    const other = 'vibe_notes_old_unknown';
    SharedPreferences.setMockInitialValues({
      key: ['bad json', '{"id":"a","text":"旧值","futureField":true}', '[]'],
      other: 42,
    });
    final store = ThreadNotesStore();
    expect((await store.listAll()).keys, [key]);
    await expectLater(store.add(other, '新值'), throwsStateError);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt(other), 42);
    await store.update(key, 'a', '新值');
    final row = jsonDecode(prefs.getStringList(key)![1]);
    expect(row['futureField'], isTrue);
    expect(row['text'], '新值');
    await store.remove(key, 'a');
    expect(prefs.getStringList(key), ['bad json', '[]']);
    await expectLater(store.update(key, 'a', '不存在'), throwsStateError);
    expect(await store.add(key, '仍可继续'), isNotNull);
    expect((await store.list(key)).single.text, '仍可继续');
  });

  test(
    'ThreadNotesStore supports per-thread add, list, update, and remove',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = ThreadNotesStore();
      final k1 = ThreadNotesStore.storageKey('h1', 't3:a');
      final k2 = ThreadNotesStore.storageKey('h1', 't3:b');

      final n1 = await store.add(k1, '第一条笔记');
      expect(n1, isNotNull);
      await store.add(k1, '第二条笔记');
      await store.add(k2, '其他会话笔记');

      final list1 = await store.list(k1);
      expect(list1.map((n) => n.text).toList(), ['第二条笔记', '第一条笔记']);
      expect((await store.list(k2)).length, 1);

      await store.update(k1, n1!.id, '第一条已编辑');
      final updated = await store.list(k1);
      expect(updated.firstWhere((n) => n.id == n1.id).text, '第一条已编辑');

      await store.remove(k1, n1.id);
      final afterDelete = await store.list(k1);
      expect(afterDelete.length, 1);
      expect(afterDelete.first.text, '第二条笔记');

      await store.add(ThreadNotesStore.globalKey, '全局灵感点子');
      final all = await store.listAll();
      expect(all.containsKey(ThreadNotesStore.globalKey), isTrue);
      expect(all[ThreadNotesStore.globalKey]!.first.text, '全局灵感点子');
      expect(all.containsKey(k1), isTrue);
      expect(all.containsKey(k2), isTrue);
    },
  );

  test(
    'favorites persist separately from notes and preserve source anchor fields',
    () async {
      SharedPreferences.setMockInitialValues({});
      final notes = ThreadNotesStore.shared;
      final favs = ThreadNotesStore.favorites;
      final noteScope = NoteScope.thread('h1', 't3:abc');
      final favScope = NoteScope.thread('h1', 't3:abc', kind: NoteKind.favorite);
      final globalFav = const NoteScope.global(kind: NoteKind.favorite);

      expect(favScope.key, startsWith(ThreadNotesStore.favPrefix));
      expect(NoteScope.fromKey(globalFav.key, []).kind, NoteKind.favorite);
      expect(NoteScope.fromKey(globalFav.key, []).isGlobal, isTrue);
      final projFav = NoteScope.project('h1', 'proj1', kind: NoteKind.favorite);
      final machFav = NoteScope.machine('h1', kind: NoteKind.favorite);
      expect(NoteScope.fromKey(projFav.key, []), projFav);
      expect(NoteScope.fromKey(machFav.key, []), machFav);
      expect(NoteScope.fromKey(favScope.key, ['h1']).kind, NoteKind.favorite);

      var noteChanges = 0;
      var favChanges = 0;
      void onNote() => noteChanges++;
      void onFav() => favChanges++;
      notes.changes.addListener(onNote);
      favs.changes.addListener(onFav);
      addTearDown(() {
        notes.changes.removeListener(onNote);
        favs.changes.removeListener(onFav);
      });

      final created = (await favs.add(
        favScope.key,
        '关键结论',
        sourceItemId: 'msg-42',
        sourceExcerpt: '这里是一段重点内容',
        sourceOrdinal: 17,
        sourceCreatedAt: 1735555555,
        sourceRole: 'assistant',
      ))!;
      expect(created.hasSource, isTrue);
      expect(created.sourceItemId, 'msg-42');
      expect(created.sourceExcerpt, '这里是一段重点内容');
      expect(created.sourceOrdinal, 17);
      expect(created.sourceCreatedAt, 1735555555);
      expect(created.sourceRole, 'assistant');
      expect(favChanges, 1);
      expect(noteChanges, 0);
      expect(await notes.list(noteScope.key), isEmpty);
      expect((await favs.list(favScope.key)).single.sourceItemId, 'msg-42');
      expect((await notes.listAll()).keys, isNot(contains(favScope.key)));
      expect((await favs.listAll()).keys, contains(favScope.key));
    },
  );
}
