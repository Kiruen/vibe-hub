import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/services/attachment_drafts.dart';

void main() {
  late Directory root;
  AttachmentDrafts open() => AttachmentDrafts(root: root.path);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('vh-draft-');
  });
  tearDown(() => root.deleteSync(recursive: true));
  const a = PendingAttachment(
    kind: 'image',
    name: 'same.png',
    mime: 'image/png',
    bytes: [1, 2],
  );
  const b = PendingAttachment(
    kind: 'image',
    name: 'same.png',
    mime: 'image/png',
    bytes: [3, 4],
  );
  const c = PendingAttachment(
    kind: 'file',
    name: 'record.m4a',
    mime: 'audio/mp4',
    bytes: [5],
  );
  test(
    'restart retains bytes, MIME and selection order without crossing hosts',
    () async {
      await open().save('a:chat', [a, b, c]);
      final items = await open().load('a:chat');
      expect(items.map((e) => e.bytes), [a.bytes, b.bytes, c.bytes]);
      expect(items.last.mime, c.mime);
      expect(await open().load('b:chat'), isEmpty);
    },
  );
  test('moving a draft keeps its files and never replaces another draft', () async {
    final store = open();
    await store.save('source', [a, c]);
    await store.save('occupied', [b]);
    await expectLater(store.move('source', 'occupied'), throwsA(isA<FileSystemException>()));
    await store.move('source', 'target');
    expect(await open().load('source'), isEmpty);
    expect((await open().load('occupied')).single.bytes, b.bytes);
    expect((await open().load('target')).map((item) => item.bytes), [a.bytes, c.bytes]);
    expect(root.listSync(), hasLength(3));
  });
  test('rapid remove and clear delete obsolete files', () async {
    final store = open();
    await Future.wait([
      store.save('thread', [a, b]),
      store.save('thread', [b]),
    ]);
    expect(root.listSync(), hasLength(1));
    expect((await open().load('thread')).single.bytes, b.bytes);
    await store.save('thread', []);
    expect(await open().load('thread'), isEmpty);
    expect(root.listSync(), isEmpty);
  });
  test('a missing file leaves other selections intact', () async {
    await open().save('k', [a, c]);
    root.listSync().first.deleteSync();
    expect(await open().load('k'), hasLength(1));
  });
}
