import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart' hide Fake;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/jarvis/controls.dart';
import 'package:vibe_hub/jarvis/dispatcher.dart';
import 'package:vibe_hub/jarvis/session.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/screens/chat_screen.dart';
import 'package:vibe_hub/screens/home_screen.dart';

import 'jarvis_test.dart' show Fake;

class _Client extends Fake {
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
    items: const [],
    more: false,
    before: null,
  );
  @override
  Future<void> unsubscribeThread(String hostId, String threadId) async {}
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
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
      expect(await d.ask('打开工具箱'), contains('已打开'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(panels.visibleThread, isNull);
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
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 3));
      expect(await d.ask('打开菜单'), contains('不支持'));
    },
  );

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
        await voice.recognized('贾维斯，测试跨端检索进展', 1, streaming: true);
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
