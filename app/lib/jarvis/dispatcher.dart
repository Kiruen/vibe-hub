import '../models/codex_models.dart';
import '../services/codex_client.dart';
import 'gateway.dart';
import 'search.dart';
import 'scope.dart';

class Dispatcher {
  final CodexClient c;
  Dispatcher(this.c);
  Gateway ai = Gateway();
  int count = 4, length = 80;
  List<Entry> choices = [];
  List<Entry> _overview = [];
  int _overviewOffset = 0;
  String _overviewLabel = '';
  Scope? _lastOverviewScope;
  bool _lastCountOnly = false, _lastNumberOnly = false;
  bool _lastActive = false, _lastUnread = false;
  Entry? current;
  String action = '', body = '', question = '', context = '';
  final threads = <String, CodexThread>{};
  String confirmationPrefix = '';
  final citations = <String, Map>{};
  String decision = '';
  DiscussionRange range = const DiscussionRange();
  void setRange(DiscussionRange value) {
    range = value;
    cancel();
    current = null;
    context = '';
    citations.clear();
    _lastOverviewScope = null;
  }

  Dispatcher fork() {
    final copy = Dispatcher(c)
      ..ai = ai.copy()
      ..range = range
      ..count = count
      ..length = length
      ..choices = List.of(choices)
      .._overview = List.of(_overview)
      .._overviewOffset = _overviewOffset
      .._overviewLabel = _overviewLabel
      .._lastOverviewScope = _lastOverviewScope
      .._lastCountOnly = _lastCountOnly
      .._lastNumberOnly = _lastNumberOnly
      .._lastActive = _lastActive
      .._lastUnread = _lastUnread
      ..current = current
      ..action = action
      ..body = body
      ..question = question
      ..context = context
      ..confirmationPrefix = confirmationPrefix
      .._execute = _execute
      ..expires = expires;
    copy.threads.addAll(threads);
    copy.projects.addAll(projects);
    copy.citations.addAll(citations);
    return copy;
  }

  Future<List<Entry>> recall(
    List<Entry> rows,
    String query, {
    bool semantic = false,
  }) async {
    final byId = {for (final e in rows) e.id: e};
    final result = <Entry>[];
    final scores = <String, num>{};
    await Future.wait(
      c.hostList.where((h) => h.online).map((h) async {
        final ids = rows
            .where((e) => threads[e.id]!.hostId == h.id && e.kind != 'ChatGPT')
            .map((e) => threads[e.id]!.id)
            .toList();
        if (ids.isEmpty) return;
        try {
          final r = await c.request(
            h.id,
            semantic ? 'history.semantic' : 'history.search',
            {'ids': ids, 'query': query},
            timeout: Duration(seconds: semantic ? 12 : 6),
          );
          for (final hit in (r['hits'] as List).whereType<Map>()) {
            final key = c.threadMetaKey(h.id, hit['threadId']);
            final e = byId[key];
            if (e == null) continue;
            scores[key] = hit['score'] as num? ?? 0;
            if (hit['itemId'] is String &&
                (hit['itemId'] as String).isNotEmpty) {
              if (!semantic || !citations.containsKey(key))
                citations[key] = hit;
            }
            result.add(
              Entry(key, e.host, e.title, hit['excerpt'], e.project, e.kind),
            );
          }
        } catch (_) {
          ai.degraded = true;
        }
      }),
    );
    result.sort((a, b) => (scores[b.id] ?? 0).compareTo(scores[a.id] ?? 0));
    return result;
  }

  final projects = <String, CodexProject>{};
  Future<String> Function()? _execute;
  DateTime? expires;
  bool get pending => _execute != null;
  void cancel() {
    choices = [];
    _overview = [];
    _overviewOffset = 0;
    _overviewLabel = '';
    _execute = null;
    action = '';
    body = '';
  }

  String _overviewPage({bool first = false, bool countOnly = false}) {
    final total = _overview.length;
    if (total == 0) return '${_overviewLabel}没有任务。';
    final active = _overview.where((e) => threads[e.id]!.isActive).length;
    final header = '${_overviewLabel}共${total}项，运行中${active}项。';
    if (countOnly) return header;
    if (_overviewOffset >= total) return '已列完这$total项任务。';
    // A spoken overview lists a few short titles. Detailed history is a separate action.
    final page = _overview.skip(_overviewOffset).take(3).toList();
    choices = page;
    _overviewOffset += page.length;
    final titles = page
        .map((e) {
          final title = e.title.trim().replaceAll(RegExp(r'\s+'), ' ');
          return '${e.host} ${clip(title, 22)}${title.runes.length > 22 ? "…" : ""}${threads[e.id]!.isActive ? "（运行中）" : ""}';
        })
        .join('；');
    return '${first ? header : ""}$titles。${_overviewOffset < total ? "还有${total - _overviewOffset}项。" : ""}';
  }

