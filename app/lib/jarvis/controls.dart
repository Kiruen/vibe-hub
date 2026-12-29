import 'dart:async';
import '../models/codex_models.dart';
import '../services/codex_client.dart';

enum PanelAction {
  back,
  home,
  drawer,
  settings,
  connections,
  jarvis,
  unread,
  active,
  clearFilters,
  group,
  ungroup,
  search,
  latest,
  oldest,
  up,
  down,
  threads,
  tools,
  models,
  attachments,
  running,
  readDraft,
  location,
  openThread,
}

class PanelCommand {
  final PanelAction action;
  final String text;
  final CodexThread? thread;
  const PanelCommand(this.action, {this.text = '', this.thread});

  // Only whole user utterances can trigger navigation, never model output.
  static PanelCommand? parse(String raw, {bool voice = false}) {
    final s = raw
        .trim()
        .replaceFirst(RegExp(r'[。！？!?]+$'), '')
        .replaceFirst(RegExp(r'^(?:请帮我|帮我|请)[，, ]*'), '');
    final search = RegExp(r'^(?:首页|大厅)(?:搜索|搜一下|搜)[，,：: ]*(.+)$').firstMatch(s);
    if (search != null && search[1]!.trim().isNotEmpty) {
      return PanelCommand(PanelAction.search, text: search[1]!.trim());
    }
    final key = s.toLowerCase().replaceAll(' ', '');
    if (voice) {
      final heard = const {
        '网上翻一页': PanelAction.up,
        '显示未读绘画': PanelAction.unread,
        '显示运行中绘画': PanelAction.active,
        '打开绘画列表': PanelAction.threads,
        '问我现在在哪个窗口': PanelAction.location,
      }[key];
      if (heard != null) return PanelCommand(heard);
    }
    final action = switch (key) {
      '返回' || '返回上一页' || '返回上一级' || '关闭弹窗' || '关掉弹窗' => PanelAction.back,
      '回首页' || '返回首页' || '回到首页' || '回大厅' || '返回大厅' => PanelAction.home,
      '展开侧栏' || '打开侧边栏' || '打开菜单' => PanelAction.drawer,
      '打开设置' || '打开设置页' || '进入设置' => PanelAction.settings,
      '打开连接管理' || '打开连接设置' || '打开主机管理' => PanelAction.connections,
      '打开贾维斯' || '打开jarvis' || '打开语音面板' => PanelAction.jarvis,
      '首页只看未读' || '筛选未读' || '显示未读会话' => PanelAction.unread,
      '首页只看运行中' || '筛选运行中' || '显示运行中会话' => PanelAction.active,
      '清空筛选' || '取消筛选' || '清除筛选' || '显示全部会话' => PanelAction.clearFilters,
      '按项目分组' || '开启项目分组' => PanelAction.group,
      '取消分组' || '取消项目分组' => PanelAction.ungroup,
      '滚到底部' || '回到底部' || '跳到最新消息' || '滚到最下面' => PanelAction.latest,
      '滚到顶部' || '回到顶部' || '滚到最上面' => PanelAction.oldest,
      '往上翻' || '向上滚动' || '上翻一页' || '往上翻一页' => PanelAction.up,
      '往下翻' || '向下滚动' || '下翻一页' || '往下翻一页' => PanelAction.down,
      '打开会话列表' || '打开会话切换' => PanelAction.threads,
      '打开工具菜单' || '打开工具箱' => PanelAction.tools,
      '打开模型选择' || '打开模型列表' || '打开模型菜单' => PanelAction.models,
      '打开附件菜单' || '打开附件面板' => PanelAction.attachments,
      '打开运行面板' || '打开运行任务' => PanelAction.running,
      '读一下草稿' || '读出草稿' || '念一下输入框' => PanelAction.readDraft,
      '我在哪个页面' || '当前界面' || '现在在哪个窗口' || '当前窗口' => PanelAction.location,
      _ => null,
    };
    return action == null ? null : PanelCommand(action);
  }
}

typedef PanelHandler = Future<String?> Function(PanelCommand command);

/// A page owns the label, availability and implementation. Never use model
/// output or user data (titles, messages) as action names.
class PageAction {
  final String label;
  final List<String> aliases;
  final FutureOr<String> Function() run;
  final String? confirmation;
  final String? target;
  const PageAction(
    this.label,
    this.run, {
    this.aliases = const [],
    this.confirmation,
    this.target,
  });

  static String _key(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r'[，,。！？!?\s]'), '')
      .replaceFirst(
        RegExp(r'^(?:请帮我|请|帮我|麻烦你|麻烦|给我)(?:点一下|点击|按一下)?|^(?:点一下|点击|按一下)'),
        '',
      )
      .replaceFirstMapped(
        RegExp(r'^(折叠|展开|收起|把)(?:当前|这个)(?:对话|会话|绘画|窗口)(?:里|中)?的?'),
        (m) => m[1]!,
      )
      .replaceFirst(RegExp(r'这个按钮$|按钮$'), '');

  bool matches(String text) {
    final key = _key(text);
    return key.isNotEmpty && [label, ...aliases].any((s) => _key(s) == key);
  }
}

typedef ActionSource = Iterable<PageAction> Function();

/// Pages register while mounted. A covered page declines a command, so a
/// sheet or a second chat cannot accidentally drive the chat beneath it.
class JarvisControls {
  static final _instances = Expando<JarvisControls>();
  static JarvisControls of(CodexClient client) =>
      _instances[client] ??= JarvisControls();
  final _pages = <PanelHandler, String? Function()?>{};
  final _sources = <Object, ActionSource>{};

  void bind(Object owner, ActionSource actions) => _sources[owner] = actions;
  void unbind(Object owner) => _sources.remove(owner);

  Iterable<(Object, PageAction)> get available sync* {
    for (final source in _sources.entries.toList().reversed) {
      for (final action in source.value()) {
        yield (source.key, action);
      }
    }
  }

  void attach(
    PanelHandler handler, {
    String? Function()? visibleThread,
    ActionSource? actions,
  }) {
    _pages[handler] = visibleThread;
    if (actions != null) bind(handler, actions);
  }

  void detach(PanelHandler handler) {
    _pages.remove(handler);
    unbind(handler);
  }

  String? get visibleThread {
    for (final lookup in _pages.values.toList().reversed) {
      final id = lookup?.call();
      if (id != null) return id;
    }
    return null;
  }

  Future<String> dispatch(PanelCommand command) async {
    for (final handler in _pages.keys.toList().reversed) {
      final result = await handler(command);
      if (result != null) return result;
    }
    return '当前页面不支持此操作。';
  }
}
