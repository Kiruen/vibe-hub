import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/jarvis/gateway.dart';
import 'package:vibe_hub/jarvis/session.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/models/meta_models.dart';
import 'package:vibe_hub/screens/chat_screen.dart';
import 'package:vibe_hub/screens/home_screen.dart';
import 'package:vibe_hub/screens/home_thread_groups.dart';
import 'package:vibe_hub/screens/settings_screen.dart';
import 'package:vibe_hub/services/active_thread_runs.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/services/thread_ai_categories.dart';
import 'package:vibe_hub/services/thread_notes.dart';
import 'package:vibe_hub/widgets/meta_sheets.dart';

class _Client extends CodexClient {
  @override
  bool get initialized => true;

  @override
  ActiveTransport transportForHost(String hostId) => hostId == 'offline'
      ? ActiveTransport.disconnected
      : ActiveTransport.direct;
}

CodexThread thread(String title, DateTime updated, {bool pinned = false}) =>
    CodexThread(
      id: title,
      hostId: 'host',
      title: title,
      preview: 'A note about $title',
      cwd: '',
      projectId: null,
      pinned: pinned,
      status: 'idle',
      updatedAt: updated.millisecondsSinceEpoch ~/ 1000,
      createdAt: 0,
    );

Map<String, Object> _aiReply(String content) => {
  'choices': [
    {
      'message': {'content': content},
    },
  ],
};