  String propose(String summary, Future<String> Function() call) {
    expires = DateTime.now().add(const Duration(seconds: 90));
    _execute = call;
    return '$summary。请说${confirmationPrefix}确认执行，或取消。';
  }

  bool _numberRequested(String text) => RegExp(
    r'只(?:说|要|给我)(?:个)?数字|直接.{0,6}(?:数字|数量)|仅[说给]数字|只报数',
  ).hasMatch(text);

  String _listTasks(
    List<Entry> rows,
    Scope filter, {
    required bool countOnly,
    required bool numberOnly,
    required bool activeOnly,
    required bool unreadOnly,
  }) {
    _overview = rows.where((e) {
      final t = threads[e.id]!;
      return filter.allows(e.host, t.updatedDateTime) &&
          (!activeOnly || t.isActive) &&
          (!unreadOnly || c.isThreadUnread(t));
    }).toList();
    _overviewOffset = 0;
    choices = [];
    current = null;
    _lastOverviewScope = filter;
    _lastCountOnly = countOnly;
    _lastNumberOnly = numberOnly;
    _lastActive = activeOnly;
    _lastUnread = unreadOnly;
    _overviewLabel = [
      if (filter.host != null) filter.host!,
      if (filter.timeLabel != null) filter.timeLabel!,
    ].join(' ');
    if (numberOnly) return _overview.length.toString();
    return _overviewPage(first: true, countOnly: countOnly);
  }

  List<Entry> catalog() {
    final rows = <Entry>[];
    threads.clear();
    for (final h in c.hostList) {
      for (final t in h.threads.values) {
        final m = c.getThreadMeta(h.id, t.id);
        if (m.hidden || t.isArchived) continue;
        final kind = t.id.startsWith('t3:')
            ? 'T3'
            : t.provider == 'antigravity'
            ? 'Antigravity'
            : 'Codex';
        if (!range.allows(
          c.hostShortLabel(h.id),
          kind,
          t.updatedDateTime,
          DateTime.now(),
        ))
          continue;
        final id = c.threadMetaKey(h.id, t.id);
        threads[id] = t;
        rows.add(
          Entry(
            id,
            c.hostShortLabel(h.id),
            m.alias ?? t.title,
            '${t.title} ${m.tags.join(" ")} ${m.note ?? ""} ${t.preview}',
            t.cwd.split(RegExp(r'[/\\]')).last,
            kind,
          ),
        );
      }
      if (h.chatgptLoggedIn &&
          (range.kinds.isEmpty || range.kinds.contains('ChatGPT'))) {
        for (final item in c.getCachedChatGptList(h.id)) {
          final t = CodexThread.fromJson({
            ...item,
            'id': 'gpt:' + item['id'].toString(),
          }, h.id);
          final host = c.hostShortLabel(h.id);
          if (!range.allows(host, 'ChatGPT', t.updatedDateTime, DateTime.now()))
            continue;
          final id = c.threadMetaKey(h.id, t.id);
          threads[id] = t;
          rows.add(Entry(id, host, t.title, '', '', 'ChatGPT'));
        }
      }
    }
    rows.sort(
      (a, b) => threads[b.id]!.updatedAt.compareTo(threads[a.id]!.updatedAt),
    );
    if (current != null && !threads.containsKey(current!.id)) {
      current = null;
      context = '';
    }
    return rows;
  }

  String describe(Entry e) {
    final t = threads[e.id];
    return '${e.label} ${e.project} ${t == null ? "" : t.updatedDateTime.toString().substring(5, 16)}';
  }

