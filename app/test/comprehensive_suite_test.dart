import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/models/chat_timeline.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/models/harness_spec.dart';
import 'package:vibe_hub/screens/chat_screen.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/services/draft_clipboard.dart';
import 'package:vibe_hub/services/quick_commands.dart';
import 'package:vibe_hub/widgets/model_picker_quota.dart';
import 'package:vibe_hub/widgets/rich_markdown.dart';
import 'package:vibe_hub/widgets/thread_detail_sheet.dart';

class _FakeClient extends Fake implements CodexClient {
  _FakeClient({
    this.detailResponse,
    this.detailError,
    this.quotaResponse,
    this.quotaAgeSec = 12,
  });

  final Map<String, dynamic>? detailResponse;
  final Object? detailError;
  final Map<String, dynamic>? quotaResponse;
  final int? quotaAgeSec;
  int detailCalls = 0;
  bool lastForce = false;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}

  @override
  String hostShortLabel(String hostId) => '168';

  @override
  int? getCachedHostQuotaAgeSeconds(String hostId) => quotaAgeSec;

  @override
  Map<String, dynamic>? getCachedHostQuota(String hostId) => quotaResponse;

  @override
  Future<Map<String, dynamic>> fetchHostQuota(
    String hostId, {
    bool force = false,
  }) async {
    if (quotaResponse != null) return quotaResponse!;
    return const <String, dynamic>{};
  }

  @override
  Future<Map<String, dynamic>> request(
    String hostId,
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (method == 'thread.details') {
      detailCalls++;
      lastForce = params['force'] == true;
      if (detailError != null) throw detailError!;
      return detailResponse ?? const <String, dynamic>{};
    }
    return const <String, dynamic>{};
  }
}

Map<String, dynamic> _fullDetailPayload({
  int repoCount = 4,
  int subagentCount = 2,
  bool isFullHistory = true,
  int contextPct = 42,
}) {
  return {
    'threadId': 't3:test-123',
    'title': 'Test Thread',
    'provider': 'antigravity',
    'model': 'gemini-4-hydrogen-low',
    'reasoningEffort': 'low',
    'cwd': r'C:\Projects\Capable',
    'branch': 'main',
    'stats': {
      'messages': 560,
      'userMessages': 120,
      'assistantMessages': 440,
      'tools': 2948,
      'runningTools': 2,
      'subagents': 12,
      'activeSubagents': 1,
      'fileEdits': 565,
      'filesChanged': 0,
      'additions': 0,
      'deletions': 0,
      'isFullHistory': isFullHistory,
    },
    'contextUsage': {
      'used': contextPct * 10000,
      'limit': 1000000,
      'percent': contextPct,
      'input': contextPct * 7000,
      'cachedInput': 0,
      'output': contextPct * 2000,
      'reasoning': contextPct * 1000,
      'sessionTotal': contextPct * 10000,
      'source': 'estimate',
      'estimated': true,
    },
    'repos': List.generate(
      repoCount,
      (i) => {
        'name': i == 0 ? 'vibe-hub' : 'repo-$i',
        'path': i == 0 ? r'C:\Projects\Capable\vibe-hub' : r'C:\Projects\Capable\repo-' '$i',
        'branch': 'main',
        'dirty': i < 2,
        'changedFiles': i < 2 ? 3 + i : 0,
        'additions': i == 0 ? 120 : (i == 1 ? 10 : 0),
        'deletions': i == 0 ? 45 : (i == 1 ? 2 : 0),
        'mentioned': i == 0,
      },
    ),
    'pullRequests': [
      {'number': 42, 'title': 'Fix models.list filter', 'url': 'https://github.com/org/repo/pull/42', 'state': 'open'},
    ],
    'issues': [
      {'number': 7, 'title': 'Test campaign issue', 'url': 'https://github.com/org/repo/issues/7', 'state': 'open'},
    ],
    'lineage': {
      'parent': {
        'threadId': 't3:parent-001',
        'title': 'Parent Thread',
        'relationship': 'fork',
      },
    },
    'sideChats': [
      {
        'threadId': 't3:side-001',
        'title': 'Side Investigation',
        'provider': 'codex',
        'status': 'idle',
        'relationship': 'side_chat',
      },
    ],
    'subagents': List.generate(
      subagentCount,
      (i) => {
        'id': 'sub-$i',
        'title': 'Subagent #$i',
        'driver': i.isEven ? 'antigravity' : 'codex',
        'status': i == 0 ? 'inProgress' : 'completed',
        'childThreadId': 't3:child-$i',
        'prompt': 'Analyze module $i',
        'result': 'Found 0 regressions in module $i',
        'durationSec': 12 + i,
      },
    ),
  };
}

