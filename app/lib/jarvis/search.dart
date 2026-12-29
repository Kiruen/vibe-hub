import 'dart:math';
import 'package:lpinyin/lpinyin.dart';

String clip(String s, int n) =>
    s.length <= n ? s : String.fromCharCodes(s.runes.take(n));
final _wide = RegExp(r'[Ａ-Ｚａ-ｚ０-９]');
final _punctuation = RegExp(r'[^a-z0-9\u3400-\u9fff]');
final _topicTail1 = RegExp(
  r'[，,]\s*(?:你|请|帮我)?(?:再)?(?:看一下|看看|看下|说一下|告诉我|具体说说).*$',
);
final _topicFiller = RegExp(r'[，,、]\s*(那个|呃|嗯)(?=[，,、])');
final _topicWrap = RegExp(
  r'^(?:贾维斯|请|帮我|我问的是|我问的|我记得)*(?:你?(?:查一下|看一下|看看|查看|说说|找一下|搜索|告诉我|汇报一下|查询)|那个|关于|一下)?|(?:[啊呀吧呢吗了？?。！!]+)$',
);
final _topicStatus = RegExp(
  r'的?(?:现在|目前|最新)?(?:有(?:什么|没有|新的?)?)?(?:(?:进展|进度|情况|结果)(?:如何|得?怎么样)?|新的进展|怎么样|(?:进行|进展|处理|做|跑)?到哪(?:一?步|里|儿)?|还在(?:查|处理|运行|做)|(?:查|处理|做)得怎样|(?:做|跑|处理)完|完成|结论)$',
);
final _topicSuffix = RegExp(r'的(?:问题|对话|会话|任务)$');
final _storageWord = RegExp(r'固态硬盘|硬盘|磁盘');

String norm(String s) {
  if (_wide.hasMatch(s)) {
    s = s.replaceAllMapped(
      _wide,
      (m) => String.fromCharCode(m[0]!.codeUnitAt(0) - 0xfee0),
    );
  }
  return s.toLowerCase().replaceAll(_punctuation, '');
}

String topic(String s) => s
    .replaceFirst(_topicTail1, '')
    .replaceAll(_topicFiller, '')
    .replaceAll(_topicWrap, '')
    .replaceAll(_topicStatus, '')
    .replaceFirst(_topicSuffix, '')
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

// A single ASR edit or transposition is useful for words, but do not
// promote different machine IDs or version numbers to strong matches.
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
    if (query.codeUnitAt(i) <= 57 || title.codeUnitAt(j) <= 57) return false;
    if (query.length == title.length &&
        i + 1 < query.length &&
        query.codeUnitAt(i) == title.codeUnitAt(j + 1) &&
        query.codeUnitAt(i + 1) == title.codeUnitAt(j)) {
      i += 2;
      j += 2;
      continue;
    }
    if (query.length >= title.length) i++;
    if (title.length >= query.length) j++;
  }
  return edits + (query.length - i) + (title.length - j) <= 1;
}

// Only cache pronunciation, never a host list or past search result. Each
// lookup still sees exactly the rows allowed by the current catalog scope.
class _Reading {
  static final _cache = <String, _Reading>{};
  static final _han = RegExp(r'[\u3400-\u9fff]+');
  static final _letters = RegExp(r'^[a-z]+$');
  static final _retroflex = RegExp(r'^(zh|ch|sh)');
  static final _nasal = RegExp(r'([aei]n)g$');
  final String name;
  final List<String> syllables;
  late final String joined = syllables.join();
  late final String delimited = ' ${syllables.join(" ")} ';

  static String _convert(Match m) {
    try {
      return ' ${PinyinHelper.getPinyin(m[0]!)} ';
    } on PinyinException {
      return ' ${m[0]} ';
    }
  }

  _Reading(this.name)
    : syllables = name
          .replaceAllMapped(_han, _convert)
          .trim()
          .split(RegExp(r'\s+'));

  static _Reading of(String name) {
    final hit = _cache[name];
    if (hit != null) return hit;
    if (_cache.length >= 2048) _cache.remove(_cache.keys.first);
    return _cache[name] = _Reading(name);
  }

  static String _soft(String s) => s
      .replaceFirstMapped(_retroflex, (m) => m[0]![0])
      .replaceFirstMapped(_nasal, (m) => m[1]!);

  // Full homophones > syllable-aligned fragment > one regional sound shift.
  // Never allow a near match to change an identifier or version.
  int match(_Reading title) {
    if (_letters.hasMatch(name)) {
      return name.length >= 6 && name == title.joined ? 3 : 0;
    }
    if (delimited == title.delimited) return 3;
    if (syllables.length < 4) return 0;
    if (title.delimited.contains(delimited) &&
        !RegExp(r'[0-9]').hasMatch(title.name))
      return 2;
    if (syllables.length != title.syllables.length) return 0;
    var changed = 0;
    for (var i = 0; i < syllables.length; i++) {
      final a = syllables[i], b = title.syllables[i];
      if (a == b) continue;
      if (++changed > 1 || _soft(a) != _soft(b)) return 0;
    }
    return 1;
  }
}

class SearchIndex {
  final List<Entry> data;
  SearchIndex(this.data);
  List<Entry> spokenTitles(String raw, {bool near = true}) {
    final q = norm(topic(raw));
    if (q.length < 3 || q.length > 96) return [];
    final key = _Reading.of(q);
    var best = near ? 1 : 3;
    final hits = <Entry>[];
    for (final row in data) {
      if (row.name.length < 3 ||
          row.name.length > 160 ||
          !_Reading._han.hasMatch(row.name))
        continue;
      final score = key.match(_Reading.of(row.name));
      if (score < best) continue;
      if (score > best) {
        best = score;
        hits.clear();
      }
      hits.add(row);
    }
    return hits;
  }

