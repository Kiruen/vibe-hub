import 'live_queries.dart';
import 'search.dart';

/// A read-only interpretation. Never feed these strings back into the command
/// parser: a correction may itself quote a command.
class ReadIntent {
  final String subject;
  final bool project, corrected, question;
  ReadIntent._(this.subject, this.project, this.corrected, this.question);

  static final _correction = RegExp(
    r'^(?:不是.+?[，, ]*(?:而是|[，,]是)|.+?[，,](?:不对|说错了)[，, ]*(?:我说的是|我是说|是)?|我说的是|我问的是)',
  );
  static final _facet = RegExp(
    r'的?(?:现在|目前|最新的?|最后)?(?:效果|表现|测试结果|结果|进度|进展|情况|回复|结论|状态|消息|卡在哪了?|弄完没|还在运行吗|得出了什么结论)(?:如何|怎么样了?|怎样了?)?[吗啊呀呢吧？?。]*$',
  );
  static final _lead = RegExp(
    r'^(?:我想|想|麻烦|请|帮我|你|我|能不能|听听|问问|看一下|查一下|看看|说说|那个|这个|关于|一下)+',
  );
  static final _test = RegExp(
    r'testsandbox|(?:automated|integration|smoke).{0,32}(?:test|check|e2e)|(?:^|\b)e2e(?:\b|_)|自动化测试沙箱',
    caseSensitive: false,
  );
  static bool fixture(Entry e) => _test.hasMatch('${e.project} ${e.title}');
  static bool asksForTests(String s) =>
      RegExp('测试|沙箱|test|sandbox|e2e', caseSensitive: false).hasMatch(s);

  factory ReadIntent.parse(String raw) {
    final revised = raw.replaceFirst(_correction, '').trim();
    final text = revised.replaceFirst(_lead, '');
    final name = LiveQuery.projectName(text);
    final focus = name ?? topic(text.replaceFirst(_facet, ''));
    final key = norm(focus);
    return ReadIntent._(
      key,
      name != null,
      revised != raw,
      name != null ||
          _facet.hasMatch(text) ||
          RegExp(r'怎么样|情况如何|进度|进展|项目|会话|任务|查一下|帮我查').hasMatch(raw),
    );
  }

  // Exact directory, title and workspace subdirectory evidence beat a partial
  // directory match. A monorepo can have many products under one cwd.
  List<Entry> projects(List<Entry> rows, String Function(Entry) cwd) {
    if (subject.isEmpty) return [];
    final term = rows.any((e) => norm(e.project) == subject)
        ? subject
        : const {
                '哈巴': 'hub',
                '哈布': 'hub',
                'webb': 'web',
                'webhub': 'vibehub',
                '应用': 'app',
                '客户端': 'app',
                '手机端': 'app',
              }[subject] ??
              subject;
    final results = <Entry>[];
    var best = 1;
    for (final e in rows) {
      final folder = norm(e.project);
      final path = cwd(e).split(RegExp(r'[/\\]')).map(norm);
      final score = folder == term || e.name == term
          ? 5
          : path.contains(term)
          ? 4
          : term != 'app' && e.name.contains(term)
          ? 3
          : folder.contains(term)
          ? 2
          : 0;
      if (score < best) continue;
      if (score > best) {
        results.clear();
        best = score;
      }
      results.add(e);
    }
    return results;
  }
}
