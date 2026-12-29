import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/jarvis/attention.dart';
import 'package:vibe_hub/jarvis/nls.dart';
import 'package:vibe_hub/jarvis/session.dart';
import 'package:vibe_hub/jarvis/utterance.dart';
import 'package:vibe_hub/services/codex_client.dart';

class _DelayedNls extends NlsStream {
  _DelayedNls(super.client);
  Completer<void>? handshake;
  final received = <int>[];
  @override
  bool audio(Uint8List frame) {
    received.add(frame.first);
    return true;
  }

  final ack = Completer<bool>();
  late void Function(String) update;
  late void Function(String) finalized;
  @override
  Future<void> start({
    required Future<void> Function() ready,
    required void Function(String) partial,
    required void Function(String) sentence,
    required void Function(String) error,
  }) async {
    update = partial;
    finalized = sentence;
    if (handshake != null) await handshake!.future;
    await ready();
  }

  @override
  Future<bool> finish() => ack.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 22);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late JarvisSession session;
  final methods = <String>[];
  setUp(() {
    methods.clear();
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(JarvisSession.voice, (call) async {
      methods.add(call.method);
      return true;
    });
    session = JarvisSession(CodexClient())
      ..ready = true
      ..tts = 'mute'
      ..asr = 'system';
    session.d.ai.provider = 'custom';
  });
  tearDown(() {
    session.stop();
    JarvisSession.voice.setMethodCallHandler(null);
    messenger.setMockMethodCallHandler(JarvisSession.voice, null);
  });

  testWidgets(
    'a separately finalized 行 completes 运行 without accepting standalone chatter',
    (tester) async {
      session.active = true;
      await session.recognized('贾维斯，多少项目正在运？', .92, streaming: true);
      await tester.pump(const Duration(milliseconds: 120));
      await session.recognized('行。', .91, streaming: true);
      expect(session.heard, '行。');
      await tester.pump(const Duration(milliseconds: 510));
      expect(session.log.where((r) => r.$1 == '我').single.$2, '多少项目正在运行');
      expect(Utterance.noise('行。'), isTrue);
      session.stop();
    },
  );

  for (final delay in [0, 60, 180, 320, 580, 810, 950, 1100, 1250, 1900]) {
    for (var frames = 1; frames <= 20; frames++) {
      testWidgets('sparse PTT: ${delay}ms handshake, $frames frames', (
        tester,
      ) async {
        session.dispose();
        final c = CodexClient();
        final fake = _DelayedNls(c)..handshake = Completer<void>();
        session = JarvisSession(c, stream: fake);
        await session.init();
        session.tts = 'mute';
        session.asr = 'nls';
        session.d.ai.provider = 'custom';
        await session.startPushToTalk();
        await tester.pump(const Duration(milliseconds: 1));
        expect(methods, contains('pcmStart'));
        final timer = Timer(
          Duration(milliseconds: delay),
          () => fake.handshake!.complete(),
        );
        for (var i = 0; i < frames; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          await session.event(
            MethodCall('pcm', Uint8List(3200)..first = i + 1),
          );
        }
        final result = session.finishPushToTalk();
        await tester.pump(const Duration(milliseconds: 160));
        expect(methods, contains('pcmStop'));
        final late = delay >= frames * 100 + 1360;
        if (late) await tester.pump(const Duration(milliseconds: 1200));
        if (timer.isActive)
          await tester.pump(
            Duration(
              milliseconds: delay - frames * 100 - 160 - (late ? 1200 : 0),
            ),
          );
        await tester.pump();
        if (!late) {
          fake.finalized('多少项目正在运行？');
          fake.ack.complete(true);
        }
        await tester.pump();
        await result;
        expect(
          fake.received,
          late ? isEmpty : List.generate(frames, (i) => i + 1),
        );
        expect(session.log.where((r) => r.$1 == '我'), hasLength(late ? 0 : 1));
        expect(session.active, isFalse);
        session.dispose();
        c.dispose();
      });
    }
  }

  for (final mode in ['silence', 'no-frames', 'failure', 'cancel']) {
    testWidgets('PTT $mode never dispatches a stale phrase', (tester) async {
      session.dispose();
      final c = CodexClient();
      final fake = _DelayedNls(c);
      if (mode == 'cancel') fake.handshake = Completer<void>();
      session = JarvisSession(c, stream: fake);
      await session.init();
      session.asr = 'nls';
      session.tts = 'mute';
      await session.startPushToTalk();
      await tester.pump(const Duration(milliseconds: 1));
      if (mode!='no-frames') {
        await session.event(
          MethodCall('pcm', Uint8List(9600)..first = mode == 'silence' ? 0 : 5),
        );
      }
      if (mode == 'cancel') {
        session.cancelPushToTalk();
        fake.handshake!.complete();
        await tester.pump();
        expect(fake.received, isEmpty);
      } else {
        fake.finalized('多少项目正在运行');
        if (mode == 'failure') session.nlsFailed('disconnected');
        final result = session.finishPushToTalk();
        fake.ack.complete(true);
        await tester.pump(const Duration(milliseconds: 200));
        await result;
        expect(session.status, contains(mode == 'failure' ? '连接断了' : '没收到声音'));
      }
      expect(session.log, isEmpty);
      expect(methods, isNot(contains('listen')));
      session.dispose();
      c.dispose();
    });
  }
  test('release before native start invalidates late callback',()async{
    await session.init();
    final starting=Completer<void>();
    final gate=Completer<bool>();
    messenger.setMockMethodCallHandler(JarvisSession.voice,(call)async{
      methods.add(call.method);
      if(call.method=='start') {
        starting.complete();
        return gate.future;
      }
      return true;
    });
    final opening=session.startPushToTalk();
    await starting.future.timeout(const Duration(seconds:2));
    expect(methods,contains('start'));
    await session.finishPushToTalk();
    gate.complete(true);
    await opening.timeout(const Duration(seconds:2));
    expect(session.active,isFalse);
    expect(methods, isNot(contains('listen')));
    expect(session.log,isEmpty);
  });

  for (final ok in [true, false]) {
    testWidgets(
      'PTT never submits a partial before the stream acknowledgement: $ok',
      (tester) async {
        session.dispose();
        final c = CodexClient();
        final fake = _DelayedNls(c);
        session = JarvisSession(c, stream: fake);
        await session.init();
        session.tts = 'mute';
        session.asr = 'nls';
        session.d.ai.provider = 'custom';
        await session.startPushToTalk();
        await tester.pump(const Duration(milliseconds: 1));
        expect(methods, contains('pcmStart'));
        fake.update('多少项目正在运？');
        await session.event(MethodCall('pcm',Uint8List(3200)..first=1));
        final result = session.finishPushToTalk();
        await tester.pump(const Duration(milliseconds: 700));
        expect(session.log, isEmpty);
        if (ok) {
          fake.finalized('多少项目正在运？');
          fake.finalized('行。');
        }
        fake.ack.complete(ok);
        await tester.pump();
        await result;
        expect(
          session.log.where((r) => r.$1 == '我').map((r) => r.$2),
          ok ? ['多少项目正在运行。'] : [],
        );
        expect(session.active, isFalse);
        session.stop();
      },
    );
  }

  test('ambient greetings and unfinished speech do not trigger progress', () {
    expect(Utterance.noise('喂，你好。'), isTrue);
    expect(Utterance.noise('喂，你好，查一下项目'), isFalse);
    expect(Utterance.isIncomplete('这个项目有两个问题，就是说。'), isTrue);
    expect(Utterance.shouldAnnounce('这个项目有两个问题，就是说。'), isFalse);
    expect(Utterance.shouldAnnounce('你你和你无关，我会说完的人'), isFalse);
    expect(Utterance.shouldAnnounce('帮我查一下额度'), isTrue);
  });
  test('partial wake previews never arm or consume a wake', () {
    final a = Attention();
    expect(a.canInterrupt('Jarvis', 1, now, pending: false), isTrue);
    expect(a.wakeAt, isNull);
    expect(a.accept('Jarvison', 1, now, pending: false), isNull);
    a.words = '小助手,小助';
    expect(a.accept('小助手，看进度', 1, now, pending: false), '看进度');
    expect(a.accept('Jarvis任务', 1, now, pending: false), isNull);
  });

  test(
    'follow-up permits speech fragments but rejects ambient conversations',
    () {
      final a = Attention()..lastReply = now;
      for (final s in [
        '那个今天吃什么',
        '她回家了吗',
        '现在几点了',
        '哎呀',
        '谢谢',
        '没多少钱',
        '你好',
        'Who is she?',
      ]) {
        expect(
          a.accept(s, 1, now, pending: false, continuing: true),
          isNull,
          reason: s,
        );
      }
      for (final s in ['第二个呢', '那近一小时呢', '126上的那个任务']) {
        expect(a.accept(s, 1, now, pending: false, continuing: true), s);
      }
      expect(
        a.accept(
          '那个',
          1,
          now.add(const Duration(seconds: 13)),
          pending: false,
          continuing: true,
        ),
        isNull,
      );
      a
        ..requireWake = false
        ..guardIncomplete = false;
      expect(a.accept('现在几点了', 1, now, pending: false), '现在几点了');
    },
  );

  test('merged fragments retain weakest known confidence and reset it', () {
    final u = Utterance()
      ..add('贾维斯，', confidence: .9)
      ..add('测试进度。', confidence: .77)
      ..add('测试进度');
    expect(u.confidence, .77);
    expect(u.take(), '贾维斯，测试进度。');
    expect(u.confidence, -1);
    expect(Utterance.mergeRequest('最近两小时。', '最近两小时有哪些任务'), '最近两小时有哪些任务');
    expect(Utterance.mergeRequest('发给126', '算了。'), '算了。');
    expect(Utterance.isIncomplete('资源是否饱和'), isFalse);
  });

  test(
    'noise and low confidence cannot interrupt TTS or leave stale partials',
    () async {
      session
        ..speaking = true
        ..partial = '测试'
        ..reply = '运行中有两项';
      for (final s in ['今天吃饭吗', '啊啊啊', '运行中有两项']) {
        await session.recognized(s, 1, streaming: true);
      }
      await session.recognized('贾维斯打开', .2, streaming: true);
      expect(session.partial, isEmpty);
      expect(session.speaking, isTrue);
      expect(methods, isNot(contains('stopSpeech')));
      expect(session.acceptedCount, 0);
    },
  );

  test(
    'late spoken events and trailing TTS instructions cannot self-confirm',
    () async {
      var calls = 0;
      session
        ..active = true
        ..speaking = true;
      session.d.confirmationPrefix = '贾维斯';
      session.reply = session.d.propose('向 126 发送', () async => '${++calls}');
      await session.interruptSpeech();
      await session.event(const MethodCall('spoken', false));
      await session.recognized('贾维斯确认执行', 1, streaming: true);
      await session.recognized('Jarvis，确认执行。', 1, streaming: true);
      expect(calls, 0);
      expect(session.feedback, isEmpty);
      expect(session.d.pending, isTrue);
    },
  );

  test(
    'concurrent punctuated confirmations execute once and keep the result',
    () async {
      final operation = Completer<String>();
      var calls = 0;
      session.d.propose('发送', () {
        calls++;
        return operation.future;
      });
      final first = session.ask('确认执行！');
      await session.ask('确认执行');
      operation.complete('执行成功');
      await first;
      expect(calls, 1);
      expect(session.reply, '执行成功');
      expect(session.busy, isFalse);
      expect(session.d.pending, isFalse);
    },
  );

  testWidgets('NLS waits 500ms for additions, skips low-confidence fragments', (
    tester,
  ) async {
    session.active = true;
    await session.recognized('贾维斯，最近2小时', .98, streaming: true);
    await tester.pump(const Duration(milliseconds: 300));
    await session.recognized('错误内容', .2, streaming: true);
    await session.recognized('有哪些任务', .9, streaming: true);
    await tester.pump(const Duration(milliseconds: 499));
    expect(session.acceptedCount, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(session.acceptedCount, 1);
    expect(session.log.last.$2, '最近2小时，有哪些任务');
    session.stop();
  });

  testWidgets('typed cancellation supersedes buffered voice', (tester) async {
    session.active = true;
    await session.recognized('贾维斯帮我', .91, streaming: true);
    await session.ask('取消');
    await tester.pump(const Duration(seconds: 16));
    expect(session.reply, '已取消。');
    expect(session.acceptedCount, 0);
    expect(session.feedback, isNot('已忽略未完成句子'));
    session.stop();
  });

  test(
    'push to talk dispatches once and ignores late ASR after release',
    () async {
      await session.init();
      session.tts = 'mute';
      session.asr = 'system';
      session.d.ai.provider = 'custom';
      final quiet = Completer<void>();
      messenger.setMockMethodCallHandler(JarvisSession.voice, (call) async {
        methods.add(call.method);
        if (call.method == 'quiet') await quiet.future;
        return true;
      });
      await session.startPushToTalk();
      await session.recognized('现在有多少正在运行的项目？', 1, streaming: true);
      final submitted = session.finishPushToTalk();
      await session.recognized('这是一条迟到的转写', 1, streaming: true);
      quiet.complete();
      await submitted;
      expect(session.log.where((row) => row.$1 == '我').map((row) => row.$2), [
        '现在有多少正在运行的项目？',
      ]);
      expect(session.reply, '当前有0个项目有任务运行。');
      expect(session.status, '已完成');
      expect(session.active, isFalse);
      expect(methods.where((method) => method == 'quiet'), hasLength(1));
    },
  );

  test('identical partials are not redrawn', () async {
    session.active = true;
    for (var i = 0; i < 20; i++) {
      await session.event(const MethodCall('partial', '贾维斯'));
    }
    expect(methods.where((m) => m == 'display'), hasLength(1));
  });
}