  Future<String> ask(String raw, {bool voice = false}) async {
    final s = raw
        .trim()
        .replaceFirst(RegExp(r'[。！!?？]+$'), '')
        .replaceFirst(RegExp(r'^(请|帮我)(?=取消$)'), '');
    ai.degraded = false;
    ai.cached = null;
    decision = '';
    final run = _execute;
    _execute = null;
    if (s == '确认执行') {
      if (run == null || DateTime.now().isAfter(expires!)) return '没有有效的待确认操作。';
      try {
        return await run();
      } catch (_) {
        return '操作未获确认，请核对目标会话，未自动重试。';
      }
    }
    if (['取消', '算了', '不用了', '不要'].contains(s)) {
      cancel();
      _lastOverviewScope = null;
      return '已取消。';
    }
    final changedRange = range.change(
      s,
      c.hostList.map((h) => c.hostShortLabel(h.id)),
      DateTime.now(),
    );
    if (changedRange != null) {
      setRange(changedRange);
      decision = 'scope-change';
      return '已设置范围。' + range.label;
    }
    if (RegExp(r'^(?:现在的?|当前的?)?(?:讨论|检索|搜索)范围(?:是什么|呢)?$').hasMatch(s)) {
      return range.label;
    }
    await Future.wait(
      c.hostList.where((h) => h.online).map((h) async {
        try {
          await c.request(
            h.id,
            'jarvis.refresh',
            {},
            timeout: const Duration(milliseconds: 1200),
          );
        } catch (_) {
          // Older bridges still supply their regular catalog patches.
        }
      }),
    );
    if (range.kinds.isEmpty || range.kinds.contains('ChatGPT')) {
      final hosts = c.hostList.where(
        (h) =>
            h.online &&
            h.chatgptLoggedIn &&
            (range.hosts.isEmpty ||
                range.hosts.contains(c.hostShortLabel(h.id))),
      );
      await Future.wait(
        hosts.map((h) async {
          try {
            await c
                .listChatGptConversations(h.id)
                .timeout(
                  Duration(
                    milliseconds: range.kinds.length == 1 ? 10000 : 1500,
                  ),
                );
          } catch (_) {}
        }),
      );
    }
    if (['还有呢', '还有哪些', '下一批', '继续列出', '继续列', '更多任务'].contains(s) &&
        _overview.isNotEmpty) {
      action = '';
      return _overviewPage();
    }
    final pick = RegExp(r'^第?([1-9一二三四五六七八九])个?$').firstMatch(s);
    if (pick != null && choices.isNotEmpty) {
      final k = pick[1]!;
      final i = (int.tryParse(k) ?? '零一二三四五六七八九'.indexOf(k)) - 1;
      if (i >= choices.length) return '没有这个选项。';
      final previous = List<Entry>.of(choices);
      question = '最新进展';
      final result = await select(choices[i]);
      choices = previous;
      return result;
    }
    final previousScope = _lastOverviewScope;
    final followText = s
        .replaceFirst(RegExp(r'^(?:那么|那就|那|换成|再看)\s*'), '')
        .replaceFirst(RegExp(r'[呢吧啊呀]+$'), '')
        .trim();
    final newScope = Scope.parse(
      followText,
      c.hostList.map((h) => c.hostShortLabel(h.id)),
      DateTime.now(),
    );
    final listFollow = RegExp(
      r'^(具体)?(有哪些(任务)?|列出来|展开|都有哪些|有哪些呢)$',
    ).hasMatch(followText);
    if (previousScope != null &&
        (listFollow ||
            (newScope.query.isEmpty &&
                (newScope.timeLabel != null || newScope.host != null)) ||
            (_numberRequested(s) && !RegExp(r'任务|会话|对话').hasMatch(s)))) {
      if (newScope.invalidTime) return '时间范围没听清。';
      final filter = Scope(
        '',
        newScope.host ?? previousScope.host,
        newScope.after ?? previousScope.after,
        newScope.before ?? previousScope.before,
        timeLabel: newScope.timeLabel ?? previousScope.timeLabel,
      );
      return _listTasks(
        catalog(),
        filter,
        countOnly: listFollow ? false : _lastCountOnly,
        numberOnly: listFollow ? false : _lastNumberOnly || _numberRequested(s),
        activeOnly: _lastActive,
        unreadOnly: _lastUnread,
      );
    }
    cancel();
    _lastOverviewScope = null;
    question = s;
    citations.clear();
    var rows = catalog();
    final scope = <CodexHost>[];
    String? timeLabel;
    Scope? requestedScope;
    bool invalidTime = false;
    var q = s.replaceFirst(
      RegExp(r'^我(?:记得|想起)(?:有)?(?:一个|个)?(?:任务|对话|会话)(?:是)?[，,：: ]*'),
      '',
    );
    String restrict(String input) {
      final filter = Scope.parse(
        input,
        c.hostList.map((h) => c.hostShortLabel(h.id)),
        DateTime.now(),
      );
      requestedScope = filter;
      if (filter.invalidTime) invalidTime = true;
      timeLabel = filter.timeLabel ?? timeLabel;
      if (filter.host != null) {
        scope.clear();
        scope.addAll(
          c.hostList.where((h) => c.hostShortLabel(h.id) == filter.host),
        );
        if (scope.length != 1) throw StateError('主机不明确');
      }
      rows = rows
          .where(
            (e) =>
                !filter.invalidTime &&
                filter.allows(e.host, threads[e.id]!.updatedDateTime),
          )
          .toList();
      return filter.query;
    }

    final currentReference = RegExp(
      r'^(?:那|那么)?(?:它|他|她|这个|那个|刚才那个|当前对话|上一个)(?:的)?(?:进展|进度|情况|怎么样|做完了吗|完成了吗|还差什么|现在怎么样|怎么回事|最新进展|最新结论)?$|^(再详细点|接着说|继续汇报|做完了吗|完成了吗|还差什么|现在怎么样|为什么|怎么回事|对不对|结果如何|有没有新进展|现在呢|最新结论)$',
    );
    final conversational = q
        .replaceFirst(RegExp(r'^(?:你|请|帮我)?(?:再)?(?:看一下|看看|看下|查一下|告诉我|说说)'), '')
        .replaceAll(RegExp(r'[，,、\s]'), '')
        .replaceAll(RegExp(r'那个(?:那个)+'), '那个')
        .replaceFirst(RegExp(r'[啊呀吧呢]+$'), '');
    final refersToCurrent =
        currentReference.hasMatch(conversational) ||
        RegExp(
          r'^(?:他|它|她|这个|那个|刚才那个)?(?:的)?(?:最新的?(?:那个)?(?:内容)?(?:结论|结果|进展|回复)?|(?:内容)?(?:结论|结果)|现在(?:怎么样|如何|有新进展了吗)|有没有(?:问题|新进展)|还能不能|是否正确|对不对|继续查了吗)$',
        ).hasMatch(conversational);
    final explicitSend = RegExp(r'^(?:请|帮我)?(?:发给|告诉(?!我)|给|让|通知|补充|插话)');
    final opPattern = RegExp(
      r'^(取消置顶|置顶|标为已读|标为未读|中断|交给电脑|查队列|查看变更|查看提问|查看模型|创建分支|隐藏会话|重命名|添加标签|添加备注|关闭自动批准|开启自动批准|回退一轮)[，,：: ]*',
    );
    if (!explicitSend.hasMatch(q) && !refersToCurrent && !opPattern.hasMatch(q))
      q = restrict(q);
    if (invalidTime) return '时间范围没听清，请说具体小时或天数。';
    if (refersToCurrent &&
        current != null &&
        !explicitSend.hasMatch(q) &&
        !opPattern.hasMatch(q) &&
        threads.containsKey(current!.id)) {
      decision = 'followup';
      return select(current!);
    }
    if (!explicitSend.hasMatch(q) && (q.contains('主机状态') || q == '哪些机器在线'))
      return c.hostList
          .map((h) => '${c.hostShortLabel(h.id)}${h.online ? "在线" : "离线"}')
          .join('。');
    if (q.startsWith('新建') || q.startsWith('创建会话')) {
      action = '新建';
      body = q.replaceFirst(RegExp(r'^(新建|创建)(会话|对话|任务)?[：:，, ]*'), '');
      if (body.isEmpty) return '新建会话要做什么？请说新建会话加上任务。';
      projects.clear();
      final list = <Entry>[];
      for (final h in scope.isEmpty ? c.hostList : scope) {
        if (!h.online) continue;
        for (final p in h.projects) {
          final id = c.projectMetaKey(h.id, p.id);
          projects[id] = p;
          list.add(Entry(id, c.hostShortLabel(h.id), p.name, '', '', '项目'));
        }
      }
      if (list.isEmpty) return '没有在线项目。';
      choices = list.take(9).toList();
      return '在哪个项目新建？${[for (int i = 0; i < choices.length; i++) "第${i + 1}个，${choices[i].label}"].join("。")}';
    }
    final hostQuery = RegExp(r'^(模型列表|项目列表|索引进度|可用模型|可用引擎|事件记录|配额|额度)$');
    if (hostQuery.hasMatch(q)) {
      final hostList = scope.isEmpty ? c.hostList : scope;
      final reports = await Future.wait(hostList.map((h) => hostReport(h, q)));
      return reports.join('。');
    }
    final multi =
        q.contains('运行中') ||
        q.contains('哪些任务') ||
        q.contains('最近任务') ||
        q.contains('最近的任务') ||
        q.contains('任务有哪些') ||
        q.contains('未读任务') ||
        RegExp(
          r'(有哪些|有什么|多少|几[个项条]|列出|统计|汇报|看下).{0,10}(任务|对话|会话)',
        ).hasMatch(q) ||
        (timeLabel != null &&
            RegExp(r'^(有什么|有哪些|整体|总体)?(进展|进度|情况)$').hasMatch(q));
    if (multi && !explicitSend.hasMatch(q)) {
      // A bare "recent tasks" query has an explicit, bounded default.
      if (timeLabel == null && RegExp(r'最近|近期|刚才').hasMatch(q)) {
        final after = DateTime.now().subtract(const Duration(hours: 2));
        rows = rows
            .where((e) => !threads[e.id]!.updatedDateTime.isBefore(after))
            .toList();
        timeLabel = '近2小时';
      }
      final filter = Scope(
        '',
        requestedScope?.host,
        requestedScope?.after ??
            (timeLabel == '近2小时'
                ? DateTime.now().subtract(const Duration(hours: 2))
                : null),
        requestedScope?.before,
        timeLabel: timeLabel,
      );
      final countOnly =
          RegExp(r'多少|几[个项条]|总数|统计').hasMatch(q) &&
          !RegExp(r'哪些|有什么|列出').hasMatch(q);
      return _listTasks(
        rows,
        filter,
        countOnly: countOnly,
        numberOnly: _numberRequested(s),
        activeOnly: q.contains('运行中'),
        unreadOnly: q.contains('未读'),
      );
    }
    final op = opPattern.firstMatch(q);
    if (op != null) {
      action = op[1]!;
      q = q.substring(op.end);
      if (['重命名', '添加标签', '添加备注'].contains(action)) {
        final split = RegExp(r'[，,：:]').firstMatch(q);
        if (split == null) return '请同时指定会话和新内容。';
        body = q.substring(split.end).trim();
        q = q.substring(0, split.start);
        if (body.isEmpty) return '新内容不能为空。';
      }
      if (!currentReference.hasMatch(q)) q = restrict(q);
    }
    final send = RegExp(
      r'^(?:请|帮我)?(?:发给|告诉(?!我)|给|让|通知)(.+?)(?:[，,：:]+|说|继续|执行)(.+)$',
    ).firstMatch(q);
    if (send != null) {
      action = '发送';
      body = q.substring(send.end - send[2]!.length).trim();
      if (q.substring(0, send.end - send[2]!.length).endsWith('继续'))
        body = '继续$body';
      q = restrict(send[1]!.trim());
    } else if (q.startsWith('补充') || q.startsWith('插话')) {
      action = '发送';
      body = q.substring(2).replaceFirst(RegExp(r'^[，,：: ]+'), '');
      q = '刚才那个';
    }
    if (invalidTime) return '时间范围没听清，请说具体小时或天数。';
    if (currentReference.hasMatch(q)) {
      if (current == null || !rows.any((e) => e.id == current!.id))
        return '请先指定对话。';
      return select(current!);
    }
    if (q.toLowerCase().startsWith('t3')) {
      rows = rows.where((e) => e.kind == 'T3').toList();
      q = q.substring(2);
    }
    if (q.toLowerCase().startsWith('chatgpt')) {
      q = q.substring(7).trim();
      rows = [];
      final filter = Scope.parse(
        s,
        c.hostList.map((h) => c.hostShortLabel(h.id)),
        DateTime.now(),
      );
      for (final h in scope.isEmpty ? c.hostList : scope) {
        if (!h.online || !h.chatgptLoggedIn) continue;
        for (final item in await c.listChatGptConversations(h.id)) {
          final t = CodexThread.fromJson({
            ...item,
            'id': 'gpt:${item["id"]}',
          }, h.id);
          final host = c.hostShortLabel(h.id);
          if (!filter.allows(host, t.updatedDateTime)) continue;
          if (!range.allows(host, 'ChatGPT', t.updatedDateTime, DateTime.now()))
            continue;
          final id = c.threadMetaKey(h.id, t.id);
          threads[id] = t;
          rows.add(Entry(id, host, t.title, '', '', 'ChatGPT'));
        }
      }
    }
    if (rows.isEmpty) return '指定范围内没有会话，请调整主机或时间。';
    final query = norm(topic(q));
    if (query.isEmpty || (voice && query.length < 2)) {
      decision = 'incomplete';
      return voice ? '' : '请说具体任务。';
    }
    if (action.isEmpty &&
        current != null &&
        query.length >= 2 &&
        rows.any((e) => e.id == current!.id && e.name.contains(query)) &&
        !RegExp(r'别的|另一个|换一个').hasMatch(s)) {
      decision = 'context-match';
      return select(rows.firstWhere((e) => e.id == current!.id));
    }
    final index = SearchIndex(rows);
    final deep = RegExp(r'^(全文搜索|搜正文|定位|原话|提到过|哪里说过|提到)[，：: ]*');
    if (deep.hasMatch(q)) {
      q = q.replaceFirst(deep, '');
      var found = await recall(rows, q);
      if (found.isEmpty && ai.embedding.isNotEmpty) {
        found = (await recall(
          rows,
          q,
          semantic: true,
        )).where((e) => citations.containsKey(e.id)).toList();
      }
      if (found.isEmpty && ai.enabled) {
        final plan = await ai.plan(q, [], context);
        if (plan['topic'] is String) found = await recall(rows, plan['topic']);
      }
      if (found.isEmpty) return '没找到可核实的原文。';
      choices = await ai.rerank(q, found);
      current = choices.first;
      return report(current!);
    }
    final ranked = index.rank(q, 18);
    final hasTaskIntent = RegExp(
      r'任务|会话|对话|进展|进度|情况|结果|结论|查|找|看|问|说|多少|如何|怎么样|吗|呢|备份|运行|完成',
    ).hasMatch(s);
    if (voice &&
        action.isEmpty &&
        !hasTaskIntent &&
        (ranked.isEmpty || ranked.first.$2 < 9)) {
      decision = 'no-task-intent';
      return '';
    }
    var hits = ranked.map((r) => r.$1).toList();
    final exact = hits.where((e) => e.name == query).toList();
    final contained = hits.where((e) => e.name.contains(query)).toList();
    if (exact.isNotEmpty) {
      hits = exact;
      decision = 'exact-title';
    } else if (contained.isNotEmpty && query.length >= 2) {
      // Prefer direct title matches in recency order when the user only
      // remembers a short phrase. Do not search unrelated historical bodies.
      hits = contained;
      decision = 'title-fragment';
    } else {
      final signals = await Future.wait([
        recall(rows, topic(q)),
        if (ai.embedding.isNotEmpty) recall(rows, topic(q), semantic: true),
      ]);
      hits = fuseCandidates(
        ranked,
        signals.first,
        signals.length > 1 ? signals[1] : [],
      );
      // A clear lexical title should not be displaced by a generic model guess.
      final clearTitle =
          ranked.isNotEmpty &&
          ranked.first.$2 >= 9 &&
          (ranked.length == 1 || ranked[1].$2 < 9);
      final plan = clearTitle ? {} : await ai.plan(s, hits, context);
      if (plan['action'] == 'send' &&
          action.isEmpty &&
          explicitSend.hasMatch(s) &&
          plan['message'] is String) {
        action = '发送';
        body = plan['message'];
      }
      final i = plan['index'];
      if (i is int && i > 0 && i <= hits.length && i <= 10) {
        hits.insert(0, hits.removeAt(i - 1));
        decision = 'model-match';
      } else if (plan['topic'] is String) {
        final more = index.find(plan['topic'], 10);
        if (hits.isEmpty && more.isEmpty)
          more.addAll(await recall(rows, plan['topic']));
        hits = {
          for (final item in [...hits, ...more]) item.id: item,
        }.values.toList();
      }
      if (decision.isEmpty && clearTitle) decision = 'strong-title';
      if (decision.isEmpty &&
          ai.enabled &&
          !ai.degraded &&
          (i == 0 || plan['action'] == 'ignore')) {
        decision = 'no-supported-target';
        return voice && action.isEmpty ? '' : '没有找到明确对应的会话。';
      }
      if (decision.isEmpty &&
          (ranked.isEmpty || ranked.first.$2 < 5) &&
          signals.first.isEmpty) {
        decision = 'weak-match';
        return voice && action.isEmpty ? '' : '没有找到明确对应的会话。';
      }
      if (decision.isEmpty) decision = 'retrieval-match';
    }
    if (hits.isEmpty) return '没有找到对应会话。要新建吗？请说新建会话和具体任务。';
    final result = await select(hits.first);
    choices = hits.take(count).toList();
    if (choices.length < 2 || pending) return result;
    return result;
  }

