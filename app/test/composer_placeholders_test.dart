import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/widgets/composer_placeholders.dart';

void main() {
  test('formats quote, image, and file placeholder tokens compactly', () {
    expect(formatQuotePlaceholder(1), '[引用 1]');
    expect(formatImagePlaceholder(2), '[图片 2]');
    expect(formatFilePlaceholder(1, 'spec.pdf'), '[附件 1: spec.pdf]');
    expect(formatFilePlaceholder(3, '   '), '[附件 3]');
    final longName = formatFilePlaceholder(1, 'very_long_report_document_final.pdf');
    expect(longName.startsWith('[附件 1: '), isTrue);
    expect(longName.endsWith('.pdf]'), isTrue);
    expect(longName.length, lessThanOrEqualTo(28));
  });

  test('inserts tokens cleanly at cursor and collapses spaces on removal', () {
    const initial = TextEditingValue(
      text: '先看这里',
      selection: TextSelection.collapsed(offset: 2),
    );
    final inserted = insertPlaceholderTokens(initial, [formatQuotePlaceholder(1)]);
    expect(inserted.text, '先看 [引用 1] 这里');

    final withImg = insertPlaceholderTokens(inserted, [
      formatImagePlaceholder(1),
      formatFilePlaceholder(1, 'a.txt'),
    ]);
    expect(withImg.text, '先看 [引用 1] [图片 1] [附件 1: a.txt] 这里');

    final afterQuoteRemove = removeAndRenumberQuoteToken(withImg, 1);
    expect(afterQuoteRemove.text, '先看 [图片 1] [附件 1: a.txt] 这里');
  });

  test('renumbers quotes, images, and files independently without losing filenames', () {
    const start = TextEditingValue(
      text: '对比 [引用 1] [引用 2] 和 [图片 1] [图片 2] 以及 [附件 1: first.pdf] [附件 2: second.pdf]',
      selection: TextSelection.collapsed(offset: 0),
    );
    final rmQuote = removeAndRenumberQuoteToken(start, 1);
    expect(rmQuote.text, contains('[引用 1]'));
    expect(rmQuote.text, isNot(contains('[引用 2]')));

    final rmImg = removeAndRenumberAttachmentToken(rmQuote, isImage: true, removedNumber: 1);
    expect(rmImg.text, contains('[图片 1]'));
    expect(rmImg.text, isNot(contains('[图片 2]')));

    final rmFile = removeAndRenumberAttachmentToken(rmImg, isImage: false, removedNumber: 1);
    expect(rmFile.text, contains('[附件 1: second.pdf]'));
    expect(rmFile.text, isNot(contains('first.pdf')));
    expect(rmFile.text, isNot(contains('[附件 2')));
  });

  test('stripPlaceholdersIfStandalone clears only placeholder-only sends', () {
    expect(stripPlaceholdersIfStandalone('[图片 1] [附件 1: a.pdf]'), '');
    expect(stripPlaceholdersIfStandalone('  [引用 1]  '), '');
    expect(
      stripPlaceholdersIfStandalone('帮我对比 [图片 1] 和 [引用 1]'),
      '帮我对比 [图片 1] 和 [引用 1]',
    );
  });

  testWidgets('controller highlights quote, image, file, and mention tokens in blue', (tester) async {
    final ctrl = ComposerPlaceholderController(
      text: '看下 [引用 1] 和 [图片 1] 与 [附件 1: doc.md] 以及 @spec \$review',
    )..mentionTokens = ['@spec'];
    addTearDown(ctrl.dispose);

    late TextSpan built;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              built = ctrl.buildTextSpan(
                context: context,
                style: const TextStyle(color: Colors.white, fontSize: 15),
                withComposing: false,
              );
              return Text.rich(built);
            },
          ),
        ),
      ),
    );

    final children = built.children!.whereType<TextSpan>().toList();
    expect(built.toPlainText(), ctrl.text);
    for (final tok in ['[引用 1]', '[图片 1]', '[附件 1: doc.md]', '@spec', '\$review']) {
      final span = children.firstWhere((sp) => sp.text == tok);
      expect(span.style?.color, kComposerPlaceholderBlue);
    }
    final plain = children.firstWhere((sp) => sp.text == '看下 ');
    expect(plain.style?.color, Colors.white);
  });

  testWidgets('controller preserves full length and underline during IME composing', (tester) async {
    final ctrl = ComposerPlaceholderController()
      ..value = const TextEditingValue(
        text: '[图片 1] nihao',
        selection: TextSelection.collapsed(offset: 12),
        composing: TextRange(start: 7, end: 12),
      );
    addTearDown(ctrl.dispose);

    late TextSpan built;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              built = ctrl.buildTextSpan(
                context: context,
                style: const TextStyle(color: Colors.white, fontSize: 15),
                withComposing: true,
              );
              return Text.rich(built);
            },
          ),
        ),
      ),
    );

    expect(built.toPlainText(), ctrl.text);
    final children = built.children!.whereType<TextSpan>().toList();
    expect(children.any((sp) => sp.text == '[图片 1]' && sp.style?.color == kComposerPlaceholderBlue), isTrue);
    expect(children.any((sp) => sp.text == 'nihao' && sp.style?.decoration == TextDecoration.underline), isTrue);
  });
}
