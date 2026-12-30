import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/models/chat_timeline.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/screens/chat_screen.dart';
import 'package:vibe_hub/screens/home_screen.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/services/draft_clipboard.dart';

class _OnlineStubClient extends CodexClient {
  @override
  bool get initialized => true;

  @override
  ActiveTransport transportForHost(String hostId) => ActiveTransport.direct;

  @override
  Future<ThreadSnapshotData> subscribeThread(String hostId, String threadId) async {
    final t = hosts[hostId]?.threads[threadId];
    return ThreadSnapshotData(
      threadId: threadId,
      hostId: hostId,
      title: t?.title ?? 'Test',
      cwd: t?.cwd ?? '',
      projectId: t?.projectId,
      status: t?.status ?? 'idle',
      activeSince: t?.activeSince,
      provider: t?.provider,
      items: const [],
      more: false,
      before: null,
    );
  }

  @override
  Future<void> unsubscribeThread(String hostId, String threadId) async {}
}

class _PausedQueueClient extends _OnlineStubClient {
  final starts = <Map<String, dynamic>>[];
  static const message = 'A paused follow-up';
  bool running = false;
  bool delivered = false;
  bool writerBusy = false;
  static const busyMessage = '当前回复仍在执行。回合结束后可继续队列。';

  @override
  Future<Map<String, dynamic>> request(String hostId, String method,
      Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    if (method == 'thread.queue') {
      return {
        'canStart': true,
        'items': [
          if (!delivered)
            {'id': 'queue-kept', 'clientId': 'original', 'kind': 'user', 'status': 'queued', 'text': message},
        ],
      };
    }
    if (method == 'thread.queueStart') {
      starts.add(params);
      if (writerBusy) return {'delivery': 'waiting'};
      if (running) throw Exception(busyMessage);
      delivered = true;
      return {'delivery': 'started'};
    }
    return {};
  }

  @override
  Future<ThreadSnapshotData> subscribeThread(String hostId, String threadId) async {
    return ThreadSnapshotData(
      hostId: hostId, threadId: threadId, title: 'Test', cwd: '',
      projectId: null, status: running ? 'active' : 'idle', more: false, before: null,
      items: [
        if (delivered)
          const ChatItem(id: 'delivered', clientId: 'original', kind: 'user', status: 'completed', text: message),
      ],
    );
  }
}

class _TurnActionClient extends _OnlineStubClient {
  String status = 'active';
  final actions = <String>[];
  final messages = <String>[];

  @override
  Future<ThreadSnapshotData> subscribeThread(String hostId, String threadId) async =>
      ThreadSnapshotData(
        hostId: hostId, threadId: threadId, title: 'Test', cwd: '',
        projectId: null, status: status, more: false, before: null, items: const [],
      );

  @override
  Future<Map<String, dynamic>> request(
    String hostId, String method, Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    if (method != 'thread.interrupt') return {};
    final action = params['action'] as String;
    actions.add(action);
    status = action == 'pause' ? 'paused' : 'stopped';
    return {'status': status};
  }

  @override
  Future<Map<String, dynamic>> sendMessage(
    String hostId, String threadId, String text, {
    List<PendingAttachment> attachments = const [],
    String? provider,
    String? model,
    String? effort,
    String? messageId,
  }) async {
    messages.add(text);
    status = 'active';
    return {'delivery': 'started'};
  }
}

class _DesktopDraftClient extends _OnlineStubClient {
  final draftRequests = <(String, String)>[];
  String? text = '电脑上还没发出的内容';

  @override
  Future<Map<String, dynamic>> request(
    String hostId,
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    if (method != 'thread.desktopDraft') return {};
    draftRequests.add((hostId, params['threadId'] as String));
    return {'text': text};
  }
}

class _T3QueuedAttachmentClient extends _OnlineStubClient {
  int sentAttachments = 0;

