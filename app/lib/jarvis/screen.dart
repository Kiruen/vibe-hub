import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/codex_models.dart';
import '../services/codex_client.dart';
import '../screens/chat_screen.dart';
import '../screens/settings_screen.dart';
import 'dispatcher.dart';
import 'attention.dart';
import 'session.dart';
import 'recording_screen.dart';
import 'scope.dart';

class JarvisScreen extends StatefulWidget {
  final CodexClient client;
  const JarvisScreen(this.client, {super.key});
  @override
  State<JarvisScreen> createState() => _JarvisState();
}

class _JarvisState extends State<JarvisScreen> {
  static const green = Color(0xff65dcba);
  late final session = JarvisSession.of(widget.client);
  Dispatcher get d => session.d;
  Attention get attention => session.attention;
  final input = TextEditingController();
  List<(String, String)> get log => session.log;
  bool get active => session.active;
  bool get busy => session.busy;
  bool get ready => session.ready;
  String get status => session.status;
  String get partial => session.partial;
  String get asr => session.asr;
  set asr(String value) => session.asr = value;
  String get tts => session.tts;
  set tts(String value) => session.tts = value;
  double get rate => session.rate;
  set rate(double value) => session.rate = value;
  Map get engines => session.engines;

  @override
  void initState() {
    super.initState();
    session.screenOpen = true;
    session.addListener(refresh);
    session.init().then((_) {
      if (mounted &&
          !session.active &&
          (ModalRoute.of(context)?.isCurrent ?? true)) {
        session.start();
      }
    });
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  Future<void> ask(String text) async {
    if (ready && !busy && text.trim().isNotEmpty) await session.ask(text);
  }

  void submit() {
    final text = input.text.trim();
    if (!ready || busy || text.isEmpty) return;
    input.clear();
    ask(text);
  }

  Future<void> start() => session.start();
  void stop() => session.stop();
  Future<void> modelSettings() async {
    final resume = active;
    if (resume) stop();
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(
      builder: (_) => SettingsScreen(client: widget.client, openAi: true),
    ));
    if (mounted && resume) await start();
  }

