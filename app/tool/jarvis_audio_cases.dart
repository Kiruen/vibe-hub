// Synthetic fixtures only. The same IDs drive audio generation and the oracle.
import 'dart:convert';
import 'dart:io';

const jobs = [
  ('支付回调', '重复扣款已拦截'),
  ('缓存预热', '命中率升至九成'),
  ('轨迹同步', '离线队列还剩六条'),
  ('语音降噪', '风噪样本还没录完'),
  ('离线地图', '瓦片下载暂停'),
  ('容器迁移', '健康探针报错'),
  ('日志轮转', '磁盘释放三百兆'),
  ('向量索引', '增量构建结束'),
  ('官网首屏', '字体加载超时'),
  ('消息推送', '重复通知已复现'),
  ('数据库备份', '恢复演练待验收'),
  ('蓝牙切换', '重连仍有延迟'),
  ('账单导出', '缺两笔明细'),
  ('相册去重', '扫描到一百张'),
  ('版本发布', '签名步骤未通过'),
  ('视频转码', '剩下两个片段'),
  ('订单对账', '还有三笔退款'),
  ('权限管理', '新增只读角色'),
  ('图片压缩', '体积减少一半'),
  ('账号登录', '短信超时已修复'),
  ('前端路由', '返回路径已修正'),
  ('文档翻译', '日文版还差两页'),
  ('数据清洗', '跳过五条空记录'),
  ('接口限流', '峰值压测通过'),
  ('时区转换', '夏令时用例失败'),
  ('性能分析', '瓶颈在渲染线程'),
  ('搜索排序', '长尾词召回提升'),
  ('自动更新', '灰度暂停'),
  ('单元测试', '只剩一个失败'),
  ('网络重连', '退避上限十秒'),
];

typedef AudioCase = ({String op, int target, String text});

const panels = {
  'back': '返回上一页',
  'home': '回到首页',
  'drawer': '展开侧栏',
  'settings': '进入设置',
  'connections': '打开连接管理',
  'jarvis': '打开语音面板',
  'unread': '显示未读会话',
  'active': '筛选运行中',
  'clearFilters': '清空筛选',
  'group': '按项目分组',
  'ungroup': '取消项目分组',
  'search': '首页搜索蓝牙',
  'latest': '跳到最新消息',
  'oldest': '回到顶部',
  'up': '往上翻一页',
  'down': '往下翻一页',
  'threads': '打开会话列表',
  'tools': '打开工具箱',
  'models': '打开模型选择',
  'attachments': '打开附件面板',
  'running': '打开运行面板',
  'readDraft': '读一下草稿',
  'location': '现在在哪个窗口',
};

// Ten quiet probes are not part of the noisy acceptance denominator.
final probes = <AudioCase>[
  (op: 'brief', target: -1, text: '骑行简报'),
  (op: 'progress', target: 3, text: '语音降噪做到哪一步了'),
  (op: 'model', target: 4, text: '查看模型离线地图'),
  (op: 'open', target: 10, text: '打开会话数据库备份'),
  (op: 'queue', target: 9, text: '查队列消息推送'),
  (op: 'changes', target: 12, text: '查看变更账单导出'),
  (op: 'prompts', target: 5, text: '查看提问容器迁移'),
  (op: 'home', target: -1, text: '返回首页'),
  (op: 'latest', target: -1, text: '跳到最新消息'),
  (op: 'readDraft', target: -1, text: '读出草稿'),
];

List<AudioCase> scenarios() {
  final result = <AudioCase>[];
  for (var i = 0; i < jobs.length; i++) {
    final t = jobs[i].$1;
    final queries = {
      'progress': ['帮我看看$t的进展如何', '$t做到哪一步了', '说说$t现在怎么样了', '看一下$t跑完了吗'],
      'model': ['查看模型$t', '$t用的什么模型', '帮我看看$t的模型'],
      'changes': ['查看变更$t', '$t改了哪些文件', '看看$t的变更'],
      'queue': ['查队列$t', '$t排了几条', '查一下$t的队列'],
      'prompts': ['查看提问$t', '$t有待处理的提问吗', '看看$t的提问'],
      'open': ['打开会话$t', '帮我切到$t那个会话', '切换到任务$t', '打开$t的对话'],
    };
    for (final entry in queries.entries) {
      final variants = entry.value;
      result.add((
        op: entry.key,
        target: i,
        text: variants[i % variants.length],
      ));
    }
  }
  for (final entry in panels.entries) {
    result.add((op: entry.key, target: -1, text: '请帮我${entry.value}'));
  }
  result.addAll([
    (op: 'brief', target: -1, text: '播报工作简报'),
    (op: 'online', target: -1, text: '哪些机器在线'),
    (op: 'activeCount', target: -1, text: '有几个运行中的项目'),
    (op: 'recent', target: -1, text: '近一小时有哪些任务'),
    (op: 'runningList', target: -1, text: '有哪些运行中的任务'),
    (op: 'unreadList', target: -1, text: '有哪些未读任务'),
  ]);
  return result;
}

const uiPrompts = [
  '展开全部过程记录',
  '折叠当前对话的非文字消息内容',
  '现在折叠了吗',
  '展开这个会话的非文字消息',
  '帮我把当前对话的过程记录折叠起来',
  '这个页面有哪些操作',
  '让T3接管当前对话',
  '取消',
  '打开目录用量排行',
  '刷新统计',
  '播报模型排行',
  '返回上一页',
];

void main() {
  final cases = [...probes, ...scenarios()];
  final dir = Directory('build/jarvis-audio')..createSync(recursive: true);
  const tails = [
    '多少项目正在运行',
    '有多少项目正在运行',
    '现在有几个项目在跑',
    '现在还有多少额度',
    '查一下最新用量',
    '折叠当前对话的非文字内容',
  ];
  File('${dir.path}/tail-manifest.json').writeAsStringSync(
    jsonEncode([
      for (var i = 0; i < 12; i++)
        {'id': 2000 + i, 'text': '${tails[i % tails.length]}。', 'pilot': false},
    ]),
  );
  File('${dir.path}/ui-manifest.json').writeAsStringSync(
    jsonEncode([
      for (final (i, text) in uiPrompts.indexed)
        {'id': 1000 + i, 'text': '贾维斯，$text。', 'pilot': false},
    ]),
  );
  File('${dir.path}/manifest.json').writeAsStringSync(
    jsonEncode([
      for (var i = 0; i < cases.length; i++)
        {'id': i, 'text': '贾维斯，${cases[i].text}。', 'pilot': i < probes.length},
    ]),
  );
}
