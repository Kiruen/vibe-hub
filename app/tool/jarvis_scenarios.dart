import 'package:matcher/matcher.dart';
import 'package:vibe_hub/services/codex_client.dart';
import 'package:vibe_hub/jarvis/attention.dart';
import 'package:vibe_hub/jarvis/controls.dart';
import 'package:vibe_hub/jarvis/dispatcher.dart';
import 'package:vibe_hub/jarvis/scope.dart';
import 'package:vibe_hub/models/codex_models.dart';

// Run identical assertions in a release APK without a test runner or VM service.
void expect(Object? value, Object? expected, {String? reason}) {
  final matcher = expected is Matcher ? expected : equals(expected);
  if (!matcher.matches(value, {})) {
    throw StateError('${reason ?? "Scenario"}: expected $matcher, got $value');
  }
}

// Golden tasks: spoken title, last verified evidence, modified file, next instruction.
const tasks = [
  ('支付回调', '重放验证已通过', 'pay.go', '补充并发幂等测试'),
  ('缓存预热', '命中率升至九成', 'cache.ts', '比较冷启动耗时'),
  ('轨迹同步', '离线队列还剩六条', 'sync.kt', '检查断网恢复'),
  ('语音降噪', '风噪样本还没录完', 'sound.dart', '补录地铁样本'),
  ('离线地图', '瓦片下载暂停', 'map.swift', '先处理存储不足'),
  ('容器迁移', '健康探针报错', 'deploy.yaml', '先在沙箱验证'),
  ('日志轮转', '磁盘释放三百兆', 'logs.conf', '对比压缩开销'),
  ('向量索引', '增量构建结束', 'index.py', '测召回前五'),
  ('官网首屏', '字体加载超时', 'layout.css', '改成本地字体'),
  ('消息推送', '重复通知已复现', 'push.rs', '补跨时区测试'),
  ('数据库备份', '恢复演练待验收', 'backup.sql', '只做只读核对'),
  ('蓝牙切换', '重连仍有延迟', 'audio.java', '记录路由切换时间'),
  ('账单导出', '缺两笔明细', 'bill.rb', '按月核对总额'),
  ('相册去重', '扫描到一百张', 'photo.cpp', '生成预览不要删除'),
  ('版本发布', '签名步骤未通过', 'build.gradle', '定位签名失败原因'),
  ('视频转码', '剩下两个片段', 'encode.sh', '比较两种码率'),
];

String host(int i) => i.isEven ? '201' : '202';
String id(int i) => i % 4 == 0 ? 't3:$i' : 'job$i';

class OutdoorRig extends CodexClient {
  final List<(String, String, String, String)> fixtures;
  final sent = <String>[];
  int reads = 0;
  @override
  String hostShortLabel(String hostId) => hostId;
  final pages = <PanelCommand>[];
  String? visible;
  OutdoorRig({this.fixtures = tasks}) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    for (final h in ['201', '202']) {
      hosts[h] = CodexHost(
        id: h,
        name: h,
        online: true,
        projects: [],
        threads: {},
      );
    }
    for (var i = 0; i < fixtures.length; i++) {
      final h = host(i);
      hosts[h]!.threads[id(i)] = CodexThread(
        id: id(i),
        hostId: h,
        title: fixtures[i].$1,
        preview: '',
        cwd: 'workspace/app$i',
        projectId: 'p$i',
        pinned: false,
        provider: i % 4 == 1 ? 'antigravity' : 'codex',
        status: i % 3 == 0 ? 'active' : 'idle',
        updatedAt: now - i * 600 - 300,
        createdAt: now - 30000,
      );
    }
    JarvisControls.of(this).attach((cmd) async {
      pages.add(cmd);
      return '收到界面动作';
    }, visibleThread: () => visible);
  }

  @override
  bool isThreadUnread(CodexThread t) => t.hostId == '202';

  @override
  Future<Map<String, dynamic>> request(
    String h,
    String method,
    Map<String, dynamic> p, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    if (method == 'thread.queue' || method == 'thread.read') {
      final i = List.generate(fixtures.length, id).indexOf(p['threadId']);
      expect(h, host(i));
      if (method == 'thread.queue') return {'items': List.filled(i, {})};
      reads++;
      return {
        'thread': {
          'hostId': h,
          'id': id(i),
          'status': i % 3 == 0 ? 'active' : 'idle',
          'model': 'local-$i',
          'reasoningEffort': 'high',
          'items': [
            {'kind': 'assistant', 'id': 'old', 'text': '已停用方案'},
            {
              'kind': 'assistant',
              'id': 'answer$i',
              'text': fixtures[i].$2,
              'changes': [
                {'path': fixtures[i].$3, 'name': fixtures[i].$3},
              ],
            },
          ],
          'prompts': [
            if (i.isOdd)
              {
                'id': 'prompt$i',
                'method': 'question',
                'params': {'reason': '核对项目$i'},
              },
          ],
        },
      };
    }
    if (method == 'jarvis.refresh') return {'refreshedAt': 1};
    if (method == 'thread.send') {
      sent.add('$h:${p["threadId"]}:${p["text"]}');
      return {'delivery': 'queued'};
    }
    throw StateError('Unexpected RPC $method');
  }
}