  Future<void> scopeSettings() async {
    final resume = active;
    if (resume) stop();
    var minutes = d.range.minutes;
    final hosts = d.range.hosts.toSet();
    final kinds = d.range.kinds.toSet();
    final availableHosts = {
      for (final h in widget.client.hostList)
        widget.client.hostShortLabel(h.id),
      ...hosts,
    };
    final durations = {
      30,
      60,
      120,
      360,
      1440,
      4320,
      10080,
      20160,
      43200,
      129600,
      if (minutes > 0) minutes,
    }.toList()..sort();
    durations.add(0);
    final applied = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text('讨论范围', style: TextStyle(fontSize: 20)),
                    ),
                    TextButton(
                      onPressed: () => update(() {
                        minutes = 10080;
                        hosts.clear();
                        kinds.clear();
                      }),
                      child: const Text('恢复默认'),
                    ),
                  ],
                ),
                const Text('时间'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final value in durations)
                      ChoiceChip(
                        label: Text(DiscussionRange(minutes: value).timeLabel),
                        selected: minutes == value,
                        onSelected: (_) => update(() => minutes = value),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text('机器'),
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('全部'),
                      selected: hosts.isEmpty,
                      onSelected: (_) => update(hosts.clear),
                    ),
                    for (final label in availableHosts)
                      FilterChip(
                        label: Text(label),
                        selected: hosts.contains(label),
                        onSelected: (v) => update(() {
                          if (v) {
                            hosts.add(label);
                          } else {
                            hosts.remove(label);
                          }
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text('Harness'),
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('全部'),
                      selected: kinds.isEmpty,
                      onSelected: (_) => update(kinds.clear),
                    ),
                    for (final kind in DiscussionRange.harnesses)
                      FilterChip(
                        label: Text(kind),
                        selected: kinds.contains(kind),
                        onSelected: (v) => update(() {
                          if (v) {
                            kinds.add(kind);
                          } else {
                            kinds.remove(kind);
                          }
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('应用范围'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (applied == true) {
      d.setRange(DiscussionRange(minutes: minutes, hosts: hosts, kinds: kinds));
      await session.saveRange();
      refresh();
    }
    if (resume) await start();
  }

  Future<void> jumpToReference(CodexThread target, Map source) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          client: widget.client,
          thread: target,
          initialAnchorId: source['itemId']?.toString(),
          initialAnchorOrdinal: (source['ordinal'] as num?)?.toInt(),
          initialAnchorExcerpt: source['excerpt']?.toString(),
        ),
      ),
    );
  }

  Future<void> referenceMenu(
    CodexThread target,
    Map source,
    Offset position,
  ) async {
    final renderObj = Overlay.of(context).context.findRenderObject();
    if (renderObj is! RenderBox) return;
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(position.dx, position.dy, 1, 1),
        Offset.zero & renderObj.size,
      ),
      items: [
        const PopupMenuItem(value: 'jump', child: Text('跳转原文并高亮')),
        const PopupMenuItem(value: 'copy', child: Text('复制原文片段')),
      ],
    );
    if (!mounted) return;
    if (selected == 'jump') await jumpToReference(target, source);
    if (selected == 'copy') {
      await Clipboard.setData(
        ClipboardData(text: source['excerpt']?.toString() ?? ''),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('已复制原文片段'),
            duration: Duration(seconds: 1),
          ),
        );
    }
  }

  @override
  void dispose() {
    session.screenOpen = false;
    session.removeListener(refresh);
    input.dispose();
    super.dispose();
  }

  Future<void> settings() async {
    final resume = active;
    stop();
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          Widget engine(
            String name,
            String field,
            String value,
            ValueChanged<String> change,
          ) {
            final options = {
              '': '系统默认',
              if (field == 'asr') 'auto': '自动（优先阿里云 NLS）',
              if (field == 'asr') 'nls': '阿里云 NLS',
              if (field == 'tts') 'mute': '不播报',
              ...Map<String, String>.from(engines[field] ?? {}),
            };
            return DropdownButtonFormField<String>(
              decoration: InputDecoration(labelText: name),
              isExpanded: true,
              value: options.containsKey(value) ? value : '',
              items: [
                for (final e in options.entries)
                  DropdownMenuItem(
                    value: e.key,
                    child: Text(e.value, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (v) => update(() => change(v!)),
            );
          }

          Widget slider(
            String label,
            double v,
            double a,
            double b,
            int steps,
            ValueChanged<double> change,
          ) => Row(
            children: [
              Flexible(
                child: Text(
                  '$label  ${v.toStringAsFixed((b - a) / steps >= 1 ? 0 : 1)}',
                ),
              ),
              Expanded(
                flex: 2,
                child: Slider(
                  value: v.clamp(a, b),
                  min: a,
                  max: b,
                  divisions: steps,
                  onChanged: (x) => update(() => change(x)),
                ),
              ),
            ],
          );
          Widget field(
            String name,
            String value,
            ValueChanged<String> change, {
            bool secret = false,
          }) => TextFormField(
            initialValue: value,
            obscureText: secret,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(labelText: name),
            onChanged: (v) => change(v.trim()),
          );
          return Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              12,
              20,
              MediaQuery.viewInsetsOf(ctx).bottom + 24,
            ),
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              shrinkWrap: true,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text('Jarvis 设置', style: TextStyle(fontSize: 20)),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('完成'),
                    ),
                  ],
                ),
                engine('语音识别', 'asr', asr, (v) => asr = v),
                SwitchListTile(
                  title: const Text('跨应用悬浮窗'),
                  subtitle: Text(
                    session.overlayAllowed ? '后台显示识别和回复' : '需要系统悬浮窗权限',
                  ),
                  value: session.overlay,
                  onChanged: (v) => update(() => session.overlay = v),
                ),
                if (session.overlay && !session.overlayAllowed)
                  TextButton(
                    onPressed: session.requestOverlay,
                    child: const Text('授予悬浮窗权限'),
                  ),
                engine('语音合成', 'tts', tts, (v) => tts = v),
                slider('语速', rate, .6, 2, 14, (v) => rate = v),
                SwitchListTile(
                  title: const Text('需要唤醒词'),
                  value: attention.requireWake,
                  onChanged: (v) => update(() => attention.requireWake = v),
                ),
                field('唤醒词（逗号分隔）', attention.words, (v) => attention.words = v),
                SwitchListTile(
                  title: const Text('语音确认需要唤醒词'),
                  value: attention.confirmWake,
                  onChanged: (v) => update(() => attention.confirmWake = v),
                ),
                SwitchListTile(
                  title: const Text('免唤醒追问'),
                  value: attention.follow,
                  onChanged: (v) => update(() => attention.follow = v),
                ),
                if (attention.follow)
                  slider(
                    '追问秒数',
                    attention.seconds.toDouble(),
                    2,
                    60,
                    58,
                    (v) => attention.seconds = v.round(),
                  ),
                SwitchListTile(
                  title: const Text('过滤低置信度识别'),
                  value: attention.filter,
                  onChanged: (v) => update(() => attention.filter = v),
                ),
                if (attention.filter) ...[
                  slider(
                    '识别阈值 %',
                    attention.min * 100,
                    0,
                    100,
                    20,
                    (v) => attention.min = v / 100,
                  ),
                  slider(
                    '确认阈值 %',
                    attention.confirmMin * 100,
                    0,
                    100,
                    20,
                    (v) => attention.confirmMin = v / 100,
                  ),
                ],
                SwitchListTile(
                  title: const Text('过滤未成句、噪音和无关语音'),
                  subtitle: const Text('等待话说完，再发出查询'),
                  value: attention.guardIncomplete,
                  onChanged: (v) => update(() => attention.guardIncomplete = v),
                ),
                slider(
                  '候选数',
                  d.count.toDouble(),
                  2,
                  8,
                  6,
                  (v) => d.count = v.round(),
                ),
                slider(
                  '摘要字数',
                  d.length.toDouble(),
                  60,
                  300,
                  12,
                  (v) => d.length = v.round(),
                ),
                const Divider(),
                ListTile(
                  title: const Text('AI 接口设置'),
                  subtitle: Text(d.ai.model.isEmpty ? '自动发现' : d.ai.model),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    await Navigator.of(ctx).push(
                      MaterialPageRoute(
                        builder: (_) => SettingsScreen(client: widget.client, openAi: true),
                      ),
                    );
                    if (ctx.mounted) update(() {});
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
    await session.save();
    if (!mounted) return;
    setState(() {});
    if (resume) await start();
  }

  @override
  Widget build(BuildContext context) {
    final t = d.threads[d.current?.id];
    final source = d.citations[d.current?.id];
    final label = d.current?.label;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Jarvis'),
        actions: [
          if(session.clips != null)
            IconButton(tooltip:'原声记录',icon:const Icon(Icons.graphic_eq),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder:(_)=>RecordingScreen(session)))),
          IconButton(
            tooltip: 'AI 接口设置',
            onPressed: busy || !ready ? null : modelSettings,
            icon: const Icon(Icons.memory),
          ),
          IconButton(
            tooltip: '悬浮窗权限',
            onPressed: session.requestOverlay,
            icon: Icon(
              session.overlayAllowed
                  ? Icons.picture_in_picture_alt
                  : Icons.picture_in_picture_alt_outlined,
            ),
          ),
          IconButton(
            tooltip: '语音与模型',
            onPressed: busy || !ready ? null : settings,
            icon: const Icon(Icons.tune_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxHeight < 360;
              return Column(
                children: [
                  if (!compact)
                    Row(
                      children: [
                        Icon(
                          active ? Icons.graphic_eq : Icons.mic_off_outlined,
                          color: active ? green : Colors.white54,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            status,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (session.speaking)
                          IconButton(
                            tooltip: '打断播报',
                            onPressed: session.interruptSpeech,
                            icon: const Icon(Icons.stop_circle_outlined),
                          ),
                        Flexible(
                          child: Text(
                            d.ai.enabled
                                ? (d.ai.provider == 'auto'
                                      ? 'Bridge'
                                      : d.ai.provider == 'custom'
                                      ? '自定义'
                                      : d.ai.provider)
                                : '本地检索',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white54),
                          ),
                        ),
                      ],
                    ),
                  if (!compact)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: busy || !ready ? null : scopeSettings,
                        icon: const Icon(Icons.filter_alt_outlined, size: 18),
                        label: Text(
                          d.range.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  if (!compact) const Divider(),
                  Expanded(
                    child: log.isEmpty
                        ? ListView(
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            children: [
                              for (final s in [
                                '运行中的任务',
                                '未读任务',
                                '最近2小时有哪些任务',
                                '最近任务',
                                '主机状态',
                              ])
                                ListTile(
                                  enabled: ready && !busy,
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(s),
                                  trailing: const Icon(
                                    Icons.north_west_rounded,
                                  ),
                                  onTap: () => ask(s),
                                ),
                            ],
                          )
                        : ListView.builder(
                            reverse: true,
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            itemCount: log.length,
                            itemBuilder: (_, i) => Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    log[i].$1,
                                    style: TextStyle(
                                      color: log[i].$1 == '我'
                                          ? Colors.white54
                                          : green,
                                      fontSize: 13,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  SelectableText(
                                    log[i].$2,
                                    style: const TextStyle(
                                      fontSize: 17,
                                      height: 1.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: constraints.maxHeight * .4,
                    ),
                    child: SingleChildScrollView(
                      primary: false,
                      reverse: true,
                      child: Column(
                        children: [
                          if (active && !compact) ...[
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: LinearProgressIndicator(
                                value: session.level,
                                backgroundColor: Colors.white12,
                                color: green,
                                minHeight: 4,
                              ),
                            ),
                            if (partial.isNotEmpty || session.heard.isNotEmpty)
                              Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  partial.isNotEmpty ? partial : session.heard,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white70),
                                ),
                              ),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    session.feedback.isEmpty
                                        ? session.microphone
                                        : '${session.microphone} · ${session.feedback}',
                                    maxLines: 2,
                                    style: const TextStyle(
                                      color: Colors.white54,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                Flexible(
                                  child: Text(
                                    '识别 ${session.finalCount} · 响应 ${session.acceptedCount}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white54,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                          if (!busy && d.choices.isNotEmpty)
                            SizedBox(
                              height: 48,
                              child: ListView(
                                scrollDirection: Axis.horizontal,
                                children: [
                                  for (int i = 0; i < d.choices.length; i++)
                                    TextButton(
                                      onPressed: () => ask('第${i + 1}个'),
                                      child: Text(
                                        '${i + 1}  ${d.describe(d.choices[i])}',
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          if (!busy && source != null && t != null)
                            GestureDetector(
                              onLongPressStart: (event) => referenceMenu(
                                t,
                                source,
                                event.globalPosition,
                              ),
                              onSecondaryTapDown: (event) => referenceMenu(
                                t,
                                source,
                                event.globalPosition,
                              ),
                              child: ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(Icons.format_quote),
                                trailing: IconButton(
                                  tooltip: '跳转原文并高亮',
                                  icon: const Icon(Icons.open_in_new),
                                  onPressed: () => jumpToReference(t, source),
                                ),
                                title: Text(
                                  '${source["kind"] == "user" ? "我" : "助手"} · 原文${source["line"] == null ? "" : " 第${source["line"]}行"}',
                                ),
                                subtitle: Text(
                                  source['excerpt']?.toString() ?? '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: () => showModalBottomSheet(
                                  context: context,
                                  useSafeArea: true,
                                  builder: (sheet) {
                                    final text =
                                        source['excerpt']?.toString() ?? '';
                                    var i =
                                        (int.tryParse(
                                                  source['mark'].toString(),
                                                ) ??
                                                0)
                                            .clamp(0, text.length);
                                    if (i > 0 &&
                                        i < text.length &&
                                        (text.codeUnitAt(i) & 0xfc00) == 0xdc00) {
                                      i--;
                                    }
                                    return SingleChildScrollView(
                                      padding: const EdgeInsets.all(22),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          SelectableText(
                                            '${label ?? t.title}${source["line"] == null ? "" : "\n第${source["line"]}行"}',
                                          ),
                                          const Divider(),
                                          TextButton.icon(
                                            onPressed: () {
                                              Navigator.pop(sheet);
                                              jumpToReference(t, source);
                                            },
                                            icon: const Icon(Icons.open_in_new),
                                            label: const Text('跳转原文并高亮'),
                                          ),
                                          SelectableText.rich(
                                            TextSpan(
                                              children: [
                                                TextSpan(
                                                  text: text.substring(0, i),
                                                ),
                                                const TextSpan(
                                                  text: '▸ ',
                                                  style: TextStyle(
                                                    color: green,
                                                  ),
                                                ),
                                                TextSpan(
                                                  text: text.substring(i),
                                                  style: const TextStyle(
                                                    color: green,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                          if (!busy && d.pending)
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                TextButton(
                                  onPressed: () => ask('取消'),
                                  child: const Text('取消'),
                                ),
                                FilledButton(
                                  onPressed: () => ask('确认执行'),
                                  child: const Text('确认执行'),
                                ),
                              ],
                            )
                          else if (t != null &&
                              !busy &&
                              source == null &&
                              d.current?.kind != 'ChatGPT')
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              dense: true,
                              title: Text(
                                t.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: const Icon(Icons.open_in_new),
                              onTap: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => ChatScreen(
                                      client: widget.client,
                                      thread: t,
                                    ),
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (compact)
                    Row(
                      children: [
                        if (session.speaking)
                          IconButton(
                            tooltip: '打断播报',
                            onPressed: session.interruptSpeech,
                            icon: const Icon(Icons.stop_circle_outlined),
                          )
                        else
                          IconButton.filledTonal(
                            tooltip: active ? '停止待命' : '开始待命',
                            onPressed: !ready
                                ? null
                                : () => active ? stop() : start(),
                            icon: Icon(active ? Icons.pause : Icons.mic),
                          ),
                        Expanded(
                          child: TextField(
                            controller: input,
                            minLines: 1,
                            maxLines: 1,
                            textInputAction: TextInputAction.send,
                            decoration: const InputDecoration(
                              hintText: '询问进度或下达指令',
                              border: InputBorder.none,
                            ),
                            onSubmitted: (_) => submit(),
                          ),
                        ),
                        if (busy)
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 12),
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        else
                          ValueListenableBuilder<TextEditingValue>(
                            valueListenable: input,
                            builder: (_, value, _) => IconButton(
                              tooltip: '提交',
                              onPressed:
                                  !ready || busy || value.text.trim().isEmpty
                                  ? null
                                  : submit,
                              icon: const Icon(Icons.arrow_upward),
                            ),
                          ),
                      ],
                    )
                  else
                    Container(
                      decoration: BoxDecoration(
                        color: const Color(0xFF1C1C1E),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                            color: const Color(0xFF2F2F33), width: 0.9),
                      ),
                      padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: TextField(
                              controller: input,
                              minLines: 1,
                              maxLines: 5,
                              textInputAction: TextInputAction.send,
                              decoration: const InputDecoration(
                                isDense: true,
                                hintText: '询问进度或下达指令',
                                border: InputBorder.none,
                                contentPadding:
                                    EdgeInsets.fromLTRB(0, 10, 0, 8),
                              ),
                              onSubmitted: (_) => submit(),
                            ),
                          ),
                          Row(
                            children: [
                              IconButton(
                                tooltip: active ? '停止待命' : '开始待命',
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints(
                                    minWidth: 32, minHeight: 32),
                                padding: EdgeInsets.zero,
                                iconSize: 19,
                                onPressed: !ready
                                    ? null
                                    : () => active ? stop() : start(),
                                icon: Icon(active ? Icons.pause : Icons.mic),
                              ),
                              const Spacer(),
                              ValueListenableBuilder<TextEditingValue>(
                                valueListenable: input,
                                builder: (_, value, _) => IconButton.filled(
                                  tooltip: '提交',
                                  constraints: const BoxConstraints(
                                      minWidth: 34, minHeight: 34),
                                  padding: EdgeInsets.zero,
                                  iconSize: 18,
                                  onPressed: !ready ||
                                          busy ||
                                          value.text.trim().isEmpty
                                      ? null
                                      : submit,
                                  icon: const Icon(Icons.arrow_upward),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
