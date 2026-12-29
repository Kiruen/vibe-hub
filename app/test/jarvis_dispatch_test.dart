import 'package:flutter_test/flutter_test.dart' hide Fake;
import 'package:vibe_hub/jarvis/dispatcher.dart';
import 'package:vibe_hub/jarvis/gateway.dart';
import 'package:vibe_hub/jarvis/scope.dart';
import 'package:vibe_hub/jarvis/search.dart';
import 'jarvis_test.dart' show Fake;

class _Gateway extends Gateway {
  String? selection;
  final calls = <Map>[];
  @override
  bool get enabled => true;
  @override
  Future<String> complete(
    String system,
    Object data, {
    int? maxTokens,
    double? randomness,
  }) async {
    calls.add(data as Map);
    if(data.containsKey('options') && selection!=null) return selection!;
    return '已核实';
  }
}

class _Client extends Fake {
  final ops = <String>[];
  String reply = '完成';
  bool waiting = false;
  @override
  Future<Map<String, dynamic>> request(
    String h,
    String method,
    Map<String, dynamic> p, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    ops.add('$h:$method');
    if (method == 'history.search') {
      return {
        'hits': [
          for (final score in [100, 32])
            {
              'score': score,
              'threadId': '2',
              'itemId': 'item$score',
              'excerpt': '命中$score',
              'kind': 'user',
              'line': 1,
              'mark': 0,
            },
        ],
      };
    }
    final r = await super.request(h, method, p, timeout: timeout);
    if (method == 'thread.read') {
      final items = r['thread']['items'] as List;
      items.first['text'] = reply;
      if (waiting) items.add({'id': 'b', 'kind': 'user', 'text': '重新来过'});
    }
    return r;
  }
}

void main() {
  late _Client c;
  late Dispatcher d;
  late _Gateway ai;
  setUp(() {
    c = _Client();
    ai = _Gateway();
    d = Dispatcher(c)..ai = ai;
  });

  test('spoken duplicate titles need a host or ordinal before reading', () async {
    expect(await d.ask('测试跨端检索进展',voice:true),contains('还是'));
    expect(c.reads,0);
    expect(d.choices.map((e)=>e.host).toSet(),{'201','202'});
    final next=d.fork();
    expect(await next.ask('那第二个吧',voice:true),contains('完成'));
    expect(next.current!.id,d.choices[1].id);
    expect(c.sent,isEmpty);
  });

  test('read resolver never interprets a model action or an invalid index', () async {
    final options=[Entry('a','201','甲','内容','项目','Codex')];
    for(final raw in ['{"index":2}', '{"index":-1}', '{"index":"1"}','not json']){
      ai.selection=raw;
      expect((await ai.resolveRead('怎么样',options,'')).index,0);
    }
    ai.selection='{"index":1,"action":"send","message":"删除"}';
    final answer=await d.ask('201上的跨端查找效果怎么样',voice:true);
    expect(d.decision,'read-model');
    expect(answer,contains('已核实'));
    expect(d.pending,isFalse);
    expect(c.sent,isEmpty);
    expect(d.current!.host,'201');
  });

  test('paging skips removed chats without dropping the next chat', () async {
    await d.ask('近2小时有哪些任务');
    final gone = d.threads[d.choices.first.id]!;
    final next = d.threads.keys.singleWhere(
      (id) => d.choices.every((e) => e.id != id),
    );
    c.hosts[gone.hostId]!.threads.remove(gone.id);
    await d.ask('还有呢');
    expect(d.choices.single.id, next);
  });

  test('host, harness and time are independent follow-up axes', () async {
    expect(await d.ask('201上最近2个小时有哪些任务'), contains('共2项'));
    expect(c.ops, ['201:jarvis.refresh']);
    expect(await d.ask('那202呢'), contains('共2项'));
    expect(await d.ask('那T3呢'), contains('没有任务'));
    expect(await d.ask('换成Codex呢'), contains('共2项'));
    expect(await d.ask('那运行中的呢'), contains('没有任务'));
    expect(await d.ask('那全部呢'), contains('共2项'));
    expect(d.choices.every((e) => e.host == '202'), true);
    expect(c.reads, 0);
  });
  test('persistent host boundary limits status and refresh', () async {
    d.setRange(const DiscussionRange(hosts: {'201'}));
    expect(await d.ask('主机状态'), '201在线');
    await d.ask('最近两小时有哪些任务');
    expect(c.ops, ['201:jarvis.refresh']);
    expect(await d.ask('999上测试跨端检索'), contains('找不到'));
    expect(c.ops, ['201:jarvis.refresh']);
  });
  test(
    'paging reuses catalog; ordinal reads only one current snapshot',
    () async {
      await d.ask('近2个小时有哪些任务');
      c.ops.clear();
      await d.ask('还有呢');
      expect(c.ops, isEmpty);
      expect(await d.ask('第一个怎么样'), contains('完成'));
      expect(c.ops, hasLength(1));
      expect(ai.calls, isEmpty);
      expect(d.citations[d.current!.id]?['itemId'], 'a');
    },
  );
  test(
    'navigating siblings still works after asking a status question',
    () async {
      await d.ask('201上测试跨端检索');
      expect(await d.ask('它还在运行吗'), '当前未运行。');
      await d.ask('下一个');
      expect(d.current?.id, '201::90');
      await d.ask('上一个');
      expect(d.current?.id, '201::2');
      expect(ai.calls, isEmpty);
      expect(c.ops.every((o) => o == '201:thread.read'), true);
    },
  );
  test('same title and host do not imply same previous context', () async {
    c.reply = '状态' * 60;
    await d.ask('201上测试跨端检索');
    await d.ask('第二个');
    await d.ask('再详细点');
    expect(ai.calls, hasLength(3));
    expect(ai.calls[1].containsKey('previous'), false);
    expect(ai.calls[2].containsKey('previous'), true);
  });
  test('a newer user message prevents a stale assistant conclusion', () async {
    await d.ask('201上测试跨端检索');
    c.waiting = true;
    final r = await d.ask('最新消息');
    expect(r, contains('还没有回复'));
    expect(r, isNot(contains('完成')));
    expect(ai.calls, isEmpty);
    expect(d.citations, isEmpty);
  });
  test(
    'two indistinguishable targets need a selection before a write',
    () async {
      expect(await d.ask('给201上测试跨端检索，补测试'), contains('同名'));
      expect(d.pending, false);
      await d.ask('第二个');
      expect(d.pending, true);
      await d.ask('确认执行');
      await d.ask('确认执行');
      expect(c.sent, ['201:90:补测试']);
      expect(d.choices, isEmpty);
    },
  );
  test(
    'strongest verified source wins over a second hit from same thread',
    () async {
      expect(await d.ask('201上定位命中'), contains('命中100'));
      expect(d.choices, hasLength(1));
      expect(d.citations['201::2']?['itemId'], 'item100');
      expect(c.ops, ['201:history.search']);
    },
  );
}
