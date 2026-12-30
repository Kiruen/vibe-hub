import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/widgets/chat_quotes.dart';

void main() {
  testWidgets('draft cards overlap in one compact row and open for editing', (
    tester,
  ) async {
    final quotes = <DraftQuote>[
      (author: '助手', text: '第一段原文'),
      (author: '我', text: '第二段原文'),
      (author: '助手', text: '第三段原文'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 300,
              child: StatefulBuilder(
                builder: (context, refresh) => DraftQuoteStack(
                  quotes: quotes,
                  onEdit: (quote) async {
                    refresh(() {
                      quotes[quotes.indexOf(quote)] = (
                        author: quote.author,
                        text: '已编辑',
                      );
                    });
                  },
                  onRemove: (quote) => refresh(() => quotes.remove(quote)),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final stack = find.byType(DraftQuoteStack);
    final front = tester.getRect(
      find.byKey(const ValueKey('quote-stack-front')),
    );
    for (var layer = 1; layer <= 2; layer++) {
      final back = tester.getRect(find.byKey(ValueKey('quote-layer-$layer')));
      expect(back.overlaps(front), isTrue);
      expect(back.bottom, greaterThan(front.bottom));
    }
    expect(tester.getSize(stack).height, lessThanOrEqualTo(48));
    expect(find.text('第二段原文'), findsNothing);

    await tester.tap(find.text('3 条'));
    await tester.pumpAndSettle();
    expect(find.text('引用 · 3 条'), findsOneWidget);
    await tester.tap(find.text('第二段原文'));
    await tester.pumpAndSettle();
    expect(find.text('已编辑'), findsOneWidget);

    await tester.tap(find.byTooltip('移除引用 2'));
    await tester.pumpAndSettle();
    expect(find.text('已编辑'), findsNothing);
    expect(find.text('引用 2 · 助手'), findsOneWidget);
    await tester.tapAt(const Offset(100, 100));
    await tester.pumpAndSettle();
    expect(find.text('2 条'), findsOneWidget);
    expect(tester.getSize(stack).height, lessThanOrEqualTo(48));
  });

  testWidgets('each numbered placeholder opens its own full quote', (
    tester,
  ) async {
    final message = ChatItem.fromJson({
      'kind': 'user',
      'text':
          '<quoted_message>\n第一段\n完整原文\n</quoted_message>\n\n'
          '<quoted_message>\n第二段\n完整原文\n</quoted_message>\n\n请继续',
    });
    String? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 240,
            child: Column(
              children: [
                Text(message.text),
                for (final (index, quote) in message.annotations.indexed)
                  SentQuotePlaceholder(
                    number: index + 1,
                    text: quote,
                    onTap: () => opened = quote,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.text('请继续'), findsOneWidget);
    await tester.tap(find.text('引用 2'));
    expect(opened, '第二段\n完整原文');
    await tester.tap(find.text('引用 1'));
    expect(opened, '第一段\n完整原文');
  });

  test('equal excerpts keep both reference positions after history sync', () {
    final message = ChatItem.fromJson({
      'kind': 'user',
      'annotations': ['同样的原文'],
      'text':
          '<quoted_message>同样的原文</quoted_message>\n'
          '<quoted_message>同样的原文</quoted_message>',
    });
    expect(message.text, isEmpty);
    expect(message.annotations, ['同样的原文', '同样的原文']);
  });
}
