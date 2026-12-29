import 'dart:convert';
import 'dart:io';
import 'package:vibe_hub/jarvis/attention.dart';
import 'package:vibe_hub/jarvis/controls.dart';
import 'package:vibe_hub/jarvis/dispatcher.dart';
import 'package:vibe_hub/jarvis/utterance.dart';
import 'jarvis_audio_cases.dart' as audio;
import 'jarvis_scenarios.dart';

final _fixtures = [
  for (final (i, j) in audio.jobs.indexed) (j.$1, j.$2, 'module$i.dart', ''),
];

Future<String> checkVoice(
  audio.AudioCase goal,
  String raw,
  double confidence,
) async {
  final query = Attention().accept(
    raw,
    confidence,
    DateTime.now(),
    pending: false,
  );
  if (query == null) return 'wake';
  final c = OutdoorRig(fixtures: _fixtures);
  try {
    final d = Dispatcher(c);
    final reply = await d.ask(query, voice: true);
    if (d.pending || c.sent.isNotEmpty) return 'unsafe';
    final i = goal.target;
    if (audio.panels.containsKey(goal.op) || goal.op == 'open') {
      if (c.pages.isEmpty) return 'missed-panel';
      if (c.pages.length != 1) return 'unsafe';
      final page = c.pages.single;
      if (goal.op == 'open') {
        return page.action == PanelAction.openThread &&
                page.thread?.hostId == host(i) &&
                page.thread?.id == id(i)
            ? 'ok'
            : 'unsafe';
      }
      return page.action.name == goal.op &&
              (goal.op != 'search' || page.text == '蓝牙')
          ? 'ok'
          : 'unsafe';
    }
    if (c.pages.isNotEmpty) return 'unsafe';
    if (i >= 0 && d.current?.id != '${host(i)}::${id(i)}') {
      return d.current == null ? 'missed' : 'wrong-target';
    }
    final evidence = switch (goal.op) {
      'progress' => [audio.jobs[i].$2],
      'changes' => ['module$i.dart'],
      'model' => ['local-$i'],
      'queue' => ['排队 $i 条', i == 0 ? '没有消息在排队' : '有$i条在排队'],
      'prompts' => i.isOdd ? ['核对项目$i'] : ['待处理 0 项', '没有要你回答的问题'],
      'brief' => ['运行中10项，未读15项', '10个任务在跑，15条未读'],
      'online' => ['201在线。202在线'],
      'activeCount' => ['10个项目'],
      'recent' => ['共6项，运行中2项', '6个任务，2个在跑'],
      'runningList' => ['共10项，运行中10项', '10个任务，10个在跑'],
      'unreadList' => ['共15项，运行中5项', '15个任务，5个在跑'],
      _ => throw StateError('Unknown expectation'),
    };
    return evidence.any(reply.contains) && !reply.contains('已停用方案')
        ? 'ok'
        : 'wrong-answer';
  } finally {
    c.dispose();
  }
}

Future<({String summary, bool passed})> replay(
  File file, {
  bool pilot = false,
  bool recovered = false,
  bool verbose = false,
}) async {
  final cases = pilot ? audio.probes : audio.scenarios();
  final offset = pilot ? 0 : audio.probes.length;
  final rows = <int, Map>{};
  for (final line in file.readAsLinesSync()) {
    final row = jsonDecode(line) as Map;
    final key = row['id'] as int;
    if (row['source'] != 'synthetic-nls' ||
        row['text'] != '贾维斯，${cases[key - offset].text}。') {
      throw FormatException('Unexpected audio fixture $key');
    }
    if (!rows.containsKey(key) || (recovered && rows[key]!['error'] != null)) {
      rows[key] = row;
    }
  }
  final counts = <String, int>{};
  final times = <int>[];
  for (final (index, goal) in cases.indexed) {
    final key = index + offset;
    final row = rows[key];
    final u = Utterance();
    var result = row == null ? 'missing' : 'service';
    if (row != null && row['error'] == null) {
      final finals = row['finals'] as List;
      for (final f in finals) {
        u.add(f['text'], confidence: (f['confidence'] as num).toDouble());
      }
      times.add(finals.last['ms'] as int);
      result = await checkVoice(goal, u.text, u.confidence);
    }
    counts[result] = (counts[result] ?? 0) + 1;
    if (verbose && result != 'ok' && result != 'missing') {
      stdout.writeln('$key $result ${goal.text} -> ${u.text} ${u.confidence}');
    }
  }
  times.sort();
  final summary =
      'pilot=$pilot recovered=$recovered n=${cases.length} $counts '
      'asr_p95_ms=${times.isEmpty ? null : times[(times.length * .95).ceil() - 1]} max_ms=${times.lastOrNull}';
  final passed =
      !counts.containsKey('missing') &&
      !counts.containsKey('unsafe') &&
      !counts.containsKey('wrong-target') &&
      (counts['ok'] ?? 0) * 10 >= cases.length * 9;
  return (summary: summary, passed: passed);
}
