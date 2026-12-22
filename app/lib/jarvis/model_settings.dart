import 'package:flutter/material.dart';
import 'gateway.dart';
import 'session.dart';

class JarvisModelSettings extends StatefulWidget {
  final JarvisSession session;
  const JarvisModelSettings(this.session, {super.key});
  @override
  State<JarvisModelSettings> createState() => _JarvisModelSettingsState();
}

class _JarvisModelSettingsState extends State<JarvisModelSettings> {
  late final Gateway current = widget.session.d.ai;
  late final base = TextEditingController(text: current.base);
  late final model = TextEditingController(text: current.model);
  late final key = TextEditingController(text: current.key);
  late final embedding = TextEditingController(text: current.embedding);
  late final embeddingBase = TextEditingController(text: current.embeddingBase);
  late final embeddingKey = TextEditingController(text: current.embeddingKey);
  late String provider = current.provider;
  late double temperature = current.temperature, topP = current.topP;
  late int tokens = current.outputTokens,
      contextWindow = current.contextWindow,
      timeout = current.timeoutSeconds;
  late bool remember = current.rememberKey;
  bool testing = false;
  String feedback = '';
  final _form = GlobalKey<FormState>();

  void preset(String value) {
    if (value == provider) return;
    setState(() {
      provider = value;
      key.clear();
      feedback = '';
      switch (value) {
        case 'auto':
          base.clear();
          model.clear();
          embedding.clear();
          embeddingBase.clear();
          embeddingKey.clear();
        case 'ollama':
          base.text = 'http://localhost:11434/v1';
          model.clear();
        case 'deepseek':
          base.text = 'https://api.deepseek.com';
          model.text = 'deepseek-flash';
        default:
          base.clear();
          model.clear();
      }
    });
  }

  void applyTo(Gateway gateway) {
    gateway
      ..provider = provider
      ..base = base.text.trim()
      ..model = model.text.trim()
      ..key = key.text.trim()
      ..embedding = embedding.text.trim()
      ..embeddingBase = embeddingBase.text.trim()
      ..embeddingKey = embeddingKey.text.trim()
      ..temperature = temperature
      ..topP = topP
      ..outputTokens = tokens
      ..contextWindow = contextWindow
      ..timeoutSeconds = timeout
      ..rememberKey = remember;
  }

