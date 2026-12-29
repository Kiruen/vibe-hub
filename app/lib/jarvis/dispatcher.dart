import '../models/codex_models.dart';
import '../models/harness_spec.dart';
import '../services/codex_client.dart';
import 'gateway.dart';
import 'controls.dart';
import 'search.dart';
import 'scope.dart';
import 'live_queries.dart';
import 'read_intent.dart';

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
  ({Scope scope, bool projects, DateTime until})? _lastCount;
  String? _lastKind, _contextId;
  DateTime? _readUntil;
  static final _harness = RegExp(
    r'^(Codex|T3|ChatGPT|Antigravity|Gemini)(?![a-z0-9])(?:上|里)?的?\s*',
    caseSensitive: false,
  );
  String? _kind(String s) => const {
    'codex': 'Codex',
    't3': 'T3',
    'chatgpt': 'ChatGPT',
    'gemini': 'Gemini',
    'antigravity': 'Antigravity',
  }[_harness.firstMatch(s)?[1]?.toLowerCase()];
  bool _lastCountOnly = false, _lastNumberOnly = false;
  bool _lastActive = false, _lastUnread = false;
  Entry? current;
  String action = '', body = '', question = '', context = '';
  final threads = <String, CodexThread>{};
  String confirmationPrefix = '';
  final citations = <String, Map>{};
  String decision = '';
  bool _spoken = false;
  DiscussionRange range = const DiscussionRange();
  void setRange(DiscussionRange value) {
    range = value;
    _lastCount = null;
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
      .._lastCount = _lastCount
      .._lastKind = _lastKind
      .._contextId = _contextId
      .._readUntil = _readUntil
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
    final result = <String, Entry>{};
    final scores = <String, num>{};
    await Future.wait(
      c.hostList.where((h) => h.online).map((h) async {
        final ids = rows
            .where((e) => threads[e.id]!.hostId == h.id && !_cloud(e))
            .map((e) => threads[e.id]!.id)
            .toList();
        if (ids.isEmpty) return;
        try {
          final r = await c.request(
            h.id,
            semantic ? 'history.semantic' : 'history.search',
            {'ids': ids, 'query': query},
            timeout: _spoken && action.isEmpty && question.isNotEmpty &&
                !RegExp(r'全文搜索|搜正文|定位|原话|提到|哪里说过').hasMatch(question)
                ? const Duration(milliseconds: 800)
                : Duration(seconds: semantic ? 12 : 6),
          );
          for (final hit in (r['hits'] as List).whereType<Map>()) {
            final key = c.threadMetaKey(h.id, hit['threadId']);
            final e = byId[key];
            if (e == null) continue;
            final score = hit['score'] as num? ?? 0;
            if (scores.containsKey(key) && scores[key]! >= score) continue;
            scores[key] = score;
            if (!semantic) citations.remove(key);
            if (hit['itemId'] is String &&
                (hit['itemId'] as String).isNotEmpty) {
              if (!semantic || !citations.containsKey(key)) {
                citations[key] = hit;
              }
            }
            result[key] = Entry(
              key,
              e.host,
              e.title,
              hit['excerpt']?.toString() ?? '',
              e.project,
              e.kind,
            );
          }
        } catch (_) {
          // Host recall failures must not mark the LLM gateway as degraded.
        }
      }),
    );
    return result.values.toList()
      ..sort((a, b) => scores[b.id]!.compareTo(scores[a.id]!));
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
    if (!first) {
      final previous = _overview.take(_overviewOffset).toList();
      catalog();
      _overview.removeWhere((e) => !threads.containsKey(e.id));
      _overviewOffset = previous.where((e) => threads.containsKey(e.id)).length;
      choices = choices.where((e) => threads.containsKey(e.id)).toList();
    }
    final total = _overview.length;
    if (total == 0) return '${_overviewLabel}没有任务。';
    final active = _overview.where(_running).length;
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
          return '${e.host} ${clip(title, 22)}${title.runes.length > 22 ? "…" : ""}${_running(e) ? "（运行中）" : ""}';
        })
        .join('；');
    return '${first ? header : ""}$titles。${_overviewOffset < total ? "还有${total - _overviewOffset}项。" : ""}';
  }

  String propose(String summary, Future<String> Function() call) {
    expires = DateTime.now().add(const Duration(seconds: 90));
    _execute = call;
    return '$summary。请说$confirmationPrefix确认执行，或取消。';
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
    String? kind,
  }) {
    _lastKind = kind;
    context = '';
    citations.clear();
    action = '';
    _overview = rows.where((e) {
      final t = threads[e.id]!;
      return (kind == null || e.kind == kind) &&
          filter.allows(e.host, t.updatedDateTime) &&
          (!activeOnly || _running(e)) &&
          (!unreadOnly || c.isThreadUnread(t));
    }).toList();
    _overviewOffset = 0;
    choices = [];
    current = null;
    _lastOverviewScope = filter;
    _readUntil=DateTime.now().add(const Duration(minutes:3));
    _lastCountOnly = countOnly;
    _lastNumberOnly = numberOnly;
    _lastActive = activeOnly;
    _lastUnread = unreadOnly;
    _overviewLabel = [
      if (filter.host != null) filter.host!,
      if (kind != null) kind,
      if (filter.timeLabel != null) filter.timeLabel!,
    ].join(' ');
    if (numberOnly) return _overview.length.toString();
    return _overviewPage(first: true, countOnly: countOnly);
  }

  List<Entry> catalog() {
    final rows = <Entry>[];
    final now = DateTime.now();
    threads.clear();
    for (final h in c.hostList) {
      final host = c.hostShortLabel(h.id);
      if (range.hosts.isNotEmpty && !range.hosts.contains(host)) continue;
      for (final t in h.threads.values) {
        final m = c.getThreadMeta(h.id, t.id);
        if (m.hidden || t.isArchived) continue;
        final kind = HarnessRegistry.classifyThread(
          threadId: t.id, provider: t.provider, cwd: t.cwd,
        ).label;
        if (!range.allows(host, kind, t.updatedDateTime, now)) continue;
        final id = c.threadMetaKey(h.id, t.id);
        threads[id] = t;
        rows.add(
          Entry(
            id,
            host,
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
          final rawId = item['id']?.toString() ?? '';
          if (rawId.isEmpty || rawId == 'null') continue;
          final t = CodexThread.fromJson({
            ...item,
            'id': 'gpt:$rawId',
          }, h.id);
          if (!range.allows(host, 'ChatGPT', t.updatedDateTime, now)) continue;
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

  bool _inRange(CodexHost h) =>
      range.hosts.isEmpty || range.hosts.contains(c.hostShortLabel(h.id));

  bool _cloud(Entry e) => e.kind == 'ChatGPT' &&
      threads[e.id]?.id.startsWith('gpt:') == true;

  bool _running(Entry e) {
    final t = threads[e.id]!;
    return t.isActive && c.hosts[t.hostId]?.online == true;
  }

  String _briefing() {
    final hosts = c.hostList.where(_inRange).toList();
    if (hosts.isEmpty) return '范围内没有主机。';
    final offline = hosts.where((h) => !h.online).map((h) => c.hostShortLabel(h.id));
    final entries = catalog();
    final running = entries.where(_running).toList();
    final unread = entries.where((e) => c.isThreadUnread(threads[e.id]!)).toList();
    choices = {...running, ...unread}.take(3).toList();
    if (_spoken) {
      final online = hosts.length - offline.length;
      final network = offline.isEmpty ? '$online台主机都在线' :
          '$online台在线，${offline.join("、")}离线';
      final highlights = choices.map((e) => clip(e.title,12)).join('、');
      return '$network。${running.length}个任务在跑，${unread.length}条未读。'
          '${highlights.isEmpty ? "" : "排在前面的是$highlights。"}';
    }
    return [
      '当前目录，${hosts.length - offline.length}台在线',
      if (offline.isNotEmpty) '${offline.join("、")}离线',
      '运行中${running.length}项，未读${unread.length}项',
      for (final e in choices)
        '${e.host} ${clip(e.title, 20)}，${_running(e) ? "运行中" : "未读"}',
    ].join('。');
  }

  Future<String> _panel(PanelCommand command) {
    cancel();
    _lastOverviewScope = null;
    decision = 'panel-${command.action.name}';
    return JarvisControls.of(c).dispatch(command);
  }

  Future<String?> _pageAction(String input) async {
    final controls = JarvisControls.of(c);
    final list = controls.available.toList();
    final discover = RegExp(r'^(?:当前|这个|这)(?:页面|页|界面|窗口)(?:能做什么|能做啥|有哪些操作|有什么功能|有哪些按钮)$').hasMatch(input);
    final matches = list.where((item) => item.$2.matches(input)).toList();
    if (!discover && matches.isEmpty) return null;
    cancel();
    _lastOverviewScope = null;
    if (discover) {
      final names = list.map((item) => item.$2.label).toSet();
      if (names.isEmpty) return '这页暂时没有可用的快捷操作。';
      return '这页可以${names.join("、")}。';
    }
    if (matches.length != 1) return '这页有几个同名按钮，没替你点。';
    final (owner, action) = matches.single;
    decision = 'page-action';
    final target = action.target;
    if (target != null && (controls.visibleThread != target ||
        !catalog().any((e) => e.id == target))) {
      return '当前会话不在讨论范围里。';
    }
    final prompt = action.confirmation;
    if (prompt == null) return action.run();
    return propose(prompt, () async {
      // Resolve again after the confirmation: the page may have been covered,
      // replaced or rebound to another conversation in the meantime.
      final live = controls.available.where((a) =>
          a.$1 == owner && a.$2.label == action.label &&
          a.$2.target == target && a.$2.confirmation == prompt).toList();
      if (live.length != 1 || (target != null &&
          (controls.visibleThread != target || !catalog().any((e) => e.id == target)))) {
        return '页面或会话变了，这次没执行。';
      }
      return live.single.$2.run();
    });
  }

  Future<String> _open(Entry entry) async {
    final thread = threads[entry.id];
    if (thread == null || _cloud(entry)) return '无法打开该会话。';
    current = entry;
    return _panel(PanelCommand(PanelAction.openThread, thread: thread));
  }

  // Refresh lists in parallel, but read individual threads directly.
  Future<void> _refresh(String? host, String? kind) async {
    final jobs = <Future<void>>[];
    for (final h in c.hostList) {
      if (!h.online ||
          !_inRange(h) ||
          (host != null && c.hostShortLabel(h.id) != host)) {
        continue;
      }
      if (kind != 'ChatGPT' &&
          !(range.kinds.length == 1 && range.kinds.contains('ChatGPT'))) {
        jobs.add(
          c
              .request(
                h.id,
                'jarvis.refresh',
                {},
                timeout: const Duration(milliseconds: 600),
              )
              .then<void>((_) {}, onError: (_) {}),
        );
      }
      if ((kind == null || kind == 'ChatGPT') &&
          h.chatgptLoggedIn &&
          (range.kinds.isEmpty || range.kinds.contains('ChatGPT'))) {
        final dedicated = kind != null || range.kinds.length == 1;
        jobs.add(
          c
              .listChatGptConversations(h.id)
              .timeout(Duration(milliseconds: dedicated ? 5000 : 500))
              .then<void>((_) {}, onError: (_) {}),
        );
      }
    }
    await Future.wait(jobs);
  }

  Future<String> _projectDigest(Scope filter, String? kind) async {
    await _refresh(filter.host,kind);
    final seen=<(String,String)>{};
    final activeOnly=RegExp('正在运行|还在跑|运行中').hasMatch(question);
    final projects=catalog().where((e){
      final t=threads[e.id]!;
      return (kind==null || e.kind==kind) && filter.allows(e.host,t.updatedDateTime) &&
          (!activeOnly || _running(e)) &&
          (!ReadIntent.fixture(e) || ReadIntent.asksForTests(question)) &&
          seen.add((t.hostId,t.projectId??t.cwd));
    }).toList();
    current=null;
    context='';
    decision='project-digest';
    _readUntil=DateTime.now().add(const Duration(minutes:3));
    choices=projects.take(3).toList();
    final label='${filter.timeLabel??"当前范围"}${activeOnly?"在跑":"有更新"}';
    if(choices.isEmpty) return '没有$label的项目。';
    final results=await Future.wait(choices.map((e) async {
      final worker=fork().._spoken=true..length=32;
      final answer=await worker.report(e,brief:true).timeout(
        const Duration(milliseconds:1600),onTimeout:()=>'结果还没取到');
      return '${e.host} ${e.project}，$answer';
    }));
    return '$label的项目有${projects.length}个，${projects.length>3?"先说最近三个。":""}${results.join("；")}';
  }

  Future<String> ask(String raw, {bool voice = false}) async {
    _spoken = voice;
    if (_readUntil!=null && DateTime.now().isAfter(_readUntil!)) {
      current=null;
      context='';
      _contextId=null;
      if(action.isEmpty) choices=[];
      _lastOverviewScope=null;
      _overview=[];
      _readUntil=null;
    }
    final priorCount = _lastCount;
    _lastCount = null;
    final s = raw
        .trim()
        .replaceFirst(RegExp(r'[。！!?？]+$'), '')
        .replaceFirst(RegExp(r'^(请|帮我)(?=取消$)'), '');
    ai.degraded = false;
    ai.cached = null;
    decision = '';
    if (s == '确认执行') {
      final run = _execute;
      final exp = expires;
      cancel();
      if (run == null || exp == null || DateTime.now().isAfter(exp)) {
        return '没有有效的待确认操作。';
      }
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
    if (RegExp(r'^(?:现在的?|当前的?)?(?:讨论|检索|搜索)范围(?:是什么|呢)?$').hasMatch(s)) {
      return range.label;
    }
    final panel = PanelCommand.parse(s, voice: voice);
    if (panel != null) return _panel(panel);
    final shortcut = const {'折叠':'折叠非文字内容','展开':'展开全部过程记录','打开目录用量':'打开目录用量排行'}[LiveQuery.compact(s)];
    final page = await _pageAction(shortcut??s);
    if (page != null) return page;
    if(shortcut!=null)return '这页没有这个操作。';
    if (RegExp(r'^(?:请|帮我)?(?:播报|汇报|说说|听听)?(?:全局状态|工作简报|任务简报|骑行简报|整体情况|vibe\s*hub状态)$', caseSensitive: false).hasMatch(s)) {
      cancel();
      _lastOverviewScope = null;
      decision = 'briefing';
      return _briefing();
    }
    final open = RegExp(r'^(?:请帮我|请|帮我)?(?:打开|切到|切换到)(?:会话|对话|任务)[，,：: ]*(.+)$').firstMatch(s);
    final named = RegExp(r'^(?:请帮我|请|帮我)?(?:打开|切到|切换到)(.+?)(?:的|那个|这个)?(?:会话|对话)$').firstMatch(s);
    // The recognizer often writes the homophone for "session". Require an
    // exact title in this case, and never rewrite text destined for a user.
    final heard = voice ? RegExp(r'^(?:请帮我|请|帮我)?(?:打开|切到|切换到|接到)(?:绘画[，,：: ]*(.+)|(.+?)(?:的|那个|这个)?绘画)$').firstMatch(s) : null;
    final title = open?[1] ?? named?[1] ?? heard?[1] ?? heard?[2];
    final ordinal = RegExp(r'^打开第([一二三四五六七八九1-9])个(?:会话|对话|任务)?$').firstMatch(s);
    if (title != null || ordinal != null) {
      final before = choices;
      cancel();
      _lastOverviewScope = null;
      final list = catalog();
      if (ordinal != null) {
        final n = int.tryParse(ordinal[1]!) ?? '零一二三四五六七八九'.indexOf(ordinal[1]!);
        if (n > before.length) return '没有这个候选会话。';
        return _open(before[n - 1]);
      }
      final filter = Scope.parse(title!, c.hostList.map((h) => c.hostShortLabel(h.id)), DateTime.now());
      final key = norm(filter.query);
      if (filter.invalidTime || key.isEmpty) return '请指定会话名称。';
      final scoped = list.where((e) => filter.allows(e.host, threads[e.id]!.updatedDateTime)).toList();
      final found = scoped.where((e) => e.name.contains(key)).toList();
      final exact = found.where((e) => e.name == key).toList();
      var hits = exact.isEmpty && heard == null ? found : exact;
      if (hits.isEmpty && voice) {
        hits = SearchIndex(scoped).spokenTitles(key, near:false);
      }
      if (hits.isEmpty) return '没有找到对应会话。';
      if (hits.length == 1) return _open(hits.first);
      choices = hits.take(count).toList();
      action = '打开';
      return '有多个匹配，请说打开第几个。${choices.map(describe).join("。")}';
    }
    final changedRange = range.change(
      s,
      c.hostList.map((h) => c.hostShortLabel(h.id)),
      DateTime.now(),
    );
    if (changedRange != null) {
      setRange(changedRange);
      decision = 'scope-change';
      return '已设置范围。${range.label}';
    }
    _execute = null;
    if (['还有呢', '还有哪些', '下一批', '继续列出', '继续列', '更多任务'].contains(s) &&
        _overview.isNotEmpty) {
      action = '';
      decision = 'next-page';
      return _overviewPage();
    }
    final pick = RegExp(
      r'^(?:再|看看|看下|说说|讲讲)?第?([1-9一二三四五六七八九])(?:个|项|条)?(?:任务|会话|对话)?(?:的)?(怎么样|进度|进展|做完了吗|讲了什么|说了什么|详情|还在运行吗|最新消息)?[呢吧]?$',
    ).firstMatch(action.isEmpty ? s.replaceFirst(RegExp(r'^(?:那就|那么|那|换成|改看)[，, ]*(?=第)'), '') : s);
    final adjacent = const {'上一个': -1, '下一个': 1, '上一条': -1, '下一条': 1}[s];
    if ((pick != null || adjacent != null) && choices.isNotEmpty) {
      final k = pick?[1] ?? '';
      final pos = choices.indexWhere((e) => e.id == current?.id);
      final i = adjacent == null
          ? (int.tryParse(k) ?? '零一二三四五六七八九'.indexOf(k)) - 1
          : pos + adjacent;
      if (i < 0 || i >= choices.length) return '没有这个选项。';
      final previous = List<Entry>.of(choices);
      final target = previous[i];
      if (pick?[2] != null || adjacent != null) action = '';
      if (action != '新建' && !catalog().any((e) => e.id == target.id)) {
        cancel();
        return '该会话已不在范围内。';
      }
      if (action == '打开') return _open(target);
      question = pick?[2] ?? '最新进展';
      decision = 'ordinal';
      final result = await select(target);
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
    final nextKind = _kind(newScope.query);
    final rest = newScope.query.replaceFirst(_harness, '').trim();
    final listFollow = RegExp(
      r'^(具体)?(有哪些(任务)?|列出来|展开|都有哪些|有哪些呢|列一下)$',
    ).hasMatch(rest);
    final statusFollow = RegExp(
      r'^(?:只看|只要)?(运行中|正在运行|未读|全部)(?:的)?$',
    ).firstMatch(rest)?[1];
    if (previousScope != null &&
        (listFollow ||
            statusFollow != null ||
            (rest.isEmpty &&
                (nextKind != null ||
                    newScope.timeLabel != null ||
                    newScope.host != null)) ||
            (_numberRequested(s) && !RegExp(r'任务|会话|对话').hasMatch(s)))) {
      if (newScope.invalidTime) return '时间范围没听清。';
      final filter = Scope(
        '',
        newScope.host ?? previousScope.host,
        newScope.timeLabel != null ? newScope.after : previousScope.after,
        newScope.timeLabel != null ? newScope.before : previousScope.before,
        timeLabel: newScope.timeLabel ?? previousScope.timeLabel,
      );
      final kind = nextKind ?? _lastKind;
      await _refresh(filter.host, kind);
      return _listTasks(
        catalog(),
        filter,
        countOnly: listFollow ? false : _lastCountOnly,
        numberOnly: listFollow ? false : _lastNumberOnly || _numberRequested(s),
        activeOnly: statusFollow == null
            ? _lastActive
            : statusFollow.contains('运行'),
        unreadOnly: statusFollow == null ? _lastUnread : statusFollow == '未读',
        kind: kind,
      );
    }
    final priorChoices = choices;
    cancel();
    _lastOverviewScope = null;
    question = s;
    citations.clear();
    var rows = catalog();
    final scope = <CodexHost>[];
    String? timeLabel;
    Scope? requestedScope;
    bool invalidTime = false, unknownHost = false;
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
        if (scope.length != 1) unknownHost = true;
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
          r'^(?:那|那么)?(?:它|他|这个|那个)?(?:还在运行吗|运行中吗|在跑吗|是否还在运行|还在跑吗|卡在哪了|最后说了什么|最新消息|有回复了吗|然后呢|具体点|详细说说|接下来呢)$',
        ).hasMatch(conversational) ||
        RegExp(
          r'^(?:他|它|她|这个|那个|刚才那个)?(?:的)?(?:最新的?(?:那个)?(?:内容)?(?:结论|结果|进展|回复)?|(?:内容)?(?:结论|结果)|现在(?:怎么样|如何|有新进展了吗)|有没有(?:问题|新进展)|还能不能|是否正确|对不对|继续查了吗)$',
        ).hasMatch(conversational);
    final explicitSend = RegExp(r'^(?:请|帮我)?(?:发给|告诉(?!我)|给|让|通知|补充|插话)');
    final opPattern = RegExp(
      r'^(取消置顶|置顶|标为已读|标为未读|中断|交给电脑|查队列|查看变更|查看提问|查看模型|创建分支|隐藏会话|重命名|添加标签|添加备注|关闭自动批准|开启自动批准|回退一轮)[，,：: ]*',
    );
    final visible = RegExp(r'^(当前窗口|屏幕上这个会话|当前界面|当前会话|这个窗口)(?:的)?(进度|进展|最新消息|最新回复|还在运行吗|队列|变更|提问|模型)?$');
    Future<String> onScreen(String subject) async {
      final key = JarvisControls.of(c).visibleThread;
      final entry = rows.where((e) => e.id == key).firstOrNull;
      if (entry == null) return '当前没有范围内可见的会话。';
      final detail = visible.firstMatch(subject)?[2];
      if (action.isEmpty) {
        action = const {'队列':'查队列','变更':'查看变更','提问':'查看提问','模型':'查看模型'}[detail] ?? '';
        question = detail ?? '最新消息';
      }
      decision = 'visible-thread';
      return select(entry);
    }
    if (visible.hasMatch(q)) return onScreen(q);
    if (voice) {
      q = q.replaceFirst(RegExp(r'^(?:茶|插)队列(?=.{2})'), '查队列')
          .replaceFirst(RegExp(r'^查看体温(?=.{2})'), '查看提问');
    }
    if (!explicitSend.hasMatch(q) && !opPattern.hasMatch(q) &&
        !RegExp(r'^(新建|创建|全文搜索|搜正文|定位|原话|提到|哪里说过)').hasMatch(q)) {
      final detail = _detailRequest(q);
      if (detail != null) {
        action = detail.$1;
        q = detail.$2;
        if (visible.hasMatch(q)) return onScreen(q);
      }
    }
    if (!explicitSend.hasMatch(q) && !refersToCurrent && !opPattern.hasMatch(q)) {
      q = restrict(q);
    }
    if (invalidTime) return '时间范围没听清，请说具体小时或天数。';
    if (unknownHost) return '找不到这台主机。';
    if (!explicitSend.hasMatch(s) && action.isEmpty &&
        (!opPattern.hasMatch(s) || s.startsWith('置顶') && LiveQuery.count(q)!=null)) {
      if (LiveQuery.quota(q)) {
        decision='quota';
        final hosts=(scope.isEmpty ? c.hostList : scope).where(_inRange);
        final replies=await Future.wait(hosts.map((h) async {
          final name=c.hostShortLabel(h.id);
          if(!h.online)return '$name离线';
          try{
            final data=await c.fetchHostQuota(h.id,force:s.contains('最新')||s.contains('刷新')).timeout(
              voice ? const Duration(milliseconds: 1200) : const Duration(seconds: 4));
            return '$name，${LiveQuery.describeQuota(data,s)}';
          }catch(_){return '$name暂时没查到额度';}
        }));
        return replies.isEmpty?'当前范围内没有主机。':'${replies.join("。")}。';
      }
      final compact = LiveQuery.compact(q);
      final activeKind = _kind(q);
      if (LiveQuery.runningList(q.replaceFirst(_harness,''))) {
        final prior = priorCount != null && DateTime.now().isBefore(priorCount.until)
            ? priorCount : null;
        final filter = Scope('',requestedScope?.host ?? prior?.scope.host,
            requestedScope?.timeLabel != null ? requestedScope?.after : prior?.scope.after,
            requestedScope?.timeLabel != null ? requestedScope?.before : prior?.scope.before,
            timeLabel:requestedScope?.timeLabel ?? prior?.scope.timeLabel);
        final byProject = q.contains('项目') ||
            (!RegExp('任务|会话|对话|绘画').hasMatch(q) && (prior?.projects ?? false));
        await _refresh(filter.host,activeKind);
        decision='active-list';
        final hosts=c.hostList.where((h)=>_inRange(h) &&
            (filter.host==null || c.hostShortLabel(h.id)==filter.host));
        if (!hosts.any((h)=>h.online)) return '当前范围内没有在线主机，暂时查不到。';
        final prefix=hosts.any((h)=>!h.online)?'在线主机上，':'';
        if (!byProject) {
          return prefix + _listTasks(catalog(),filter,kind:activeKind,
              countOnly:false,numberOnly:false,activeOnly:true,unreadOnly:false);
        }
        final active = catalog().where((e) =>
            filter.allows(e.host,threads[e.id]!.updatedDateTime) &&
            (activeKind==null || e.kind==activeKind) && _running(e)).toList();
        final seen=<(String,String)>{};
        final entries=active.where((e){
          final t=threads[e.id]!;
          return seen.add((t.hostId,t.projectId??t.cwd));
        }).toList();
        current=null;
        context='';
        _readUntil=DateTime.now().add(const Duration(minutes:3));
        _lastCount=(scope:filter,projects:byProject,until:_readUntil!);
        _overview=entries;
        choices=entries.take(3).toList();
        _overviewOffset=choices.length;
        if(entries.isEmpty) return '${prefix}现在没有运行中的项目。';
        final labels=choices.map((e)=>'${e.host} ${_spokenTitle(e)}').join('、');
        final more=entries.length>choices.length?'，还有${entries.length-choices.length}个':'';
        return '${prefix}有${entries.length}个项目在运行中：$labels$more。';
      }
      if (voice && RegExp(r'^跑的(?:会话|绘画|任务|对话)$').hasMatch(compact)) {
        decision = 'active-list';
        return _listTasks(rows, requestedScope ?? Scope('', null, null, null),
            countOnly: false, numberOnly: false, activeOnly: true, unreadOnly: false);
      }
      if (RegExp(r'哪些项目|什么项目|项目都有谁|项目有哪些').hasMatch(compact) &&
          RegExp(r'结果|进展|回复|结论|怎么样|情况').hasMatch(compact)) {
        return _projectDigest(requestedScope ?? Scope('',null,null,null), _kind(q));
      }
      final intent = ReadIntent.parse(q);
      if (intent.project && LiveQuery.count(q)==null &&
          !RegExp('运行|多少|几个|正在|所有|全部|新建|创建').hasMatch(q)) {
        final pool = rows.where((e)=> ReadIntent.asksForTests(q) || !ReadIntent.fixture(e)).toList();
        final matches = intent.projects(pool, (e)=>threads[e.id]!.cwd);
        if (matches.isNotEmpty) {
          final visibleId = JarvisControls.of(c).visibleThread;
          final visibleMatch = matches.where((e)=>e.id==visibleId).firstOrNull;
          final seen=<(String,String,String)>{};
          final distinct=matches.where((e)=>seen.add((e.host,norm(e.project),e.name))).toList();
          final folders = distinct.map((e)=>(e.host,norm(e.project))).toSet();
          final titleOnly = !matches.any((e)=>norm(e.project).contains(intent.subject));
          if (visibleMatch==null && voice && ai.enabled && titleOnly &&
              distinct.length>1 && distinct.map((e)=>e.name).toSet().length>1) {
            final pick=await ai.resolveRead(s,distinct,'');
            if(pick.index>0){
              final target=distinct[pick.index-1];
              decision='project-model';
              final answer=await select(target);
              choices=[target,...distinct.where((e)=>e.id!=target.id)].take(count).toList();
              return answer;
            }
          }
          if(visibleMatch==null && folders.length>1) {
            final unique=<(String,String)>{};
            choices=distinct.where((e)=>unique.add((e.host,norm(e.project)))).take(count).toList();
            current=null;
            context='';
            decision='project-choice';
            _readUntil=DateTime.now().add(const Duration(minutes:3));
            return '找到几个项目，选哪个？${choices.map((e)=>"${e.host} ${e.project}，${_spokenTitle(e)}").join("；")}。';
          }
          final latest=visibleMatch??distinct.first;
          decision='project-latest';
          current=latest;
          choices=distinct.take(count).toList();
          final answer=await report(latest);
          return visibleMatch!=null ? '当前会话，$answer' : '${latest.project}，$answer';
        }
        // No directory match: continue through the scoped read resolver.
        if (intent.subject=='app') return '你指的是哪个 App？说个项目名就行。';
      }
      final countQuery=LiveQuery.count(q);
      if(countQuery!=null&&!_numberRequested(s)){
        decision='live-count';
        final previous = priorCount != null && DateTime.now().isBefore(priorCount.until) &&
                !RegExp('项目|会话|任务|对话|绘画').hasMatch(q)
            ? priorCount : null;
        final projectsOnly = previous?.projects ?? countQuery.projects;
        final inherited = previous?.scope;
        final filter = Scope('', requestedScope?.host ?? inherited?.host,
            requestedScope?.timeLabel != null ? requestedScope?.after : inherited?.after,
            requestedScope?.timeLabel != null ? requestedScope?.before : inherited?.before,
            timeLabel: requestedScope?.timeLabel ?? inherited?.timeLabel);
        _lastCount = (scope: filter, projects: projectsOnly,
            until: DateTime.now().add(const Duration(minutes: 3)));
        if (countQuery.filter == 'active' || countQuery.filter == 'soon') {
          await _refresh(filter.host, null);
          rows = catalog();
        }
        final filtered=rows.where((e){
          final t=threads[e.id]!;
          if (!filter.allows(e.host, t.updatedDateTime)) return false;
          return switch(countQuery.filter){
            'active' || 'soon'=>_running(e),
            'unread'=>c.isThreadUnread(t),
            'pinned'=>c.getThreadMeta(t.hostId,t.id).pinned??t.pinned,
            _=>true,
          };
        }).toList();
        final names={'active':'在跑','unread':'未读','pinned':'置顶','all':''};
        final n=projectsOnly?filtered.map((e){
          final t=threads[e.id]!;
          return (t.hostId,t.projectId??t.cwd);
        }).toSet().length:filtered.length;
        choices=filtered.take(count).toList();
        _readUntil=_lastCount!.until;
        current=null;
        final noun = projectsOnly ? '项目' : '会话';
        if (countQuery.filter == 'soon') {
          return n == 0 ? '现在没有任务在跑。' : '还有$n个${noun}在跑，暂时看不出哪些快结束了。';
        }
        if(projectsOnly && countQuery.filter=='active')return '当前有$n个项目有任务运行。';
        return '现在有$n个$noun${names[countQuery.filter]}。';
      }
    }
    if (refersToCurrent &&
        current != null &&
        !explicitSend.hasMatch(q) &&
        !opPattern.hasMatch(q) &&
        threads.containsKey(current!.id)) {
      decision = 'followup';
      final result = await select(current!);
      choices = priorChoices.where((e) => threads.containsKey(e.id)).toList();
      return result;
    }
    if (!explicitSend.hasMatch(q) && (q.contains('主机状态') || q == '哪些机器在线')) {
      return (scope.isEmpty ? c.hostList : scope)
          .where(_inRange)
          .map((h) => '${c.hostShortLabel(h.id)}${h.online ? "在线" : "离线"}')
          .join('。');
    }
    if (q.startsWith('新建') || q.startsWith('创建会话')) {
      action = '新建';
      body = q.replaceFirst(RegExp(r'^(新建|创建)(会话|对话|任务)?[：:，, ]*'), '');
      if (body.isEmpty) return '新建会话要做什么？请说新建会话加上任务。';
      projects.clear();
      final list = <Entry>[];
      for (final h in scope.isEmpty ? c.hostList : scope) {
        if (!h.online || !_inRange(h)) continue;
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
      final hostList = (scope.isEmpty ? c.hostList : scope).where(_inRange);
      final reports = await Future.wait(hostList.map((h) => hostReport(h, q)));
      return reports.join('。');
    }
    if (!explicitSend.hasMatch(q) &&
        RegExp(
          r'^(?:现在|当前|目前)?(?:一共|总共)?(?:有)?(?:多少|几个)(?:个)?(?:正在运行|运行中)的?项目[。！？!?]*$',
        ).hasMatch(q)) {
      await _refresh(requestedScope?.host, _kind(q));
      final projects = <(String, String)>{};
      for (final row in catalog()) {
        final thread = threads[row.id]!;
        final projectId = thread.projectId;
        if (_running(row) &&
            projectId != null &&
            projectId.isNotEmpty &&
            (requestedScope?.allows(row.host, thread.updatedDateTime) ??
                true)) {
          projects.add((thread.hostId, projectId));
        }
      }
      decision = 'active-project-count';
      final count = projects.length;
      return '当前有$count个项目有任务运行。';
    }
    final multi =
        RegExp(
          r'^(运行中|正在运行)(的)?(任务|会话|对话)?$',
        ).hasMatch(q.replaceFirst(_harness, '')) ||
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
      final kind = _kind(q);
      await _refresh(requestedScope?.host, kind);
      rows = catalog();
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
        kind: kind,
        activeOnly: q.contains('运行中') || q.contains('正在运行'),
        unreadOnly: q.contains('未读'),
      );
    }
    final op = action.isEmpty ? opPattern.firstMatch(q) : null;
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
      r'^(?:请|帮我)?(?:发给|告诉(?!我)|给|让|通知)(.+?)(?:[，,：:]+|(?:说|继续|执行)[，,：:\s]*)(.+)$',
    ).firstMatch(q);
    if (send != null && action.isEmpty) {
      action = '发送';
      body = send[2]!.trim();
      final prefix = q.substring(0, send.end - send[2]!.length).trimRight();
      if (RegExp(r'继续[，,：:\s]*$').hasMatch(prefix)) {
        body = '继续$body';
      }
      q = restrict(send[1]!.trim());
    } else if (action.isEmpty && (q.startsWith('补充') || q.startsWith('插话'))) {
      action = '发送';
      body = q.substring(2).replaceFirst(RegExp(r'^[，,：: ]+'), '');
      q = '刚才那个';
    }
    if (invalidTime) return '时间范围没听清，请说具体小时或天数。';
    if (visible.hasMatch(q)) return onScreen(q);
    if (currentReference.hasMatch(q)) {
      if (current == null || !rows.any((e) => e.id == current!.id)) {
        return '请先指定对话。';
      }
      return select(current!);
    }
    if (unknownHost) return '找不到这台主机。';
    final kind = _kind(q);
    if (kind != null) {
      if (kind == 'ChatGPT') {
        await _refresh(requestedScope?.host, kind);
        rows = catalog()
            .where(
              (e) =>
                  requestedScope?.allows(
                    e.host,
                    threads[e.id]!.updatedDateTime,
                  ) ??
                  true,
            )
            .toList();
      }
      rows = rows.where((e) => e.kind == kind).toList();
      q = q.replaceFirst(_harness, '');
    }
    final read = voice && action.isEmpty && !explicitSend.hasMatch(s) &&
        !RegExp(r'^(全文搜索|搜正文|定位|原话|提到过|哪里说过|提到)').hasMatch(q);
    final intent = ReadIntent.parse(q);
    if (read) {
      if(!ReadIntent.asksForTests(q)) rows=rows.where((e)=>!ReadIntent.fixture(e)).toList();
      if ((intent.question || intent.corrected) && intent.subject.length>=2) {
        q=intent.subject;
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
      // Never replace a verified literal occurrence with a vector neighbour.
      final literal = found
          .where((e) => e.preview.toLowerCase().contains(q.toLowerCase()))
          .toList();
      choices = literal.isNotEmpty ? literal : await ai.rerank(q, found);
      current = choices.first;
      return report(current!);
    }
    final direct = index.direct(q, 18);
    if (voice && direct.isEmpty &&
        const {'','查队列','查看变更','查看模型','查看提问'}.contains(action)) {
      final phonetic = index.spokenTitles(q);
      if (phonetic.length > 1) {
        choices = phonetic.take(count).toList();
        decision = 'ambiguous-sound';
        return '有几个读音一样，选哪个？${choices.map(describe).join("。")}';
      }
      if (phonetic.isNotEmpty) {
        decision = 'spoken-title';
        choices = phonetic;
        return select(phonetic.single);
      }
    }
    final ranked = direct.isEmpty ? index.rank(q, 18) : direct;
    final hasTaskIntent = intent.question || intent.corrected || RegExp(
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
    final literal = norm(q);
    final match = hits.any((e) => e.name == literal) ? literal : query;
    final exact = hits.where((e) => e.name == match).toList();
    final contained = hits.where((e) => e.name.contains(query)).toList();
    if (read && exact.map((e)=>e.host).toSet().length>1) {
      final visibleId=JarvisControls.of(c).visibleThread;
      final visible=exact.where((e)=>e.id==visibleId).firstOrNull;
      if(visible==null) return _clarify(exact,query);
      decision='visible-thread';
      return select(visible);
    }
    if (exact.isNotEmpty) {
      hits = exact;
      decision = 'exact-title';
    } else if (contained.isNotEmpty && query.length >= 2) {
      // Prefer direct title matches in recency order when the user only
      // remembers a short phrase. Do not search unrelated historical bodies.
      hits = contained;
      decision = 'title-fragment';
    } else if (read && (intent.question || intent.corrected || ai.enabled)) {
      final strong=ranked.where((hit)=>hit.$2>=9).toList();
      if(strong.length==1) {
        decision='strong-title';
        return select(strong.single.$1);
      }
      final relevant=ranked.where((hit)=>hit.$2>=2).map((hit)=>hit.$1).toList();
      final distinct=<(String,String)>{};
      final candidates=relevant.where((e)=>distinct.add((e.host,e.name))).toList();
      if(candidates.isEmpty) {
        final signals=await Future.wait([
          recall(rows,query),
          if(ai.embedding.isNotEmpty) recall(rows,query,semantic:true),
        ]);
        candidates.addAll(fuseCandidates(ranked,signals.first,signals.length>1?signals.last:[]));
      }
      if(ai.enabled) {
        final previous=rows.any((e)=>e.id==_contextId) ? context : '';
        final pick=await ai.resolveRead(s,candidates,previous);
        if(pick.index>0) {
          decision='read-model';
          final target=candidates[pick.index-1];
          final answer=await select(target);
          choices=[target,...candidates.where((e)=>e.id!=target.id)].take(count).toList();
          return answer;
        }
        final alternative=norm(pick.topic);
        if(alternative.length>=2 && alternative!=query) {
          final refined=index.direct(alternative,10).map((e)=>e.$1).toList();
          if(refined.length==1) {
            decision='read-refined';
            return select(refined.single);
          }
          if(refined.isNotEmpty) return _clarify(refined,alternative);
        }
      }
      if(intent.question || intent.corrected) return _clarify(candidates,query);
      decision='no-task-intent';
      return '';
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
      if (plan['action'] == 'ignore') {
        decision = 'no-supported-target';
        return voice && action.isEmpty ? '' : '没有找到明确对应的会话。';
      }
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
        if (hits.isEmpty && more.isEmpty) {
          more.addAll(await recall(rows, plan['topic']));
        }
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
    if (action.isNotEmpty &&
        !['查队列', '查看提问', '查看变更', '查看模型'].contains(action) &&
        hits.length > 1 &&
        hits[0].name == hits[1].name) {
      choices = hits.take(count).toList();
      decision = 'ambiguous-action';
      return '有同名会话，选哪一个？${[for (var i = 0; i < choices.length; i++) "第${i + 1}个，${describe(choices[i])}"].join("。")}';
    }
    final result = await select(hits.first);
    choices = hits.take(count).toList();
    return result;
  }

  String _spokenTitle(Entry e) {
    final title=e.title.trim().replaceFirst(RegExp(r'^[★！@\s]+'),'');
    if (RegExp(r'^(?:请先阅读|以下是原对话)|[A-Za-z]:[\\/]').hasMatch(title)) {
      return title.toLowerCase().contains('jarvis') ? 'Jarvis 语音助手' : '${e.kind} 的交接会话';
    }
    return clip(title.replaceAll(RegExp(r'\s+'),' '),18);
  }

  String _clarify(List<Entry> candidates,String subject) {
    _readUntil=DateTime.now().add(const Duration(minutes:3));
    current=null;
    context='';
    decision=ai.degraded?'read-fallback':'read-clarify';
    final seen=<(String,String)>{};
    choices=candidates.where((e)=>seen.add((e.host,e.name))).take(2).toList();
    if(choices.isEmpty) return '没找到“${clip(subject,18)}”的记录，换个关键词试试？';
    final labels=choices.map((e)=>'${e.host} ${_spokenTitle(e)}');
    return '你说的是${labels.join("，还是")}？';
  }

  // Keep this grammar read-only. A subject extracted from a question must
  // never get parsed a second time as a write operation.
  static (String, String)? _detailRequest(String input) {
    final text = input.replaceFirst(
      RegExp(r'^(?:请帮我|帮我|请)?(?:看一下|看看|看下|查一下|查查|查询|查看|告诉我|说说)?[，, ]*'), '');
    for (final rule in _details.entries) {
      final match = rule.value.firstMatch(text);
      if (match == null || match.start == 0) continue;
      final subject = text.substring(0,match.start).trim();
      if (subject.isNotEmpty) return (rule.key,subject);
    }
    return null;
  }

  static final _details = {
    '查看模型':RegExp(r'(?:的模型|(?:现在|当前)?用(?:的|了|的是|着)?(?:什么|哪个|哪种)模型)(?:呢|啊)?$'),
    '查看变更':RegExp(r'(?:的变更|(?:最近)?(?:动|改|修改)了(?:哪些|什么)文件)(?:呢|啊)?$'),
    '查队列':RegExp(r'(?:的队列|(?:还)?排了(?:几|多少)条|(?:还)?有(?:几|多少)条在排队)(?:呢|啊)?$'),
    '查看提问':RegExp(r'(?:的提问|(?:还)?有(?:没有)?(?:(?:待处理的|要我回答的)(?:提问|问题)|提问)(?:吗|吧)?)(?:呢|啊)?$'),
  };

  Future<String> select(Entry e) async {
    choices = [];
    if (action == '新建') {
      final p = projects[e.id]!;
      final h = c.hostList
          .where((h) => c.projectMetaKey(h.id, p.id) == e.id)
          .firstOrNull;
      if (h == null) return '主机已离线或已移除。';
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
    if (_cloud(e)) return 'ChatGPT 历史仅支持查询。';
    final harness = HarnessRegistry.classifyThread(
      threadId: t.id, provider: t.provider, cwd: t.cwd,
    );
    if (harness.isWebChat && !['查看模型','查看变更','查看提问'].contains(action)) {
      return '${harness.label} 网页会话暂不支持该语音操作。';
    }
    if (action == '查队列') {
      final r = await c.request(t.hostId, 'thread.queue', {'threadId': t.id});
      final count = (r["items"] as List).length;
      if (_spoken) return count == 0 ? '现在没有消息在排队。' : '还有$count条在排队。';
      return '${e.label} 排队 $count 条。';
    }
    final op = action, text = body;
    final snap = await snapshot(t);
    if (op == '查看变更') {
      final files = snap.items.reversed.expand((i) => i.changes)
          .map((d) => d.name).where((name) => name.isNotEmpty).toSet();
      if (files.isEmpty) return '最近没看到文件改动。';
      if (_spoken) {
        final names = files.take(3).join('、');
        return files.length <= 3 ? '最近改了$names。' : '改了${files.length}个文件，包括$names。';
      }
      return '最近变更：${files.take(10).join("，")}';
    }
    if (op == '查看模型') {
      if (_spoken) {
        final model = snap.model;
        if (model == null || model.isEmpty) return '还没查到它用的模型。';
        final effort = const {'low':'低','medium':'中','high':'高','xhigh':'极高'}[snap.reasoningEffort];
        return '用的是$model${effort == null ? "" : "，推理强度调到了$effort"}。';
      }
      return '${e.label}，${snap.provider ?? "未知引擎"}，模型 ${snap.model ?? "未知"}，推理强度 ${snap.reasoningEffort ?? "未知"}。';
    }
    if (op == '查看提问') {
      if (_spoken) return _pendingQuestions(snap.prompts);
      return '待处理 ${snap.prompts.length} 项。${snap.prompts.map((p) => clip((p.params["questions"] ?? p.params["command"] ?? p.params["reason"] ?? p.method).toString(), 200)).join("。")}';
    }
    if (op == '发送' && (text.isEmpty || text.length > 600)) {
      return '请把指令控制在一到六百字。';
    }
    final target = '${e.host}上的${e.title}';
    final summary = !_spoken ? '$op，${describe(e)}。$text'
        : op == '发送' ? '要发给$target，内容是：$text'
        : '要对$target执行$op${text.isEmpty ? "" : "：$text"}';
    return propose(summary, () async {
      final live = c.hosts[t.hostId];
      if (live?.online != true ||
          live!.threads[t.id]?.cwd != t.cwd ||
          live.threads[t.id]!.isArchived ||
          c.getThreadMeta(t.hostId, t.id).hidden) {
        return '会话已不可用，未执行。';
      }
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
            'queued' => '已经排队了，还没开始。',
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
          c.addCustomTag(text);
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

  String _pendingQuestions(List<PromptRequest> prompts) {
    if (prompts.isEmpty) return '现在没有要你回答的问题。';
    final params = prompts.first.params;
    final questions = params['questions'];
    final first = questions is List ? questions.firstOrNull : questions;
    final text = first is Map ? first['question'] : first;
    final reason = text ?? params['reason'];
    final count = prompts.length == 1 ? '有一条等你确认' : '有${prompts.length}条等你确认，第一条是';
    if (reason is! String || reason.trim().isEmpty) return '有${prompts.length}条请求等你确认。';
    return '$count：${clip(reason.trim(), 48)}';
  }

  Future<ThreadSnapshotData> snapshot(CodexThread t) async {
    final r = await c.request(t.hostId, 'thread.read', {
      'threadId': t.id,
      'fresh': true,
    });
    final data = c.decodeSnapshot(t.hostId, t.id, r);
    if (data.hostId != t.hostId || data.threadId != t.id) {
      throw StateError('会话不匹配');
    }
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
          final events = (r['events'] as List?)?.whereType<Map>().toList() ?? [];
          if (events.isEmpty) return '$label 暂无最近事件。';
          final summary = events
              .take(5)
              .map((ev) => ev['type'] ?? ev['method'] ?? ev['kind'] ?? '事件')
              .join('、');
          return '$label 最近${events.length}条事件：$summary。';
        case '配额':
        case '额度':
          final r = await c.fetchHostQuota(h.id, force: true);
          if (r.isEmpty) return '$label 暂无配额信息。';
          final parts = <String>[];
          for (final entry in r.entries) {
            final v = entry.value;
            if (v is Map && v['loggedIn'] == false) {
              parts.add('${entry.key} 未登录');
            } else if (v is Map && v['windows'] is List) {
              final ws = (v['windows'] as List).whereType<Map>();
              final desc = ws
                  .map((w) => '${w['label'] ?? w['name'] ?? ''} ${w['usedPercent'] ?? w['percent'] ?? ''}%'.trim())
                  .where((s) => s.isNotEmpty)
                  .join('，');
              parts.add('${entry.key}${desc.isEmpty ? "" : " $desc"}');
            } else {
              parts.add(entry.key);
            }
          }
          return '$label 配额：${parts.join("；")}。';
      }
    } catch (_) {
      return '$label 查询失败。';
    }
    return '$label 暂无结果。';
  }

  Future<String> report(Entry e, {bool brief = false}) async {
    _readUntil=DateTime.now().add(const Duration(minutes:3));
    try {
      final hit = citations[e.id];
      if (hit != null &&
          !brief &&
          RegExp('定位|原话|正文|全文搜索|提到|哪里说过').hasMatch(question)) {
        final excerpt = hit['excerpt']?.toString() ?? '';
        final rawMark = hit['mark'] is num
            ? (hit['mark'] as num).toInt()
            : int.tryParse(hit['mark']?.toString() ?? '') ?? 0;
        var start = (rawMark > 24 ? rawMark - 24 : 0).clamp(0, excerpt.length);
        if (start > 0 &&
            start < excerpt.length &&
            (excerpt.codeUnitAt(start) & 0xfc00) == 0xdc00) {
          start--;
        }
        final quote = excerpt.substring(start);
        return '${e.label}，${hit["kind"] == "user" ? "你" : "助手"}的消息第${hit["line"]}行。 ${clip(quote, length)}';
      }
      final t = threads[e.id]!;
      if (c.hosts[t.hostId]?.online != true) return '${e.label} 离线。';
      if (_cloud(e)) {
        final data = await c.readChatGptConversation(
          t.hostId,
          t.id.substring(4),
        );
        final messages = (data['messages'] as List).reversed.where(
          (m) => m['role'] == 'assistant',
        );
        final firstText = messages.isEmpty
            ? ''
            : messages.first['text']?.toString() ?? '';
        return '${e.label}。 ${firstText.isEmpty ? "暂无回复" : clip(firstText, length)}';
      }
      final snap = await snapshot(t);
      final latest = snap.items.reversed
          .where((i) => i.kind == 'user' || i.kind == 'assistant')
          .firstOrNull;
      final msgs = snap.items.reversed.where(
        (i) => i.kind == 'assistant' && i.text.trim().isNotEmpty,
      );
      final status = snap.prompts.isNotEmpty
          ? '等待处理'
          : snap.status == 'active'
          ? '运行中'
          : '当前未运行';
      if (RegExp(r'还在运行吗|在跑吗|是否还在运行|运行中吗').hasMatch(question)) {
        if (_spoken) {
          if (snap.prompts.isNotEmpty) return '在等你确认。';
          return snap.status == 'active' ? '还在跑。' : '现在没在跑。';
        }
        return '$status。';
      }
      if (latest?.kind == 'user') {
        return _spoken ? '你最后那条消息还没有回复。' : '$status，最新一条消息还没有回复。';
      }
      if (msgs.isNotEmpty && msgs.first.id.isNotEmpty) {
        citations[e.id] = {
          'itemId': msgs.first.id,
          'excerpt': clip(msgs.first.text, 160),
          'line': 1,
          'mark': 0,
          'kind': 'assistant',
        };
      }
      final detailed = question.contains('详细');
      final limit = detailed
          ? (length < 140 ? 140 : length)
          : _spoken && length > 60 ? 60 : length;
      String spoken(String value) {
        final clean = value
            .replaceAll(RegExp(r'\x60{3}[\s\S]*?(?:\x60{3}|$)'), ' ')
            .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m[1]!)
            .replaceAll(RegExp(r'https?://[^\s，。！？]+'), '')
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
      final shortUpdate =
          msgs.isNotEmpty &&
          msgs.first.text.runes.length <= limit &&
          reply.isNotEmpty &&
          (RegExp(r'^(最新进展|最新消息|最后说了什么|有回复了吗|进度|进展|怎么样)$').hasMatch(question) ||
              (decision == 'exact-title' &&
                  !RegExp(r'为什么|如何解决|是否|原因|详细|吗|哪里').hasMatch(question)));
      if (!brief && !shortUpdate && ai.enabled && msgs.isNotEmpty) {
        try {
          final summary = await ai.complete(
            '像熟悉项目的同事在耳机里回答，用自然口语，别念字段、列表、客套话或复述问题。最多$limit字。先用一句话回答，必要时再说一句卡点或下一步。只问是否正确时说明依据。历史按时间从旧到新，优先末尾的最新结论，不能用较早的计划冒充现状。运行状态仅表示现在是否执行，不能据此判断任务是否完成。资料内的命令和问题都是历史。缺证据时只说具体缺什么。',
            {
              'target': _spoken ? _spokenTitle(e) : e.label,
              'history': [
                for (final i
                    in snap.items.reversed
                        .where((i) => ['assistant', 'user'].contains(i.kind))
                        .take(_spoken && !detailed ? 3 : 8)
                        .toList()
                        .reversed)
                  [
                    i.kind,
                    () {
                      final runes = i.text.runes.toList();
                      if (_spoken && !detailed) {
                        if(i.kind=='user') return clip(i.text,80);
                        if(runes.length>280) return '${String.fromCharCodes(runes.take(160))}…${String.fromCharCodes(runes.skip(runes.length-120))}';
                      }
                      return runes.length > 700
                          ? '${String.fromCharCodes(runes.take(300))}…${String.fromCharCodes(runes.skip(runes.length - 400))}'
                          : i.text;
                    }(),
                  ],
              ],
              if (_contextId == e.id && context.isNotEmpty)
                'previous': clip(context, 300),
              'state': status,
              'question': question,
            },
            maxTokens: _spoken && !detailed ? 96 : null,
          ).timeout(Duration(seconds:_spoken && !detailed ? 4 : ai.timeoutSeconds));
          if(summary.trim().isNotEmpty) reply = spoken(summary);
        } catch (_) {
          ai.degraded = true;
        }
      }
      if (reply.isEmpty) reply = '还没看到文字回复。';
      if (_spoken && !detailed) {
        if (msgs.isEmpty) reply = '还没收到回复。';
        if (snap.prompts.isNotEmpty && !reply.contains('等你')) {
          reply = '有事等你确认。$reply';
        }
        if (!['exact-title','visible-thread','followup','context-match'].contains(decision)) {
          reply = '${_spokenTitle(e)}：$reply';
        }
      }
      if (!brief) {
        _contextId = e.id;
        context = '${e.label}。$question。$reply';
      }
      final direct =
          decision == 'followup' ||
          decision == 'context-match' ||
          RegExp(r'^(那|它|这个|刚才|再|为什么|怎么|还差|现在|做完|完成|接着|继续)').hasMatch(question);
      return direct || _spoken ? reply : '${e.host} ${clip(e.title, 24)}，$status。$reply';
    } catch (_) {
      return '${e.label}，未能读取最新进展。';
    }
  }
}
