import 'package:vibe_hub/services/thread_notes.dart';
import 'package:vibe_hub/widgets/rich_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: ThemeData.dark(),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: child,
      ),
    ),
  );
}

void main() {
  group('RichMarkdownView Widget Tests', () {
    testWidgets('routes a desktop video embed to the file preview',
        (tester) async {
      String? openedPath;
      await tester.pumpWidget(_wrap(RichMarkdownView(
        data: '![双机位短片](C:/Projects/Example/camera.mp4)',
        onTapLink: (_, href, _) => openedPath = href,
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.text('▶ 双机位短片', findRichText: true));
      expect(openedPath, 'C:/Projects/Example/camera.mp4');
    });

    testWidgets('renders fenced SVG natively and toggles source code view',
        (tester) async {
      const md = '''
评分表盘：
```svg
<svg viewBox="0 0 100 100" xmlns="http://www.w3.org/2000/svg" width="88px" height="88px">
  <circle cx="50" cy="50" r="40" stroke="currentColor" stroke-width="8" fill="none" />
  <text x="50" y="56" font-size="20" text-anchor="middle" fill="currentColor">5.5</text>
</svg>
```
''';
      await tester.pumpWidget(_wrap(const RichMarkdownView(data: md)));
      await tester.pumpAndSettle();

      expect(find.text('SVG 矢量图'), findsOneWidget);
      expect(find.byType(SvgPicture), findsOneWidget);
      expect(find.text('源码'), findsOneWidget);

      // Toggle to source view
      await tester.tap(find.text('源码'));
      await tester.pumpAndSettle();
      expect(find.text('看图形'), findsOneWidget);
      expect(find.byType(SvgPicture), findsNothing);
      expect(find.textContaining('<svg viewBox="0 0 100 100"'), findsOneWidget);

      // Toggle back to visual SVG
      await tester.tap(find.text('看图形'));
      await tester.pumpAndSettle();
      expect(find.byType(SvgPicture), findsOneWidget);
    });

    testWidgets('renders standalone inline <svg> without code fence',
        (tester) async {
      const md =
          '走势示意：\n<svg viewBox="0 0 110 65" width="105px"><path d="M4 58 H106" stroke="currentColor" fill="none"/></svg>\n说明文字。';
      await tester.pumpWidget(_wrap(const RichMarkdownView(data: md)));
      await tester.pumpAndSettle();

      expect(find.byType(SvgPicture), findsOneWidget);
      expect(find.text('SVG 矢量图'), findsOneWidget);
    });

    testWidgets(
        'renders ChatGPT charts_widget_v2 as native chart and toggles data table',
        (tester) async {
      const md =
          '股价走势：\n\uE200genui\uE202{"charts_widget_v2":{"content":{"chartType":"line","xKey":"date","series":[{"dataKey":"price","label":"收盘价","valuePrefix":"\$"},{"dataKey":"ipo","label":"IPO价","valuePrefix":"\$"}],"data":[{"date":"11/19","price":97.17,"ipo":83},{"date":"11/20","price":88.91,"ipo":83},{"date":"11/23","price":87.64,"ipo":83}]}}}\uE201';

      await tester.pumpWidget(_wrap(const RichMarkdownView(data: md)));
      await tester.pumpAndSettle();

      // Legend items visible
      expect(find.text('收盘价'), findsOneWidget);
      expect(find.text('IPO价'), findsOneWidget);
      expect(find.text('数据表'), findsOneWidget);
      expect(find.byType(DataTable), findsNothing);

      // Switch to DataTable
      await tester.tap(find.text('数据表'));
      await tester.pumpAndSettle();
      expect(find.text('图表'), findsOneWidget);
      expect(find.byType(DataTable), findsOneWidget);
      expect(find.text(r'$97.17'), findsOneWidget);
      expect(find.text('11/20'), findsOneWidget);
    });

    testWidgets('renders ChatGPT bar chart without throwing', (tester) async {
      const md =
          '\uE200genui\uE202{"charts_widget_v2":{"content":{"chartType":"bar","xKey":"q","series":[{"dataKey":"rev","label":"营收"}],"data":[{"q":"Q1","rev":120},{"q":"Q2","rev":150}]}}}\uE201';
      await tester.pumpWidget(_wrap(const RichMarkdownView(data: md)));
      await tester.pumpAndSettle();
      expect(find.text('营收'), findsOneWidget);
      expect(find.text('数据表'), findsOneWidget);
    });

    testWidgets(
        'renders ChatGPT Slider fallback as interactive card with scale labels and web button',
        (tester) async {
      bool webOpened = false;
      const md = '''
未来平仓价格

> **Slider**
>
> Current value unavailable.
>
> **Range:** 60 to 220
>
> **Step:** 1
>
> **Scale labels:** 60 — \$60 · 140 — \$140 · 220 — \$220
''';
      await tester.pumpWidget(_wrap(RichMarkdownView(
        data: md,
        onOpenWeb: () => webOpened = true,
      )));
      await tester.pumpAndSettle();

      expect(find.byType(Slider), findsOneWidget);
      expect(find.text('滑块预览：140'), findsOneWidget);
      expect(find.text('范围 60 ~ 220'), findsOneWidget);
      expect(find.text(r'$60'), findsOneWidget);
      expect(find.text(r'$220'), findsOneWidget);
      expect(find.text('网页交互'), findsOneWidget);

      await tester.tap(find.text('网页交互'));
      await tester.pump();
      expect(webOpened, true);
    });

    testWidgets('handles malformed genui JSON and incomplete Slider gracefully',
        (tester) async {
      const md = '''
Bad chart: \uE200genui\uE202{not valid json}\uE201

> **Slider**
>
> Current value unavailable.
''';
      await tester.pumpWidget(_wrap(const RichMarkdownView(data: md)));
      await tester.pumpAndSettle();

      expect(find.byType(Slider), findsNothing);
      expect(find.byType(DataTable), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('replaces [Input value unavailable] with clean Chinese badge',
        (tester) async {
      const md = '假设年化借券费率 (%)\n\n[Input value unavailable]';
      await tester.pumpWidget(_wrap(const RichMarkdownView(data: md)));
      await tester.pumpAndSettle();

      expect(find.textContaining('Input value unavailable'), findsNothing);
      expect(find.textContaining('交互输入项'), findsOneWidget);
    });

    testWidgets(
        'renders full mixed ChatGPT document (Markdown + SVG + Chart + Slider)',
        (tester) async {
      const md = '''
# 综合分析

```svg
<svg viewBox="0 0 100 100"><circle cx="50" cy="50" r="35" stroke="#d97706" fill="none"/></svg>
```

\uE200genui\uE202{"charts_widget_v2":{"content":{"chartType":"line","xKey":"d","series":[{"dataKey":"v","label":"价格"}],"data":[{"d":"D1","v":10},{"d":"D2","v":12}]}}}\uE201

> **Slider**
> **Range:** 0 to 100
> **Step:** 5

结论完成。
''';
      await tester.pumpWidget(_wrap(const RichMarkdownView(data: md)));
      await tester.pumpAndSettle();

      expect(find.byType(SvgPicture), findsOneWidget);
      expect(find.text('价格'), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('prepareSvgForDarkTheme strips <script> tags and replaces currentColor',
        () {
      const dirty =
          '<svg><script>alert(1)</script><path stroke="currentColor" fill="currentColor"/></svg>';
      final clean = prepareSvgForDarkTheme(dirty);
      expect(clean.contains('<script'), false);
      expect(clean.contains('alert'), false);
      expect(clean.contains('currentColor'), false);
      expect(clean.contains('#F4F4F5'), true);
    });

    testWidgets(
        'fuzz test: 25 randomized mixed markdown/SVG/chart/slider documents never throw',
        (tester) async {
      final seeds = List.generate(25, (i) => i + 1);
      for (final s in seeds) {
        final buf = StringBuffer();
        buf.writeln('## 随机压测文档 #$s');
        if (s % 2 == 0) {
          buf.writeln(
              '```svg\n<svg viewBox="0 0 ${80 + s * 5} ${60 + s * 3}"><rect x="2" y="2" width="40" height="20" stroke="currentColor" fill="none"/></svg>\n```');
        }
        if (s % 3 == 0) {
          final pts = List.generate(
            (s % 7) + 1,
            (j) => '{"x":"D$j","v":${(j - 2) * s * 1.5}}',
          ).join(',');
          final chartType = s % 2 == 0 ? 'bar' : 'line';
          buf.writeln(
              '\uE200genui\uE202{"charts_widget_v2":{"content":{"chartType":"$chartType","xKey":"x","series":[{"dataKey":"v","label":"指标$s"}],"data":[$pts]}}}\uE201');
        }
        if (s % 4 == 0) {
          buf.writeln(
              '> **Slider**\n>\n> Current value unavailable.\n>\n> **Range:** ${-s * 10} to ${s * 20}\n>\n> **Step:** ${(s % 5) + 1}');
        }
        buf.writeln(
            '公式：\\(\\frac{100}{x} \\approx $s\\) [Input value unavailable]');

        await tester
            .pumpWidget(_wrap(RichMarkdownView(data: buf.toString())));
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'Failed on fuzz seed $s');
      }
    });

    test('strips codex-annotation tokens and SYSTEM_MESSAGE envelopes while preserving prose', () {
      const ann =
          ':codex-annotation{index="1" id="48e35708-5d32-4e48-a49f-24f2a2bedb1b"}\n\n按你要求已达标。';
      expect(preprocessMarkdownForDisplay(ann), '按你要求已达标。');

      const sys =
          'The following is a <SYSTEM_MESSAGE> not actually sent by the user. It is provided by the system.\n\n'
          '<SYSTEM_MESSAGE>\n[Message] timestamp=2026-12-29T11:00:05Z sender=abc/task-2225 content=truncated';
      expect(preprocessMarkdownForDisplay(sys), '');

      const prose = '如果正文里提到 <SYSTEM_MESSAGE> 标签不要误删</SYSTEM_MESSAGE>';
      expect(preprocessMarkdownForDisplay(prose), prose);
    });

    testWidgets(
      'renders underlined favorite star and note book icons in plain text and markdown and fires tap callback',
      (tester) async {
        final favAnn = ChatInlineAnnotation(
          kind: NoteKind.favorite,
          note: const ThreadNote(
            id: 'f1',
            text: '关键结论',
            createdAt: 1,
            updatedAt: 1,
            sourceItemId: 'm1',
            sourceExcerpt: '关键结论',
          ),
        );
        final noteAnn = ChatInlineAnnotation(
          kind: NoteKind.note,
          note: const ThreadNote(
            id: 'n1',
            text: '补充说明',
            createdAt: 1,
            updatedAt: 1,
            sourceItemId: 'm1',
            sourceExcerpt: '补充说明',
          ),
        );

        final tapped = <String>[];
        await tester.pumpWidget(_wrap(
          AnnotatedPlainText(
            text: '这里是关键结论，还有补充说明。',
            style: const TextStyle(color: Colors.white, fontSize: 15),
            annotations: [favAnn, noteAnn],
            onTapAnnotation: (ann) => tapped.add(ann.id),
          ),
        ));
        await tester.pump();
        expect(find.byIcon(Icons.star_rounded), findsOneWidget);
        expect(find.byIcon(Icons.menu_book_rounded), findsOneWidget);
        await tester.tap(find.byIcon(Icons.star_rounded));
        await tester.tap(find.byIcon(Icons.menu_book_rounded));
        expect(tapped, ['f1', 'n1']);

        tapped.clear();
        const md = '正文里的 **关键结论** 很重要，另外还有 补充说明。\n\n```dart\nfinal x = "关键结论";\n```';
        final injected = injectInlineAnnotations(md, [favAnn, noteAnn]);
        expect(injected.matchedIds, containsAll(['f1', 'n1']));
        expect(injected.markdown, contains('final x = "关键结论";'));

        await tester.pumpWidget(_wrap(
          RichMarkdownView(
            data: md,
            selectable: false,
            annotations: [favAnn, noteAnn],
            onTapAnnotation: (ann) => tapped.add(ann.id),
          ),
        ));
        await tester.pump();
        expect(find.byIcon(Icons.star_rounded), findsOneWidget);
        expect(find.byIcon(Icons.menu_book_rounded), findsOneWidget);
        await tester.tap(find.byIcon(Icons.star_rounded));
        await tester.tap(find.byIcon(Icons.menu_book_rounded));
        expect(tapped, ['f1', 'n1']);
      },
    );

    testWidgets(
      'aligns inline annotations to code-span boundaries and never leaks sentinel glyphs',
      (tester) async {
        const leakChars = ['\uE300', '\uE301', '\uE302'];
        String extractAllText(WidgetTester t) {
          final buf = StringBuffer();
          for (final w in t.allWidgets) {
            if (w is RichText) buf.write(w.text.toPlainText());
          }
          return buf.toString();
        }

        // Exact screenshot case: excerpt starts right after opening backtick of `.202`.
        final annStartInCode = ChatInlineAnnotation(
          kind: NoteKind.favorite,
          note: const ThreadNote(
            id: '1798687050149-1033772804',
            text: '关键匹配',
            createdAt: 1,
            updatedAt: 1,
            sourceItemId: 'm1',
            sourceExcerpt: '.202 匹配到实例 948ab10e...。临时测试脚本只输出样本编号、耗时和结果类型。',
          ),
        );
        const md1 =
            '`.202` 匹配到实例 `948ab10e...`。临时测试脚本只输出样本编号、耗时和结果类型。';
        final res1 = injectInlineAnnotations(md1, [annStartInCode]);
        expect(res1.matchedIds, contains('1798687050149-1033772804'));
        expect(res1.markdown, startsWith('\uE300'));
        await tester.pumpWidget(_wrap(RichMarkdownView(
          data: md1,
          selectable: false,
          annotations: [annStartInCode],
        )));
        await tester.pump();
        final rendered1 = extractAllText(tester);
        for (final c in leakChars) {
          expect(rendered1.contains(c), isFalse, reason: 'leaked sentinel $c');
        }
        expect(find.byIcon(Icons.star_rounded), findsOneWidget);

        // Partial slice strictly inside a longer code span wraps externally and
        // highlights only the inner substring without leaking sentinel glyphs.
        final annInnerCode = ChatInlineAnnotation(
          kind: NoteKind.note,
          note: const ThreadNote(
            id: 'n-inner',
            text: 'IP 后缀',
            createdAt: 1,
            updatedAt: 1,
            sourceItemId: 'm1',
            sourceExcerpt: '.202',
          ),
        );
        const md2 = '地址是 `10.1.0.202` 结束。';
        final res2 = injectInlineAnnotations(md2, [annInnerCode]);
        expect(res2.matchedIds, contains('n-inner'));
        expect(res2.markdown, contains('\uE300'));
        await tester.pumpWidget(_wrap(RichMarkdownView(
          data: md2,
          selectable: false,
          annotations: [annInnerCode],
        )));
        await tester.pump();
        final rendered2 = extractAllText(tester);
        for (final c in leakChars) {
          expect(rendered2.contains(c), isFalse, reason: 'leaked sentinel $c');
        }
        expect(find.byIcon(Icons.menu_book_rounded), findsOneWidget);
        expect(
          tester.allWidgets.whereType<RichText>().any((w) {
            final spans = <TextSpan>[];
            w.text.visitChildren((s) {
              if (s is TextSpan) spans.add(s);
              return true;
            });
            return spans.any((s) =>
                s.text == '.202' &&
                s.style?.decoration == TextDecoration.underline &&
                (s.style?.decorationThickness ?? 0) >= 2.5 &&
                s.style?.backgroundColor != null);
          }),
          isTrue,
          reason: 'inner code target must have vivid underline + background tint',
        );

        // Full inner content of a code span expands to wrap the backticks cleanly.
        final annWholeCode = ChatInlineAnnotation(
          kind: NoteKind.favorite,
          note: const ThreadNote(
            id: 'f-whole',
            text: '文件名',
            createdAt: 1,
            updatedAt: 1,
            sourceItemId: 'm1',
            sourceExcerpt: 'abc.mjs',
          ),
        );
        const md3 = '修改 `abc.mjs` 即可。';
        final res3 = injectInlineAnnotations(md3, [annWholeCode]);
        expect(res3.matchedIds, contains('f-whole'));
        await tester.pumpWidget(_wrap(RichMarkdownView(
          data: md3,
          selectable: false,
          annotations: [annWholeCode],
        )));
        await tester.pump();
        final rendered3 = extractAllText(tester);
        for (final c in leakChars) {
          expect(rendered3.contains(c), isFalse, reason: 'leaked sentinel $c');
        }
        expect(find.byIcon(Icons.star_rounded), findsOneWidget);

        // Excerpt ending strictly inside a trailing code span expands to closing backtick.
        final annEndInCode = ChatInlineAnnotation(
          kind: NoteKind.note,
          note: const ThreadNote(
            id: 'n-end',
            text: '实例前缀',
            createdAt: 1,
            updatedAt: 1,
            sourceItemId: 'm1',
            sourceExcerpt: '匹配到 948ab',
          ),
        );
        const md4 = '已匹配到 `948ab10e` 完成。';
        final res4 = injectInlineAnnotations(md4, [annEndInCode]);
        expect(res4.matchedIds, contains('n-end'));
        await tester.pumpWidget(_wrap(RichMarkdownView(
          data: md4,
          selectable: false,
          annotations: [annEndInCode],
        )));
        await tester.pump();
        final rendered4 = extractAllText(tester);
        for (final c in leakChars) {
          expect(rendered4.contains(c), isFalse, reason: 'leaked sentinel $c');
        }
        expect(find.byIcon(Icons.menu_book_rounded), findsOneWidget);
      },
    );

    testWidgets(
      'keeps markdown links intact, places star cleanly, and disambiguates using sourceContext',
      (tester) async {
        // Exact screenshot case: partial selection inside a markdown link must
        // NEVER split the link into `rich_markdown_widget_test ★ .dart`.
        final annLinkPart = ChatInlineAnnotation(
          kind: NoteKind.favorite,
          note: const ThreadNote(
            id: 'f-link',
            text: '测试文件',
            createdAt: 1,
            updatedAt: 1,
            sourceItemId: 'm1',
            sourceExcerpt: 'rich_markdown_widget_test',
          ),
        );
        const mdLink =
            '在 [rich_markdown_widget_test.dart](file:///tmp/rich_markdown_widget_test.dart) 新增回归测试。';
        final resLink = injectInlineAnnotations(mdLink, [annLinkPart]);
        expect(resLink.matchedIds, contains('f-link'));
        // Marker must wrap the full link externally, not sit inside `[ ... ]`.
        expect(
          resLink.markdown,
          contains('\uE300f-link\uE302f\uE3021\uE302[rich_markdown_widget_test.dart](file:///tmp/rich_markdown_widget_test.dart)\uE301'),
        );
        await tester.pumpWidget(_wrap(RichMarkdownView(
          data: mdLink,
          selectable: false,
          annotations: [annLinkPart],
        )));
        await tester.pump();
        expect(find.byIcon(Icons.star_rounded), findsOneWidget);
        // Star WidgetSpan must be right after the FULL `rich_markdown_widget_test.dart`
        // label, never between `test` and `.dart`.
        final allPlain = tester.allWidgets
            .whereType<RichText>()
            .map((w) => w.text.toPlainText())
            .toList();
        expect(
          allPlain.any((t) => t.contains('rich_markdown_widget_test.dart')),
          isTrue,
          reason: 'plain texts were: $allPlain',
        );
        final linkRich = tester.allWidgets.whereType<RichText>().firstWhere(
          (w) => w.text.toPlainText().contains('rich_markdown_widget_test.dart'),
        );
        final renderedLinkPlain = linkRich.text.toPlainText();
        expect(
          renderedLinkPlain,
          contains('rich_markdown_widget_test.dart\uFFFC 新增回归测试。'),
          reason: 'allPlain=$allPlain',
        );
        expect(
          tester.allWidgets.whereType<RichText>().any((w) {
            final spans = <TextSpan>[];
            w.text.visitChildren((s) {
              if (s is TextSpan) spans.add(s);
              return true;
            });
            return spans.any((s) =>
                s.text == 'rich_markdown_widget_test' &&
                s.style?.decoration == TextDecoration.underline &&
                (s.style?.decorationThickness ?? 0) >= 2.5 &&
                s.style?.backgroundColor != null);
          }),
          isTrue,
          reason: 'annotated link target must render vivid underline + tint',
        );

        // Multi-token inline code span: icon must sit right after the matched token,
        // NOT after trailing flags/commands.
        final annCodeTok = ChatInlineAnnotation(
          kind: NoteKind.favorite,
          note: const ThreadNote(
            id: 'f-tok',
            text: '目标文件',
            createdAt: 1,
            updatedAt: 1,
            sourceItemId: 'm1',
            sourceExcerpt: 'rich_markdown_widget_test.dart',
            sourceContext: 'activity_usage.test.mjs rich_markdown_widget_test.dart: 14/14 通过',
          ),
        );
        const mdDup =
            '在 [rich_markdown_widget_test.dart](file:///tmp/a.dart) 新增回归测试。\n\n'
            '验证结果：\n'
            '- `node --test bridge/test/activity_usage.test.mjs rich_markdown_widget_test.dart --reporter=dot`: 14/14 通过';
        final resDup = injectInlineAnnotations(mdDup, [annCodeTok]);
        expect(resDup.matchedIds, contains('f-tok'));
        // Must pick the second line (matching sourceContext), NOT the first link line!
        final lines = resDup.markdown.split('\n');
        expect(lines.first.contains('\uE300'), isFalse,
            reason: 'must not match the prose link when sourceContext points to 验证结果');
        expect(lines.last.contains('\uE300'), isTrue);
        await tester.pumpWidget(_wrap(RichMarkdownView(
          data: mdDup,
          selectable: false,
          annotations: [annCodeTok],
        )));
        await tester.pump();
        final codeRich = tester.allWidgets.whereType<RichText>().firstWhere(
          (w) => w.text.toPlainText().contains('--reporter=dot'),
        );
        final codeSpans = <InlineSpan>[];
        codeRich.text.visitChildren((s) {
          if (s is TextSpan || s is WidgetSpan) codeSpans.add(s);
          return true;
        });
        final iconIdx = codeSpans.indexWhere((s) => s is WidgetSpan);
        expect(iconIdx, greaterThan(0));
        expect((codeSpans[iconIdx - 1] as TextSpan).text, 'rich_markdown_widget_test.dart');
        expect((codeSpans[iconIdx + 1] as TextSpan).text, contains('--reporter=dot'));

        // Fenced code block disambiguation via sourceContext: prose mention must be skipped.
        final annFence = ChatInlineAnnotation(
          kind: NoteKind.note,
          note: const ThreadNote(
            id: 'n-fence',
            text: '代码块里的测试',
            createdAt: 1,
            updatedAt: 1,
            sourceItemId: 'm1',
            sourceExcerpt: 'rich_markdown_widget_test.dart',
            sourceContext: 'flutter test test/rich_markdown_widget_test.dart --no-pub',
          ),
        );
        const mdFence =
            '先改 rich_markdown_widget_test.dart。\n\n'
            '```sh\nflutter test test/rich_markdown_widget_test.dart --no-pub\n```';
        final resFence = injectInlineAnnotations(mdFence, [annFence]);
        expect(resFence.matchedIds, isEmpty,
            reason: 'prose match must yield to fenced code block when sourceContext matches the code block');
      },
    );

    testWidgets(
      'matches cross-block flattened note excerpts while preserving ordered list markers',
      (tester) async {
        const md =
            '### 改为稳妥方案（不 OOM，同样达标「1.4 MP + 16.5s」）\n\n'
            '因为 `124` 帧（~5.2s）已经实测零 OOM 稳跑：\n\n'
            '1. 先跑第 1 段（5.2s）完整两阶段：`544×992` 一采 →**896×1632 (1.4 MP) 3D Latent 放大二采**（`euler` 6 步）';
        final noteAnn = ChatInlineAnnotation(
          kind: NoteKind.note,
          note: const ThreadNote(
            id: 'n-cross',
            text: '稳妥方案',
            createdAt: 1,
            updatedAt: 1,
            sourceItemId: 'm1',
            sourceExcerpt:
                '为稳妥方案（不 OOM，同样达标「1.4 MP + 16.5s」）因为 124 帧（~5.2s）已经实测零 OOM 稳跑：1.先跑第 1 段（5.2s）完整两阶段：544×992 一采 →896×1632 (1.4 MP) 3D Latent 放大二采（euler 6',
          ),
        );
        final res = injectInlineAnnotations(md, [noteAnn]);
        expect(res.matchedIds, contains('n-cross'));
        final outLines = res.markdown.split('\n');
        expect(outLines.last.startsWith('1. \uE300'), isTrue,
            reason: 'ordered list marker must stay outside the sentinel token');

        await tester.pumpWidget(_wrap(RichMarkdownView(
          data: md,
          selectable: false,
          annotations: [noteAnn],
        )));
        await tester.pump();
        expect(find.byIcon(Icons.menu_book_rounded), findsOneWidget);
        for (final w in tester.allWidgets.whereType<RichText>()) {
          final plain = w.text.toPlainText();
          expect(plain.contains('\uE300'), isFalse);
          expect(plain.contains('\uE301'), isFalse);
          expect(plain.contains('\uE302'), isFalse);
        }
      },
    );
  });
}
