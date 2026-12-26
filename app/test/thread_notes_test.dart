import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/services/thread_notes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ThreadNotesStore supports per-thread add, list, update, and remove', () async {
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
  });
}
