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

// A bounded edit distance catches a one-character ASR substitution,
// insertion or deletion without sweeping unrelated long titles.
bool _nearTitle(String query, String title) {
  if (query.length < 6 || (query.length - title.length).abs() > 1) return false;
  var i = 0, j = 0, edits = 0;
  while (i < query.length && j < title.length) {
    if (query.codeUnitAt(i) == title.codeUnitAt(j)) {
      i++;
      j++;
      continue;
    }
    if (++edits > 1) return false;
    if (query.length >= title.length) i++;
    if (title.length >= query.length) j++;
  }
  return edits + (query.length - i) + (title.length - j) <= 1;
}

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

  List<Entry> find(String raw, int limit) =>
      rank(raw, limit).map((r) => r.$1).toList();

  List<(Entry, double)> rank(String raw, int limit) {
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
      } else if (_nearTitle(q, e.name)) {
        score = 18;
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
    return ranked.take(limit).toList();
  }
}

/// Combine distinct retrieval signals with bounded reciprocal-rank contributions.
/// Strong title evidence stays ahead of broad historical keyword matches.
List<Entry> fuseCandidates(
  List<(Entry, double)> titles,
  List<Entry> lexical,
  List<Entry> semantic, {
  int limit = 12,
}) {
  final entries = <String, Entry>{};
  final scores = <String, double>{};
  void add(List<Entry> rows, double weight) {
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      entries.putIfAbsent(row.id, () => row);
      scores.update(
        row.id,
        (score) => score + weight / (4 + i),
        ifAbsent: () => weight / (4 + i),
      );
    }
  }

  add(titles.map((r) => r.$1).toList(), 2.5);
  add(lexical, 1.5);
  add(semantic, 1.5);
  for (final (entry, score) in titles) {
    if (score >= 9) scores[entry.id] = scores[entry.id]! + 3;
  }
  final result = entries.values.toList()
    ..sort((a, b) => scores[b.id]!.compareTo(scores[a.id]!));
  return result.take(limit).toList();
}