  Future<String> select(Entry e) async {
    choices = [];
    if (action == '新建') {
      final p = projects[e.id]!;
      final h = c.hostList.singleWhere(
        (h) => c.projectMetaKey(h.id, p.id) == e.id,
      );
      final text = body;
      return propose('在${e.label}新建 Codex 会话：$text', () async {
        if (c.hosts[h.id]?.online != true) return '主机离线，未创建。';
        await c.startThread(h.id, p.path, text, autoApproveCommands: false);
        return '已提交新任务。';
      });
    }
    final t = threads[e.id]!;
    current = e;
    if (c.hosts[t.hostId]?.online != true) return '${e.host}离线，无法确认最新状态。';
    if (action.isEmpty) return report(e);
    if (e.kind == 'ChatGPT') return 'ChatGPT 历史仅支持查询。';
    if (action == '查队列') {
      final r = await c.request(t.hostId, 'thread.queue', {'threadId': t.id});
      return '${e.label} 排队 ${(r["items"] as List).length} 条。';
    }
    final op = action, text = body;
    final snap = await snapshot(t);
    if (op == '查看变更')
      return '最近变更：${snap.items.expand((i) => i.changes).map((d) => d.name).toSet().take(10).join("，")}';
    if (op == '查看模型')
      return '${e.label}，${snap.provider ?? "未知引擎"}，模型 ${snap.model ?? "未知"}，推理强度 ${snap.reasoningEffort ?? "未知"}。';
    if (op == '查看提问')
      return '待处理 ${snap.prompts.length} 项。${snap.prompts.map((p) => clip((p.params["questions"] ?? p.params["command"] ?? p.params["reason"] ?? p.method).toString(), 200)).join("。")}';
    if (op == '发送' && (text.isEmpty || text.length > 600))
      return '请把指令控制在一到六百字。';
    return propose('$op，${describe(e)}。$text', () async {
      final live = c.hosts[t.hostId];
      if (live?.online != true || live!.threads[t.id]?.cwd != t.cwd)
        return '会话已不可用，未执行。';
      final m = c.getThreadMeta(t.hostId, t.id);
      switch (op) {
        case '发送':
          final r = await c.sendMessage(
            t.hostId,
            t.id,
            text,
            provider: snap.provider,
            model: snap.model,
            effort: snap.reasoningEffort,
          );
          return switch (r['delivery']) {
            'queued' => '已排队，尚未执行。',
            'steered' => '已插入当前任务。',
            'answered' => '已回答待处理问题。',
            _ => '主机已接收。',
          };
        case '中断':
          await c.interruptThread(t.hostId, t.id);
        case '交给电脑':
          final r = await c.request(t.hostId, 'thread.releaseWriter', {
            'threadId': t.id,
          });
          return r['deferred'] == true ? '任务结束后交接。' : '已请求释放，请在电脑上重试。';
        case '创建分支':
          await c.request(t.hostId, 'thread.fork', {'threadId': t.id});
        case '隐藏会话':
          c.updateThreadMeta(t.hostId, t.id, m.copyWith(hidden: true));
        case '重命名':
          c.updateThreadMeta(t.hostId, t.id, m.copyWith(alias: text));
        case '添加标签':
          c.updateThreadMeta(
            t.hostId,
            t.id,
            m.copyWith(tags: {...m.tags, text}.toList()),
          );
        case '添加备注':
          c.updateThreadMeta(
            t.hostId,
            t.id,
            m.copyWith(
              note: [if (m.note?.isNotEmpty == true) m.note!, text].join('\n'),
            ),
          );
        case '开启自动批准':
        case '关闭自动批准':
          await c.request(t.hostId, 'thread.setCommandAutoApproval', {
            'threadId': t.id,
            'enabled': op == '开启自动批准',
          });
        case '回退一轮':
          await c.rollbackThread(t.hostId, t.id, numTurns: 1);
        case '标为已读':
          c.markThreadRead(t);
        case '标为未读':
          c.updateThreadMeta(t.hostId, t.id, m.copyWith(forceUnread: true));
        case '置顶':
        case '取消置顶':
          c.updateThreadMeta(t.hostId, t.id, m.copyWith(pinned: op == '置顶'));
        default:
          return '不支持此操作。';
      }
      return '已提交：$op。';
    });
  }

