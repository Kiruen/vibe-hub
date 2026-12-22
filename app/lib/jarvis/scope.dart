class Scope {
  final String query;
  final String? host;
  final DateTime? after, before;
  final String? timeLabel;
  final bool invalidTime;
  Scope(
    this.query,
    this.host,
    this.after,
    this.before, {
    this.timeLabel,
    this.invalidTime = false,
  });
  bool allows(String machine, DateTime time) =>
      (host == null || machine == host) &&
      (after == null || !time.isBefore(after!)) &&
      (before == null || time.isBefore(before!));

  static const _number = r'[0-9０-９]+(?:[.．][0-9０-９]+)?|[一二两三四五六七八九十零〇]+|半';
  static double? _quantity(String raw) {
    final text = raw.replaceAllMapped(
      RegExp(r'[０-９．]'),
      (m) =>
          m[0] == '．' ? '.' : String.fromCharCode(m[0]!.codeUnitAt(0) - 0xfee0),
    );
    final numeric = double.tryParse(text);
    if (numeric != null) return numeric;
    if (text == '半') return .5;
    const digits = {
      '零': 0,
      '〇': 0,
      '一': 1,
      '二': 2,
      '两': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
    };
    if (digits.containsKey(text)) return digits[text]!.toDouble();
    final parts = text.split('十');
    if (parts.length != 2) return null;
    final tens = parts[0].isEmpty ? 1 : digits[parts[0]];
    final ones = parts[1].isEmpty ? 0 : digits[parts[1]];
    if (tens == null || ones == null) return null;
    return (10 * tens + ones).toDouble();
  }

  static Scope parse(String raw, Iterable<String> hosts, DateTime now) {
    var s = raw.trim().replaceFirst(
      RegExp(
        r'^(?:(?:请|帮我|查一下|看看|查看|找一下|搜索|告诉我|汇报一下|那个|关于|查询|一下|我想知道|我想问)\s*)+',
      ),
      '',
    );
    final labels = hosts.where((h) => h.isNotEmpty).toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    String? host;
    void readHost() {
      if (host != null) return;
      for (final h in labels) {
        final rx = RegExp(
          r'^(?:在|主机|机器|服务器)?\s*' +
              RegExp.escape(h) +
              r'(?!\d)\s*(?:号机|机器|主机|服务器|号)?(?:上面的|上面|上的|上)?(?:这台机器)?的?\s*[，,：:]?\s*',
          caseSensitive: false,
        );
        if (rx.hasMatch(s)) {
          host = h;
          s = s.replaceFirst(rx, '');
          break;
        }
      }
      final unknown = RegExp(
        r'^(?:在|主机|机器|服务器)?(\d{2,4})(?:上|号机|主机|机器|服务器)',
      ).firstMatch(s);
      if (host == null && unknown != null) host = unknown[1];
    }

    readHost();
    DateTime? after, before;
    String? timeLabel;
    var invalidTime = false;
    final day = DateTime(now.year, now.month, now.day);
    s = s.trim();
    final when = RegExp(r'^(刚才|刚刚|今天|昨天|前天)').firstMatch(s);
    if (when != null) {
      final w = when[1]!;
      final days = ['今天', '昨天', '前天'].indexOf(w);
      if (days >= 0) {
        after = DateTime(day.year, day.month, day.day - days);
        before = DateTime(day.year, day.month, day.day - days + 1);
        timeLabel = w;
      } else {
        after = now.subtract(const Duration(minutes: 30));
        before = now.add(const Duration(minutes: 1));
        timeLabel = '近30分钟';
      }
      s = s.substring(when.end);
    } else {
      // Recognizers commonly add classifiers, spaces and Chinese numerals.
      final duration =
          RegExp(
            r'(?:最近|过去|近|这)\s*(?:大约|约)?\s*(' +
                _number +
                r')\s*(?:个\s*)?(半\s*)?(分钟|分|小时|钟头|天|日|周|星期)(?:\s*(?:以内|之内|内|以来))?',
          ).firstMatch(s) ??
          RegExp(
            '(' +
                _number +
                r')\s*(?:个\s*)?(半\s*)?(分钟|分|小时|钟头|天|日|周|星期)\s*(?:以内|之内|内|以来)',
          ).firstMatch(s);
      if (duration != null) {
        final quantity = _quantity(duration[1]!);
        final value = quantity == null
            ? null
            : quantity + (duration[2] == null ? 0 : .5);
        final unit = duration[3]!;
        final multiplier = switch (unit) {
          '小时' || '钟头' => 60,
          '天' || '日' => 1440,
          '周' || '星期' => 10080,
          _ => 1,
        };
        if (value == null ||
            !value.isFinite ||
            value <= 0 ||
            value * multiplier > 52560000) {
          invalidTime = true;
        } else {
          after = now.subtract(
            Duration(seconds: (value * multiplier * 60).round()),
          );
          before = now.add(const Duration(minutes: 1));
          final display = value == value.roundToDouble()
              ? value.toInt().toString()
              : value.toString();
          timeLabel = '近$display${unit == "钟头" ? "小时" : unit}';
          s = s.replaceRange(duration.start, duration.end, '').trim();
        }
      } else if (RegExp(
        r'(?:最近|过去|近|这)\s*(?:大约|约)?\s*[0-9０-９一二两三四五六七八九十半零〇][^，。！？?？]{0,10}(?:小时|钟头|分钟|天|周|月|年)',
      ).hasMatch(s)) {
        invalidTime = true;
      }
    }
    s = s.trim().replaceFirst(RegExp(r'^的'), '').trim();
    readHost();
    s = s.replaceFirst(RegExp(r'^(聊过|聊|讨论过|讨论|说过|说|的|那个|关于|[，,：:\s])+'), '');
    return Scope(
      s,
      host,
      after,
      before,
      timeLabel: timeLabel,
      invalidTime: invalidTime,
    );
  }
}

