import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/screens/chat_screen.dart';
import 'package:vibe_hub/services/codex_client.dart';

class _Client extends CodexClient {
  final calls = <(String, String, Map<String, dynamic>)>[];

  @override
  ActiveTransport transportForHost(String hostId) => ActiveTransport.direct;

  @override
  Future<void> unsubscribeThread(String hostId, String threadId) async {}

  @override
  Future<ThreadSnapshotData> subscribeThread(String hostId, String threadId) async {
    return ThreadSnapshotData(
      hostId: hostId, threadId: threadId, title: 'Test', cwd: '/work',
      projectId: 'main', status: 'idle', more: false, before: null,
      items: const [
        ChatItem(id: 'u', kind: 'user', text: 'question', status: 'completed'),
        ChatItem(id: 't', kind: 'tool', text: 'private output', status: 'completed'),
        ChatItem(id: 'a', kind: 'assistant', text: 'answer', status: 'completed'),
        ChatItem(id: 'later', kind: 'user', text: 'later', status: 'completed'),
      ],
    );
  }

  @override
  Future<Map<String, dynamic>> request(String hostId, String method,
      Map<String, dynamic> params, {Duration timeout = const Duration(seconds: 25)}) async {
    if (method == 'thread.queue') return {};
    calls.add((hostId, method, params));
    return {'threadId': 'branch'};
  }
}

void main() {
  testWidgets('draft keeps text and sends to the selected host and directory', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(390, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = _Client();
    for (final host in ['local', 'remote']) {
      client.hosts[host] = CodexHost(
        id: host, name: host, online: true, threads: {},
        projects: [CodexProject(id: 'p', name: 'Project $host', path: '/$host')],
      );
    }
    final draft = CodexThread.fromJson({
      'id': '', 'hostId': 'local', 'title': '新对话', 'projectId': 'p', 'cwd': '/local',
    });
    await tester.pumpWidget(MaterialApp(home: ChatScreen(client: client, thread: draft)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'keep this draft');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Project local'));
    await tester.pumpAndSettle();
    expect(find.text('原机器 · 原项目（默认）'), findsNothing);
    await tester.tap(find.text('remote'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Project remote'));
    await tester.pumpAndSettle();
    expect(find.text('remote'), findsOneWidget);
    expect(find.text('Project remote'), findsOneWidget);
    expect(find.text('keep this draft'), findsOneWidget);
    await tester.tap(find.textContaining('ChatGPT').first);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Codex').first);
    await tester.pumpAndSettle();
    expect(find.text('Project remote'), findsOneWidget);
    expect(find.text('keep this draft'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pump(const Duration(milliseconds: 400));
    final (host, _, params) = client.calls.singleWhere((c) => c.$2 == 'thread.start');
    expect(host, 'remote');
    expect(params['cwd'], '/remote');
    expect(find.byIcon(Icons.unfold_more_rounded), findsOneWidget);
    expect(find.byIcon(Icons.unfold_less_rounded), findsNothing);
  });

  for (final destination in ['default', 'local', 'remote', 'cancel']) {
    testWidgets('branch from assistant reply: $destination', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final client = _Client();
      for (final host in ['local', 'remote', 'offline']) {
        client.hosts[host] = CodexHost(
          id: host, name: host, online: host != 'offline', threads: {},
          projects: [
            if (host == 'local') const CodexProject(id: 'main', name: 'Main', path: '/work'),
            CodexProject(id: 'p', name: 'Project $host', path: '/$host'),
          ],
        );
      }
      final thread = CodexThread.fromJson({
        'id': 'original', 'hostId': 'local', 'title': 'Test', 'projectId': 'main', 'cwd': '/work',
      });
      await tester.pumpWidget(MaterialApp(home: ChatScreen(client: client, thread: thread)));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('创建对话分支'));
      await tester.pumpAndSettle();
      expect(find.text('离线'), findsOneWidget);
      expect(client.calls, isEmpty);
      if (destination == 'cancel') {
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(client.calls, isEmpty);
        return;
      }
      if (destination == 'default') {
        await tester.tap(find.text('原机器 · 原项目（默认）'));
      } else {
        await tester.tap(find.descendant(of: find.byType(ExpansionTile), matching: find.text(destination)));
        await tester.pumpAndSettle();
        final entry = find.text('Project $destination');
        await tester.ensureVisible(entry);
        await tester.tap(entry);
      }
      await tester.pumpAndSettle();
      final (host, method, params) = client.calls.single;
      final remote = destination == 'remote';
      expect(host, remote ? 'remote' : 'local');
      expect(params['projectId'], destination == 'default' ? null : 'p');
      if (remote) {
        expect(method, 'thread.importBranch');
        expect(params['messages'], [
          {'kind': 'user', 'text': 'question'}, {'kind': 'assistant', 'text': 'answer'},
        ]);
      } else {
        expect(method, destination == 'default' ? 'thread.fork' : 'thread.forkToProject');
        expect(params['itemId'], 'a');
        expect(params['trailingTurns'], 1);
      }
      final branch = tester.widget<ChatScreen>(find.byType(ChatScreen)).thread;
      expect(branch.hostId, host);
      expect(branch.cwd, destination == 'default' ? '/work' : '/$host');
    });
  }
}