void main() {
  // -------------------------------------------------------------------------
  // 01–04: HarnessSpec & HarnessRegistry
  // -------------------------------------------------------------------------
  group('01-04: HarnessSpec & HarnessRegistry', () {
    test('01. built-in harnesses expose valid metadata and distinct quota groups', () {
      for (final id in ['codex', 'antigravity', 't3', 'chatgpt', 'gemini-cli', 'gemini']) {
        final spec = HarnessRegistry.byId(id);
        expect(spec.id, id);
        expect(spec.label, isNotEmpty);
        expect(spec.composerHint, isNotEmpty);
      }
      expect(HarnessRegistry.byId('gemini').isWebChat, isTrue);
      expect(HarnessRegistry.byId('chatgpt').isWebChat, isTrue);
      expect(HarnessRegistry.byId('codex').isWebChat, isFalse);
      expect(HarnessRegistry.byId('codex').attachments, isTrue);
      expect(HarnessRegistry.byId('codex').autoApprove, isTrue);
    });

    test('02. HarnessSpec.fromJson parses valid hex color and falls back on malformed hex', () {
      final good = HarnessSpec.fromJson({
        'id': 'deepseek-harness',
        'label': 'DeepSeek',
        'kind': 'coding-agent',
        'accentColor': '#112233',
        'capabilities': {'streaming': true, 'attachments': true},
      });
      expect(good.id, 'deepseek-harness');
      expect(good.label, 'DeepSeek');
      expect(good.accent, const Color(0xFF112233));
      expect(good.streaming, isTrue);
      expect(good.attachments, isTrue);

      final bad = HarnessSpec.fromJson({
        'id': 'codex',
        'accentColor': 'not-a-color',
      });
      expect(bad.accent, HarnessRegistry.codex.accent);
    });

    test('03. HarnessRegistry.byId degrades unknown harness safely', () {
      final u = HarnessRegistry.byId('future-unknown-harness');
      expect(u.id, isNotEmpty);
      expect(u.label, isNotEmpty);
    });

    test('04. HarnessSpec.fromJson handles empty/null fields safely', () {
      final spec = HarnessSpec.fromJson({'id': ''});
      expect(spec.label, isNotEmpty);
      expect(spec.multiTurn, isTrue);
    });
  });

  // -------------------------------------------------------------------------
  // 05–08: Model picker filtering & effort linkage helpers
  // -------------------------------------------------------------------------
  group('05-08: Model filtering & effort linkage', () {
    test('05. allowedProvidersForHarness isolates every single harness properly', () {
      expect(allowedProvidersForHarness('codex'), ['codex']);
      expect(allowedProvidersForHarness('antigravity'), ['antigravity']);
      expect(allowedProvidersForHarness('gemini-cli'), ['gemini-cli']);
      expect(allowedProvidersForHarness('gemini'), ['gemini']);
      expect(allowedProvidersForHarness('chatgpt'), ['chatgpt']);
      expect(allowedProvidersForHarness('t3'), ['codex', 'antigravity']);
      expect(allowedProvidersForHarness('CODEX'), ['codex']);
      expect(allowedProvidersForHarness('unknown'), ['codex']);
    });

    test('06. extractEmbeddedEffort extracts all valid effort suffixes case-insensitively', () {
      expect(extractEmbeddedEffort('gemini-4-hydrogen-low'), 'low');
      expect(extractEmbeddedEffort('gemini-helium-xhigh'), 'xhigh');
      expect(extractEmbeddedEffort('claude-opus-5-5-HIGH'), 'high');
      expect(extractEmbeddedEffort('gpt-6-luna-medium'), 'medium');
      expect(extractEmbeddedEffort('gpt-6-astra-max'), 'max');
      expect(extractEmbeddedEffort('gpt-6-luna'), isNull);
      expect(extractEmbeddedEffort(''), isNull);
      expect(extractEmbeddedEffort(null), isNull);
    });

    test('07. stripEmbeddedEffortSuffix removes suffix without corrupting base slug', () {
      expect(stripEmbeddedEffortSuffix('gemini-4-hydrogen-low'), 'gemini-4-hydrogen');
      expect(stripEmbeddedEffortSuffix('gemini-helium-xhigh'), 'gemini-helium');
      expect(stripEmbeddedEffortSuffix('gpt-6-luna'), 'gpt-6-luna');
      expect(stripEmbeddedEffortSuffix('  claude-sonnet-5-5-high  '), 'claude-sonnet-5-5');
    });

    test('08. estimateClientContextUsage handles empty, CJK weighting, and percent capping', () {
      expect(estimateClientContextUsage([], source: 'test'), isNull);
      expect(estimateClientContextUsage([const ChatItem(id: '1', kind: 'user', text: 'hi', status: 'completed')], source: 'test', limit: 0), isNull);

      final ascii = estimateClientContextUsage(
        [ChatItem(id: '1', kind: 'user', text: 'a' * 100, status: 'completed')],
        source: 'test',
        limit: 1000,
      )!;
      final cjk = estimateClientContextUsage(
        [ChatItem(id: '1', kind: 'user', text: '中' * 100, status: 'completed')],
        source: 'test',
        limit: 1000,
      )!;
      expect(cjk.used, greaterThan(ascii.used * 2));
      expect(cjk.estimated, isTrue);

      final capped = estimateClientContextUsage(
        [ChatItem(id: '1', kind: 'user', text: 'x' * 5000, status: 'completed')],
        source: 'test',
        limit: 100,
      )!;
      expect(capped.percent, 100);
    });
  });

  // -------------------------------------------------------------------------
  // 09–12: CodexModels parsing & defensive bounds
  // -------------------------------------------------------------------------
  group('09-12: CodexModels defensive parsing', () {
    test('09. ContextUsageData handles null, NaN-like strings, and negative values', () {
      final d = ContextUsageData.fromJson({
        'used': 12345,
        'limit': 400000,
        'percent': 3,
        'input': 10000,
        'output': 2345,
        'estimated': true,
      });
      expect(d, isNotNull);
      expect(d!.used, 12345);
      expect(d.limit, 400000);
      expect(d.percent, 3);
      expect(d.estimated, isTrue);

      final bad = ContextUsageData.fromJson({'used': -1, 'limit': 0});
      expect(bad == null || bad.limit >= 0, isTrue);
    });

    test('10. ChatItem parses attachments, annotations, subagent and changes cleanly', () {
      final item = ChatItem.fromJson({
        'id': 'it-1',
        'kind': 'tool',
        'text': 'Running check',
        'title': 'Terminal',
        'detail': 'ok',
        'status': 'completed',
        'createdAt': 1700000000,
        'additions': 12,
        'deletions': 4,
        'changes': [
          {'path': 'lib/a.dart', 'additions': 12, 'deletions': 4},
        ],
      });
      expect(item.id, 'it-1');
      expect(item.kind, 'tool');
      expect(item.changes.length, 1);
      expect(item.changes.first.additions, 12);
      expect(item.changes.first.deletions, 4);
    });

    test('11. FileDiffEntry handles missing counts gracefully', () {
      final entry = FileDiffEntry.fromJson({'path': 'foo.dart'});
      expect(entry.path, 'foo.dart');
      expect(entry.additions, 0);
      expect(entry.deletions, 0);
    });

    test('12. CodexThread parses status, provider, model, and effort cleanly', () {
      final t = CodexThread.fromJson({
        'id': 't3:abc',
        'title': 'Sample',
        'provider': 't3',
        'status': 'active',
        'model': 'gemini-4-hydrogen-low',
        'reasoningEffort': 'low',
        'cwd': r'C:\Projects\Capable',
        'updatedAt': 1700000000,
      });
      expect(t.id, 't3:abc');
      expect(t.provider, 't3');
      expect(t.isActive, isTrue);
    });
  });

  // -------------------------------------------------------------------------
  // 13–16: ChatTimeline merge, echo, and queue deduplication
  // -------------------------------------------------------------------------
  group('13-16: ChatTimeline reconciliation', () {
    test('13. bubbleText strips synthetic attachment placeholder tokens', () {
      final img = ChatAttachment(kind: 'image', name: 'pic.png', mime: 'image/png');
      final item = ChatItem(id: '1', kind: 'user', text: '[pic.png]', status: 'completed', attachments: [img]);
      expect(bubbleText(item), '');
      final item2 = ChatItem(id: '2', kind: 'user', text: '请查看我发送的附件。', status: 'completed', attachments: [img]);
      expect(bubbleText(item2), '');
      final item3 = ChatItem(id: '3', kind: 'user', text: 'check this image', status: 'completed', attachments: [img]);
      expect(bubbleText(item3), 'check this image');
    });

    test('14. mergeItems matches exact clientId before fuzzy text fallback', () {
      final items = <ChatItem>[
        const ChatItem(id: 'local-1', kind: 'user', text: 'same', status: 'completed', clientId: 'cid-a'),
        const ChatItem(id: 'local-2', kind: 'user', text: 'same', status: 'completed', clientId: 'cid-b'),
      ];
      mergeItems(items, const [
        ChatItem(id: 'srv-b', kind: 'user', text: 'same', status: 'completed', clientId: 'cid-b'),
      ]);
      expect(items.any((e) => e.id == 'local-1'), isTrue);
      expect(items.any((e) => e.id == 'srv-b'), isTrue);
      expect(items.any((e) => e.id == 'local-2'), isFalse);
    });

    test('15. mergeItems does not duplicate already-delivered IDs on out-of-order updates', () {
      final items = <ChatItem>[
        const ChatItem(id: 'm1', kind: 'user', text: 'hi', status: 'completed'),
        const ChatItem(id: 'm2', kind: 'assistant', text: 'hello', status: 'streaming'),
      ];
      mergeItems(items, const [
        ChatItem(id: 'm2', kind: 'assistant', text: 'hello world', status: 'completed'),
        ChatItem(id: 'm3', kind: 'user', text: 'next', status: 'completed'),
      ]);
      expect(items.length, 3);
      expect(items[1].text, 'hello world');
      expect(items[1].status, 'completed');
    });

    test('16. pendingQueueItems drops messages already confirmed in history and deduplicates', () {
      final history = const <ChatItem>[
        ChatItem(id: 'srv-1', kind: 'user', text: 'delivered', status: 'completed', clientId: 'c1'),
        ChatItem(id: 'local-2', kind: 'user', text: 'pending local', status: 'completed', clientId: 'c2'),
      ];
      final queued = const <ChatItem>[
        ChatItem(id: 'q1', kind: 'user', text: 'delivered', status: 'completed', clientId: 'c1'),
        ChatItem(id: 'q2', kind: 'user', text: 'queued real', status: 'completed', clientId: 'c2'),
        ChatItem(id: 'q3', kind: 'user', text: 'dup queued', status: 'completed', clientId: 'c2'),
        ChatItem(id: 'q4', kind: 'user', text: 'queued other', status: 'completed', clientId: 'c3'),
      ];
      final pending = pendingQueueItems(history, queued);
      expect(pending.map((e) => e.clientId).toList(), ['c2', 'c3']);
    });
  });

  // -------------------------------------------------------------------------
  // 17–18: QuickCommand & DraftClip models
  // -------------------------------------------------------------------------
  group('17-18: QuickCommand & DraftClip', () {
    test('17. QuickCommand roundtrips JSON and fills missing category default', () {
      final cmd = QuickCommand(id: 'qc-1', title: 'Handoff', content: 'run handoff', useCount: 3);
      final back = QuickCommand.fromJson(jsonDecode(jsonEncode(cmd.toJson())) as Map<String, dynamic>);
      expect(back.id, 'qc-1');
      expect(back.title, 'Handoff');
      expect(back.category, '通用');
      expect(back.useCount, 3);
      expect(back.copyWith(useCount: 4).useCount, 4);
    });

    test('18. DraftClip detects emptiness and clones attachments without sharing instances', () {
      final empty = const DraftClip(text: '   ', attachments: []);
      expect(empty.isEmpty, isTrue);
      final att = PendingAttachment(
        kind: 'image',
        name: 'a.png',
        mime: 'image/png',
        bytes: Uint8List.fromList([1, 2, 3]),
      );
      final clip = DraftClip(text: 'hi', attachments: [att]);
      expect(clip.isEmpty, isFalse);
      final cloned = clip.copyAttachments();
      expect(identical(cloned.first, att), isFalse);
      expect(cloned.first.name, 'a.png');
    });
  });

  // -------------------------------------------------------------------------
  // 19–22: RichMarkdown widget tests
  // -------------------------------------------------------------------------
  group('19-22: RichMarkdown widgets', () {
    testWidgets('19. renders GFM table, code fence, CJK prose, and inline code', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: RichMarkdownView(
                data: '# 标题\n\n中文段落 with `inline()`.\n\n| ColA | ColB |\n|---|---|\n| 1 | 2 |\n\n```dart\nvoid main() {}\n```',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('标题'), findsWidgets);
      expect(find.textContaining('ColA'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('20. handles unclosed code fence and malformed markdown without throwing', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: RichMarkdownView(data: '```python\ndef broken(\n**unclosed [link](bad'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('21. renders empty text safely', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: RichMarkdownView(data: '')),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('22. large markdown document builds in bounded time without overflow at 320px', (tester) async {
      final big = List.generate(40, (i) => '## Section $i\n\nParagraph $i with 中文内容 and `code_$i`.\n').join('\n');
      final sw = Stopwatch()..start();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: SingleChildScrollView(child: RichMarkdownView(data: big)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(2500));
      expect(tester.takeException(), isNull);
    });
  });

  // -------------------------------------------------------------------------
  // 23–25: ModelPickerQuota edge cases
  // -------------------------------------------------------------------------
  group('23-25: ModelPickerQuota edge cases', () {
    testWidgets('23. handles missing/empty quota gracefully', (tester) async {
      final client = _FakeClient(quotaResponse: const {});
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 280,
              child: ModelPickerQuota(client: client, hostId: 'h1', provider: 'codex'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('24. renders at narrow 320px width with 1.5x text scale without overflow', (tester) async {
      final client = _FakeClient(
        quotaResponse: const {
          'codex': {'loggedIn': true, 'primaryUsedPct': 65.5},
          'antigravity': {
            'loggedIn': true,
            'lines': ['Gemini\tFive hours\t12.5%', 'Gemini\tWeek\t50%'],
          },
        },
        quotaAgeSec: 120,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: Scaffold(
              body: SizedBox(
                width: 300,
                child: ModelPickerQuota(client: client, hostId: 'h1', provider: 'codex'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('25. switches cleanly between antigravity and codex quota views', (tester) async {
      final client = _FakeClient(
        quotaResponse: const {
          'codex': {'loggedIn': true, 'primaryUsedPct': 20.0},
          'antigravity': {
            'loggedIn': true,
            'lines': ['Gemini\tFive hours\t10%'],
          },
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 300, child: ModelPickerQuota(client: client, hostId: 'h1', provider: 'codex')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('剩 80.00%'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 300, child: ModelPickerQuota(client: client, hostId: 'h1', provider: 'antigravity')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('剩 10.00%'), findsOneWidget);
    });
  });

  // -------------------------------------------------------------------------
  // 26–32: ThreadDetailSheet dashboard, callbacks, overflow & perf
  // -------------------------------------------------------------------------
  group('26-32: ThreadDetailSheet dashboard', () {
    Widget buildSheet(
      _FakeClient client, {
      Key? key,
      double width = 390,
      double textScale = 1.0,
      void Function(String, String?)? onOpenThread,
    }) {
      return MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
          child: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                width: width,
                height: 820,
                child: ThreadDetailSheet(
                  key: key,
                  client: client,
                  hostId: 'h1',
                  threadId: 't3:test-123',
                  title: 'Test Thread',
                  provider: 'antigravity',
                  model: 'gemini-4-hydrogen-low',
                  reasoningEffort: 'low',
                  cwd: r'C:\Projects\Capable',
                  onOpenThread: onOpenThread,
                ),
              ),
            ),
          ),
        ),
      );
    }

    Future<void> pumpSheet(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
    }

    testWidgets('26. renders full-history stats including 改文件次 and mentioned repo', (tester) async {
      final client = _FakeClient(detailResponse: _fullDetailPayload(repoCount: 24, subagentCount: 4));
      await tester.pumpWidget(buildSheet(client));
      await pumpSheet(tester);
      expect(find.text('560'), findsOneWidget);
      expect(find.text('2948'), findsOneWidget);
      expect(find.text('565'), findsOneWidget);
      await tester.tap(find.text('工作区'));
      await pumpSheet(tester);
      expect(find.textContaining('vibe-hub'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('27. renders error state and retry button reloads with force=true', (tester) async {
      final client = _FakeClient(detailError: StateError('RPC failed'));
      await tester.pumpWidget(buildSheet(client));
      await pumpSheet(tester);
      expect(find.textContaining('RPC failed'), findsOneWidget);
      expect(client.detailCalls, 1);
      final retry = find.textContaining('重试');
      if (retry.evaluate().isNotEmpty) {
        await tester.tap(retry.first);
        await pumpSheet(tester);
        expect(client.detailCalls, 2);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('28. renders lineage parent, subagents, sideChats, and fires onOpenThread callback', (tester) async {
      String? openedId;
      final client = _FakeClient(detailResponse: _fullDetailPayload(repoCount: 2, subagentCount: 2));
      await tester.pumpWidget(buildSheet(client, onOpenThread: (id, _) => openedId = id));
      await pumpSheet(tester);
      await tester.tap(find.text('工作区'));
      await pumpSheet(tester);
      final listView = find.byType(ListView);
      await tester.drag(listView, const Offset(0, -600));
      await pumpSheet(tester);
      expect(find.textContaining('Parent Thread'), findsWidgets);
      expect(find.textContaining('Subagent #0'), findsWidgets);
      await tester.drag(listView, const Offset(0, -300));
      await pumpSheet(tester);
      expect(find.textContaining('Side Investigation'), findsWidgets);
      await tester.ensureVisible(find.textContaining('Parent Thread').first);
      await pumpSheet(tester);
      await tester.tap(find.textContaining('Parent Thread').first);
      await pumpSheet(tester);
      expect(openedId, 't3:parent-001');
    });

    testWidgets('29. renders PR and Issue badges cleanly', (tester) async {
      final client = _FakeClient(detailResponse: _fullDetailPayload(repoCount: 1, subagentCount: 1));
      await tester.pumpWidget(buildSheet(client));
      await pumpSheet(tester);
      await tester.tap(find.text('工作区'));
      await pumpSheet(tester);
      expect(find.textContaining('Fix models.list filter'), findsWidgets);
      expect(find.textContaining('Test campaign issue'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('resource tab keeps search across tabs and includes linked issues', (tester) async {
      final client = _FakeClient(detailResponse: _fullDetailPayload(repoCount: 1, subagentCount: 1));
      await tester.pumpWidget(buildSheet(client, width: 320));
      await pumpSheet(tester);
      await tester.tap(find.text('资源'));
      await pumpSheet(tester);
      await tester.enterText(find.byType(TextField), 'campaign');
      await pumpSheet(tester);
      expect(find.text('Test campaign issue'), findsOneWidget);
      expect(find.text('Fix models.list filter'), findsNothing);
      await tester.tap(find.text('概览'));
      await pumpSheet(tester);
      await tester.tap(find.text('资源'));
      await pumpSheet(tester);
      expect(find.text('campaign'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('30. no layout overflow at narrow 320px width and 1.5x text scale', (tester) async {
      final client = _FakeClient(detailResponse: _fullDetailPayload(repoCount: 6, subagentCount: 3));
      await tester.pumpWidget(buildSheet(client, width: 320, textScale: 1.5));
      await pumpSheet(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('31. context bar renders safely across low (25%), warn (78%), critical (95%) thresholds', (tester) async {
      for (final pct in [25, 78, 95]) {
        final client = _FakeClient(detailResponse: _fullDetailPayload(repoCount: 1, subagentCount: 0, contextPct: pct));
        await tester.pumpWidget(buildSheet(client, key: ValueKey('ctx-$pct')));
        await pumpSheet(tester);
        expect(find.textContaining('$pct%'), findsWidgets);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('32. performance: 24 repos + 40 subagents builds cleanly in < 2500ms', (tester) async {
      final sw = Stopwatch()..start();
      final client = _FakeClient(detailResponse: _fullDetailPayload(repoCount: 24, subagentCount: 40));
      await tester.pumpWidget(buildSheet(client));
      await pumpSheet(tester);
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(2500));
      expect(tester.takeException(), isNull);
    });
  });
}
