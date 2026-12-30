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
  });
}