  @override
  Future<Map<String, dynamic>> sendMessage(
    String hostId,
    String threadId,
    String text, {
    List<PendingAttachment> attachments = const [],
    String? provider,
    String? model,
    String? effort,
    String? messageId,
  }) async {
    sentAttachments = attachments.length;
    return {'delivery': 'queued'};
  }
}

void main() {
  testWidgets('composer pauses with a draft, continues, and confirms termination', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final client = _TurnActionClient();
    final thread = CodexThread.fromJson({
      'id': 't3:turn-actions', 'hostId': 'h1', 'title': 'Test', 'status': 'active',
    });
    await tester.pumpWidget(MaterialApp(home: ChatScreen(client: client, thread: thread)));
    await tester.pump(const Duration(milliseconds: 400));
    final composer = find.byType(TextField);
    const draft = '保留这条补充';
    await tester.enterText(composer, draft);
    await tester.pump();

    final pause = find.byIcon(Icons.pause_rounded);
    final resume = find.byIcon(Icons.play_arrow_rounded);
    await tester.tap(pause);
    await tester.pump();
    expect(client.actions, ['pause']);
    expect(tester.widget<TextField>(composer).controller!.text, draft);
    expect(client.messages, isEmpty);

    await tester.tap(resume);
    await tester.pump(const Duration(milliseconds: 400));
    expect(client.messages, [draft]);

    await tester.longPress(pause);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('终止本轮'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.text('终止本轮？')), findsOneWidget);
    expect(client.actions, ['pause']);
    await tester.tap(find.descendant(of: dialog, matching: find.text('终止本轮')));
    await tester.pumpAndSettle();
    expect(client.actions, ['pause', 'stop']);
    expect(pause, findsNothing);
    expect(resume, findsNothing);
    await tester.pumpWidget(const SizedBox());
    client.dispose();
  });

  testWidgets('composer shows a zoomable draft image and keeps queued T3 messages visible', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final client = _T3QueuedAttachmentClient();
    final thread = CodexThread.fromJson({'id': 't3:thread', 'hostId': 'h1', 'title': 'Test'});
    final attachment = PendingAttachment(
      kind: 'image', name: 'draft.png', mime: 'image/png',
      bytes: base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aN7cAAAAASUVORK5CYII='),
    );
    await tester.pumpWidget(MaterialApp(home: ChatScreen(
      client: client, thread: thread, initialClip: DraftClip(text: 'caption', attachments: [attachment]),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Image));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.text('draft.png'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final composer = find.byType(TextField);
    await tester.tap(composer);
    await tester.pump();
    expect(tester.widget<TextField>(composer).focusNode!.hasFocus, isTrue);
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(composer).focusNode!.hasFocus, isFalse);
    expect(client.sentAttachments, 1);
    expect(find.text('已排队'), findsOneWidget);
    expect(find.text('caption'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    client.dispose();
  });

  testWidgets('desktop draft opens on demand and preserves the phone draft', (tester) async {
    const key = 'vibe_draft_h1_thread';
    const phoneDraft = '手机上还没发出的内容';
    SharedPreferences.setMockInitialValues({key: phoneDraft});
    final client = _DesktopDraftClient();
    final thread = CodexThread.fromJson({
      'id': 'thread',
      'hostId': 'h1',
      'title': 'Test',
    });
    await tester.pumpWidget(MaterialApp(home: ChatScreen(client: client, thread: thread)));
    await tester.pumpAndSettle();
    expect(client.draftRequests, isEmpty);

    Future<void> openDesktopDraft() async {
      await tester.tap(find.byIcon(Icons.menu_book_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看电脑草稿'));
      await tester.pumpAndSettle();
    }

    await openDesktopDraft();
    expect(client.draftRequests, [('h1', 'thread')]);
    expect(find.widgetWithText(SelectableText, client.text!), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, phoneDraft);

    client.text = null;
    await openDesktopDraft();
    expect(find.text('这条对话暂无电脑草稿。'), findsOneWidget);
    expect(client.draftRequests, [('h1', 'thread'), ('h1', 'thread')]);
    await tester.pumpWidget(const SizedBox());
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(key), phoneDraft);
    client.dispose();
  });

  for (final cancel in [false, true]) {
    testWidgets('wait for the original queue item; cancel=$cancel', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      SharedPreferences.setMockInitialValues({});
      final client = _PausedQueueClient()..writerBusy = true;
      final thread = CodexThread.fromJson({'id': 'thread', 'hostId': 'h1', 'title': 'Test'});
      await tester.pumpWidget(MaterialApp(home: ChatScreen(client: client, thread: thread)));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('继续队列'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('等待空闲 · 取消'), findsOneWidget);
      if (cancel) await tester.tap(find.textContaining('等待空闲 · 取消'));
      client.writerBusy = false;
      await tester.pump(const Duration(seconds: 11));
      await tester.pump(const Duration(milliseconds: 300));
      expect(client.starts.length, cancel ? 1 : 2);
      expect(client.starts.last, {'threadId': 'thread', 'queueId': 'kept'});
      expect(client.delivered, !cancel);
      expect(find.text(_PausedQueueClient.message), findsOneWidget);
    });
  }
  TestWidgetsFlutterBinding.ensureInitialized();

  test('CodexThread preserves activeSince across JSON and copyWith', () {
    final t = CodexThread.fromJson({
      'id': 't3:abc',
      'hostId': 'h1',
      'title': 'CoCamera build',
      'preview': 'T3 · antigravity',
      'cwd': 'C:/Projects/Capable',
      'status': 'active',
      'activeSince': 1798179900,
      'updatedAt': 1798179950,
      'createdAt': 1798179800,
      'provider': 'antigravity',
    });
    expect(t.activeSince, 1798179900);
    expect(t.toJson()['activeSince'], 1798179900);
    expect(t.copyWith(status: 'idle', clearActiveSince: true).activeSince, isNull);
  });

  test('mergeItems deduplicates optimistic user image bubble against stripped T3 echo', () {
    final local = ChatItem(
      id: 'local-123',
      clientId: 'm-local-123',
      kind: 'user',
      text: '拍照 开始录像超时',
      status: 'completed',
      attachments: const [ChatAttachment(kind: 'image', name: 'shot.jpg', mime: 'image/jpeg')],
    );
    final remote = ChatItem(
      id: 't3-msg-999',
      kind: 'user',
      text: '拍照 开始录像超时',
      status: 'completed',
      attachments: const [ChatAttachment(kind: 'image', name: 'shot.jpg', mime: 'image/jpeg', path: 'C:/tmp/shot.jpg')],
    );
    final items = [local];
    mergeItems(items, [remote]);
    expect(items.length, 1);
    expect(items.first.id, 't3-msg-999');
  });

  testWidgets('HomeScreen displays 运行中 badge for active T3 thread', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final client = _OnlineStubClient();
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final activeThread = CodexThread(
      id: 't3:cam-1',
      hostId: 'h1',
      title: 'Capclip 协摄像头卡顿与连接优化',
      preview: 'T3 · antigravity',
      cwd: 'C:/Projects/Capable',
      projectId: 'p1',
      pinned: false,
      status: 'active',
      activeSince: nowSec - 125,
      updatedAt: nowSec,
      createdAt: nowSec - 300,
      provider: 'antigravity',
    );
    client.hosts['h1'] = CodexHost(
      id: 'h1',
      name: '168',
      online: true,
      projects: const [CodexProject(id: 'p1', name: 'Capable', path: 'C:/Projects/Capable')],
      threads: {'t3:cam-1': activeThread},
    );

    await tester.pumpWidget(MaterialApp(home: HomeScreen(client: client)));
    await tester.pump();

    expect(find.text('运行中'), findsWidgets);
    expect(find.text('Capclip 协摄像头卡顿与连接优化'), findsWidgets);
  });

  testWidgets('ChatScreen initializes elapsed timer from server activeSince instead of 0s', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final client = _OnlineStubClient();
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final activeThread = CodexThread(
      id: 't3:cam-1',
      hostId: 'h1',
      title: 'Capclip 协摄像头卡顿与连接优化',
      preview: 'T3 · antigravity',
      cwd: 'C:/Projects/Capable',
      projectId: 'p1',
      pinned: false,
      status: 'active',
      activeSince: nowSec - 125,
      updatedAt: nowSec,
      createdAt: nowSec - 300,
      provider: 'antigravity',
    );
    client.hosts['h1'] = CodexHost(
      id: 'h1',
      name: '168',
      online: true,
      projects: const [CodexProject(id: 'p1', name: 'Capable', path: 'C:/Projects/Capable')],
      threads: {'t3:cam-1': activeThread},
    );

    await tester.pumpWidget(MaterialApp(home: ChatScreen(client: client, thread: activeThread)));
    await tester.pump(const Duration(milliseconds: 100));

    final match = find.byWidgetPredicate(
      (w) =>
          w is Text &&
          RegExp(r'^(?:\d+m \d+s|\d+s)$').hasMatch((w.data ?? '').trim()),
    );
    expect(match, findsOneWidget);
    final label = (tester.widget(match) as Text).data!.trim();
    final minMatch = RegExp(r'^(\d+)m (\d+)s$').firstMatch(label);
    final seconds = minMatch != null
        ? int.parse(minMatch.group(1)!) * 60 + int.parse(minMatch.group(2)!)
        : int.parse(RegExp(r'^(\d+)s$').firstMatch(label)!.group(1)!);
    expect(seconds, greaterThanOrEqualTo(120));
  });

  testWidgets('ChatScreen continues the original queued item and displays only its delivered echo', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final client = _PausedQueueClient();
    final thread = CodexThread.fromJson({
      'id': 'existing-thread', 'hostId': 'h1', 'title': 'Test', 'status': 'idle',
    });
    await tester.pumpWidget(MaterialApp(home: ChatScreen(client: client, thread: thread)));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('继续队列'), findsOneWidget);
    await tester.tap(find.text('继续队列'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(client.starts, [{'threadId': 'existing-thread', 'queueId': 'kept'}]);
    expect(find.text('继续队列'), findsNothing);
    expect(find.text(_PausedQueueClient.message), findsOneWidget);
  });

  testWidgets('ChatScreen asks the host to continue even when it shows a running turn', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final client = _PausedQueueClient()..running = true;
    final thread = CodexThread.fromJson({
      'id': 'running-thread', 'hostId': 'h1', 'title': 'Test', 'status': 'active',
    });
    await tester.pumpWidget(MaterialApp(home: ChatScreen(client: client, thread: thread)));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.text('继续队列'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(_PausedQueueClient.busyMessage), findsOneWidget);
    expect(find.text('已排队'), findsOneWidget);

    client.running = false;
    await tester.tap(find.text('继续队列'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(client.starts, [
      {'threadId': 'running-thread', 'queueId': 'kept'},
      {'threadId': 'running-thread', 'queueId': 'kept'},
    ]);
    expect(find.text('继续队列'), findsNothing);
    expect(find.text(_PausedQueueClient.message), findsOneWidget);
  });

  testWidgets('HomeScreen displays 草稿 and 笔记 badges on row 2 when drafts or notes exist', (tester) async {
    SharedPreferences.setMockInitialValues({
      'vibe_draft_h1_t3:draft-1': '按钮一定要修哦',
      'attachments:vibe_draft_h1_t3:draft-2': ['{"id":"vh-1-1","kind":"image","name":"a.png","mime":"image/png"}'],
      'vibe_notes_h1_t3:draft-1': ['{"id":"n1","text":"记住修复结论","createdAt":1,"updatedAt":1}'],
    });
    final client = _OnlineStubClient();
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    client.hosts['h1'] = CodexHost(
      id: 'h1',
      name: '168',
      online: true,
      projects: const [CodexProject(id: 'p1', name: 'Capable', path: 'C:/Projects/Capable')],
      threads: {
        't3:draft-1': CodexThread(
          id: 't3:draft-1', hostId: 'h1', title: 'Text Draft Thread', preview: '',
          cwd: 'C:/Projects/Capable', projectId: 'p1', pinned: true,
          status: 'idle', updatedAt: nowSec, createdAt: nowSec - 10, provider: 'antigravity',
        ),
        't3:draft-2': CodexThread(
          id: 't3:draft-2', hostId: 'h1', title: 'Image Draft Thread', preview: '',
          cwd: 'C:/Projects/Capable', projectId: 'p1', pinned: true,
          status: 'idle', updatedAt: nowSec - 5, createdAt: nowSec - 20, provider: 'antigravity',
        ),
        't3:clean': CodexThread(
          id: 't3:clean', hostId: 'h1', title: 'Clean Thread', preview: '',
          cwd: 'C:/Projects/Capable', projectId: 'p1', pinned: true,
          status: 'idle', updatedAt: nowSec - 10, createdAt: nowSec - 30, provider: 'antigravity',
        ),
      },
    );

    await tester.pumpWidget(MaterialApp(home: HomeScreen(client: client)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Pinned threads from today render in both 置顶 and 今天 sections.
    expect(find.text('Text Draft Thread'), findsNWidgets(2));
    expect(find.text('Image Draft Thread'), findsNWidgets(2));
    expect(find.text('Clean Thread'), findsNWidgets(2));
    expect(find.text('草稿'), findsNWidgets(4));
    expect(find.text('笔记'), findsNWidgets(2));
  });

  testWidgets('ChatScreen folds all non-text items into a single latest-activity row', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final client = _FoldTimelineClient();
    final thread = CodexThread.fromJson({
      'id': 'fold-thread', 'hostId': 'h1', 'title': 'Fold Test', 'status': 'active',
    });
    await tester.pumpWidget(MaterialApp(home: ChatScreen(client: client, thread: thread)));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('用户第一句'), findsOneWidget);
    expect(find.text('AI第一句回复'), findsOneWidget);
    // Defaults to per-block collapsed: Block 1 has [t1] (1 item), Block 2 has [t2, t3] (2 items).
    expect(find.text('out1'), findsNothing);
    expect(find.text('out2'), findsNothing);
    expect(find.text('running'), findsNothing);
    expect(find.text('已折叠 1 条'), findsOneWidget);
    expect(find.text('已折叠 2 条'), findsOneWidget);
    expect(find.text('latest-cmd-3'), findsWidgets);
    // Collapsed command summary renders on a separate line below the status/count header.
    final block2SummaryRect = tester.getRect(find.text('已折叠 2 条'));
    final block2CmdRect = tester.getRect(find.text('latest-cmd-3').first);
    expect(block2CmdRect.top, greaterThanOrEqualTo(block2SummaryRect.bottom - 0.5));
    expect((block2CmdRect.left - block2SummaryRect.left).abs(), lessThan(24));
    expect(client.getThreadMeta('h1', 'fold-thread').hideNonTextItems, isNull);

    // Button sits directly to the left of the running task strip.
    final btnRect = tester.getRect(find.byTooltip('展开全部过程记录'));
    final stripRect = tester.getRect(find.text('latest-cmd-3').last);
    expect(btnRect.right, lessThanOrEqualTo(stripRect.left));
    expect((btnRect.center.dy - stripRect.center.dy).abs(), lessThan(18));

    // Tapping Block 2 expands ONLY Block 2; Block 1 stays collapsed.
    await tester.tap(find.text('已折叠 2 条'));
    await tester.pump();

    expect(find.text('out1'), findsNothing);
    expect(find.text('已折叠 1 条'), findsOneWidget);
    expect(find.text('older-cmd-2'), findsOneWidget);
    expect(find.text('已折叠 2 条'), findsNothing);
    expect(find.text('收起这 2 条'), findsOneWidget);
    expect(client.getThreadMeta('h1', 'fold-thread').hideNonTextItems, isNull);

    // Collapsing just Block 2 restores its collapsed row.
    await tester.tap(find.text('收起这 2 条'));
    await tester.pump();
    expect(find.text('older-cmd-2'), findsNothing);
    expect(find.text('已折叠 2 条'), findsOneWidget);

    // Global tap to expand -> expands ALL blocks and persists false on this thread only.
    await tester.tap(find.byTooltip('展开全部过程记录'));
    await tester.pump();

    expect(find.text('older-cmd-1'), findsOneWidget);
    expect(find.text('older-cmd-2'), findsOneWidget);
    expect(find.text('latest-cmd-3'), findsWidgets);
    expect(find.text('已折叠 1 条'), findsNothing);
    expect(find.text('已折叠 2 条'), findsNothing);
    expect(client.getThreadMeta('h1', 'fold-thread').hideNonTextItems, false);
    expect(client.getThreadMeta('h1', 'other-thread').hideNonTextItems, isNull);

    // Global tap to collapse -> persists true on this thread.
    await tester.tap(find.byTooltip('折叠非文字内容（仅保留最新动静）'));
    await tester.pump();

    expect(find.text('out1'), findsNothing);
    expect(find.text('out2'), findsNothing);
    expect(find.text('已折叠 1 条'), findsOneWidget);
    expect(find.text('已折叠 2 条'), findsOneWidget);
    expect(client.getThreadMeta('h1', 'fold-thread').hideNonTextItems, true);

    // Expand all and reopen the same thread to confirm persisted state.
    await tester.tap(find.byTooltip('展开全部过程记录'));
    await tester.pump();
    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(key: const ValueKey('reopen'), client: client, thread: thread),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('older-cmd-1'), findsOneWidget);
    expect(find.text('older-cmd-2'), findsOneWidget);
    expect(find.text('已折叠 1 条'), findsNothing);
    expect(find.text('已折叠 2 条'), findsNothing);
  });

  testWidgets('ChatScreen keeps fold button above composer even when idle', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final client = _FoldTimelineClient(status: 'idle');
    final thread = CodexThread.fromJson({
      'id': 'fold-idle', 'hostId': 'h1', 'title': 'Fold Idle', 'status': 'idle',
    });
    await tester.pumpWidget(MaterialApp(home: ChatScreen(client: client, thread: thread)));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 300));

    final btnRect = tester.getRect(find.byTooltip('展开全部过程记录'));
    final inputRect = tester.getRect(find.byType(TextField));
    expect(btnRect.bottom, lessThanOrEqualTo(inputRect.top));
  });
}

class _FoldTimelineClient extends _OnlineStubClient {
  _FoldTimelineClient({this.status = 'active'});
  final String status;

  @override
  Future<ThreadSnapshotData> subscribeThread(String hostId, String threadId) async {
    return ThreadSnapshotData(
      hostId: 'h1',
      threadId: threadId,
      title: 'Fold Test',
      cwd: '',
      projectId: null,
      status: status,
      more: false,
      before: null,
      items: [
        ChatItem(id: 'u1', kind: 'user', status: 'completed', text: '用户第一句'),
        ChatItem(id: 't1', kind: 'tool', status: 'completed', title: 'older-cmd-1', text: 'out1'),
        ChatItem(id: 'a1', kind: 'assistant', status: 'completed', text: 'AI第一句回复'),
        ChatItem(id: 't2', kind: 'tool', status: 'completed', title: 'older-cmd-2', text: 'out2'),
        ChatItem(id: 't3', kind: 'tool', status: 'streaming', title: 'latest-cmd-3', text: 'running'),
      ],
    );
  }
}
