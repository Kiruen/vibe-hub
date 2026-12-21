import 'dart:math';

String clip(String s, int n) => String.fromCharCodes(s.runes.take(n));
String norm(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u3400-\u9fff]'), '');
String topic(String s) => s
    .replaceAll(
      RegExp(
        r'^(贾维斯|请|帮我|查一下|看看|查看|找一下|搜索|告诉我|汇报一下|那个|关于|查询|一下)+|((的)?(进展如何|进度如何|怎么样了|怎么样|进度|进展|情况|对话|会话|任务|到哪了|了吗|如何|呢|了|[？?。]))+$',
      ),
      '',
    )
    .trim();

class Entry {
  final String id, host, title, preview, project, kind;
  Entry(this.id, this.host, this.title, this.preview, this.project, this.kind);
  String get label => '$host $kind $title';
  late final name = norm(title);
  late final body = norm('$project ${clip(preview, 400)}');
  late final grams = _grams(name);
}

Set<String> _grams(String s) => {
  for (int i = 1; i < s.length; i++) s.substring(i - 1, i + 1),
};

class SearchIndex {
  final List<Entry> data;
  final df = <String, int>{};
  SearchIndex(this.data) {
    for (final e in data) {
      for (final g in e.grams) {
        df[g] = (df[g] ?? 0) + 1;
      }
    }
  }

  List<Entry> find(String raw, int limit) {
    final q = norm(topic(raw));
    if (q.isEmpty) return [];
    final grams = _grams(q);
    final weights = {
      for (final g in grams) g: log(2 + data.length / (1 + (df[g] ?? 0))),
    };
    final total = weights.values.fold(0.0, (a, b) => a + b);
    final ranked = <(Entry, double)>[];
    for (final e in data) {
      if (e.name.isEmpty) continue;
      double score = 0;
      if (e.name == q) {
        score = 100;
      } else if (e.name.contains(q)) {
        score = 12 + q.length / e.name.length;
      } else if (q.contains(e.name) && e.name.length >= 3) {
        score = 9 + e.name.length / q.length;
      } else {
        double sum = 0;
        for (final g in grams) {
          if (e.grams.contains(g)) sum += weights[g]!;
        }
        if (total > 0 && sum / total >= .24) score = sum / total * 7;
        if (e.body.contains(q)) score += 4;
      }
      if (score > 0) ranked.add((e, score));
    }
    ranked.sort((a, b) => b.$2.compareTo(a.$2));
    return ranked.take(limit).map((e) => e.$1).toList();
  }
}