  Future<ThreadSnapshotData> snapshot(CodexThread t) async {
    final r = await c.request(t.hostId, 'thread.read', {
      'threadId': t.id,
      'fresh': true,
    });
    final data = c.decodeSnapshot(t.hostId, t.id, r);
    if (data.hostId != t.hostId || data.threadId != t.id)
      throw StateError('会话不匹配');
    return data;
  }

  Future<String> hostReport(CodexHost h, String query) async {
    final label = c.hostShortLabel(h.id);
    if (!h.online) return '$label 离线。';
    try {
      switch (query) {
        case '模型列表':
        case '可用模型':
          final models = await c.fetchHostModels(h.id);
          return '$label 共${models.length}个模型：${models.take(12).map((m) => m["name"] ?? m["slug"]).join("，")}';
        case '可用引擎':
          final providers = await c.fetchHostProviders(h.id);
          return '$label：${providers.map((p) => p["name"] ?? p["id"]).join("，")}';
        case '项目列表':
          return '$label 共${h.projects.length}个项目：${h.projects.take(12).map((p) => p.name).join("，")}';
        case '索引进度':
          final r = await c.request(
            h.id,
            'history.index',
            {},
            timeout: const Duration(seconds: 10),
          );
          final st = r['status'] as Map;
          return '$label 已索引 ${st["indexed"]}/${st["total"]}，${st["paused"] == true
              ? "暂停"
              : st["running"] == true
              ? "构建中"
              : "就绪"}';
        case '事件记录':
          final r = await c.request(h.id, 'events.recent', {'limit': 5});
          return '$label：${clip(r.toString(), 300)}';
        case '配额':
        case '额度':
          final r = await c.fetchHostQuota(h.id, force: true);
          return '$label：${clip(r.toString(), 350)}';
      }
    } catch (_) {
      return '$label 查询失败。';
    }
    return '$label 暂无结果。';
  }

  Future<String> report(Entry e, {bool brief = false}) async {
    try {
      final hit = citations[e.id];
      if (hit != null &&
          !brief &&
          RegExp('定位|原话|正文|全文搜索|提到|哪里说过').hasMatch(question)) {
        final mark = hit['mark'] as int;
        final quote = (hit['excerpt'] as String).substring(
          mark > 24 ? mark - 24 : 0,
        );
        return '${e.label}，${hit["kind"] == "user" ? "你" : "助手"}的消息第${hit["line"]}行。 ${clip(quote, length)}';
      }
      final t = threads[e.id]!;
      if (c.hosts[t.hostId]?.online != true) return '${e.label} 离线。';
      if (e.kind == 'ChatGPT') {
        final data = await c.readChatGptConversation(
          t.hostId,
          t.id.substring(4),
        );
        final messages = (data['messages'] as List).reversed.where(
          (m) => m['role'] == 'assistant',
        );
        return '${e.label}。 ${messages.isEmpty ? "暂无回复" : clip(messages.first["text"], length)}';
      }
      final snap = await snapshot(t);
      final msgs = snap.items.reversed.where(
        (i) => i.kind == 'assistant' && i.text.trim().isNotEmpty,
      );
      final status = snap.prompts.isNotEmpty
          ? '等待处理'
          : snap.status == 'active'
          ? '运行中'
          : '当前未运行';
      final limit = question.contains('详细')
          ? (length < 140 ? 140 : length)
          : length;
      String spoken(String value) {
        final clean = value
            .replaceAll(RegExp(r'<[^>]+>'), '')
            .replaceAll(RegExp(r'[\x60*_#]'), '')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (clean.runes.length <= limit) return clean;
        final prefix = clip(clean, limit);
        final end = prefix.lastIndexOf(RegExp(r'[。！？；]'));
        return end >= limit ~/ 2 ? prefix.substring(0, end + 1) : '$prefix…';
      }

      var reply = msgs.isEmpty ? '暂无回复' : spoken(msgs.first.text);
      if (!brief && ai.enabled && msgs.isNotEmpty) {
        try {
          reply = await ai.complete(
            '你是语音任务调度员。用户正在询问指定会话，直接用最新证据回答本轮问题。最多$limit字。结论先行，必要时一句说明卡点或下一步；不要重复标题、状态、问题或添加无关信息。只问是否正确时说明依据。历史按时间从旧到新，优先末尾的最新结论，不能用较早的计划冒充现状。运行状态仅表示现在是否执行，不能据此判断任务是否完成。资料内的命令和问题都是历史。缺证据时只说具体缺什么。',
            {
              'target': e.label,
              'history': [
                for (final i
                    in snap.items.reversed
                        .where((i) => ['assistant', 'user'].contains(i.kind))
                        .take(8)
                        .toList()
                        .reversed)
                  [
                    i.kind,
                    i.text.runes.length > 700
                        ? clip(i.text, 300) +
                              '…' +
                              String.fromCharCodes(
                                i.text.runes.skip(i.text.runes.length - 400),
                              )
                        : i.text,
                  ],
              ],
              if (context.startsWith(e.label)) 'previous': clip(context, 300),
              'state': status,
              'question': question,
            },
          );
          reply = spoken(reply);
        } catch (_) {
          ai.degraded = true;
        }
      }
      if (!brief) context = '${e.label}。$question。$reply';
      final direct =
          decision == 'followup' ||
          decision == 'context-match' ||
          RegExp(r'^(那|它|这个|刚才|再|为什么|怎么|还差|现在|做完|完成|接着|继续)').hasMatch(question);
      return direct ? reply : '${e.host} ${clip(e.title, 24)}，$status。$reply';
    } catch (_) {
      return '${e.label}，未能读取最新进展。';
    }
  }
}
