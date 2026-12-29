import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/jarvis/scope.dart';
import 'package:vibe_hub/jarvis/search.dart';

Entry _row(String id, String title, [String preview = '']) =>
    Entry(id, '126', title, preview, '', 'Codex');

void main() {
  test('local pinyin: new vocabulary, tone, initials, finals and IDs', () {
    final log = _row('a', '日志存储');
    final net = _row('b', '网络重连');
    final api = _row('c', '接口限流2');
    final index = SearchIndex([log, net, api]);
    expect(index.spokenTitle('ri zhi cun chu'), log);
    expect(index.spokenTitle('日制存储'), log);
    expect(index.spokenTitle('日子存储'), log);
    expect(index.spokenTitle('网洛重连'), net);
    expect(index.spokenTitle('借口限流2'), api);
    expect(index.spokenTitle('借口限流3'), isNull);
    expect(index.spokenTitles('日子存储', near: false), isEmpty);
    expect(SearchIndex([log, _row('d', '日制存储')]).spokenTitle('日治存储'), isNull);
  });
  final now = DateTime.utc(2026, 1, 1, 15, 26);
  const hosts = ['126', '168'];
  Scope parse(String input) => Scope.parse(input, hosts, now);

  test('spoken host, punctuation and time may appear in either order', () {
    for (final input in [
      '幺二六上刚才聊的那个跨端检索',
      '一百二十六号机，刚才讨论的那个跨端检索',
      '刚才，在服务器１２６ 上说的跨端检索',
      '刚刚，在一二六上的跨端检索',
    ]) {
      final result = parse(input);
      expect(result.host, '126', reason: input);
      expect(result.query, '跨端检索', reason: input);
      expect(result.allows('126', now), isTrue);
      expect(result.allows('168', now), isFalse);
      expect(
        result.allows('126', now.subtract(const Duration(minutes: 31))),
        isFalse,
      );
    }
  });
  test('unknown explicit hosts never fall back to the full catalog', () {
    for (final input in ['在服务器999上的任务', '昨天，九九九上聊的部署']) {
      final result = parse(input);
      expect(result.host, '999');
      expect(hosts.any((host) => result.allows(host, now)), isFalse);
    }
  });
  test('a number in a measurement is not a host ID', () {
    final result = parse('168小时内的任务');
    expect(result.host, isNull);
    expect(result.after, now.subtract(const Duration(hours: 168)));
    expect(parse('126GB 内存测试').query, '126GB 内存测试');
  });
  test('calendar days are half-open in the supplied clock zone', () {
    final result = parse('昨天，168上聊的那个任务');
    expect(result.after, DateTime.utc(2025, 12, 31));
    expect(result.before, DateTime.utc(2026));
    expect(result.allows('168', result.after!), isTrue);
    expect(result.allows('168', result.before!), isFalse);
  });
  test('compound durations and natural half-hour placement', () {
    for (final input in [
      '近一小时半的任务',
      '过去１小时３０分钟的任务',
      '一个小时三十分内的任务',
      '最近一小时三十分钟的任务',
      '最近一小时30分钟以内的任务',
    ]) {
      final result = parse(input);
      expect(
        result.after,
        now.subtract(const Duration(minutes: 90)),
        reason: input,
      );
      expect(result.query, '任务', reason: input);
    }
    expect(parse('近一天十二小时的任务').after, now.subtract(const Duration(hours: 36)));
  });
  test('a malformed duration never widens a saved range', () {
    const range = DiscussionRange(hosts: {'126'}, kinds: {'T3'});
    for (final input in [
      '只看168最近零分钟',
      '只看168最近半分钟',
      '只看168最近二个月',
      '限定范围在999和Codex最近一天',
    ]) {
      expect(range.change(input, hosts, now), isNull, reason: input);
    }
  });
  test(
    'changing the duration does not also select an identically numbered host',
    () {
      const range = DiscussionRange(hosts: {'126'}, kinds: {'T3'});
      final changed = range.change('只看过去168小时', hosts, now)!;
      expect(changed.hosts, {'126'});
      expect(changed.kinds, {'T3'});
      expect(changed.minutes, 168 * 60);
      final next = changed.change('范围改成一六八和 Chat GPT、Ｔ ３，近两天', hosts, now)!;
      expect(next.hosts, {'168'});
      expect(next.kinds, {'ChatGPT', 'T3'});
      expect(next.minutes, 2880);
    },
  );
  test('preserve meaningful Chinese title prefixes', () {
    for (final title in ['聊天记录', '说明文档', '讨论组邀请']) {
      expect(parse('昨天，126上聊的那个$title').query, title);
      expect(parse(title).query, title);
    }
  });
  test('literal title wins over spoken status suffix stripping', () {
    final first = _row('a', '测试');
    final second = _row('b', '测试进展');
    final index = SearchIndex([first, second]);
    expect(index.find('测试进展', 5), [second]);
    expect(index.find('测试现在做到哪一步了？', 5), [first]);
    expect(index.find('测试进展得怎么样了', 5), [first]);
    expect(index.find('测试跑完了吗', 5), [first]);
  });
  test('title fast path preserves duplicate candidates in source order', () {
    final rows = [
      _row('a', '部署 API 2'),
      _row('b', '部署 API 2'),
      _row('c', '其他'),
    ];
    final index = SearchIndex(rows);
    expect(index.direct('部署ＡＰＩ ２', 5).map((r) => r.$1), rows.take(2));
    expect(index.find('api', 2), rows.take(2));
    expect(index.direct('完全无关', 5), isEmpty);
    expect(index.find('api', 0), isEmpty);
  });
  test(
    'word transposition gives a strong title, changed host number does not',
    () {
      final index = SearchIndex([_row('a', '核对服务器126状态')]);
      expect(index.rank('核对务服器126状态', 1).first.$2, greaterThanOrEqualTo(9));
      expect(index.rank('核对服务器127状态', 1).first.$2, lessThan(9));
    },
  );
  test('untitled threads remain searchable by preview', () {
    final row = _row('a', '', '检查上游依赖');
    expect(SearchIndex([row]).find('上游依赖', 1), [row]);
  });
  test('repeated excerpts from one source have a single vote', () {
    final weak = _row('a', '相关标题');
    final lexical = _row('a', '相关标题', '精确命中');
    final semantic = _row('a', '相关标题', '语义命中');
    final noisy = _row('b', '其他');
    final results = fuseCandidates(
      [(weak, 4)],
      [...List.filled(100, noisy), lexical],
      [semantic],
    );
    expect(results, [lexical, noisy]);
  });
}
