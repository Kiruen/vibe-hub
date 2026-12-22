import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/jarvis/dispatcher.dart';
import 'package:vibe_hub/jarvis/scope.dart';
import 'package:vibe_hub/jarvis/search.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/services/codex_client.dart';

class Fake extends CodexClient {
  final sent = <String>[];
  int reads = 0;
  Fake() {
    for (final h in ['201', '202']) {
      hosts[h] = CodexHost(
        id: h,
        name: h,
        online: true,
        projects: [],
        threads: {
          for (final age in [2, 90])
            '$age': CodexThread(
              id: '$age',
              hostId: h,
              title: '测试跨端检索',
              preview: '',
              cwd: 'test',
              projectId: null,
              pinned: false,
              status: 'idle',
              updatedAt:
                  DateTime.now()
                      .subtract(Duration(minutes: age))
                      .millisecondsSinceEpoch ~/
                  1000,
              createdAt: 1,
            ),
        },
      );
    }
  }
  @override
  String hostShortLabel(String hostId) => hostId;
  @override
  Future<Map<String, dynamic>> request(
    String h,
    String method,
    Map<String, dynamic> p, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    if (method == 'history.search') return {'hits': []};
    if (method == 'thread.read') {
      reads++;
      return {
        'thread': {
          'hostId': h,
          'id': p['threadId'],
          'items': [
            {'id': 'a', 'kind': 'assistant', 'text': '完成'},
          ],
        },
      };
    }
    sent.add('$h:${p["threadId"]}:${p["text"]}');
    return {'delivery': 'queued'};
  }
}

void main() {
  late Fake c;
  late Dispatcher d;
  setUp(() {
    c = Fake();
    d = Dispatcher(c);
  });
  test('host time topic no clarification', () async {
    expect(await d.ask('202上刚才聊的那个跨端检索进度如何'), contains('完成'));
    expect(d.current!.id, '202::2');
    expect(d.choices.length, 1);
    expect(c.sent, isEmpty);
  });
  test('send once only after confirmation', () async {
    await d.ask('给202上刚才聊的那个跨端检索，增加测试');
    expect(c.sent, isEmpty);
    expect(await d.ask('确认执行'), contains('排队'));
    await d.ask('确认执行');
    expect(c.sent, ['202:2:增加测试']);
  });
  test('cancel invalidates command', () async {
    await d.ask('告诉201上跨端检索，检查');
    await d.ask('取消');
    await d.ask('确认执行');
    expect(c.sent, isEmpty);
  });
  test('speech spacing is not the command delimiter', () async {
    await d.ask('给 202 上 刚才聊的那个跨端检索，继续压测');
    await d.ask('确认执行');
    expect(c.sent, ['202:2:继续压测']);
  });
  test('expired command never sent', () async {
    await d.ask('告诉201上跨端检索，检查');
    d.expires = DateTime(2000);
    await d.ask('确认执行');
    expect(c.sent, isEmpty);
  });
  test('relative range excludes other machines and days', () {
    final now = DateTime(2025, 2, 1, 9);
    final scope = Scope.parse('201上昨天聊的那个检索', ['201'], now);
    expect(scope.query, '检索');
    expect(scope.allows('201', DateTime(2025, 1, 31)), true);
    expect(scope.allows('202', DateTime(2025, 1, 31)), false);
    expect(scope.allows('201', now), false);
  });
  test('ordinal correction', () async {
    await d.ask('201上的跨端检索');
    await d.ask('第二个');
    expect(d.current!.id, '201::90');
  });
  test('time can precede machine in spoken query', () async {
    await d.ask('刚才202上聊的那个跨端检索');
    expect(d.current!.id, '202::2');
  });
  test('explicit send with status terms is still a send', () async {
    await d.ask('告诉202上刚才聊的那个跨端检索，检查运行中的任务和主机状态');
    expect(d.pending, true);
    await d.ask('确认执行');
    expect(c.sent, ['202:2:检查运行中的任务和主机状态']);
  });
  test(
    'selected conversation supports follow-up without repeating title',
    () async {
      await d.ask('202上刚才聊的那个跨端检索');
      await d.ask('刚才那个的进度');
      expect(d.current!.id, '202::2');
      expect(c.sent, isEmpty);
    },
  );
  test('fusion preserves strong titles and deduplicates signals', () {
    final title = Entry('a', '201', '部署测试', '', '', 'Codex');
    final body = Entry('b', '201', '别的任务', '部署测试', '', 'Codex');
    expect(
      fuseCandidates([(title, 12)], [body], [body, title]).map((e) => e.id),
      ['a', 'b'],
    );
  });
  test('spoken relative ranges preserve the two-hour filter', () {
    final now = DateTime(2026, 12, 22, 15, 26);
    for (final phrase in [
      '最近2个小时有哪些任务',
      '近两小时有哪些任务',
      '过去两个小时有哪些任务',
      '最近 ２ 个 小时有哪些任务',
      '2小时内有哪些任务',
      '有哪些任务在最近2个小时',
      '202上最近2个小时有哪些任务',
      '最近二小时202上有哪些任务',
    ]) {
      final range = Scope.parse(phrase, ['201', '202'], now);
      expect(
        range.after,
        now.subtract(const Duration(hours: 2)),
        reason: phrase,
      );
      expect(range.timeLabel, '近2小时', reason: phrase);
      expect(range.invalidTime, false, reason: phrase);
      expect(
        range.allows('202', now.subtract(const Duration(minutes: 121))),
        false,
        reason: phrase,
      );
      expect(
        range.allows('202', now.subtract(const Duration(minutes: 119))),
        true,
        reason: phrase,
      );
    }
    expect(
      Scope.parse('最近一个半小时有哪些任务', [], now).after,
      now.subtract(const Duration(minutes: 90)),
    );
    expect(
      Scope.parse('最近半小时有哪些任务', [], now).after,
      now.subtract(const Duration(minutes: 30)),
    );
  });
  test(
    'recent task overview filters 900 old records without reading histories',
    () async {
      final host = c.hosts['201']!;
      final now = DateTime.now();
      for (var i = 0; i < 900; i++) {
        host.threads['old$i'] = CodexThread(
          id: 'old$i',
          hostId: '201',
          title: '历史任务$i',
          preview: '过时的回复',
          cwd: 'test',
          projectId: null,
          pinned: false,
          status: 'idle',
          updatedAt:
              now.subtract(const Duration(hours: 3)).millisecondsSinceEpoch ~/
              1000,
          createdAt: 1,
        );
      }
      final summary = await d.ask('最近2个小时有哪些任务');
      expect(summary, startsWith('近2小时共4项'));
      expect(summary, contains('还有1项'));
      expect(summary, isNot(contains('历史任务')));
      expect(summary.runes.length, lessThan(140));
      expect(c.reads, 0);
      expect(d.choices.length, 3);
      final next = await d.ask('还有呢');
      expect(next, isNot(contains('历史任务')));
      expect(d.choices.length, 1);
      expect(c.reads, 0);
      await d.ask('第一个');
      expect(c.reads, 1);
    },
  );
  test('invalid time range never expands to entire catalog', () async {
    final reply = await d.ask('最近2个月有哪些任务');
    expect(reply, contains('时间范围'));
    expect(c.reads, 0);
  });
}
