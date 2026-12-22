import 'dart:math';

String clip(String s, int n) => String.fromCharCodes(s.runes.take(n));
String norm(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u3400-\u9fff]'), '');
String topic(String s) => s
    .replaceFirst(
      RegExp(r'[，,]\s*(?:你|请|帮我)?(?:再)?(?:看一下|看看|看下|说一下|告诉我|具体说说).*$'),
      '',
    )
    .replaceAll(RegExp(r'[，,、]\s*(那个|呃|嗯)(?=[，,、])'), '')
    .replaceAll(
      RegExp(
        r'^(?:贾维斯|请|帮我|我问的是|我问的|我记得)*(?:你?(?:查一下|看一下|看看|查看|找一下|搜索|告诉我|汇报一下|查询)|那个|关于|一下)?|(?:[啊呀吧呢吗了？?。！!]+)$',
      ),
      '',
    )
    .replaceAll(
      RegExp(
        r'的?(?:现在|目前|最新)?(?:有(?:什么|没有|新的?)?)?(?:进展如何|进度如何|最新进展|新的进展|怎么样|进度|进展|情况|到哪|还在查|还在处理|还在运行|还在做|查得怎样|处理得怎样|做得怎样|做完|完成|结果如何|结论)$',
      ),
      '',
    )
    .replaceFirst(RegExp(r'的(?:问题|对话|会话|任务)$'), '')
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
    final literal = norm(raw);
    final q = norm(topic(raw));
    if (q.isEmpty && literal.isEmpty) return [];
    final storageQuery = q.replaceAll(RegExp(r'固态硬盘|硬盘|磁盘'), 'ssd');
    final grams = _grams(q);
    final weights = {
      for (final g in grams) g: log(2 + data.length / (1 + (df[g] ?? 0))),
    };
    final total = weights.values.fold(0.0, (a, b) => a + b);
    final ranked = <(Entry, double)>[];
    final order = {for (var i = 0; i < data.length; i++) data[i].id: i};
    for (final e in data) {
      if (e.name.isEmpty) continue;
      double score = 0;
      if (e.name == literal) {
        score = 110;
      } else if (e.name == q) {
        score = 100;
      } else if (literal.length >= 3 && e.name.contains(literal)) {
        score = 24 + literal.length / e.name.length;
      } else if (q.isNotEmpty && e.name.contains(q)) {
        score = 20 + q.length / e.name.length;
      } else if (storageQuery != q && e.name.contains(storageQuery)) {
        score = 16 + storageQuery.length / e.name.length;
      } else if (_nearTitle(q, e.name)) {
        score = 18;
      } else if (q.contains(e.name) && e.name.length >= 3) {
        score = 9 + e.name.length / q.length;
      } else {
        double sum = 0;
        for (final g in grams) {
          if (e.grams.contains(g)) sum += weights[g]!;
        }
        if (total > 0 && sum / total >= .24) score = sum / total * 7;
        if (q.isNotEmpty && e.body.contains(q)) score += 4;
      }
      if (score > 0) ranked.add((e, score));
    }
    ranked.sort((a, b) {
      final score = b.$2.compareTo(a.$2);
      return score != 0 ? score : order[a.$1.id]!.compareTo(order[b.$1.id]!);
    });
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