void main() {
  final now = DateTime(2026, 12, 31, 12);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'pins stay in their groups with overlapping tags and mixed timestamp units',
    () {
      final older = thread('older', now.subtract(const Duration(days: 7)));
      final pinned = thread('pinned', now, pinned: true);
      final recent = thread(
        'recent',
        now.subtract(const Duration(hours: 1)),
      ).copyWith(updatedAt: now.millisecondsSinceEpoch - 3600000);
      final client = _Client();
      addTearDown(client.dispose);
      client.threadMeta['host::pinned'] = const ThreadMeta(
        tags: ['a', 'b', 'a'],
      );
      client.threadMeta['host::recent'] = const ThreadMeta(tags: ['a']);

      List<HomeThreadSection> groups(
        HomeDimension dimension, {
        HomeGroupShortcut? shortcut,
      }) => buildHomeThreadSections(
        [older, recent, pinned],
        dimension: dimension,
        client: client,
        now: now,
        shortcut: shortcut,
      );

      final time = groups(HomeDimension.time);
      expect(time.map((group) => group.title), ['今天', '过去 7 天']);
      expect(time.first.threads.map((item) => item.id), ['pinned', 'recent']);
      final tags = groups(HomeDimension.tag);
      expect(tags.map((group) => group.title), ['#a', '#b', '无标签']);
      expect(tags[0].threads.map((item) => item.id), ['pinned', 'recent']);
      expect(tags[1].threads.single.id, 'pinned');
      expect(tags.first.key, isNot(time.first.key));
      final overview = groups(
        HomeDimension.tag,
        shortcut: HomeGroupShortcut.overview,
      );
      expect(overview.map((group) => group.title), ['全部', '#a', '#b', '无标签']);
      expect(overview.first.threads.map((item) => item.id), [
        'pinned',
        'recent',
        'older',
      ]);
      final vertical = groups(
        HomeDimension.tag,
        shortcut: HomeGroupShortcut.pinned,
      );
      expect(vertical.first.title, '置顶');
      expect(vertical.first.threads.single.id, 'pinned');
      expect(
        groups(
          HomeDimension.project,
        ).single.buckets[HomeThreadBucket.pinned]!.single.id,
        'pinned',
      );
    },
  );

  test(
    'classification shares names and leaves a concurrent manual move intact',
    () async {
      final client = _Client();
      addTearDown(client.dispose);
      final first = thread('first', now);
      final second = thread('second', now);
      final response = Completer<Map>();
      final batchRequested = Completer<void>();
      final gateway = Gateway()
        ..base = 'https://gateway.test/v1'
        ..proxyBase = 'https://gateway.test/v1'
        ..model = 'test'
        ..proxy = (path, body) async {
          expect(path, 'chat/completions');
          final messages = body['messages'] as List;
          if ((messages.last['content'] as String).contains('sampleTitles')) {
            expect(body['response_format'], isA<Map>());
            return _aiReply('{"categories":["开发"]}');
          }
          expect(body['response_format']?['type'], 'json_schema');
          final schema =
              (body['response_format'] as Map)['json_schema']['schema'] as Map;
          expect(schema['required'], ['0', '1']);
          expect(schema['properties']['0']['enum'], ['其他', '开发']);
          expect(messages.last['content'], contains('A note about first'));
          batchRequested.complete();
          return response.future;
        };
      final result = classifyHomeThreads(
        client: client,
        gateway: gateway,
        threads: [first, second],
        isCancelled: () => false,
        onProgress: (_) {},
      );
      await batchRequested.future;
      client.setThreadAiCategory(first, '自定义', manual: true);
      response.complete(_aiReply('{"0":"开发","1":"开发"}'));
      expect(await result, 2);
      expect(client.getThreadMeta('host', first.id).aiCategory, '自定义');
      expect(client.getThreadMeta('host', second.id).aiCategory, '开发');
      expect(threadAiCategoryNames(client), ['开发', '自定义']);
    },
  );

  test(
    'unusable batches retry, split and keep their catalogue on restart',
    () async {
      final client = _Client();
      addTearDown(client.dispose);
      final samples = List.generate(2, (i) => thread('retry $i', now));
      final sizes = <int>[];
      var planningCalls = 0;
      final gateway = Gateway()
        ..base = 'https://gateway.test/v1'
        ..proxyBase = 'https://gateway.test/v1'
        ..model = 'test'
        ..outputTokens = 64
        ..proxy = (_, body) async {
          final input =
              jsonDecode((body['messages'] as List).last['content'] as String)
                  as Map;
          if (input.containsKey('sampleTitles')) {
            planningCalls++;
            return _aiReply('建议类目\n```json\n["开发"]\n```');
          }
          final size = input.length;
          sizes.add(size);
          final schema =
              (body['response_format'] as Map)['json_schema']['schema'] as Map;
          expect(schema['properties']['0']['enum'], ['其他', '开发']);
          return _aiReply(size == 2 ? '{"0":"开发"}' : '{"0":"开发"}');
        };
      final recovery = <String>[];
      expect(
        await classifyHomeThreads(
          client: client,
          gateway: gateway,
          threads: samples,
          isCancelled: () => false,
          onProgress: (_) {},
          onRecovery: recovery.add,
        ),
        2,
      );
      expect(sizes, [2, 2, 1, 1]);
      expect(recovery, hasLength(2));
      expect(threadAiCategoryNames(client), ['开发']);

      final reopened = _Client();
      addTearDown(reopened.dispose);
      expect(
        await classifyHomeThreads(
          client: reopened,
          gateway: gateway,
          threads: [thread('after restart', now)],
          isCancelled: () => false,
          onProgress: (_) {},
        ),
        1,
      );
      expect(planningCalls, 1);
      expect(threadAiCategoryNames(reopened), ['开发']);
    },
  );

  test(
    'the category catalogue is bounded and frozen for all batches',
    () async {
      final client = _Client();
      addTearDown(client.dispose);
      final existing = thread('existing', now);
      client.setThreadAiCategory(existing, '开发', manual: true);
      final samples = List.generate(3, (i) => thread('sample $i', now));
      final seenCatalogues = <List<dynamic>>[];
      final gateway = Gateway()
        ..base = 'https://gateway.test/v1'
        ..proxyBase = 'https://gateway.test/v1'
        ..model = 'test'
        ..outputTokens = 12
        ..proxy = (_, body) async {
          final input =
              jsonDecode((body['messages'] as List).last['content'] as String)
                  as Map;
          if (input.containsKey('sampleTitles')) {
            expect(input['existingCategories'], ['其他', '开发']);
            return _aiReply(
              jsonEncode({
                'categories': [
                  '开 发',
                  ...List.generate(30, (i) => '主题 $i'),
                ],
              }),
            );
          }
          final schema =
              (body['response_format'] as Map)['json_schema']['schema'] as Map;
          seenCatalogues.add(schema['properties']['0']['enum'] as List);
          return _aiReply(
            seenCatalogues.length == 1 ? '{"0":"主题 0"}' : '{"0":"新建近义类目"}',
          );
        };
      expect(
        await classifyHomeThreads(
          client: client,
          gateway: gateway,
          threads: samples,
          isCancelled: () => false,
          onProgress: (_) {},
        ),
        3,
      );
      expect(seenCatalogues, hasLength(3));
      for (final catalogue in seenCatalogues) {
        expect(catalogue, seenCatalogues.first);
        expect(catalogue, hasLength(12));
        expect(catalogue, isNot(contains('开 发')));
      }
      expect(threadAiCategoryNames(client), ['主题 0', '其他', '开发']);
    },
  );

  test(
    'cross-host branch metadata and notes are copied independently',
    () async {
      final client = _Client();
      addTearDown(client.dispose);
      const source = ThreadMeta(
        alias: '别名',
        note: '备注',
        tags: ['测试'],
        pinned: true,
        hidden: true,
        forceUnread: true,
        lastReadAt: 12,
        hideNonTextItems: false,
        aiCategory: '开发',
        aiCategoryManual: true,
      );
      client.updateThreadMeta('host', 'source', source);
      final notes = ThreadNotesStore.shared;
      final original = await notes.add(
        ThreadNotesStore.storageKey('host', 'source'),
        '锚点笔记',
        sourceExcerpt: '原文',
        sourceOrdinal: 3,
      );
      final targetNotes = ThreadNotesStore.storageKey('other', 'branch');
      await client.inheritThreadMetadata('host', 'source', 'other', 'branch');
      expect(client.getThreadMeta('other', 'branch').toJson(), source.toJson());
      final copy = (await notes.list(targetNotes)).single;
      expect(copy.id, isNot(original!.id));
      expect(copy.createdAt, original.createdAt);
      expect(copy.sourceExcerpt, '原文');
      expect(copy.sourceOrdinal, 3);
      client.setThreadAiCategory(
        thread('branch', now).copyWith(hostId: 'other'),
        '独立分类',
        manual: true,
      );
      await client.inheritThreadMetadata('host', 'source', 'other', 'branch');
      expect(client.getThreadMeta('host', 'source').aiCategory, '开发');
      expect(client.getThreadMeta('other', 'branch').aiCategory, '独立分类');
      expect(await notes.list(targetNotes), hasLength(1));
    },
  );

  testWidgets('narrow home toggles group layouts and moves an AI category', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = _Client();
    addTearDown(client.dispose);
    final today = thread('当前对话', DateTime.now());
    final earlier = thread(
      '旧会话',
      DateTime.now().subtract(const Duration(days: 2)),
    );
    client.hosts['host'] = CodexHost(
      id: 'host',
      name: '主机 1',
      online: true,
      projects: [],
      threads: {today.id: today, earlier.id: earlier},
    );
    await tester.pumpWidget(MaterialApp(home: HomeScreen(client: client)));
    await tester.pumpAndSettle();
    expect(find.text('当前对话'), findsOneWidget);
    expect(find.text('旧会话'), findsOneWidget);
    expect(find.byKey(const ValueKey('all-subgroup-tab')), findsOneWidget);
    await tester.tap(find.byTooltip('切换为竖排分组'));
    await tester.pumpAndSettle();
    expect(find.text('旧会话'), findsOneWidget);
    expect(find.byKey(const ValueKey('all-subgroup-tab')), findsNothing);
    expect(find.textContaining('会话 · '), findsNothing);
    await tester.tap(find.byTooltip('全部折叠'));
    await tester.pumpAndSettle();
    expect(find.text('当前对话'), findsNothing);
    expect(find.text('旧会话'), findsNothing);
    await tester.tap(find.byTooltip('全部展开'));
    await tester.pumpAndSettle();
    expect(find.text('当前对话'), findsOneWidget);
    expect(find.text('旧会话'), findsOneWidget);
    await tester.tap(find.byTooltip('切换为横排分组'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('过去 7 天'));
    await tester.pumpAndSettle();
    expect(find.text('旧会话'), findsOneWidget);
    expect(find.text('当前对话'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(MaterialApp(home: HomeScreen(client: client)));
    await tester.pumpAndSettle();
    expect(find.text('旧会话'), findsOneWidget);
    expect(find.text('当前对话'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('all-subgroup-tab')));
    await tester.pumpAndSettle();
    expect(find.text('当前对话'), findsOneWidget);
    await tester.tap(find.text('AI 分类'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('智能分类'), findsOneWidget);
    await tester.longPress(find.text('当前对话'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI 分类 · 待分类'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '搜索或新建分类'), '产品');
    await tester.pump();
    await tester.tap(find.text('移动'));
    await tester.pumpAndSettle();
    expect(client.getThreadMeta('host', today.id).aiCategory, '产品');
    expect(tester.takeException(), isNull);
    Navigator.of(tester.element(find.byType(ThreadActionSheet))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多分类维度'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(PopupMenuItem<HomeDimension>),
        matching: find.text('harness'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('切换为竖排分组'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('全部折叠'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(MaterialApp(home: HomeScreen(client: client)));
    await tester.pumpAndSettle();
    expect(find.text('harness'), findsOneWidget);
    expect(find.byTooltip('切换为横排分组'), findsOneWidget);
    expect(find.byTooltip('全部展开'), findsOneWidget);
    expect(find.text('当前对话'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 550));
  });

  test(
    'subgroup sort uses running status, pinned status and latest update',
    () {
      final client = _Client();
      addTearDown(client.dispose);
      final pinnedIdle = thread(
        'pinned idle',
        now.subtract(const Duration(hours: 3)),
        pinned: true,
      );
      final pinnedActive = thread(
        'pinned running',
        now.subtract(const Duration(hours: 4)),
        pinned: true,
      ).copyWith(status: 'active');
      final running = thread(
        'running',
        now.subtract(const Duration(hours: 2)),
      ).copyWith(status: 'active');
      final recent = thread('idle', now);
      final offline = thread(
        'offline',
        now.subtract(const Duration(hours: 1)),
      ).copyWith(status: 'active', hostId: 'offline');
      final group = buildHomeThreadSections(
        [recent, offline, running, pinnedIdle, pinnedActive],
        dimension: HomeDimension.time,
        client: client,
        now: now,
      ).last;
      expect(group.threads, [
        running,
        pinnedActive,
        pinnedIdle,
        recent,
        offline,
      ]);
      expect(group.buckets[HomeThreadBucket.running], [running, pinnedActive]);
      expect(group.buckets[HomeThreadBucket.pinned], [pinnedIdle, pinnedActive]);
      expect(group.buckets[HomeThreadBucket.conversations], [
        recent,
        offline,
        running,
        pinnedIdle,
        pinnedActive,
      ]);
      expect(group.activeCount, 2);
    },
  );

  testWidgets(
    'many pins leave recent conversations visible and folds persist',
    (tester) async {
      final client = _Client();
      addTearDown(client.dispose);
      final latest = DateTime.now();
      final pins = List.generate(
        18,
        (index) => thread(
          '固定 $index',
          latest.subtract(Duration(minutes: index + 1)),
          pinned: true,
        ),
      );
      final running = thread('最新运行', latest).copyWith(status: 'active');
      final recent = thread('最新会话', latest);
      client.hosts['host'] = CodexHost(
        id: 'host',
        name: '主机 1',
        online: true,
        projects: [],
        threads: {
          for (final entry in [...pins, running, recent]) entry.id: entry,
        },
      );
      Future<void> openHome() async {
        await tester.pumpWidget(MaterialApp(home: HomeScreen(client: client)));
        await tester.pumpAndSettle();
      }

      await openHome();
      // No standalone pinned tab in the horizontal bar (only the 10px row badges).
      expect(
        find.byWidgetPredicate(
          (w) => w is Text && w.data == '置顶' && (w.style?.fontSize ?? 0) > 10,
        ),
        findsNothing,
      );
      expect(find.text('置顶 · 18'), findsOneWidget);
      expect(
        tester
            .getSize(find.byKey(const ValueKey('time:overview::pinned')))
            .height,
        24,
      );
      expect(find.text('最新会话'), findsOneWidget);
      final runningRow = find.byKey(
        ValueKey(('time:overview', 'running', 'host', running.id)),
      );
      final convoRunningRow = find.byKey(
        ValueKey(('time:overview', 'conversations', 'host', running.id)),
      );
      expect(runningRow, findsOneWidget);
      expect(convoRunningRow, findsOneWidget);
      await tester.tap(find.text('正在运行 · 1'));
      await tester.pumpAndSettle();
      expect(runningRow, findsNothing);
      expect(convoRunningRow, findsOneWidget);
      await tester.tap(find.text('会话 · 20'));
      await tester.pumpWidget(const SizedBox.shrink());
      await openHome();
      expect(runningRow, findsNothing);
      expect(convoRunningRow, findsNothing);
      expect(find.text('最新会话'), findsNothing);
      expect(find.text('固定 0'), findsNothing);
      await tester.tap(find.text('正在运行 · 1'));
      await tester.pumpAndSettle();
      expect(runningRow, findsOneWidget);
      expect(convoRunningRow, findsNothing);
      expect(find.text('最新会话'), findsNothing);
      await tester.tap(find.text('置顶 · 18'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(ValueKey(('time:overview', 'pinned', 'host', pins.first.id))),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 550));
    },
  );

  testWidgets('home asks which running conversation to open', (tester) async {
    final client = _Client();
    addTearDown(client.dispose);
    final first = thread(
      '运行甲',
      DateTime.now().subtract(const Duration(minutes: 1)),
      pinned: true,
    ).copyWith(status: 'active');
    final second = thread('运行乙', DateTime.now()).copyWith(status: 'active');
    client.hosts['host'] = CodexHost(
      id: 'host',
      name: '主机 1',
      online: true,
      projects: [],
      threads: {first.id: first, second.id: second},
    );
    await tester.pumpWidget(MaterialApp(home: HomeScreen(client: client)));
    await tester.pump();
    await tester.tap(find.text('运行中 2'));
    await tester.pumpAndSettle();
    expect(find.text('运行中的会话 · 2'), findsOneWidget);
    expect(find.byType(ChatScreen), findsNothing);
    expect(
      tester
          .getTopLeft(
            find.byKey(const ValueKey(('running-thread', 'host', '运行乙'))),
          )
          .dy,
      lessThan(
        tester
            .getTopLeft(
              find.byKey(const ValueKey(('running-thread', 'host', '运行甲'))),
            )
            .dy,
      ),
    );
    await tester.tap(
      find.byKey(const ValueKey(('running-thread', 'host', '运行乙'))),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      tester.widget<ChatScreen>(find.byType(ChatScreen)).thread.id,
      second.id,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 550));
  });

  testWidgets(
    'AI details can be minimized, reopened and stopped during a batch',
    (tester) async {
      final client = _Client();
      addTearDown(client.dispose);
      final session = JarvisSession.of(client);
      await session.loadGatewaySettings();
      final response = Completer<Map>();
      session.d.ai
        ..base = 'https://gateway.test/v1'
        ..proxyBase = 'https://gateway.test/v1'
        ..model = 'test'
        ..proxy = (_, body) async {
          final input =
              jsonDecode((body['messages'] as List).last['content'] as String)
                  as Map;
          if (input.containsKey('sampleTitles')) {
            return _aiReply('{"categories":["开发"]}');
          }
          expect(input, hasLength(2));
          return response.future;
        };
      final current = thread('待分类会话', DateTime.now());
      final elsewhere = thread(
        '另一主机待分类会话',
        DateTime.now(),
      ).copyWith(hostId: 'other');
      final classified = thread(
        '已有分类',
        DateTime.now(),
      ).copyWith(hostId: 'other');
      client.hosts['host'] = CodexHost(
        id: 'host',
        name: '主机 1',
        online: true,
        projects: [],
        threads: {current.id: current},
      );
      client.hosts['other'] = CodexHost(
        id: 'other',
        name: '其他主机',
        online: true,
        projects: [],
        threads: {elsewhere.id: elsewhere, classified.id: classified},
      );
      client.setThreadAiCategory(classified, '开发', manual: true);
      final currentHost = client.hostShortLabel('host');
      await tester.pumpWidget(MaterialApp(home: HomeScreen(client: client)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(currentHost).first);
      await tester.pumpAndSettle();
      expect(find.text('另一主机待分类会话'), findsNothing);
      await tester.tap(find.text('AI 分类'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('智能分类'));
      await tester.pumpAndSettle();
      expect(find.text('全部 3 个会话 · 待分类 2 个'), findsOneWidget);
      await tester.tap(find.text('开始分类'));
      await tester.pumpAndSettle();
      expect(find.text('分类中 · 1 / 3 个对话'), findsOneWidget);
      expect(find.textContaining('第 1 批'), findsOneWidget);
      await tester.tap(find.text('收起'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('AI 分类详情'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('停止分类'));
      await tester.pumpAndSettle();
      expect(find.text('正在停止 · 1 / 3 个对话'), findsOneWidget);
      response.complete(_aiReply('{"0":"开发","1":"开发"}'));
      await tester.pumpAndSettle();
      expect(find.text('已停止 · 1 / 3 个对话'), findsOneWidget);
      expect(client.getThreadMeta('host', current.id).aiCategory, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'AI batches retain completed progress and record malformed replies safely',
    () async {
      final client = _Client();
      addTearDown(client.dispose);
      final first = thread('first', now);
      final second = thread('second', now);
      final run = AiClassificationRun(total: 2);
      addTearDown(run.dispose);
      var calls = 0;
      final gateway = Gateway()
        ..base = 'https://gateway.test/v1'
        ..proxyBase = 'https://gateway.test/v1'
        ..model = 'test'
        ..outputTokens = 12
        ..proxy = (_, __) async => _aiReply(switch (++calls) {
          1 => '{"categories":["开发"]}',
          2 => '{"0":"开发"}',
          _ => 'untrusted output',
        });
      await run.start(
        client: client,
        threads: [first, second],
        openGateway: () async => gateway,
      );
      expect(run.status, AiClassificationStatus.failed);
      expect(run.completed, 1);
      expect(client.getThreadMeta('host', first.id).aiCategory, '开发');
      expect(client.getThreadMeta('host', second.id).aiCategory, isNull);
      expect(run.log.first.$2, contains('分类格式'));
      expect(run.log.first.$2, isNot(contains('untrusted output')));
    },
  );

  testWidgets('AI settings opens directly and saves the shared Jarvis config', (
    tester,
  ) async {
    final client = _Client();
    addTearDown(client.dispose);
    await tester.pumpWidget(
      MaterialApp(home: SettingsScreen(client: client, openAi: true)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Jarvis 与智能分类共用此接口'), findsOneWidget);
    await tester.enterText(
      find.byType(TextField).first,
      'https://gateway.test/v1',
    );
    await tester.enterText(find.byType(TextField).at(1), 'shared-model');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(
      (await SharedPreferences.getInstance()).getString('j.model'),
      'shared-model',
    );
    expect(JarvisSession.of(client).d.ai.model, 'shared-model');
  });

  test(
    'classification falls back cleanly when provider rejects json_schema',
    () async {
      final client = _Client();
      addTearDown(client.dispose);
      final first = thread('first', now);
      var schemaErrors = 0;
      var legacyCalls = 0;
      final gateway = Gateway()
        ..base = 'https://gateway.test/v1'
        ..proxyBase = 'https://gateway.test/v1'
        ..model = 'test'
        ..proxy = (_, body) async {
          if (body.containsKey('response_format')) {
            schemaErrors++;
            throw Exception('Inference HTTP 400');
          }
          legacyCalls++;
          final input =
              jsonDecode((body['messages'] as List).last['content'] as String)
                  as Map;
          if (input.containsKey('sampleTitles')) {
            return _aiReply('["开发"]');
          }
          return _aiReply('[1]');
        };
      expect(
        await classifyHomeThreads(
          client: client,
          gateway: gateway,
          threads: [first],
          isCancelled: () => false,
          onProgress: (_) {},
        ),
        1,
      );
      expect(schemaErrors, 2);
      expect(legacyCalls, 2);
      expect(client.getThreadMeta('host', first.id).aiCategory, '开发');
    },
  );

  test(
    'active run stats deduplicate native and T3 aggregate pairs while marking both',
    () {
      final nativeA = thread('native-a', now).copyWith(status: 'active');
      final nativeB = thread(
        'native-b',
        now.subtract(const Duration(minutes: 1)),
      );
      final t3A = thread('t3:a', now).copyWith(
        nativeThreadIds: const ['native-a'],
      );
      final t3B = thread('t3:b', now).copyWith(
        status: 'active',
        nativeThreadIds: const ['native-b'],
      );
      final nativeC1 = thread('native-c1', now).copyWith(status: 'active');
      final nativeC2 = thread('native-c2', now).copyWith(status: 'active');
      final t3C = thread('t3:c', now).copyWith(
        nativeThreadIds: const ['native-c1', 'native-c2'],
      );
      final standalone = thread('standalone', now).copyWith(status: 'active');
      final all = [
        nativeA,
        nativeB,
        t3A,
        t3B,
        nativeC1,
        nativeC2,
        t3C,
        standalone,
      ];
      final runs = ActiveThreadRuns(all);

      for (final item in all) {
        expect(runs.isRunning(item), isTrue, reason: item.id);
      }
      expect(runs.count([nativeA, t3A]), 1);
      expect(runs.count([nativeB, t3B]), 1);
      expect(runs.count([nativeC1, nativeC2, t3C]), 2);
      expect(runs.count(all), 5);
      expect(
        runs.representatives([nativeA, t3A]).single.id,
        t3A.id,
      );
      expect(
        runs.representatives([nativeB, t3B]).single.id,
        t3B.id,
      );
      // If the aggregate is hidden, the visible native still counts once.
      expect(runs.representatives([nativeA]).single.id, nativeA.id);
    },
  );

  testWidgets('home badges both native and T3 rows but counts them once', (
    tester,
  ) async {
    final client = _Client();
    addTearDown(client.dispose);
    final native = thread('原生会话', DateTime.now()).copyWith(status: 'active');
    final t3 = thread('t3:wrapped', DateTime.now()).copyWith(
      title: 'T3 聚合会话',
      nativeThreadIds: const ['原生会话'],
    );
    final other = thread('独立会话', DateTime.now()).copyWith(status: 'active');
    client.hosts['host'] = CodexHost(
      id: 'host',
      name: '主机 1',
      online: true,
      projects: [],
      threads: {native.id: native, t3.id: t3, other.id: other},
    );
    await tester.pumpWidget(MaterialApp(home: HomeScreen(client: client)));
    await tester.pump();
    // Pill and banner count 2 distinct runs, not 3 rows.
    expect(find.text('运行中 2'), findsWidgets);
    expect(find.text('运行中 3'), findsNothing);
    // Bucket header also counts 2 distinct runs; each running row appears in both
    // Running and Conversations buckets with its badge (3 * 2 = 6).
    expect(find.text('正在运行 · 2'), findsOneWidget);
    expect(find.text('会话 · 3'), findsOneWidget);
    expect(find.text('运行中'), findsNWidgets(6));
    await tester.tap(find.text('运行中 2').first);
    await tester.pumpAndSettle();
    expect(find.text('运行中的会话 · 2'), findsOneWidget);
    expect(
      find.byKey(const ValueKey(('running-thread', 'host', 't3:wrapped'))),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey(('running-thread', 'host', '原生会话'))),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 550));
  });

  testWidgets('narrow dimension bar shows all tabs unclipped and drags horizontally', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = _Client();
    addTearDown(client.dispose);
    final sample = thread('样例会话', DateTime.now());
    client.hosts['host'] = CodexHost(
      id: 'host',
      name: '主机 1',
      online: true,
      projects: [],
      threads: {sample.id: sample},
    );
    await tester.pumpWidget(MaterialApp(home: HomeScreen(client: client)));
    await tester.pumpAndSettle();
    // Switch to AI + vertical so all 3 action icons (classify, fold all, layout) are visible.
    await tester.tap(find.text('AI 分类'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('切换为竖排分组'));
    await tester.pumpAndSettle();

    final aiRect = tester.getRect(find.text('AI 分类'));
    final moreRect = tester.getRect(find.byTooltip('更多分类维度'));
    final scrollRect = tester.getRect(
      find.byKey(const ValueKey('dimension-tabs-scroll')),
    );
    expect(aiRect.right, lessThanOrEqualTo(scrollRect.right));
    expect(scrollRect.right, lessThan(moreRect.left));

    final aiBtn = tester.getRect(find.byTooltip('智能分类'));
    final foldBtn = tester.getRect(find.byTooltip('全部折叠'));
    final layoutBtn = tester.getRect(find.byTooltip('切换为横排分组'));
    expect(aiBtn.width, lessThanOrEqualTo(28));
    expect(foldBtn.width, lessThanOrEqualTo(28));
    expect(layoutBtn.width, lessThanOrEqualTo(28));

    // The left tab strip holds all 14 dimensions, uses always-scrollable
    // physics, and scrolls smoothly to reveal later tabs.
    final scrollFinder = find.byKey(const ValueKey('dimension-tabs-scroll'));
    final scrollView = tester.widget<SingleChildScrollView>(scrollFinder);
    expect(scrollView.scrollDirection, Axis.horizontal);
    expect(
      scrollView.physics?.shouldAcceptUserOffset(
        FixedScrollMetrics(
          minScrollExtent: 0,
          maxScrollExtent: 0,
          pixels: 0,
          viewportDimension: scrollRect.width,
          axisDirection: AxisDirection.right,
          devicePixelRatio: 1,
        ),
      ),
      isTrue,
    );
    for (final dimension in HomeDimension.values) {
      expect(find.text(dimension.label), findsOneWidget);
    }
    await tester.drag(scrollFinder, const Offset(-600, 0));
    await tester.pumpAndSettle();
    final createdRect = tester.getRect(find.text('创建时间'));
    expect(createdRect.right, lessThanOrEqualTo(scrollRect.right + 1));
    await tester.tap(find.text('创建时间'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 550));
  });

  test('metadata scope isolates projects and subprojects accurately', () {
    final client = _Client();
    addTearDown(client.dispose);
    client.hosts['host'] = CodexHost(
      id: 'host',
      name: '主机 1',
      online: true,
      projects: const [
        CodexProject(id: 'capable', name: 'Capable', path: r'C:\Projects\Capable'),
        CodexProject(id: 'vibe', name: 'vibe-hub', path: r'C:\Projects\Capable\vibe-hub'),
      ],
      threads: const {},
    );

    final capclip = thread('capclip', now).copyWith(
      projectId: 'capable',
      cwd: r'C:\Projects\Capable\Capclip\src',
    );
    final capclipScope = resolveThreadProjectScope(client, capclip);
    expect(capclipScope.parentLabel, 'Capable');
    expect(capclipScope.subprojectLabel, 'Capclip');

    final vibeSub = thread('vibe-sub', now).copyWith(
      projectId: 'vibe',
      cwd: r'C:\Projects\Capable\vibe-hub\app',
    );
    final vibeScope = resolveThreadProjectScope(client, vibeSub);
    expect(vibeScope.parentLabel, 'vibe-hub');
    expect(vibeScope.subprojectLabel, isNull);

    final rootThread = thread('root', now).copyWith(
      projectId: 'capable',
      cwd: r'C:\Projects\Capable',
    );
    final rootScope = resolveThreadProjectScope(client, rootThread);
    expect(rootScope.parentLabel, 'Capable');
    expect(rootScope.subprojectLabel, isNull);

    final noProjContainer = thread('radar', now).copyWith(
      cwd: r'C:\Projects\Capable\tg-signal-radar',
    );
    final radarScope = resolveThreadProjectScope(client, noProjContainer);
    expect(radarScope.parentLabel, 'Capable');
    expect(radarScope.subprojectLabel, 'tg-signal-radar');

    final homeDir = thread('home', now).copyWith(cwd: r'C:\Users\39237');
    expect(resolveThreadProjectScope(client, homeDir).isScoped, isFalse);
  });

  test(
    'AI clusters related siblings within one parent and keeps unrelated apart',
    () async {
      final client = _Client();
      addTearDown(client.dispose);
      client.hosts['host'] = CodexHost(
        id: 'host',
        name: '主机 1',
        online: true,
        projects: const [
          CodexProject(id: 'capable', name: 'Capable', path: r'C:\Projects\Capable'),
          CodexProject(id: 'other', name: 'OtherProj', path: r'D:\OtherProj'),
        ],
        threads: {},
      );
      final capclip = thread('剪贴板同步', now).copyWith(
        projectId: 'capable',
        cwd: r'C:\Projects\Capable\Capclip',
      );
      final capableApp = thread('Cap-able 桌面端', now).copyWith(
        projectId: 'capable',
        cwd: r'C:\Projects\Capable\Cap-able',
      );
      final radar = thread('TG 信号抓取', now).copyWith(
        projectId: 'capable',
        cwd: r'C:\Projects\Capable\tg-signal-radar',
      );
      final capableWeb = thread('Capable 网页', now).copyWith(
        projectId: 'capable',
        cwd: r'C:\Projects\Capable\portal',
      );
      final otherWeb = thread('OtherProj 网页', now).copyWith(
        projectId: 'other',
        cwd: r'D:\OtherProj\portal',
      );
      final ambiguousRoot = thread('修复 tg-signal-radar 抓取', now).copyWith(
        projectId: 'capable',
        cwd: r'C:\Projects\Capable',
        preview: '处理 tg-signal-radar 超时',
        provider: 'codex',
      );
      final wrapped = thread('t3:radar', now).copyWith(
        nativeThreadIds: [radar.id],
      );
      client.hosts['host']!.threads.addAll({
        for (final t in [
          capclip,
          capableApp,
          radar,
          capableWeb,
          otherWeb,
          ambiguousRoot,
          wrapped,
        ])
          t.id: t,
      });
      client.setThreadAiCategory(radar, 'tg-signal-radar', manual: true);

      final calls = <Map>[];
      final gateway = Gateway()
        ..base = 'https://gateway.test/v1'
        ..proxyBase = 'https://gateway.test/v1'
        ..model = 'test'
        ..proxy = (_, body) async {
          calls.add(body);
          final input =
              jsonDecode((body['messages'] as List).last['content'] as String)
                  as Map;
          if (input.containsKey('subprojects')) {
            return _aiReply(jsonEncode({
              'clusters': [
                {
                  'name': 'Capclip生态',
                  'members': ['Capclip', 'Cap-able'],
                },
              ],
            }));
          }
          expect(input['0'], contains('命中子项目:tg-signal-radar'));
          final schema =
              (body['response_format'] as Map)['json_schema']['schema'] as Map;
          final enumValues = schema['properties']['0']['enum'] as List;
          expect(enumValues, contains('tg-signal-radar'));
          expect(enumValues, contains('Capclip生态'));
          expect(enumValues, isNot(contains('OtherProj/portal')));
          return _aiReply('{"0":"tg-signal-radar"}');
        };

      final done = await classifyHomeThreads(
        client: client,
        gateway: gateway,
        threads: [capclip, capableApp, capableWeb, otherWeb, ambiguousRoot, wrapped],
        isCancelled: () => false,
        onProgress: (_) {},
      );
      expect(done, 6);
      expect(calls, hasLength(2));
      expect(client.getThreadMeta('host', capclip.id).aiCategory, 'Capable/Capclip生态');
      expect(client.getThreadMeta('host', capableApp.id).aiCategory, 'Capable/Capclip生态');
      expect(client.getThreadMeta('host', radar.id).aiCategory, 'tg-signal-radar');
      expect(client.getThreadMeta('host', wrapped.id).aiCategory, 'tg-signal-radar');
      expect(client.getThreadMeta('host', ambiguousRoot.id).aiCategory, 'Capable/tg-signal-radar');
      expect(client.getThreadMeta('host', capableWeb.id).aiCategory, 'Capable/portal');
      expect(client.getThreadMeta('host', otherWeb.id).aiCategory, 'OtherProj/portal');
    },
  );

  test('degenerate mega-cluster from AI is rejected', () async {
    final client = _Client();
    addTearDown(client.dispose);
    client.hosts['host'] = CodexHost(
      id: 'host',
      name: '主机 1',
      online: true,
      projects: const [
        CodexProject(id: 'capable', name: 'Capable', path: r'C:\Projects\Capable'),
      ],
      threads: const {},
    );
    final a = thread('a', now).copyWith(projectId: 'capable', cwd: r'C:\Projects\Capable\Capclip');
    final b = thread('b', now).copyWith(projectId: 'capable', cwd: r'C:\Projects\Capable\Cap-able');
    final c = thread('c', now).copyWith(projectId: 'capable', cwd: r'C:\Projects\Capable\tg-signal-radar');
    final gateway = Gateway()
      ..base = 'https://gateway.test/v1'
      ..proxyBase = 'https://gateway.test/v1'
      ..model = 'test'
      ..proxy = (_, __) async => _aiReply(jsonEncode({
        'clusters': [
          {
            'name': 'Capable全部',
            'members': ['Capclip', 'Cap-able', 'tg-signal-radar'],
          },
        ],
      }));
    await classifyHomeThreads(
      client: client,
      gateway: gateway,
      threads: [a, b, c],
      isCancelled: () => false,
      onProgress: (_) {},
    );
    expect(client.getThreadMeta('host', a.id).aiCategory, 'Capable/Capclip');
    expect(client.getThreadMeta('host', b.id).aiCategory, 'Capable/Cap-able');
    expect(client.getThreadMeta('host', c.id).aiCategory, 'Capable/tg-signal-radar');
  });

  test(
    'extended Windows paths, oversized root splitting, and tree drill-down work generically',
    () async {
      final client = _Client();
      addTearDown(client.dispose);
      client.hosts['host'] = CodexHost(
        id: 'host',
        name: '主机 1',
        online: true,
        projects: const [],
        threads: {},
      );

      // Extended-length Windows path prefix + ChatGPT folder + scratch date dir.
      final study = thread('study', now).copyWith(
        cwd: r'\\?\c:\users\39237\documents\chatgpt\学习',
      );
      expect(resolveThreadProjectScope(client, study).parentLabel, '学习');
      final scratch = thread('scratch', now).copyWith(
        cwd: r'\\?\c:\users\39237\documents\codex\2026-07-25\new-chat',
      );
      expect(resolveThreadProjectScope(client, scratch).isScoped, isFalse);

      // Generic oversized project (30 root threads -> must split into a strict tree).
      final items = List.generate(
        30,
        (i) => thread('task-$i', now).copyWith(
          cwd: r'\\?\C:\Projects\AlphaLab',
          title: i == 0
              ? '# Files mentioned by the user:\n## codex-clipboard-abc.png\n修复渲染BUG'
              : (i < 15 ? '前端模块任务 $i' : '后端接口任务 $i'),
        ),
      );
      client.hosts['host']!.threads.addAll({for (final t in items) t.id: t});
      // Simulate an old flat auto-category + one manual move that must survive.
      client.setThreadAiCategory(items[0], 'AlphaLab', manual: false);
      client.setThreadAiCategory(items[1], '手工夹', manual: true);

      final gateway = Gateway()
        ..base = 'https://gateway.test/v1'
        ..proxyBase = 'https://gateway.test/v1'
        ..model = 'test'
        ..proxy = (_, body) async {
          final input =
              jsonDecode((body['messages'] as List).last['content'] as String)
                  as Map;
          if (input.containsKey('sampleTitles')) {
            expect(input['parentNode'], 'AlphaLab');
            expect(
              (input['sampleTitles'] as List).join(' '),
              isNot(contains('codex-clipboard-abc')),
            );
            return _aiReply('{"categories":["前端","后端"]}');
          }
          return _aiReply(jsonEncode({
            for (final entry in input.entries)
              entry.key: entry.value.toString().contains('前端') ? '前端' : '后端',
          }));
        };

      final targets = items
          .where((t) => !client.getThreadMeta('host', t.id).aiCategoryManual)
          .toList();
      await classifyHomeThreads(
        client: client,
        gateway: gateway,
        threads: targets,
        reclassifyAuto: true,
        isCancelled: () => false,
        onProgress: (_) {},
      );
      // Manual category preserved untouched.
      expect(client.getThreadMeta('host', items[1].id).aiCategory, '手工夹');
      // All auto-classified items are strict descendants of AlphaLab/.
      for (final t in targets) {
        final cat = client.getThreadMeta('host', t.id).aiCategory;
        expect(cat, isNotNull);
        expect(isAiCategoryDescendant(cat, const ['AlphaLab']), isTrue, reason: cat);
      }

      // Horizontal tree drill-down shows descendants strictly under the chosen node.
      final rootSections = buildHomeThreadSections(
        items,
        dimension: HomeDimension.ai,
        client: client,
        now: now,
        shortcut: HomeGroupShortcut.overview,
      );
      final alphaRoot = rootSections.firstWhere((s) => s.title == 'AlphaLab');
      expect(alphaRoot.hasAiChildren, isTrue);
      expect(alphaRoot.threads, hasLength(29));

      final childSections = buildHomeThreadSections(
        items,
        dimension: HomeDimension.ai,
        client: client,
        now: now,
        shortcut: HomeGroupShortcut.overview,
        aiPath: alphaRoot.aiPath,
      );
      expect(childSections.any((s) => s.title == '前端'), isTrue);
      expect(childSections.any((s) => s.title == '后端'), isTrue);
      expect(childSections.any((s) => s.title == '手工夹'), isFalse);
    },
  );
}
