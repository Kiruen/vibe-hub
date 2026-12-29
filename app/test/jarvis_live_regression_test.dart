import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/jarvis/dispatcher.dart';
import 'package:vibe_hub/jarvis/live_queries.dart';
import 'package:vibe_hub/jarvis/scope.dart';
import '../tool/jarvis_scenarios.dart' show OutdoorRig;

class _Client extends OutdoorRig {
  final quotaHosts = <String>[];
  @override
  Future<Map<String, dynamic>> fetchHostQuota(
    String hostId, {
    bool force = false,
  }) async {
    quotaHosts.add(hostId);
    return {
      'codex': {'loggedIn': true, 'primaryUsedPct': 25, 'secondaryUsedPct': 63},
      'options': [
        {'id': 'primary', 'usedPct': 25},
      ],
    };
  }
}

void main() {
  test('running questions and sparse follow-ups never become title searches', () async {
    final c=_Client();
    addTearDown(c.dispose);
    var d=Dispatcher(c);
    for(final speech in ['现在还有项目在运行吗？','现在正在运行的项目呀。','然后看看还有没有在运行的。','还有哪些项目在跑','现在还有没有项目正在执行']) {
      d=d.fork();
      final answer=await d.ask(speech,voice:true);
      expect(d.decision,'active-list',reason:speech);
      expect(answer,contains('6个项目'),reason:speech);
      expect(answer,contains('支付回调'));
      expect(d.choices,hasLength(3));
    }
    expect(c.reads,0);
    expect(c.sent,isEmpty);
    expect(await d.ask('201上现在还有项目在运行吗',voice:true),contains('3个项目'));
    expect(await d.fork().ask('然后看看还有没有在运行的',voice:true),contains('3个项目'));
    for(final s in ['支付回调还在运行吗','中断正在运行的项目','给支付回调，看看还有没有在运行的','有几个项目在跑']) {
      expect(LiveQuery.runningList(s),isFalse);
    }
  });

  test('time scoped digest reads recent results and preserves ordinals', () async {
    final c=_Client();
    addTearDown(c.dispose);
    final d=Dispatcher(c);
    final answer=await d.ask('我看一下最近1个小时有哪些项目的运行，他们的结果',voice:true);
    expect(answer,contains('6个'));
    expect(answer,contains('重放验证已通过'));
    expect(answer,contains('命中率升至九成'));
    expect(c.reads,3);
    expect(await d.fork().ask('那第二个吧',voice:true),contains('命中率升至九成'));
    expect(c.sent,isEmpty);
  });
  test(
    'spoken project status, clarification and incomplete active list',
    () async {
      final c = _Client();
      addTearDown(c.dispose);
      final d = Dispatcher(c);
      expect(LiveQuery.projectName('那个web hub的APP啊。'), 'webhub');
      expect(LiveQuery.projectName('那个APP项目如何了呀？'), 'app');
      expect(await d.ask('那个APP项目如何了呀？', voice: true), contains('选哪个'));
      expect(await d.ask('那个app2的APP啊。', voice: true), contains('app2'));
      expect(d.decision, 'project-latest');
      expect(await d.ask('跑的绘画吗', voice: true), contains('运行中'));
      expect(c.sent, isEmpty);
    },
  );
  final cases = <String, String>{
    for (final s in [
      '查询一下用量',
      '看一下最新用量',
      '查一下我的COAX最新用量',
      '今天codex的用量如何',
      '现在扣袋子还有多少用量，额度',
      '这个扣袋子还有多少额度',
      '我还有多少额度',
      '配额',
      '额度',
      '还有多少用量',
      '还剩多少额度',
      '现在还剩多少配额',
      '我的额度还剩多少',
      '本周还剩多少额度',
      '帮我查下用量',
      'Codex还剩多少',
      'Codex的额度呢',
      '最新配额',
      '查询一下我的剩余额度',
      '我还剩多少用量',
      '查扣戴克斯用量',
      '查一下扣得克斯的额度',
      '查看Code X配额',
      '现在扣带子还剩多少用量',
      'Codex用量还有多少',
      '今天还有多少配额',
      '能查一下我的额度吗',
      '看下我的用量吧',
    ])
      s: s.contains('本周') ? '37%' : '75%',
    for (final s in [
      '有多少项目正在运',
      '多少项目正在运',
      '有几个项目在跑',
      '现在有几个赛跑了',
      '应该有几个在跑的',
      '跑着的任务有几个',
      '有几个正在跑',
      '跑了几个任务',
      '正在跑的有多少',
      '现在在跑的有几个',
      '现在有几个在跑了',
      '有多少个项目正在运行',
      '正在运行的项目有多少个',
      '正在跑的项目有几个',
      '在跑的会话有多少',
      '现在有多少个任务在运行',
      '多少任务在跑',
      '现在有几个在运行的',
      '有几个项目还在跑',
      '有几条任务正在跑',
      '有多少会话在跑',
      '多少个任务正在执行',
      '现在还有几个项目没跑完',
      '运行中的对话有几个',
      '有几个在跑的',
      '帮我看下有多少项目在跑',
    ])
      s: '6个',
    '置顶的有多少': '0个',
    '有多少绘画': '16个',
    '有几个会话': '16个',
    '未读的有几个': '8个',
    '多少条未读': '8个',
    '有多少个未读对话': '8个',
    '我有几个置顶的会话': '0个',
    '置顶了几个': '0个',
    '我有多少个对话': '16个',
    '现在有几个项目': '16个',
    '总共有多少个项目': '16个',
    '现在有几个会话未读': '8个',
    '置顶会话有几个': '0个',
    '有几个项目未读': '8个',
  };
  for (final phrase in [
    '多少项目正在运行',
    '有几个项目正在运行',
    '现在有多少个任务在跑',
    '正在运行的会话有几个',
    '现在有几个项目在跑',
    '现在有多少项目正在运行',
    '还有多少个任务在执行',
    '正在运行的任务有多少个',
  ]) {
    for (var i = 0; i < phrase.length; i++) {
      cases[phrase.replaceRange(i, i + 1, '')] = '6个';
    }
  }
  for (final entry in cases.entries) {
    test('live: ${entry.key}', () async {
      final c = _Client();
      addTearDown(c.dispose);
      final d = Dispatcher(c);
      final reply = await d.ask(entry.key, voice: true);
      final value = entry.value;
      if (value.endsWith('个')) {
        final number = value.substring(0, value.length - 1);
        expect(reply, matches(RegExp('(?<![0-9])$number\\s*[个项条]|^$number\$')));
        if (entry.key.contains('项目')) expect(reply, contains('项目'));
      } else {
        expect(reply, contains(value));
      }
      expect(d.pending, isFalse);
      expect(c.sent, isEmpty);
      expect(c.pages, isEmpty);
      expect(c.reads, 0);
    });
  }
  test('count follow-ups retain subject through session forks', () async {
    final c = _Client();
    addTearDown(c.dispose);
    final d = Dispatcher(c);
    expect(await d.ask('有多少项目啊', voice: true), contains('16个项目'));
    final second = d.fork();
    expect(await second.ask('都有多少在运行啊', voice: true), contains('6个项目'));
    final third = second.fork();
    final answer = await third.ask('还有多少快结束了呀', voice: true);
    expect(answer, contains('6个项目'));
    expect(answer, contains('看不出'));
    expect(await third.ask('有多少会话在跑', voice: true), contains('6个会话'));
    expect(await third.ask('那个APP怎么样呢', voice: true), isNotEmpty);
    expect(c.sent, isEmpty);
  });
  test('count follow-ups preserve host until a range change', () async {
    final c = _Client();
    addTearDown(c.dispose);
    final d = Dispatcher(c);
    expect(await d.ask('201上有多少项目', voice: true), contains('项目'));
    final next = d.fork();
    expect(await next.ask('都有多少在运行啊', voice: true), isNot(contains('6个项目')));
    expect(next.choices, isNotEmpty);
    expect(next.choices.every((e) => e.host == '201'), isTrue);
    next.setRange(const DiscussionRange());
    expect(await next.ask('都有多少在运行啊', voice: true), contains('6个会话'));
  });
  test('scope and explicit send retain original wording', () async {
    final c = _Client();
    addTearDown(c.dispose);
    final d = Dispatcher(c)..setRange(const DiscussionRange(hosts: {'201'}));
    expect(await d.ask('查一下我的COAX最新用量', voice: true), contains('75%'));
    expect(c.quotaHosts, ['201']);
    await d.ask('给轨迹同步，查一下我的COAX最新用量', voice: true);
    expect(d.pending, true);
    expect(c.quotaHosts, ['201']);
    expect(c.sent, isEmpty);
    await d.ask('确认执行');
    expect(c.sent.single, endsWith('查一下我的COAX最新用量'));
  });
}
