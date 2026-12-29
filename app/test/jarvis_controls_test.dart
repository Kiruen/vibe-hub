import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart' hide Fake;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/jarvis/controls.dart';
import 'package:vibe_hub/jarvis/attention.dart';
import 'package:vibe_hub/jarvis/dispatcher.dart';
import 'package:vibe_hub/jarvis/session.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/screens/chat_screen.dart';
import 'package:vibe_hub/screens/home_screen.dart';
import 'package:vibe_hub/screens/stats_screen.dart';
import 'package:vibe_hub/widgets/page_action_button.dart';

import 'jarvis_test.dart' show Fake;
import '../tool/jarvis_audio_cases.dart' show uiPrompts;

class _Client extends Fake {
  int takeovers = 0;
  @override
  Future<Map<String, dynamic>> fetchHostStats(String hostId) async => {
    'totals': {'threads': 1},
    'models': [
      {'name': 'sandbox', 'tokens': 120, 'threads': 1},
    ],
    'topProjects': [
      {'name': 'sample', 'tokens': 120, 'threads': 1},
    ],
  };
  final gate = Completer<void>();
  @override
  bool get initialized => true;

  @override
  ActiveTransport transportForHost(String hostId) => ActiveTransport.direct;

  @override
  Future<Map<String, dynamic>> request(
    String h,
    String method,
    Map<String, dynamic> p, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    if (method == 'thread.takeoverT3') takeovers++;
    if (method == 'thread.read' || method == 'jarvis.config') await gate.future;
    if (method == 'jarvis.config') return {};
    return super.request(h, method, p, timeout: timeout);
  }

