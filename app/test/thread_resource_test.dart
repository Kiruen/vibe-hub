import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/models/thread_resources.dart';
import 'package:vibe_hub/models/preview_path.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/widgets/resource_source_flash.dart';
import 'package:vibe_hub/widgets/rich_markdown.dart';
import 'package:vibe_hub/widgets/thread_resource_tab.dart';
import 'package:vibe_hub/widgets/thread_resource_thumbnail.dart';

void main() {
  test('Windows aliases merge with exact latest time and source', () {
    final now = DateTime(2026, 12, 31, 15, 30, 7).millisecondsSinceEpoch;
    final index = ResourceIndex()
      ..add(
        r'C:\sample\clip one.mp4',
        itemId: 'old',
        createdAt: now ~/ 1000 - 1,
      )
      ..add(
        'file:///C:/sample/clip%20one.mp4',
        itemId: 'latest',
        createdAt: now,
      )
      ..add('/C:/sample/clip%20one.mp4', createdAt: now ~/ 1000 - 2);
    final r = index.entries.values.single;
    expect(r.itemId, 'latest');
    expect(r.name, 'clip one.mp4');
    expect(r.target, 'C:/sample/clip one.mp4');
    expect(r.timeLabel, '2026-12-31 15:30:07');
    expect(r.matches('15:30'), isTrue);
    expect(r.type, ResourceType.media);
    final seconds = ResourceIndex()..add('/tmp/test', createdAt: now ~/ 1000);
    expect(seconds.entries.values.single.timeLabel, r.timeLabel);
  });
  test('preview keeps web links intact and normalizes local links', () {
    expect(previewPath('/C:/demo/video.mp4'), 'C:/demo/video.mp4');
    expect(previewPath('file:///tmp/a%20b.txt#L22'), '/tmp/a b.txt');
    expect(
      previewPath('https://example.org/a%20b#L22'),
      'https://example.org/a%20b#L22',
    );
    expect(previewPath('/tmp/100%.txt'), '/tmp/100%.txt');
    expect(previewPath(r'C:\src\a.dart:11:3'), 'C:/src/a.dart');
  });
  test('PowerShell conversions are not files; true paths still work', () {
    final index = ResourceIndex()
      ..scan([
        const ChatItem(
          id: 'cmd',
          kind: 'tool',
          status: 'completed',
          text:
              r'[int]($img.Width * 0.22) [int]($img.Height * 0.08) [double](0.52) [int](42) [string]($img.Width) [guide](docs/readme.md) [clip](/C:/demo/a.mp4)',
        ),
      ]);
    expect(index.entries.values.map((r) => r.name), ['guide', 'clip']);
  });
  const item = ChatItem(
    id: 'new',
    kind: 'assistant',
    status: 'completed',
    text:
        '[报告](https://example.org/a_(b))，https://example.org/a_(b)。 [会话](thread://abc) [图表](t3-html://id) [拒绝](javascript:bad) ![影片](</tmp/my movie.mp4>)',
    attachments: [
      ChatAttachment(kind: 'image', name: '图.png', path: '/tmp/image.png'),
    ],
    annotations: ['mailto:user@example.org'],
    detail: r'C:\src\hello.dart',
  );
  test(
    'indexes messages, tool output, quotes and attachments with latest source',
    () {
      final index = ResourceIndex()
        ..scan([item])
        ..scan([
          const ChatItem(
            id: 'old',
            kind: 'tool',
            status: 'completed',
            text: '[旧标题](https://example.org/a_(b))',
          ),
        ], before: 9);
      expect(index.entries.length, 7);
      expect(
        index.entries.values.map((e) => e.type).toSet(),
        ResourceType.values.toSet(),
      );
      final link = index.entries['https://example.org/a_(b)']!;
      expect(link.itemId, 'new');
      expect(link.matches('旧标题'), isTrue);
      expect(index.entries.containsKey('/tmp/my movie.mp4'), isTrue);
    },
  );
  testWidgets('multi-select, search, retry and jump to older source', (
    tester,
  ) async {
    var calls = 0;
    ThreadResource? chosen;
    final client = CodexClient();
    addTearDown(client.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ThreadResourceTab(
            client: client,
            hostId: 'offline-test',
            current: () => (items: [item], more: true, before: 12),
            older: (before) async {
              calls++;
              if (calls == 1) throw StateError('offline');
              return {
                'items': [
                  {
                    'id': 'old',
                    'kind': 'assistant',
                    'text': '[参考](https://example.org/guide)',
                  },
                ],
                'more': false,
              };
            },
            related: const [],
            revision: 0,
            open: (r) => chosen = r,
            locate: (r) => chosen = r,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('部分历史未加载'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('网址 2'));
    await tester.pumpAndSettle();
    expect(find.text('图.png'), findsNothing);
    await tester.tap(find.text('图片 1'));
    await tester.pumpAndSettle();
    expect(find.text('图.png'), findsOneWidget);
    expect(find.byType(ThreadResourceThumbnail), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'GUIDE');
    await tester.pumpAndSettle();
    await tester.tap(find.text('参考'));
    expect(chosen?.target, 'https://example.org/guide');
    await tester.tap(find.byTooltip('定位原文'));
    expect(chosen?.before, 12);
    expect(chosen?.itemId, 'old');
    expect(calls, 2);
  });

  testWidgets(
    'resource jump reveals only the matching link and clears each flash',
    (tester) async {
      const text =
          '[下载](/tmp/other.txt)\n\n'
          '[下载](/tmp/selected.txt)\n\n';
      final index = ResourceIndex()
        ..scan(const [
          ChatItem(
            id: 'long',
            kind: 'assistant',
            status: 'completed',
            text: text,
          ),
        ]);
      final resource = index.entries['/tmp/selected.txt']!;
      final controller = ScrollController();
      addTearDown(controller.dispose);
      String? opened;
      Future<void> jump(int visit) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              controller: controller,
              reverse: true,
              children: [
                ResourceSourceFlash(
                  key: ValueKey(visit),
                  resource: resource,
                  child: RichMarkdownView(
                    data: '$text${List.filled(45, '正文段落').join('\n\n')}',
                    sourceResource: resource,
                    onTapLink: (_, href, _) => opened = href,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      for (final visit in [1, 2]) {
        controller.positions.isNotEmpty ? controller.jumpTo(0) : null;
        await jump(visit);
        await tester.pump(const Duration(milliseconds: 200));
        final marker = find.byType(ResourceSourceMarker);
        expect(marker, findsOneWidget);
        expect(tester.getCenter(marker).dy, inInclusiveRange(0, 600));
        expect(controller.offset, greaterThan(0));
        final flash = find.descendant(
          of: find.byType(ResourceSourceFlash),
          matching: find.byWidgetPredicate(
            (w) =>
                w is CustomPaint &&
                w.painter.runtimeType.toString() == '_FlashPainter',
          ),
        );
        expect(flash, findsOneWidget);
        await tester.tap(marker);
        expect(opened, '/tmp/selected.txt');
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        expect(flash, findsNothing);
      }
    },
  );
}