  Entry? spokenTitle(String raw) {
    final hits = spokenTitles(raw);
    return hits.length == 1 ? hits.single : null;
  }

  late final _postings = _buildPostings();
  late final df = _postings.map((g, rows) => MapEntry(g, rows.length));

  Map<String, List<int>> _buildPostings() {
    final result = <String, List<int>>{};
    for (var i = 0; i < data.length; i++) {
      for (final gram in data[i].grams) {
        (result[gram] ??= []).add(i);
      }
    }
    return result;
  }

  // Dispatcher can resolve these without indexing preview text or grams.
  List<(Entry, double)> direct(String raw, int limit) {
    final literal = norm(raw);
    final q = norm(topic(raw));
    if (limit <= 0 || literal.isEmpty) return [];
    final exact = <(Entry, double)>[];
    final stripped = <(Entry, double)>[];
    final fragments = <(int, double)>[];
    for (var i = 0; i < data.length; i++) {
      final row = data[i];
      if (row.name == literal) {
        exact.add((row, 110.0));
        if (exact.length == limit) return exact;
      } else if (exact.isEmpty && q.isNotEmpty && row.name == q) {
        if (stripped.length < limit) stripped.add((row, 100.0));
      } else if (exact.isEmpty &&
          stripped.isEmpty &&
          q.length >= 2 &&
          row.name.contains(q)) {
        fragments.add((i, _fragment(row.name, literal, q)));
      }
    }
    if (exact.isNotEmpty) return exact;
    if (stripped.isNotEmpty) return stripped;
    return _best(fragments, limit);
  }

  static double _fragment(String name, String literal, String q) =>
      literal.length >= 3 && name.contains(literal)
      ? 24 + literal.length / name.length
      : 20 + q.length / name.length;

  List<(Entry, double)> _best(List<(int, double)> ranked, int limit) {
    ranked.sort((a, b) {
      final score = b.$2.compareTo(a.$2);
      return score != 0 ? score : a.$1.compareTo(b.$1);
    });
    return ranked.take(limit).map((r) => (data[r.$1], r.$2)).toList();
  }

  List<Entry> find(String raw, int limit) {
    final hits = direct(raw, limit);
    return (hits.isEmpty ? rank(raw, limit) : hits).map((r) => r.$1).toList();
  }

  List<(Entry, double)> rank(String raw, int limit) {
    final literal = norm(raw);
    final q = norm(topic(raw));
    if (limit <= 0 || data.isEmpty || (q.isEmpty && literal.isEmpty)) return [];
    final storageQuery = q.replaceAll(_storageWord, 'ssd');
    final sums = List<double>.filled(data.length, 0);
    var total = 0.0;
    for (final gram in _grams(q)) {
      final rows = _postings[gram] ?? const <int>[];
      final weight = log(2 + data.length / (1 + rows.length));
      total += weight;
      for (final index in rows) {
        sums[index] += weight;
      }
    }
    final ranked = <(int, double)>[];
    for (var i = 0; i < data.length; i++) {
      final e = data[i];
      double score = 0;
      if (e.name.isEmpty) {
        if (q.length >= 2 && e.body.contains(q)) ranked.add((i, 4.0));
        continue;
      } else if (e.name == literal) {
        score = 110;
      } else if (e.name == q) {
        score = 100;
      } else if (literal.length >= 3 && e.name.contains(literal)) {
        score = 24 + literal.length / e.name.length;
      } else if (q.isNotEmpty && e.name.contains(q)) {
        score = _fragment(e.name, literal, q);
      } else if (storageQuery != q && e.name.contains(storageQuery)) {
        score = 16 + storageQuery.length / e.name.length;
      } else if (_nearTitle(q, e.name)) {
        score = 18;
      } else if (q.contains(e.name) &&
          e.name.length >= 3 &&
          e.name.length / q.length >= 0.4) {
        score = 9 + e.name.length / q.length;
      } else {
        final sum = sums[i];
        if (total > 0 && sum / total >= .24) score = sum / total * 7;
        if (q.length >= 2 && e.body.contains(q)) score += 4;
      }
      if (score > 0) ranked.add((i, score));
    }
    return _best(ranked, limit);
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
  if (limit <= 0) return [];
  final entries = <String, Entry>{};
  final scores = <String, double>{};
  final order = <String, int>{};
  final excerpts = <String>{};
  void add(Iterable<Entry> rows, double weight, {bool fromHistory = false}) {
    final seen = <String>{};
    for (final row in rows) {
      if (!seen.add(row.id)) continue;
      order.putIfAbsent(row.id, () => entries.length);
      // A hit supplies a useful excerpt; keep the lexical one before semantic.
      if (fromHistory && row.preview.isNotEmpty && excerpts.add(row.id)) {
        entries[row.id] = row;
      } else {
        entries.putIfAbsent(row.id, () => row);
      }
      final contribution = weight / (3 + seen.length);
      scores.update(
        row.id,
        (score) => score + contribution,
        ifAbsent: () => contribution,
      );
    }
  }

  add(titles.map((r) => r.$1), 2.5);
  add(lexical, 1.5, fromHistory: true);
  add(semantic, 1.5, fromHistory: true);
  final boosted = <String>{};
  for (final (entry, score) in titles) {
    if (score >= 9 && boosted.add(entry.id)) {
      scores[entry.id] = scores[entry.id]! + 3;
    }
  }
  final result = entries.values.toList()
    ..sort((a, b) {
      final score = scores[b.id]!.compareTo(scores[a.id]!);
      return score != 0 ? score : order[a.id]!.compareTo(order[b.id]!);
    });
  return result.take(limit).toList();
}
