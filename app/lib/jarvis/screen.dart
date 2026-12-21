import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/codex_client.dart';
import '../screens/chat_screen.dart';
import 'dispatcher.dart';
import 'attention.dart';

class JarvisScreen extends StatefulWidget {
  final CodexClient client;
  const JarvisScreen(this.client, {super.key});
  @override
  State<JarvisScreen> createState() => _JarvisState();
}

class _JarvisState extends State<JarvisScreen> {
  static const voice = MethodChannel('vibe/jarvis');
  static const green = Color(0xff65dcba);
  late final d = Dispatcher(widget.client);
  final input = TextEditingController();
  final attention = Attention();
  final log = <(String, String)>[];
  bool active = false, busy = false, speaking = false, ready = false;
  String status = '准备中', partial = '', asr = '', tts = '';
  double rate = 1;
  Map engines = {};
  Timer? timer;
  int errors = 0;
  @override
  void initState() {
    super.initState();
    voice.setMethodCallHandler(event);
    init();
  }

  Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    asr = p.getString('j.asr') ?? '';
    tts = p.getString('j.tts') ?? '';
    rate = p.getDouble('j.rate') ?? 1;
    attention
      ..words = p.getString('j.wake') ?? '贾维斯,Jarvis'
      ..requireWake = p.getBool('j.require') ?? true
      ..confirmWake = p.getBool('j.confirm') ?? true
      ..filter = p.getBool('j.filter') ?? true
      ..follow = p.getBool('j.follow') ?? true
      ..seconds = p.getInt('j.seconds') ?? 12
      ..min = p.getDouble('j.min') ?? .65
      ..confirmMin = p.getDouble('j.confirmMin') ?? .85;
    d.count = p.getInt('j.count') ?? 4;
    d.length = p.getInt('j.length') ?? 140;
    d.ai.base = p.getString('j.base') ?? '';
    d.ai.model = p.getString('j.model') ?? '';
    d.ai.embedding = p.getString('j.embedding') ?? '';
    d.ai.temperature = p.getDouble('j.temperature') ?? .1;
    try {
      engines = await voice.invokeMapMethod('engines') ?? {};
    } catch (_) {}
    if (!mounted) return;
    ready = true;
    await start();
  }

  Future<void> start() async {
    try {
      final ok = await voice.invokeMethod('start');
      if (!mounted) return;
      if (ok == true) {
        errors = 0;
        setState(() {
          active = true;
          status = '待命';
        });
        listen();
      } else {
        stop('未获得麦克风权限');
      }
    } catch (_) {
      stop('语音不可用，可输入文字');
    }
  }

  Future<void> native(String method, [Map? args]) async {
    try {
      await voice.invokeMethod(method, args);
    } catch (_) {
      if (mounted && method != 'stop') stop('语音服务不可用');
    }
  }

  void stop([String message = '已暂停']) {
    attention.lastReply = null;
    timer?.cancel();
    d.cancel();
    native('stop');
    if (mounted)
      setState(() {
        active = false;
        partial = '';
        speaking = false;
        status = message;
      });
  }

  void listen([int delay = 350]) {
    timer?.cancel();
    timer = Timer(Duration(milliseconds: delay), () {
      if (!mounted || !active || busy || speaking) return;
      setState(() {
        status = attention.requireWake
            ? '待命 · ${attention.names.first}'
            : '自由聆听';
        partial = '';
      });
      native('listen', {'asr': asr});
    });
  }

  Future<void> event(MethodCall call) async {
    if (!mounted || !active) return;
    switch (call.method) {
      case 'stopped':
        stop();
      case 'partial':
        if (!attention.requireWake || attention.wake.hasMatch(call.arguments))
          setState(() => partial = call.arguments);
      case 'spoken':
        if (call.arguments != true) {
          stop('播报失败，请切换语音引擎');
          return;
        }
        attention.lastReply = DateTime.now();
        setState(() => speaking = false);
        listen();
      case 'heard':
        final s = call.arguments['text'] as String;
        final error = call.arguments['error'] as int;
        if (s.trim().isEmpty) {
          if (![0, 6, 7].contains(error) && ++errors >= 3) {
            stop('识别异常 $error，请切换引擎');
            return;
          }
          listen(450 + errors * 700);
        } else {
          errors = 0;
          final q = attention.accept(
            s,
            call.arguments['confidence'] ?? -1.0,
            DateTime.now(),
            pending: d.pending,
          );
          if (q == null) {
            listen();
            return;
          }
          await ask(q);
        }
    }
  }

  Future<void> ask(String s) async {
    s = s.trim();
    if (!ready || busy || s.isEmpty) return;
    if (['停止待命', '退出贾维斯', '停止监听'].contains(s)) {
      stop();
      return;
    }
    input.clear();
    timer?.cancel();
    setState(() {
      busy = true;
      speaking = false;
      partial = '';
      status = '调度中';
      log.insert(0, ('我', s));
    });
    if (active) await native('quiet');
    final timerMs = Stopwatch()..start();
    String reply;
    try {
      d.confirmationPrefix = attention.confirmWake ? attention.names.first : '';
      reply = await d.ask(s);
      if (tts == 'mute') attention.lastReply = DateTime.now();
    } on StateError {
      reply = '主机或会话不明确，请核对名称。';
    } catch (_) {
      d.cancel();
      reply = '未能获取会话，请检查连接。';
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      log.insert(0, (
        'Jarvis  ·  ${timerMs.elapsedMilliseconds} ms${d.ai.degraded ? "  ·  本地回退" : ""}${d.ai.cached==null?"":"  ·  KV ${d.ai.cached} tokens"}',
        reply,
      ));
      if (log.length > 60) log.removeRange(60, log.length);
      speaking = active && tts != 'mute';
      status = speaking
          ? '播报中'
          : active
          ? '待命'
          : '文字模式';
    });
    if (speaking) {
      await native('speak', {'text': reply, 'rate': rate, 'tts': tts});
    } else if (active) {
      listen();
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    voice.setMethodCallHandler(null);
    native('stop');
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
              Text('$label  ${v.toStringAsFixed(1)}'),
              Expanded(
                child: Slider(
                  value: v,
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
                const Text('LiteLLM · 16K', style: TextStyle(fontSize: 17)),
                const Text(
                  '配置后将向该地址发送口述文字及相关对话片段。仅使用可信地址。',
                  style: TextStyle(color: Colors.white60),
                ),
                field('API 地址（含 /v1）', d.ai.base, (v) => d.ai.base = v),
                field('模型', d.ai.model, (v) => d.ai.model = v),
                field(
                  'Embedding 模型（可选）',
                  d.ai.embedding,
                  (v) => d.ai.embedding = v,
                ),
                field(
                  'API Key（仅本次）',
                  d.ai.key,
                  (v) => d.ai.key = v,
                  secret: true,
                ),
                slider(
                  '温度',
                  d.ai.temperature,
                  0,
                  1,
                  10,
                  (v) => d.ai.temperature = v,
                ),
              ],
            ),
          );
        },
      ),
    );
    final p = await SharedPreferences.getInstance();
    for (final e in {
      'asr': asr,
      'tts': tts,
      'base': d.ai.base,
      'model': d.ai.model,
      'embedding': d.ai.embedding,
    }.entries) {
      await p.setString('j.${e.key}', e.value);
    }
    await p.setDouble('j.rate', rate);
    await p.setString('j.wake', attention.words);
    await p.setBool('j.require', attention.requireWake);
    await p.setBool('j.confirm', attention.confirmWake);
    await p.setBool('j.filter', attention.filter);
    await p.setBool('j.follow', attention.follow);
    await p.setInt('j.seconds', attention.seconds);
    await p.setDouble('j.min', attention.min);
    await p.setDouble('j.confirmMin', attention.confirmMin);
    await p.setDouble('j.temperature', d.ai.temperature);
    await p.setInt('j.length', d.length);
    await p.setInt('j.count', d.count);
    if (!mounted) return;
    setState(() {});
    if (resume) await start();
  }

  @override
  Widget build(BuildContext context) {
    final t = d.threads[d.current?.id];
    final source = d.citations[d.current?.id];
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Jarvis'),
        actions: [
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
          child: Column(
            children: [
              Row(
                children: [
                  Icon(
                    active ? Icons.graphic_eq : Icons.mic_off_outlined,
                    color: active ? green : Colors.white54,
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text(status)),
                  Text(
                    d.ai.enabled ? 'LiteLLM 16K' : '本地检索',
                    style: const TextStyle(color: Colors.white54),
                  ),
                ],
              ),
              const Divider(),
              Expanded(
                child: log.isEmpty
                    ? ListView(
                        children: [
                          for (final s in ['运行中的任务', '未读任务', '最近任务', '主机状态'])
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(s),
                              trailing: const Icon(Icons.north_west_rounded),
                              onTap: () => ask(s),
                            ),
                        ],
                      )
                    : ListView.builder(
                        reverse: true,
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
              if (partial.isNotEmpty)
                Text(partial, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (!busy && d.choices.isNotEmpty)
                SizedBox(
                  height: 48,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (int i = 0; i < d.choices.length; i++)
                        TextButton(
                          onPressed: () => ask('第${i + 1}个'),
                          child: Text('${i + 1}  ${d.describe(d.choices[i])}'),
                        ),
                    ],
                  ),
                ),
              if (!busy && source != null)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.format_quote),
                  title: Text(
                    '原文 · 第${source["line"]}行 · 字符偏移 ${source["offset"]}',
                  ),
                  subtitle: Text(
                    source['excerpt'],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => showModalBottomSheet(
                    context: context,
                    useSafeArea: true,
                    builder: (_) {
                      final text = source['excerpt'] as String;
                      final i = source['mark'] as int;
                      return SingleChildScrollView(
                        padding: const EdgeInsets.all(22),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SelectableText(
                              '${d.current!.label}\n${source["itemId"]} · 第${source["line"]}行',
                            ),
                            const Divider(),
                            SelectableText.rich(
                              TextSpan(
                                children: [
                                  TextSpan(text: text.substring(0, i)),
                                  const TextSpan(
                                    text: '▸ ',
                                    style: TextStyle(color: green),
                                  ),
                                  TextSpan(
                                    text: text.substring(i),
                                    style: const TextStyle(color: green),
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
              else if (t != null && !busy && d.current?.kind != 'ChatGPT')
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
                    stop();
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) =>
                            ChatScreen(client: widget.client, thread: t),
                      ),
                    );
                  },
                ),
              Row(
                children: [
                  IconButton.filledTonal(
                    tooltip: active ? '停止待命' : '开始待命',
                    onPressed: busy || !ready
                        ? null
                        : () => active ? stop() : start(),
                    icon: Icon(active ? Icons.pause : Icons.mic),
                  ),
                  Expanded(
                    child: TextField(
                      controller: input,
                      decoration: const InputDecoration(
                        hintText: '询问进度或下达指令',
                        border: InputBorder.none,
                      ),
                      onSubmitted: ask,
                    ),
                  ),
                  IconButton(
                    tooltip: '提交',
                    onPressed: busy ? null : () => ask(input.text),
                    icon: const Icon(Icons.arrow_upward),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