  @override
  Future<ThreadSnapshotData> subscribeThread(
    String hostId,
    String threadId,
  ) async => ThreadSnapshotData(
    threadId: threadId,
    hostId: hostId,
    title: '蓝牙切换',
    cwd: 'test',
    projectId: null,
    status: 'idle',
    items: const [
      ChatItem(id: 'tool1', kind: 'tool', text: '读取配置', status: 'completed'),
      ChatItem(id: 'tool2', kind: 'tool', text: '编译完成', status: 'completed'),
      ChatItem(
        id: 'reply',
        kind: 'assistant',
        text: '测试结果',
        status: 'completed',
      ),
    ],
    more: false,
    before: null,
  );
  @override
  Future<void> unsubscribeThread(String hostId, String threadId) async {}
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final recorded in [
    false,
    if (const bool.fromEnvironment('NLS_UI_REPLAY')) true,
  ]) {
    testWidgets('chat to stats, voice action sequence, recorded=$recorded', (
      tester,
    ) async {
      final c = _Client();
      c.gate.complete();
      final d = Dispatcher(c);
      final a = Attention();
      await tester.pumpWidget(MaterialApp(home: HomeScreen(client: c)));
      await tester.pump();
      await d.ask('打开会话201上的测试跨端检索');
      if (d.choices.isNotEmpty) await d.ask('打开第一个');
      await tester.pumpAndSettle();
      expect(find.byType(ChatScreen), findsOneWidget);
      final rows = recorded
          ? File(
              'build/jarvis-audio/ui.jsonl',
            ).readAsLinesSync().map((s) => jsonDecode(s) as Map).toList()
          : <Map>[];
      const expected = [
        '展开了',
        '按段折叠',
        '按段折叠',
        '展开了',
        '按段折叠',
        '折叠非文字内容',
        '确认执行',
        '已取消',
        '已打开用量排行',
        '正在刷新',
        'sandbox',
        '返回',
      ];
      for (final (i, text) in uiPrompts.indexed) {
        var heard = '贾维斯，$text。';
        var confidence = 1.0;
        if (recorded) {
          final row = rows.firstWhere((r) => r['id'] == 1000 + i);
          expect(row['text'], heard);
          expect(row['error'], isNull);
          final f = (row['finals'] as List).single;
          heard = f['text'];
          confidence = (f['confidence'] as num).toDouble();
        }
        final q = a.accept(
          heard,
          confidence,
          DateTime.now(),
          pending: d.pending,
        );
        expect(q, isNotNull, reason: heard);
        final answer = await d.ask(q!, voice: true);
        await tester.pumpAndSettle();
        expect(answer, contains(expected[i]), reason: '$i: $heard');
        if (i <= 4)
          expect(
            find.textContaining('已折叠 2 条'),
            i == 0 || i == 3 ? findsNothing : findsOneWidget,
          );
        expect(d.pending, i == 6);
        if (i == 8) expect(find.byType(StatsScreen), findsOneWidget);
      }
      expect(c.takeovers, 0);
      expect(find.byType(ChatScreen), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 3));
    });
  }
  testWidgets(
    'voice filters the real list, opens a chat, respects modals and returns',
    (tester) async {
      final c = _Client();
      c.hosts['201']!.threads['2'] = c.hosts['201']!.threads['2']!.copyWith(
        title: '蓝牙切换',
      );
      final d = Dispatcher(c);
      await tester.pumpWidget(MaterialApp(home: HomeScreen(client: c)));
      await tester.pump();
      expect(await d.ask('首页搜索蓝牙'), contains('显示1个'));
      await tester.pump();
      expect(find.text('测试跨端检索'), findsNothing);
      expect(await d.ask('取消筛选'), contains('显示4个'));
      await tester.pump();
      expect(await d.ask('打开会话蓝牙切换'), contains('已打开'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byType(ChatScreen), findsOneWidget);
      final panels = JarvisControls.of(c);
      expect(panels.visibleThread, '201::2');
      expect(await d.ask('这个页面有哪些操作'), contains('折叠非文字内容'));
      expect(find.byTooltip('展开全部过程记录'), findsOneWidget);
      expect(await d.ask('展开当前对话的非文字消息内容', voice: true), contains('展开'));
      await tester.pump();
      expect(find.byTooltip('折叠非文字内容（仅保留最新动静）'), findsOneWidget);
      expect(c.getThreadMeta('201', '2').hideNonTextItems, isFalse);
      for (final phrase in ['折叠当前对话的非文字消息内容', '帮我把当前会话的非文字消息折叠起来']) {
        expect(await d.ask(phrase, voice: true), contains('按段折叠'));
        await tester.pump();
        expect(c.getThreadMeta('201', '2').hideNonTextItems, isTrue);
        expect(find.byTooltip('展开全部过程记录'), findsOneWidget);
        expect(find.textContaining('已折叠 2 条'), findsOneWidget);
        await tester.tap(find.textContaining('已折叠 2 条'));
        await tester.pump();
        expect(find.text('收起这 2 条'), findsOneWidget);
      }
      expect(c.getThreadMeta('202', '2').hideNonTextItems, isNull);
      expect(await d.ask('让T3接管当前对话', voice: true), contains('确认执行'));
      await d.ask('取消');
      expect(d.pending, isFalse);
      expect(await d.ask('打开工具箱'), contains('已打开'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(panels.visibleThread, isNull);
      expect(panels.available, isEmpty);
      expect(await d.ask('当前窗口的进度'), contains('没有范围内'));
      await d.ask('返回');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(panels.visibleThread, '201::2');
      await d.ask('返回首页');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byType(ChatScreen), findsNothing);
      expect(panels.visibleThread, isNull);
      expect(await d.ask('打开目录用量排行'), contains('排行'));
      await tester.pumpAndSettle();
      expect(find.byType(StatsScreen), findsOneWidget);
      expect(
        DefaultTabController.of(tester.element(find.byType(TabBar))).index,
        2,
      );
      expect(await d.ask('这个页面有哪些操作'), contains('刷新统计'));
      expect(await d.ask('帮我点击刷新统计按钮'), contains('正在刷新'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 3));
      expect(await d.ask('打开菜单'), contains('不支持'));
    },
  );

  testWidgets('a new named button is discoverable without a Jarvis branch', (
    tester,
  ) async {
    final c = _Client();
    final d = Dispatcher(c);
    var presses = 0;
    Widget build(int n, {bool enabled = true}) => MaterialApp(
      home: Scaffold(
        body: Row(
          children: List.generate(
            n,
            (i) => PageActionButton(
              client: c,
              tooltip: '预览构建报告',
              response: '已打开报告。',
              icon: const Icon(Icons.description),
              onPressed: enabled
                  ? () {
                      presses++;
                    }
                  : null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(build(1));
    expect(await d.ask('当前页面能做什么'), contains('预览构建报告'));
    expect(await d.ask('点击预览构建报告按钮', voice: true), '已打开报告。');
    await tester.tap(find.byIcon(Icons.description));
    expect(presses, 2);
    await tester.pumpWidget(build(2));
    expect(await d.ask('预览构建报告'), contains('同名'));
    await tester.pumpWidget(build(1, enabled: false));
    expect(JarvisControls.of(c).available, isEmpty);
    await tester.pumpWidget(build(0));
    expect(JarvisControls.of(c).available, isEmpty);
    expect(presses, 2);
  });

  for (final cancel in [false, true]) {
    testWidgets(
      'NLS final, delayed host, speech start and cancellation=$cancel',
      (tester) async {
        final c = _Client();
        final voice = JarvisSession(c)
          ..active = true
          ..ready = true
          ..asr = 'system';
        final speaks = <Map>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(JarvisSession.voice, (call) async {
          if (call.method == 'speak') speaks.add(call.arguments as Map);
          return true;
        });
        await voice.recognized('贾维斯，201上的测试跨端检索进展', 1, streaming: true);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 299));
        expect(speaks, isEmpty);
        await tester.pump(const Duration(milliseconds: 1));
        expect(speaks.single['text'], '我查一下最新消息。');
        await voice.event(const MethodCall('speechStarted', -1));
        expect(voice.firstSpeechMs, isNull);
        await voice.event(
          MethodCall('speechStarted', speaks.single['requestId']),
        );
        expect(voice.firstSpeechMs, isNotNull);
        await voice.event(const MethodCall('spoken', true));
        expect(voice.busy, isTrue);
        if (cancel) await voice.ask('取消', voiceInput: true);
        c.gate.complete();
        await tester.pump();
        expect(speaks, hasLength(2));
        expect(speaks.last['text'], contains(cancel ? '已取消' : '完成'));
        expect(voice.busy, isFalse);
        voice.stop();
        messenger.setMockMethodCallHandler(JarvisSession.voice, null);
        JarvisSession.voice.setMethodCallHandler(null);
        await tester.pump(const Duration(seconds: 3));
      },
    );
  }
}
