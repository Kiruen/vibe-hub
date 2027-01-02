import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/services/attachment_drafts.dart';
import 'package:vibe_hub/widgets/recent_photos.dart';

// 1x1 transparent PNG
final _png1x1 = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mediaChannel, (call) async {
      if (call.method == 'thumb') return _png1x1;
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mediaChannel, null);
  });

  test('SniffedMediaStore accumulates incrementally and deduplicates', () async {
    var clock = DateTime.fromMillisecondsSinceEpoch(1_798_867_200 * 1000);
    final calls = <Map<String, int>>[];
    final batches = <SniffedMediaBatch>[
      const SniffedMediaBatch(
        maxId: 10,
        items: [
          {'id': 10, 'name': 'Screenshot_1.jpg', 'time': 1798867190, 'mime': 'image/jpeg', 'shot': true, 'source': 'screenshot'},
        ],
      ),
      const SniffedMediaBatch(
        maxId: 12,
        items: [
          // Duplicate id=10 returned by overlap window
          {'id': 10, 'name': 'Screenshot_1.jpg', 'time': 1798867190, 'mime': 'image/jpeg', 'shot': true, 'source': 'screenshot'},
          {'id': 12, 'name': 'mmexport_12.jpg', 'time': 1798867210, 'mime': 'image/jpeg', 'shot': false, 'source': 'saved'},
        ],
      ),
    ];
    final store = SniffedMediaStore(
      now: () => clock,
      loader: ({required int sinceSec, required int afterId, required int limit}) async {
        calls.add({'since': sinceSec, 'afterId': afterId, 'limit': limit});
        return batches.removeAt(0);
      },
    );

    await store.refresh();
    expect(calls[0]['afterId'], 0);
    expect(calls[0]['since'], 1_798_867_200 - 120);
    expect(store.items.map((e) => e['id']).toList(), [10]);

    clock = clock.add(const Duration(seconds: 20));
    await store.refresh();
    expect(calls[1]['afterId'], 10);
    expect(calls[1]['since'], 1_798_867_200 - 5);
    expect(store.items.map((e) => e['id']).toList(), [12, 10]);

    store.dismissIds([10]);
    expect(store.items.map((e) => e['id']).toList(), [12]);
  });

  testWidgets('single saved WeChat image attaches directly on tap', (tester) async {
    final store = SniffedMediaStore(
      loader: ({required int sinceSec, required int afterId, required int limit}) async =>
          const SniffedMediaBatch(
        maxId: 5,
        items: [
          {'id': 5, 'name': 'mmexport_wx.jpg', 'time': 100, 'mime': 'image/jpeg', 'shot': false, 'source': 'saved'},
        ],
      ),
    );
    await store.refresh();
    final attached = <List<Map>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ScreenshotSuggestion(
            store: store,
            onSelect: attached.add,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('刚刚保存'), findsOneWidget);

    await tester.tap(find.text('刚刚保存'));
    await tester.pump();
    expect(attached.length, 1);
    expect(attached.single.single['id'], 5);
    expect(store.items, isEmpty);
  });

  testWidgets('multiple accumulated images open picker and attach only selected subset',
      (tester) async {
    final store = SniffedMediaStore(
      loader: ({required int sinceSec, required int afterId, required int limit}) async =>
          const SniffedMediaBatch(
        maxId: 3,
        items: [
          {'id': 3, 'name': 'mmexport_wx.jpg', 'time': 300, 'mime': 'image/jpeg', 'shot': false, 'source': 'saved'},
          {'id': 2, 'name': 'Screenshot_2.jpg', 'time': 200, 'mime': 'image/jpeg', 'shot': true, 'source': 'screenshot'},
          {'id': 1, 'name': 'Screenshot_1.jpg', 'time': 100, 'mime': 'image/jpeg', 'shot': true, 'source': 'screenshot'},
        ],
      ),
    );
    await store.refresh();
    final attached = <List<Map>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ScreenshotSuggestion(
            store: store,
            remainingSlots: 2,
            onSelect: attached.add,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('新图片 · 3 张'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);

    await tester.tap(find.text('新图片 · 3 张'));
    await tester.pumpAndSettle();
    expect(find.text('已嗅探到 3 张新图片'), findsOneWidget);

    // Select id=3 (saved) and id=1 (screenshot); id=2 stays unselected.
    await tester.tap(find.byKey(const ValueKey(('sniff-item', 3))));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey(('sniff-item', 1))));
    await tester.pump();
    // Respect remainingSlots=2: tapping id=2 should not exceed 2.
    await tester.tap(find.byKey(const ValueKey(('sniff-item', 2))));
    await tester.pump();
    expect(find.text('加入附件 (2/2)'), findsOneWidget);

    await tester.tap(find.text('加入附件 (2/2)'));
    await tester.pumpAndSettle();
    expect(attached.length, 1);
    expect(attached.single.map((e) => e['id']).toList(), [3, 1]);
    // Unselected item remains accumulated for later.
    expect(store.items.map((e) => e['id']).toList(), [2]);
    expect(find.text('刚刚截图'), findsOneWidget);
  });
}
