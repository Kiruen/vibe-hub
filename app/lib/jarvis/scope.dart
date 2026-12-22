class Scope {
  final String query;
  final String? host;
  final DateTime? after, before;
  Scope(this.query, this.host, this.after, this.before);
  bool allows(String machine, DateTime time) =>
      (host == null || machine == host) &&
      (after == null || !time.isBefore(after!)) &&
      (before == null || time.isBefore(before!));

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
    final day = DateTime(now.year, now.month, now.day);
    s = s.trim();
    final when = RegExp(
      r'^(刚才|刚刚|今天|昨天|前天|最近半小时|最近一小时|最近(\d+)(分钟|小时|天))',
    ).firstMatch(s);
    if (when != null) {
      final w = when[1]!;
      final days = ['今天', '昨天', '前天'].indexOf(w);
      if (days >= 0) {
        after = DateTime(day.year, day.month, day.day - days);
        before = DateTime(day.year, day.month, day.day - days + 1);
      } else {
        final minutes = when[2] == null
            ? (w == '最近一小时' ? 60 : 30)
            : int.parse(when[2]!) * ({'小时': 60, '天': 1440}[when[3]] ?? 1);
        after = now.subtract(Duration(minutes: minutes));
        before = now.add(const Duration(minutes: 1));
      }
      s = s.substring(when.end);
    }
    s = s.trim().replaceFirst(RegExp(r'^的'), '').trim();
    readHost();
    s = s.replaceFirst(RegExp(r'^(聊过|聊|讨论过|讨论|说过|说|的|那个|关于|[，,：:\s])+'), '');
    return Scope(s, host, after, before);
  }
}
