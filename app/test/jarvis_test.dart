import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/jarvis/dispatcher.dart';
import 'package:vibe_hub/jarvis/scope.dart';
import 'package:vibe_hub/jarvis/search.dart';
import 'package:vibe_hub/jarvis/utterance.dart';
import 'package:vibe_hub/jarvis/attention.dart';
import 'package:vibe_hub/jarvis/gateway.dart';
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
    if (method == 'jarvis.refresh') return {'refreshedAt': 1};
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
  test(
    'actual voice sequence preserves number-only intent across time followups',
    () async {
      final today = c.hostList.expand((h) => h.threads.values).where((t) {
        final now = DateTime.now();
        return t.updatedDateTime.isAfter(
          DateTime(
            now.year,
            now.month,
            now.day,
          ).subtract(const Duration(seconds: 1)),
        );
      }).length;
      expect(await d.ask('今天我一共执行了多少个任务，直接跟我说数字'), today.toString());
      expect(await d.ask('那近1个小时呢'), '2');
      expect(c.reads, 0);
      expect(await d.ask('昨天'), matches(RegExp(r'^\d+$')));
      expect(c.reads, 0);
      expect(await d.ask('那近2个小时呢'), '4');
      expect(await d.ask('具体有哪些'), contains('共4项'));
      expect(c.reads, 0);
    },
  );
  test(
    'selecting a list item reads current progress, not previous aggregate question',
    () async {
      await d.ask('最近2个小时有哪些任务');
      await d.ask('第1个');
      expect(d.question, '最新进展');
      final id = d.current!.id;
      await d.ask('它完成了吗');
      expect(d.current!.id, id);
    },
  );
  test('sentence fragments combine and incomplete requests are detected', () {
    final u = Utterance();
    u.add('我记得有一个任务是。');
    expect(u.incomplete, true);
    u.add('测试跨端检索');
    expect(u.incomplete, false);
    expect(u.take(), '我记得有一个任务是，测试跨端检索');
    expect(u.isEmpty, true);
    expect(Utterance.echoes('当前未运行', '测试任务，当前未运行。'), true);
    expect(Utterance.echoes('那近一个小时呢', '今天共七项，运行中一项'), false);
  });
  test(
    'natural time followup passes wake filter while unrelated speech is ignored',
    () {
      final now = DateTime.now();
      final attention = Attention()..lastReply = now;
      expect(attention.accept('那近1个小时呢', 1, now, pending: false), '那近1个小时呢');
      expect(attention.accept('昨天', 1, now, pending: false), '昨天');
      expect(attention.accept('今天吃什么', 1, now, pending: false), isNull);
      expect(attention.accept('确认执行', 1, now, pending: true), isNull);
    },
  );
  test('real SSD interaction keeps its target and ignores noise', () async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    for (final entry in [
      ('ssd', '201', '问题SSD备份'),
      ('qq', '202', '查找2020年前的QQ聊天记录'),
      ('health', '202', '本地心电图分析模型与报告生成'),
    ]) {
      c.hosts[entry.$2]!.threads[entry.$1] = CodexThread(
        id: entry.$1,
        hostId: entry.$2,
        title: entry.$3,
        preview: '',
        cwd: 'test',
        projectId: null,
        pinned: false,
        status: 'idle',
        updatedAt: now,
        createdAt: now,
      );
    }
    for (final phrase in [
      '备份的问题还在查吗',
      '我问的是硬盘备份的问题',
      '那个SSD备份现在有新的进展了吧',
      '你看一下他最新的那个，那个那个内容结论',
      '你看一下对不对',
      '那个SSD备份现在有新的进展了吧，你看一下他最新的那个内容结论',
    ]) {
      expect(await d.ask(phrase, voice: true), contains('完成'), reason: phrase);
      expect(d.current?.id, '201::ssd', reason: phrase);
    }
    final before = c.reads;
    expect(await d.ask('亲爱的这个人，人生', voice: true), '');
    expect(await d.ask('三种力三种力三种力三种力', voice: true), '');
    expect(c.reads, before);
  });

  test(
    'uncommitted request state is isolated and new sentences merge',
    () async {
      await d.ask('201上刚才聊的那个跨端检索');
      final abandoned = d.fork();
      await abandoned.ask('202上刚才聊的那个跨端检索');
      expect(d.current?.id, '201::2');
      final replacement = d.fork();
      final speech = Utterance.mergeRequest('202上刚才聊的那个跨端检索', '你看一下对不对');
      expect(speech, '202上刚才聊的那个跨端检索，你看一下对不对');
      await replacement.ask(speech, voice: true);
      expect(replacement.current?.id, '202::2');
      expect(d.current?.id, '201::2');
      expect(Utterance.isIncomplete('帮我看一下105手机上'), true);
      expect(Utterance.isIncomplete('现在那个，呃，怎么被硬盘被'), true);
      expect(Utterance.noise('三种力三种力三种力三种力'), true);
    },
  );
  test(
    'discussion range constrains catalog and removes previous context',
    () async {
      await d.ask('202上刚才聊的那个跨端检索');
      expect(d.current?.id, '202::2');
      expect(await d.ask('讨论范围只看201和Codex最近三天'), contains('近3天'));
      expect(d.current, isNull);
      expect(d.context, isEmpty);
      expect(d.catalog().map((e) => e.host).toSet(), {'201'});
      expect(d.range.minutes, 4320);
      expect(d.range.kinds, {'Codex'});
      expect(await d.ask('恢复默认范围'), contains('近7天'));
      expect(d.catalog().map((e) => e.host).toSet(), {'201', '202'});
      final now = DateTime.now();
      expect(
        d.range.allows(
          '201',
          'Codex',
          now.subtract(const Duration(days: 8)),
          now,
        ),
        false,
      );
      expect(d.range.allows('201', 'T3', now, now), true);
    },
  );
  test(
    'OpenAI-compatible providers use configured API and token limits',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <Map>[];
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path == '/v1/models') {
          request.response.write(
            jsonEncode({
              'data': [
                {'id': 'test-model'},
              ],
            }),
          );
        } else {
          final body =
              jsonDecode(await utf8.decoder.bind(request).join()) as Map;
          requests.add(body);
          expect(request.uri.path, '/v1/chat/completions');
          expect(request.headers.value('authorization'), 'Bearer test-key');
          request.response.write(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'OK'},
                },
              ],
            }),
          );
        }
        await request.response.close();
      });
      final gateway = Gateway()
        ..base = 'http://127.0.0.1:${server.port}/v1'
        ..model = 'test-model'
        ..key = 'test-key'
        ..outputTokens = 1024
        ..topP = .8;
      expect(await gateway.models(), ['test-model']);
      for (final provider in ['ollama', 'deepseek', 'custom']) {
        gateway.provider = provider;
        expect(await gateway.complete('Reply OK', 'ping'), 'OK');
        final body = requests.last;
        expect(body['model'], 'test-model');
        expect(body['max_tokens'], 1024);
        expect(body['top_p'], .8);
        expect(body.containsKey('thinking'), provider == 'deepseek');
      }
    },
  );
}
