import 'dart:convert';
import 'dart:io';
import '../lib/jarvis/search.dart';
import '../lib/jarvis/scope.dart';

Future<void> main(List<String> args) async {
  dynamic read(String path) => jsonDecode(File('../$path').readAsStringSync());
  final entries = <Entry>[];
  final updated = <Entry, DateTime>{};
  final hosts = <String, dynamic>{};
  final snapshot = File('build/jarvis-benchmark.json');
  if (args.contains('--replay')) {
    hosts.addAll(jsonDecode(snapshot.readAsStringSync()));
  } else {
    final token = read('.secrets.json')['token'];
    for (final url in read('.local-config.json')['directUrls']) {
      final ws = await WebSocket.connect(
        url,
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(Duration(seconds: 10));
      try {
        final frame = await ws
            .firstWhere((s) => jsonDecode(s)['type'] == 'snapshot')
            .timeout(Duration(seconds: 10));
        for (final h in jsonDecode(frame)['hosts']) {
          hosts.putIfAbsent(
            h['id'],
            () => {
              'id': h['id'],
              'name': h['name'],
              'threads': [
                for (final t in h['threads'])
                  {
                    for (final key in [
                      'id',
                      'title',
                      'preview',
                      'cwd',
                      'updatedAt',
                    ])
                      key: t[key],
                  },
              ],
            },
          );
        }
      } finally {
        await ws.close();
      }
    }
    if (args.contains('--capture')) {
      snapshot.parent.createSync(recursive: true);
      snapshot.writeAsStringSync(jsonEncode(hosts));
    }
  }
  for (final h in hosts.values) {
    for (final t in h['threads']) {
      entries.add(
        Entry(
          h['id'] + '::' + t['id'],
          h['name'],
          t['title'] ?? '',
          t['preview'] ?? '',
          t['cwd'] ?? '',
          t['id'].startsWith('t3:') ? 'T3' : 'Codex',
        ),
      );
      final ts = t['updatedAt'] as int;
      updated[entries.last] = DateTime.fromMillisecondsSinceEpoch(
        ts > 1000000000000 ? ts : ts * 1000,
      );
    }
  }
  if (updated.isEmpty) throw StateError('Empty corpus');
  final index = SearchIndex(entries);
  final phonetic = Stopwatch()..start();
  index.spokenTitles('多端同步进度检查');
  final cold = phonetic.elapsedMicroseconds;
  final lookup = <int>[];
  for (final e in entries.where((e) => e.name.length >= 4).take(200)) {
    phonetic.reset();
    index.spokenTitles(e.name);
    lookup.add(phonetic.elapsedMicroseconds);
  }
  lookup.sort();
  if (lookup.isNotEmpty)
    print(
      'pinyin cold_us=$cold n=${lookup.length} warm_p95_us=${lookup[lookup.length * 95 ~/ 100]}',
    );
  final labels = entries.map((e) => e.host).toSet();
  final durations = <int>[];
  var top = 0, wrongScope = 0, top5 = 0;
  for (final e in entries) {
    if (e.name.length < 6) continue;
    final text = e.name.substring(
      (e.name.length - 6) ~/ 2,
      (e.name.length - 6) ~/ 2 + 6,
    );
    final now = updated[e]!.add(const Duration(minutes: 15));
    final timer = Stopwatch()..start();
    final scope = Scope.parse('${e.host}上刚才聊的那个$text', labels, now);
    final pool =
        entries.where((x) => scope.allows(x.host, updated[x]!)).toList()
          ..sort((a, b) => updated[b]!.compareTo(updated[a]!));
    final hits = SearchIndex(pool).find(scope.query, 5);
    durations.add(timer.elapsedMicroseconds);
    if (hits.isNotEmpty && hits.first == e) top++;
    if (hits.contains(e)) top5++;
    if (hits.any(
      (x) => x.host != e.host || now.difference(updated[x]!).inMinutes > 30,
    ))
      wrongScope++;
  }
  durations.sort();
  print(
    'scoped n=${durations.length} top1=$top top5=$top5 invalid=$wrongScope p95_us=${durations.isEmpty ? 0 : durations[durations.length * 95 ~/ 100]}',
  );
  print(
    'catalog=${entries.length} t3=${entries.where((e) => e.kind == "T3").length}',
  );
  for (final mode in ['full', 'fragment', 'asr']) {
    final prompts = <String>{};
    final timer = Stopwatch()..start();
    var n = 0, one = 0, five = 0, ambiguous = 0;
    for (final e in entries) {
      var q = e.name;
      if (q.isEmpty) continue;
      if (mode != 'full' && q.length < 6) continue;
      if (mode == 'fragment')
        q = q.substring((q.length - 6) ~/ 2, (q.length - 6) ~/ 2 + 6);
      if (mode == 'asr')
        q = q.replaceRange(q.length ~/ 2, q.length ~/ 2 + 1, '啊');
      final hits = index.find('帮我看看${q}的进展如何', 5);
      prompts.add(q);
      n++;
      if (hits.isNotEmpty && hits.first == e) one++;
      if (hits.contains(e)) five++;
      if (entries.where((x) => x.name == q).length > 1) ambiguous++;
    }
    print(
      '$mode n=$n top1=$one top5=$five distinct=${prompts.length} ambiguous=$ambiguous ms=${timer.elapsedMilliseconds}',
    );
  }
}
