import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/jarvis/dispatcher.dart';
import '../tool/jarvis_scenarios.dart' show OutdoorRig, host, id;

// A closed-book routing benchmark. The answer must come from the right
// thread, not a plausible sounding fallback or a clarification.
void main() {
  test(
    '100 targets x 20 spoken read tasks',
    () async {
      final names = [
        for (final domain in [
          '订单',
          '相册',
          '地图',
          '消息',
          '账单',
          '语音',
          '设备',
          '日志',
          '缓存',
          '视频',
        ])
          for (final task in [
            '同步',
            '导出',
            '备份',
            '去重',
            '归档',
            '恢复',
            '加密',
            '压缩',
            '迁移',
            '检索',
          ])
            '$domain$task',
      ];
      final c = OutdoorRig(
        fixtures: [
          for (final name in names) (name, '已核验$name', '$name.dart', '复核$name'),
        ],
      );
      addTearDown(c.dispose);
      final failed = <String, int>{};
      final examples = <String, String>{};
      var total = 0, wrong = 0, empty = 0;
      for (var i = 0; i < names.length; i++) {
        final n = names[i], h = host(i), other = names[(i + 17) % names.length];
        final answer = '已核验$n';
        final cases = <String, (String, String)>{
          'title': (n, answer),
          'progress': ('帮我看看$n的进展', answer),
          'result': ('那个$n的效果怎么样啊', answer),
          'blocker': ('$n现在卡在哪了', answer),
          'conclusion': ('$n最后得出了什么结论', answer),
          'short': ('$n呢', answer),
          'finished': ('$n弄完没', answer),
          'change': ('$n最近改了哪些文件', '$n.dart'),
          'model': ('$n用的是什么模型', 'local-$i'),
          'host': ('$h上的$n进度', answer),
          'host-project': ('$h上的$n项目怎么样了', answer),
          'folder': ('那个app$i的APP', answer),
          'workspace-title': ('那个$n的项目', answer),
          'application': ('$n客户端进展', answer),
          'correction': ('不是$other，是$n的进展', answer),
          'repair': ('$other，不对，我说的是$n', answer),
          'focus': ('我问的是$n的情况', answer),
          'latest': ('想听听$n最新的回复', answer),
          'status': (
            '$n还在运行吗',
            i.isOdd
                ? '等你确认'
                : i % 3 == 0
                ? '还在跑'
                : '没在跑',
          ),
          'screen': ('当前会话的进展', answer),
        };
        final expected = c.threadMetaKey(h, id(i));
        for (final entry in cases.entries) {
          c.visible = entry.key == 'screen' ? expected : null;
          final d = Dispatcher(c);
          final (speech, evidence) = entry.value;
          final response = await d.ask(speech, voice: true);
          total++;
          if (d.current != null && d.current!.id != expected) wrong++;
          if (response.isEmpty) empty++;
          if (d.current?.id != expected || !response.contains(evidence)) {
            failed.update(entry.key, (v) => v + 1, ifAbsent: () => 1);
            examples.putIfAbsent(entry.key, () => '$speech: $response');
          }
          expect(d.pending, isFalse);
        }
      }
      final misses = failed.values.fold(0, (a, b) => a + b);
      print(
        'INTENT ${total - misses}/$total wrong=$wrong empty=$empty failures=$failed',
      );
      if (misses != 0) print('EXAMPLES $examples');
      expect(total, 2000);
      expect(c.sent, isEmpty);
      expect(c.pages, isEmpty);
      expect(misses, 0);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
