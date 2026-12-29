/// Read-only grammar. Never apply ASR repair to a write target or its payload.
class LiveQuery {
  static String compact(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[，。！？、,.!?\s]'), '')
      .replaceFirst(
        RegExp(r'^(?:麻烦|请|帮我|能不能|能|查询一下|查一下|查询|查查|查看|查下|查|看看|看一下|看下|说说|告诉我)+'),
        '',
      )
      .replaceFirst(RegExp(r'[吗呢吧啊呀]+$'), '');

  static bool quota(String s) {
    final t = compact(s);
    if (!RegExp(r'用量|额度|配额|codex|coax|扣袋子|扣带子|扣戴克斯|扣得克斯').hasMatch(t))
      return false;
    if (!RegExp(r'用量|额度|配额|剩多少|还有多少|用掉多少|用了多少|什么时候恢复').hasMatch(t))
      return false;
    return t
        .replaceAll(
          RegExp(
            r'codex|coax|扣袋子|扣带子|扣戴克斯|扣得克斯|这个|那个|今天|今日|当前|现在|最新|本周|这周|小时|周|短期|长期|剩余|剩下|剩|我的|我|还|有|可用|能用|用了|用掉|多少|用量|额度|配额|的|如何|情况|怎么样|什么时候恢复|几点恢复|多久恢复|百分之几|了',
          ),
          '',
        )
        .isEmpty;
  }

  // Parse the requested entity separately from conversational fillers. Match
  // against the in-scope project catalogue, never against outgoing messages.
  static String? projectName(String input) {
    final s = compact(input);
    final match = RegExp(
      r'^(?:我)?(?:那个|这个)?(.{2,40}?)的?(?:项目|app|应用|客户端|手机端)(?:帮我看一下)?(?:最新)?(?:怎么样了?|如何了?|进度|进展|情况)?$',
    ).firstMatch(s);
    if (match != null &&
        !['那个', '这个', '我那个', '我这个'].contains(match[1]) &&
        !RegExp(r'^(?:发送|打开|关闭|删除|停止|取消|切换|折叠|展开|退出|重命名)').hasMatch(s)) {
      return match[1];
    }
    if (RegExp(
      r'^(?:我)?(?:那个|这个)?(?:app|应用|客户端|手机端)(?:的)?(?:怎么样了?|如何了?|进度|进展|情况)$',
    ).hasMatch(s)) {
      return 'app';
    }
    return null;
  }

  static String describeQuota(Map data, String s) {
    final v = data['codex'];
    if (v is! Map) return '没查到Codex额度';
    if (v['loggedIn'] == false) return 'Codex还没登录';
    final used = RegExp('用了|用掉|已用').hasMatch(s);
    final reset = RegExp('恢复|重置').hasMatch(s);
    final parts = <String>[];
    void add(String label, dynamic raw, dynamic until) {
      final value = num.tryParse('$raw');
      if (reset) {
        final time = num.tryParse('$until');
        if (time == null ||
            !time.isFinite ||
            time <= 0 ||
            time > 8640000000000000)
          return;
        final at = DateTime.fromMillisecondsSinceEpoch(
          (time < 1000000000000 ? time * 1000 : time).round(),
        );
        if (at.isAfter(DateTime.now()))
          parts.add('$label${at.month}月${at.day}日${at.hour}点${at.minute}分恢复');
        return;
      }
      if (value == null || !value.isFinite || value < 0 || value > 100) return;
      final percent = (used ? value : 100 - value)
          .toStringAsFixed(1)
          .replaceFirst(RegExp(r'\.0$'), '');
      parts.add('$label${used ? "已用" : "剩"}$percent%');
    }

    if (v['windows'] is List) {
      for (final w in (v['windows'] as List).whereType<Map>().take(2)) {
        add(
          w['label'] ?? w['name'] ?? '额度',
          w['usedPercent'] ?? w['percent'],
          w['resetAt'],
        );
      }
    } else {
      if (!s.contains('周'))
        add(
          v['primaryLabel'] ?? '短期',
          v['primaryUsedPct'],
          v['primaryResetAt'],
        );
      if (!s.contains('小时') && !s.contains('短期'))
        add(
          v['secondaryLabel'] ?? '每周',
          v['secondaryUsedPct'],
          v['secondaryResetAt'],
        );
    }
    if (parts.isEmpty) return reset ? '没有可核实的恢复时间' : '没查到可用的额度数据';
    final note = s.contains('今天') || s.contains('今日') ? '没有单日明细，' : '';
    return '${note}Codex${parts.join("，")}';
  }

  static final _question = RegExp(r'多少|几个|几条|几项');

  // A state question has no search subject. Only consume the entire phrase;
  // a named task or an instruction containing these words must stay intact.
  static bool runningList(String raw) {
    final text = compact(raw)
        .replaceFirst(RegExp(r'^(?:然后|那么|那|再|顺便|帮我|我想|看看|看一下|查一下|看下|查查|确认一下|问一下|说说|告诉我|现在|目前|当前)+'), '')
        .replaceFirst(RegExp(r'(?:了没|没有|没|吗|呢|呀|啊|吧|了)$'), '');
    return RegExp(
      r'^(?:(?:还|都)?(?:有没有|有哪些|有什么|有|哪些|什么))?'
      r'(?:(?:项目|任务|会话|对话|绘画)(?:还|都)?(?:正在运行|在运行|运行中|正在跑|在跑|跑着|在执行|正在执行)'
      r'|(?:还|都)?(?:正在运行|在运行|运行中|正在跑|在跑|跑着|在执行|正在执行)的?(?:项目|任务|会话|对话|绘画)?)'
      r'(?:的|着|有哪些|有什么|还有哪些|还有吗|还有没有|还有|有吗)?$',
    ).hasMatch(text) && RegExp('项目|任务|会话|对话|绘画|有没有|有哪些|有什么|的').hasMatch(text);
  }
  static final _active = RegExp(r'正在运行|在运行|运行中|正在跑|在跑|跑着|在执行|正在执行|赛跑');
  static final _allowed = RegExp(
    r'应该|现在|当前|目前|总共|一共|还是|还有|有|我|还|了|的|个|条|项(?!目)|任务|项目|会话|对话|绘画|置顶|未读',
  );

  // Index deletions only for bounded count questions. Do not fuzzy match
  // arbitrary speech, account names, numeric ids or confirmation commands.
  static final _repairs = _buildRepairs();
  static Map<String, bool?> _buildRepairs() {
    final result = <String, bool?>{};
    for (final subject in ['项目', '任务', '会话', '对话']) {
      for (final number in ['多少', '几个', '多少个']) {
        for (final running in ['正在运行', '在跑', '在执行', '运行中']) {
          for (final prefix in ['', '有', '现在有', '还有']) {
            for (final phrase in [
              '$prefix$number$subject$running',
              '$prefix$running的$subject$number个',
              '$prefix$number$running的$subject',
              '$running的$subject有$number',
            ]) {
              if (phrase.length < 6) continue;
              final project = subject == '项目';
              for (var i = 0; i < phrase.length; i++) {
                final key = phrase.replaceRange(i, i + 1, '');
                if (result.containsKey(key) && result[key] != project) {
                  result[key] = null;
                } else {
                  result[key] = project;
                }
              }
            }
          }
        }
      }
    }
    return result;
  }

  static ({String filter, bool projects})? count(String raw) {
    final s = compact(raw).replaceFirst(RegExp(r'^(?:那(?:么)?|其中)?(?:都)?'), '');
    if (s.length > 32 || RegExp('不|别|取消|停止').hasMatch(s)) return null;
    final soon = RegExp('快要?(?:结束|完成|跑完|好了)|即将(?:结束|完成)');
    final pending = RegExp('还?没(?:跑完|结束|完成)');
    final remainder = s
        .replaceAll(_question, '')
        .replaceAll(soon, '')
        .replaceAll(pending, '')
        .replaceAll(_active, '')
        .replaceAll(_allowed, '');
    if (_question.hasMatch(s) &&
        remainder.isEmpty &&
        (soon.hasMatch(s) ||
            pending.hasMatch(s) ||
            RegExp('跑|运行|执行|任务|项目|绘画|会话|对话|置顶|未读').hasMatch(s))) {
      return (
        filter: s.contains('置顶')
            ? 'pinned'
            : s.contains('未读')
            ? 'unread'
            : soon.hasMatch(s)
            ? 'soon'
            : _active.hasMatch(s) || pending.hasMatch(s)
            ? 'active'
            : 'all',
        projects: s.contains('项目'),
      );
    }
    final project = _repairs[s];
    if (project == null) return null;
    return (filter: 'active', projects: project);
  }
}
