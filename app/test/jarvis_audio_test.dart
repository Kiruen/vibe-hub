import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/jarvis/controls.dart';
import 'package:vibe_hub/jarvis/dispatcher.dart';
import 'package:vibe_hub/jarvis/search.dart';
import '../tool/jarvis_audio_cases.dart';
import '../tool/jarvis_replay.dart';
import '../tool/jarvis_scenarios.dart' show OutdoorRig;

void main() {
  test(
    'audio corpus: unique operation and target pairs with verified evidence',
    () async {
      final cases = scenarios();
      expect(cases.length, greaterThanOrEqualTo(200));
      expect(
        cases.map((c) => (c.op, c.target)).toSet(),
        hasLength(cases.length),
      );
      final misses = <String>[];
      for (final goal in [...probes, ...cases]) {
        final result = await checkVoice(goal, '贾维斯，${goal.text}。', .95);
        if (result != 'ok') misses.add('${goal.text}:$result');
      }
      expect(misses, isEmpty);
    },
  );

  test('ordinary spoken answers give the fact, not status records', () async {
    final c = OutdoorRig();
    addTearDown(c.dispose);
    final d = Dispatcher(c);
    Future<String> ask(String q) => d.ask(q, voice: true);
    expect(await ask('支付回调进度如何'), '重放验证已通过');
    expect(await ask('查看模型轨迹同步'), '用的是local-2，推理强度调到了高。');
    expect(await ask('语音降噪排了几条'), '还有3条在排队。');
    expect(await ask('支付回调的提问'), '现在没有要你回答的问题。');
    for (final q in ['查看提问缓存预热', '看看离线地图的变更', '支付回调的队列']) {
      final reply = await ask(q);
      expect(reply.runes.length, lessThanOrEqualTo(60));
      expect(reply, isNot(matches(RegExp(r'未知引擎|当前未运行|待处理 |\{|\[|Codex|T3'))));
    }
    expect(c.sent, isEmpty);
  });

  test(
    'phonetic fallback needs a unique title and cannot change a message',
    () async {
      final a = Entry('a', 'A', '向量索引', '', '', 'Codex');
      final b = Entry('b', 'B', '向量索引', '', '', 'Codex');
      expect(SearchIndex([a]).spokenTitle('项梁所引'), same(a));
      expect(SearchIndex([a, b]).spokenTitle('项梁索引'), isNull);
      expect(SearchIndex([a]).spokenTitle('项梁索引2'), isNull);
      expect(PanelCommand.parse('打开绘画列表'), isNull);
      expect(
        PanelCommand.parse('打开绘画列表', voice: true)?.action,
        PanelAction.threads,
      );
      final c = OutdoorRig();
      addTearDown(c.dispose);
      final d = Dispatcher(c);
      await d.ask('打开绘画支付', voice: true);
      expect(c.pages, isEmpty);
      await d.ask('给支付回调，打开绘画列表，检查项梁索引的模型', voice: true);
      expect(c.pages, isEmpty);
      expect(c.sent, isEmpty);
      expect(d.pending, isTrue);
      await d.ask('确认执行', voice: true);
      expect(c.sent.single, endsWith('打开绘画列表，检查项梁索引的模型'));
    },
  );

  if (const bool.fromEnvironment('NLS_REPLAY')) {
    test('local, synthetic ASR observations', () async {
      for (final pilot in [true, false]) {
        final file = File(
          'build/jarvis-audio/${pilot ? "pilot" : "outdoor"}.jsonl',
        );
        for (final recovered in [false, true]) {
          final result = await replay(
            file,
            pilot: pilot,
            recovered: recovered,
            verbose: recovered,
          );
          stdout.writeln(result.summary);
          expect(result.passed, isTrue, reason: result.summary);
        }
      }
    });
  }
}