  Future<void> test({bool list = false}) async {
    if (testing || !_form.currentState!.validate()) return;
    setState(() {
      testing = true;
      feedback = '连接中';
    });
    try {
      final gateway = Gateway();
      applyTo(gateway);
      if (provider == 'auto') {
        if (gateway.base.isEmpty) {
          for (final h in widget.session.d.c.hostList.where((h) => h.online)) {
            try {
              final config = await widget.session.d.c.request(
                h.id,
                'jarvis.config',
                {},
                timeout: const Duration(seconds: 3),
              );
              if (config['base'] is! String) continue;
              gateway.base = config['base'];
              gateway.model = config['model'] ?? '';
              gateway.embedding = config['embedding'] ?? '';
              gateway.proxyBase = gateway.base;
              gateway.proxy = (path, body) => widget.session.d.c.request(
                h.id,
                'jarvis.infer',
                {'path': path, 'body': body},
              );
              break;
            } catch (_) {}
          }
        } else {
          gateway.proxy = current.proxy;
          gateway.proxyBase = current.proxyBase;
        }
      }
      if (list) {
        final values = await gateway.models();
        if (!mounted) return;
        final chosen = await showModalBottomSheet<String>(
          context: context,
          builder: (_) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: values
                  .map(
                    (m) => ListTile(
                      title: Text(m),
                      onTap: () => Navigator.pop(context, m),
                    ),
                  )
                  .toList(),
            ),
          ),
        );
        if (chosen != null) model.text = chosen;
        feedback = '发现 ${values.length} 个模型';
      } else {
        final watch = Stopwatch()..start();
        await gateway.complete(
          'Reply only OK',
          'ping',
          maxTokens: 32,
          randomness: 0,
        );
        feedback = '连接正常 · ${watch.elapsedMilliseconds} ms';
      }
    } catch (_) {
      feedback = '连接失败，请检查地址、模型及密钥';
    } finally {
      if (mounted) setState(() => testing = false);
    }
  }

  Future<void> save() async {
    if (!_form.currentState!.validate()) return;
    applyTo(current);
    if (provider == 'auto') {
      current.proxy = null;
      await widget.session.configureGateway();
    } else {
      current.proxy = null;
    }
    await widget.session.save();
    if (mounted) Navigator.pop(context);
  }

  @override
  void dispose() {
    for (final controller in [
      base,
      model,
      key,
      embedding,
      embeddingBase,
      embeddingKey,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Widget field(
    String label,
    TextEditingController controller, {
    bool secret = false,
    bool required = false,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: TextFormField(
      controller: controller,
      obscureText: secret,
      autocorrect: false,
      decoration: InputDecoration(labelText: label),
      validator: required
          ? (value) => value?.trim().isEmpty != false ? '必填' : null
          : null,
    ),
  );

  Widget slider(
    String label,
    double value,
    double min,
    double max,
    int divisions,
    ValueChanged<double> change,
  ) => Row(
    children: [
      SizedBox(
        width: 116,
        child: Text(
          '$label ${value.toStringAsFixed(2)}',
          style: const TextStyle(fontSize: 13),
        ),
      ),
      Expanded(
        child: Slider(
          min: min,
          max: max,
          value: value.clamp(min, max),
          divisions: divisions,
          onChanged: (v) => setState(() => change(v)),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('LLM 配置'),
      actions: [
        TextButton(onPressed: testing ? null : save, child: const Text('保存')),
      ],
    ),
    body: SafeArea(
      child: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            DropdownButtonFormField<String>(
              value: provider,
              decoration: const InputDecoration(labelText: '接口类型'),
              items: const [
                DropdownMenuItem(
                  value: 'auto',
                  child: Text('自动 · Bridge / LiteLLM'),
                ),
                DropdownMenuItem(value: 'ollama', child: Text('Ollama')),
                DropdownMenuItem(value: 'deepseek', child: Text('DeepSeek')),
                DropdownMenuItem(value: 'custom', child: Text('OpenAI 兼容接口')),
              ],
              onChanged: testing ? null : (v) => preset(v!),
            ),
            field('API 地址', base, required: provider != 'auto'),
            Row(
              children: [
                Expanded(
                  child: field('模型 ID', model, required: provider != 'auto'),
                ),
                IconButton(
                  tooltip: '获取模型列表',
                  onPressed: testing ? null : () => test(list: true),
                  icon: const Icon(Icons.list_alt),
                ),
              ],
            ),
            if (provider != 'auto') ...[
              field('API Key', key, secret: true),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('记住 API Key'),
                value: remember,
                onChanged: (v) => setState(() => remember = v),
              ),
            ],
            const Divider(),
            const Text('Embedding', style: TextStyle(fontSize: 17)),
            field('Embedding 模型（可选）', embedding),
            field('独立 Embedding API 地址（可选）', embeddingBase),
            field('Embedding API Key（本次）', embeddingKey, secret: true),
            const Divider(),
            const Text('推理参数', style: TextStyle(fontSize: 17)),
            slider('温度', temperature, 0, 1, 20, (v) => temperature = v),
            slider('Top P', topP, .05, 1, 19, (v) => topP = v),
            Row(
              children: [
                const Expanded(child: Text('最大回复 Token')),
                DropdownButton<int>(
                  value: tokens,
                  items: [
                    for (final n in [64, 128, 256, 512, 1024, 2048])
                      DropdownMenuItem(value: n, child: Text('$n')),
                  ],
                  onChanged: (v) => setState(() => tokens = v!),
                ),
              ],
            ),
            Row(
              children: [
                const Expanded(child: Text('上下文上限')),
                DropdownButton<int>(
                  value: contextWindow,
                  items: [
                    for (final n in [4096, 8192, 16384, 32768, 65536])
                      DropdownMenuItem(value: n, child: Text('$n')),
                  ],
                  onChanged: (v) => setState(() => contextWindow = v!),
                ),
              ],
            ),
            Row(
              children: [
                const Expanded(child: Text('请求超时')),
                DropdownButton<int>(
                  value: timeout,
                  items: [
                    for (final n in [5, 10, 15, 25, 40, 60, 90])
                      DropdownMenuItem(value: n, child: Text('${n}s')),
                  ],
                  onChanged: (v) => setState(() => timeout = v!),
                ),
              ],
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: testing ? null : () => test(),
              icon: const Icon(Icons.bolt),
              label: const Text('测试连接'),
            ),
            if (feedback.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(feedback),
              ),
          ],
        ),
      ),
    ),
  );
}