/// A persistent browsing boundary. Per-turn time/host restrictions are
/// intersected with this boundary before any titles, bodies or context are read.
class DiscussionRange {
  const DiscussionRange({
    this.minutes = 7 * 24 * 60,
    this.hosts = const {},
    this.kinds = const {},
  });
  final int minutes;
  final Set<String> hosts;
  final Set<String> kinds;
  static const harnesses = ['Codex', 'T3', 'Antigravity', 'ChatGPT'];

  String get timeLabel => minutes == 0
      ? '全部历史'
      : minutes % 1440 == 0
      ? '近' + (minutes ~/ 1440).toString() + '天'
      : minutes % 60 == 0
      ? '近' + (minutes ~/ 60).toString() + '小时'
      : '近' + minutes.toString() + '分钟';
  String get label => [
    timeLabel,
    hosts.isEmpty ? '所有机器' : hosts.join('、'),
    kinds.isEmpty ? '所有 Harness' : kinds.join('、'),
  ].join(' · ');

  bool allows(String host, String kind, DateTime time, DateTime now) =>
      (hosts.isEmpty || hosts.contains(host)) &&
      (kinds.isEmpty || kinds.contains(kind)) &&
      (minutes == 0 ||
          !time.isBefore(now.subtract(Duration(minutes: minutes))));

  DiscussionRange? change(
    String raw,
    Iterable<String> knownHosts,
    DateTime now,
  ) {
    final text = raw.trim();
    if (!RegExp(
      r'^(?:请|帮我|把|将)*(?:讨论范围|检索范围|搜索范围|范围|只看|仅看|限定|限制|恢复默认范围|重置范围)',
    ).hasMatch(text))
      return null;
    if (RegExp(r'恢复默认范围|重置范围').hasMatch(text)) return const DiscussionRange();
    var nextMinutes = minutes;
    var nextHosts = hosts;
    var nextKinds = kinds;
    var matched = false;
    final range = Scope.parse(text, knownHosts, now);
    if (range.after != null) {
      nextMinutes = now.difference(range.after!).inMinutes;
      matched = true;
    }
    if (RegExp(r'全部历史|所有时间|不限时间|时间不限').hasMatch(text)) {
      nextMinutes = 0;
      matched = true;
    }
    final selected = knownHosts
        .where(
          (host) => RegExp(
            r'(?<![0-9])' + RegExp.escape(host) + r'(?![0-9])',
            caseSensitive: false,
          ).hasMatch(text),
        )
        .toSet();
    if (selected.isNotEmpty) {
      nextHosts = selected;
      matched = true;
    }
    if (RegExp(r'所有(?:机器|主机|服务器)|全部(?:机器|主机|服务器)').hasMatch(text)) {
      nextHosts = {};
      matched = true;
    }
    final selectedKinds = harnesses
        .where((kind) => text.toLowerCase().contains(kind.toLowerCase()))
        .toSet();
    if (selectedKinds.isNotEmpty) {
      nextKinds = selectedKinds;
      matched = true;
    }
    if (RegExp(
      r'(?:所有|全部)(?:\s*harness|引擎|客户端|会话类型)',
      caseSensitive: false,
    ).hasMatch(text)) {
      nextKinds = {};
      matched = true;
    }
    if (!matched) return null;
    return DiscussionRange(
      minutes: nextMinutes,
      hosts: nextHosts,
      kinds: nextKinds,
    );
  }
}