typedef Scenario = Future<void> Function();

class OutdoorSuite {
  final cases = <String, Scenario>{};
  final elapsed = <int>[];

  String get metrics {
    elapsed.sort();
    return 'METRIC scenarios=${cases.length} turns=${elapsed.length} '
        'p95_us=${elapsed[elapsed.length * 95 ~/ 100]} max_us=${elapsed.last}';
  }

  OutdoorSuite() {
    late OutdoorRig c;
    late Dispatcher d;
    late Attention attention;
    Future<String> speak(String text) async {
      final clock = Stopwatch()..start();
      final q = attention.accept(
        '贾维斯，$text。',
        .97,
        DateTime.now(),
        pending: d.pending,
      );
      expect(q, isNotNull, reason: text);
      final work = d.fork();
      final result = await work.ask(q!, voice: true);
      d = work;
      elapsed.add(clock.elapsedMicroseconds);
      expect(clock.elapsedMilliseconds, lessThan(2000));
      return result;
    }

    void scenario(String name, Future<void> Function() run) {
      if (cases.containsKey(name))
        throw StateError('Duplicate scenario: $name');
      cases[name] = () async {
        c = OutdoorRig();
        d = Dispatcher(c);
        attention = Attention();
        try {
          await run();
        } finally {
          c.dispose();
        }
      };
    }

    for (var i = 0; i < tasks.length; i++) {
      final (title, evidence, file, follow) = tasks[i];
      final key = '${host(i)}::${id(i)}';
      for (final entry in {
        '帮我看看${title}的进度如何': evidence,
        '查看模型$title': 'local-$i',
        '查看变更$title': file,
        '查队列$title': i == 0 ? '没有消息在排队' : '有$i条在排队',
        '查看提问$title': i.isOdd ? '核对项目$i' : '没有要你回答的问题',
      }.entries) {
        scenario('read ${entry.key}', () async {
          final answer = await speak(entry.key);
          expect(answer, contains(entry.value));
          expect(answer, isNot(contains('已停用方案')));
          expect(d.current?.id, key);
          expect(c.sent, isEmpty);
          expect(d.pending, isFalse);
        });
      }
      scenario('window 打开会话$title', () async {
        expect(await speak('打开会话$title'), '收到界面动作');
        final cmd = c.pages.single;
        expect(cmd.action, PanelAction.openThread);
        expect(cmd.thread?.hostId, host(i));
        expect(cmd.thread?.id, id(i));
        expect(c.reads, 0);
      });
      scenario('visible $title overrides previous voice target', () async {
        await speak(tasks[(i + 1) % tasks.length].$1);
        c.visible = key;
        final answer = await speak('当前窗口的最新消息');
        expect(answer, contains(evidence));
        expect(d.current?.id, key);
      });
      scenario('write $title $follow', () async {
        expect(await speak('给$title，$follow'), contains('确认执行'));
        expect(c.sent, isEmpty);
        expect(await speak('确认执行'), contains('还没开始'));
        expect(c.sent, ['${host(i)}:${id(i)}:$follow']);
        expect(d.pending, isFalse);
      });
      scenario('cancel $title before delivery', () async {
        await speak('告诉$title，$follow');
        expect(d.pending, isTrue);
        await speak('取消');
        expect(
          attention.accept('贾维斯确认执行', 1, DateTime.now(), pending: d.pending),
          isNull,
        );
        expect(c.sent, isEmpty);
      });
    }
    for (final cmd in {
      '返回上一页': PanelAction.back,
      '回大厅': PanelAction.home,
      '打开菜单': PanelAction.drawer,
      '进入设置': PanelAction.settings,
      '打开连接管理': PanelAction.connections,
      '打开语音面板': PanelAction.jarvis,
      '筛选未读': PanelAction.unread,
      '显示运行中会话': PanelAction.active,
      '取消筛选': PanelAction.clearFilters,
      '按项目分组': PanelAction.group,
      '取消项目分组': PanelAction.ungroup,
      '大厅搜索蓝牙': PanelAction.search,
      '跳到最新消息': PanelAction.latest,
      '回到顶部': PanelAction.oldest,
      '上翻一页': PanelAction.up,
      '下翻一页': PanelAction.down,
      '打开会话列表': PanelAction.threads,
      '打开工具箱': PanelAction.tools,
      '打开模型选择': PanelAction.models,
      '打开附件面板': PanelAction.attachments,
      '打开运行面板': PanelAction.running,
      '读出草稿': PanelAction.readDraft,
      '现在在哪个窗口': PanelAction.location,
    }.entries) {
      scenario('panel ${cmd.key}', () async {
        expect(await speak('请帮我${cmd.key}'), '收到界面动作');
        expect(c.pages.single.action, cmd.value);
        if (cmd.value == PanelAction.search) expect(c.pages.single.text, '蓝牙');
        expect(c.sent, isEmpty);
        expect(c.reads, 0);
      });
    }

    for (final (scope, total, running) in [
      ('', 16, 6),
      ('201上', 8, 3),
      ('202上', 8, 3),
      ('近一小时', 6, 2),
      ('近两小时', 12, 4),
      ('201上近一小时', 3, 1),
      ('202上近两小时', 6, 2),
      ('T3', 4, 2),
      ('Antigravity', 4, 1),
      ('Codex', 8, 3),
    ]) {
      for (final (filter, expected) in [('', total), ('运行中的', running)]) {
        scenario('catalog $scope$filter', () async {
          final answer = await speak('${scope}有哪些${filter}任务');
          expect(answer, contains('共${expected}项'));
          expect(answer, contains('运行中${running}项'));
          expect(c.reads, 0);
        });
      }
    }
    for (final command in ['全局状态', '汇报任务简报', '播报骑行简报']) {
      scenario('briefing $command', () async {
        expect(await speak(command), contains('6个任务在跑，8条未读'));
        expect(c.reads, 0);
        await speak('打开第二个');
        expect(c.pages.single.thread?.id, id(3));
      });
    }
    for (final (input, confidence) in [
      ('打开会话支付回调', 1.0),
      ('贾维斯打开连接设置', .25),
      ('确认执行', 1.0),
      ('贾维斯，确认执行', .7),
      ('贾维斯嗯嗯嗯', 1.0),
      ('下班回家', 1.0),
      ('今天吃什么', 1.0),
      ('Jarvison 进入设置', 1.0),
      ('贾维斯，', 1.0),
      ('喂喂喂', 1.0),
    ]) {
      scenario('reject $input', () async {
        expect(
          attention.accept(input, confidence, DateTime.now(), pending: true),
          isNull,
        );
      });
    }
    for (final detail in ['模型', '变更', '提问', '队列', '最新消息']) {
      scenario('out of scope screen $detail', () async {
        d.setRange(const DiscussionRange(hosts: {'201'}));
        c.visible = '202::job1';
        expect(await speak('当前窗口的$detail'), contains('没有范围内'));
        expect(c.reads, 0);
        expect(c.sent, isEmpty);
      });
    }
    for (final kind in ['Gemini', 'ChatGPT']) {
      scenario('web harness $kind', () async {
        final source = c.hosts['201']!.threads;
        final web = source[id(2)]!.copyWith(provider: kind.toLowerCase());
        source[web.id] = web;
        expect(await speak('${kind}有哪些任务'), contains('共1项'));
        expect(d.choices.single.kind, kind);
        expect(await speak('第一个'), contains(tasks[2].$2));
      });
      scenario('web write boundary $kind', () async {
        final source = c.hosts['201']!.threads;
        source[id(2)] = source[id(2)]!.copyWith(provider: kind.toLowerCase());
        expect(await speak('中断轨迹同步'), contains('不支持'));
        expect(d.pending, isFalse);
        expect(c.sent, isEmpty);
      });
    }
    scenario('stale active on offline host', () async {
      c.hosts['201'] = CodexHost(
        id: '201',
        name: '201',
        online: false,
        projects: [],
        threads: c.hosts['201']!.threads,
      );
      expect(await speak('任务简报'), contains('201离线。3个任务在跑'));
    });
    scenario('screen send pinned even after switching windows', () async {
      c.visible = '201::job2';
      expect(await speak('给当前窗口，补一组回归'), contains('确认执行'));
      c.visible = '202::job1';
      await speak('确认执行');
      expect(c.sent, ['201:job2:补一组回归']);
    });
    scenario('exact time boundary', () async {
      final now = DateTime(2026, 1, 1, 10);
      final filter = Scope.parse('近一小时有哪些任务', ['201'], now);
      expect(filter.allows('201', DateTime(2026, 1, 1, 9)), isTrue);
      expect(
        filter.allows('201', DateTime(2026, 1, 1, 8, 59, 59, 999)),
        isFalse,
      );
    });
    scenario('full pinyin routes to a unique session', () async {
      expect(await speak('打开会话li xian di tu'), '收到界面动作');
      expect(c.pages.single.thread?.id, id(4));
    });
    scenario('homophone title reads the right file', () async {
      expect(await speak('查看变更帐单导出'), contains('bill.rb'));
      expect(c.sent, isEmpty);
    });
    scenario('discover and invoke a newly mounted action', () async {
      var calls = 0;
      final controls = JarvisControls.of(c);
      controls.bind(
        c,
        () => [
          PageAction('预览测试报告', () {
            calls++;
            return '已打开报告。';
          }),
        ],
      );
      expect(await speak('这个页面有哪些操作'), contains('预览测试报告'));
      expect(await speak('帮我点一下预览测试报告按钮'), '已打开报告。');
      controls.unbind(c);
      expect(controls.available, isEmpty);
      expect(calls, 1);
    });
    scenario('changing windows invalidates a guarded page action', () async {
      var calls = 0;
      c.visible = '201::job2';
      JarvisControls.of(c).bind(
        c,
        () => [
          PageAction(
            '由T3接管对话',
            () {
              calls++;
              return '已接管';
            },
            confirmation: '让T3接管',
            target: c.visible,
          ),
        ],
      );
      expect(await speak('由T3接管对话'), contains('确认执行'));
      c.visible = '202::job1';
      expect(await speak('确认执行'), contains('没执行'));
      expect(calls, 0);
      expect(d.pending, isFalse);
    });
    expect(cases.length, greaterThanOrEqualTo(200));
  }
}
