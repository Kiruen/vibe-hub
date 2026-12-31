import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/models/thread_resources.dart';
import 'package:vibe_hub/widgets/thread_resource_tab.dart';

void main() {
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
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ThreadResourceTab(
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
    await tester.enterText(find.byType(TextField), 'GUIDE');
    await tester.pumpAndSettle();
    await tester.tap(find.text('参考'));
    expect(chosen?.target, 'https://example.org/guide');
    await tester.tap(find.byTooltip('定位原消息'));
    expect(chosen?.before, 12);
    expect(chosen?.itemId, 'old');
    expect(calls, 2);
  });
}
