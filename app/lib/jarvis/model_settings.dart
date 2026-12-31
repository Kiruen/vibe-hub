import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'gateway.dart';
import 'session.dart';

class JarvisModelSettings extends StatefulWidget {
  final JarvisSession session;
  final bool embedded;
  const JarvisModelSettings(this.session, {super.key, this.embedded = false});
  @override
  State<JarvisModelSettings> createState() => _JarvisModelSettingsState();
}

class _JarvisModelSettingsState extends State<JarvisModelSettings>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => widget.embedded;

  Gateway get current => widget.session.d.ai;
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
  bool testing = false, saving = false, listing = false;
  final _drafts = <String, Gateway>{};
  final _revealed = <TextEditingController>{};
  String feedback = '';
  final _form = GlobalKey<FormState>();

  void preset(String value) {
    if (value == provider) return;
    final draft = Gateway();
    applyTo(draft);
    _drafts[provider] = draft;
    final next =
        _drafts[value] ??
        (value == 'custom' && provider == 'auto'
            ? (Gateway()
                ..base = draft.base
                ..model = draft.model
                ..embedding = draft.embedding)
            : null);
    setState(() {
      provider = value;
      _revealed.clear();
      feedback = '';
      base.text =
          next?.base ??
          switch (value) {
            'ollama' => 'http://localhost:11434/v1',
            'deepseek' => 'https://api.deepseek.com',
            _ => '',
          };
      model.text = next?.model ?? (value == 'deepseek' ? 'deepseek-flash' : '');
      key.text = next?.key ?? '';
      remember = next?.rememberKey ?? false;
      embedding.text = next?.embedding ?? '';
      embeddingBase.text = next?.embeddingBase ?? '';
      embeddingKey.text = next?.embeddingKey ?? '';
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

  bool validate({bool list = false}) {
    if (testing || saving) return false;
    FocusScope.of(context).unfocus();
    listing = list;
    final invalid = _form.currentState!.validateGranularly();
    if (invalid.isEmpty) return true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && invalid.first.mounted) {
        Scrollable.ensureVisible(invalid.first.context, alignment: .25);
      }
    });
    return false;
  }

  Future<void> test({bool list = false}) async {
    if (!validate(list: list)) return;
    setState(() {
      testing = true;
      feedback = '连接中';
    });
    try {
      final gateway = Gateway();
      applyTo(gateway);
      if (provider == 'auto') {
        if (gateway.base.isEmpty || current.proxy == null) {
          for (final h in widget.session.d.c.hostList.where((h) => h.online)) {
            try {
              final config = await widget.session.d.c.request(
                h.id,
                'jarvis.config',
                {},
                timeout: const Duration(seconds: 3),
              );
              if (!mounted) return;
              if (config['base'] is! String || config['model'] is! String) {
                continue;
              }
              gateway.base = config['base'] as String;
              gateway.model = config['model'] as String;
              gateway.embedding = config['embedding'] is String
                  ? config['embedding'] as String
                  : '';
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
        if (gateway.proxy == null || !gateway.enabled) {
          feedback = '没有可用的 Bridge 模型';
          return;
        }
      }
      if (list) {
        final values =
            (await gateway.models())
                .where((id) => id.isNotEmpty && id != 'null')
                .toSet()
                .toList()
              ..sort();
        if (!mounted) return;
        if (values.isEmpty) {
          feedback = '接口未返回模型';
          return;
        }
        var filter = '';
        final chosen = await showModalBottomSheet<String>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          builder: (ctx) => Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(ctx).bottom,
            ),
            child: FractionallySizedBox(
              heightFactor: .8,
              child: StatefulBuilder(
                builder: (ctx, update) {
                  final matches = values
                      .where((id) => id.toLowerCase().contains(filter))
                      .toList();
                  return SafeArea(
                    child: Column(
                      children: [
                        TextField(
                          decoration: const InputDecoration(
                            prefixIcon: Icon(Icons.search),
                            hintText: '搜索模型',
                          ),
                          onChanged: (s) =>
                              update(() => filter = s.trim().toLowerCase()),
                        ),
                        Expanded(
                          child: matches.isEmpty
                              ? const Center(child: Text('没有匹配的模型'))
                              : ListView.builder(
                                  keyboardDismissBehavior:
                                      ScrollViewKeyboardDismissBehavior.onDrag,
                                  itemCount: matches.length,
                                  itemBuilder: (_, i) => ListTile(
                                    title: Text(matches[i]),
                                    selected: model.text == matches[i],
                                    onTap: () => Navigator.pop(ctx, matches[i]),
                                  ),
                                ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        );
        if (!mounted) return;
        if (chosen != null) model.text = chosen;
        feedback = '发现 ${values.length} 个模型';
      } else {
        final watch = Stopwatch()..start();
        final response = await gateway.complete(
          'Reply only OK',
          'ping',
          maxTokens: 32,
          randomness: 0,
        );
        feedback = response.isEmpty
            ? '连接成功，模型返回为空'
            : '连接正常 · ${watch.elapsedMilliseconds} ms';
      }
    } on TimeoutException {
      feedback = '请求超时，请检查网络或调整请求超时';
    } on SocketException {
      feedback = '无法连接服务器，请检查网络和地址';
    } on HttpException catch (e) {
      feedback = switch (e.message) {
        'HTTP 401' || 'HTTP 403' => '鉴权失败，请检查密钥和权限',
        'HTTP 404' => '接口或模型不存在，请检查地址和模型 ID',
        'HTTP 429' => '请求受限，请稍后重试',
        _ => '服务器返回错误，请检查接口配置',
      };
    } catch (_) {
      feedback = '连接失败，请检查地址、模型及密钥';
    } finally {
      if (mounted) setState(() => testing = false);
    }
  }

  Future<void> save() async {
    if (!validate()) return;
    setState(() => saving = true);
    final previous = current.copy();
    try {
      applyTo(current);
      current.proxy = null;
      if (provider == 'auto') {
        current.base = current.model = current.embedding = '';
        await widget.session.configureGateway();
      }
      await widget.session.saveGatewaySettings();
      if (mounted) {
        if (widget.embedded) {
          setState(() => saving = false);
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('AI 接口配置已保存')));
        } else {
          Navigator.pop(context);
        }
      }
    } catch (_) {
      current
        ..proxy = previous.proxy
        ..proxyBase = previous.proxyBase
        ..base = previous.base
        ..model = previous.model
        ..key = previous.key
        ..embedding = previous.embedding
        ..provider = previous.provider
        ..embeddingBase = previous.embeddingBase
        ..embeddingKey = previous.embeddingKey
        ..topP = previous.topP
        ..outputTokens = previous.outputTokens
        ..timeoutSeconds = previous.timeoutSeconds
        ..contextWindow = previous.contextWindow
        ..rememberKey = previous.rememberKey
        ..temperature = previous.temperature;
      if (mounted) {
        setState(() => saving = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('配置保存失败，请重试')));
      }
    }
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

  String? validateField(TextEditingController controller, String text) {
    if (provider == 'auto' || (listing && controller != base)) return null;
    if ((controller == base || controller == model) && text.isEmpty) {
      return '必填';
    }
    if (controller == embeddingBase &&
        text.isEmpty &&
        embeddingKey.text.trim().isNotEmpty) {
      return '请填写独立 Embedding 地址';
    }
    if (controller == embedding &&
        text.isEmpty &&
        embeddingBase.text.trim().isNotEmpty) {
      return '请填写 Embedding 模型';
    }
    if (text.isNotEmpty &&
        (controller == base || controller == embeddingBase)) {
      final uri = Uri.tryParse(text);
      if (uri == null ||
          !['http', 'https'].contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          RegExp(r'\s').hasMatch(text) ||
          uri.port > 65535 ||
          uri.port == 0) {
        return '请填写有效的 HTTP 或 HTTPS 地址';
      }
      if (RegExp(
        r'/(chat/completions|models|embeddings)/?$',
      ).hasMatch(uri.path)) {
        return '请填写 API 根地址，例如 https://host/v1';
      }
    }
    return null;
  }

  Widget field(
    String label,
    TextEditingController controller, {
    bool secret = false,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: TextFormField(
      controller: controller,
      key: ValueKey(controller),
      readOnly: testing || saving,
      obscureText: secret && !_revealed.contains(controller),
      enableSuggestions: false,
      keyboardType: (controller == base || controller == embeddingBase)
          ? TextInputType.url
          : TextInputType.text,
      autocorrect: false,
      decoration: InputDecoration(
        labelText: label,
        errorMaxLines: 2,
        suffixIcon: !secret
            ? null
            : IconButton(
                tooltip: _revealed.contains(controller) ? '隐藏密钥' : '显示密钥',
                icon: Icon(
                  _revealed.contains(controller)
                      ? Icons.visibility_off
                      : Icons.visibility,
                ),
                onPressed: () => setState(() {
                  if (!_revealed.remove(controller)) _revealed.add(controller);
                }),
              ),
      ),
      validator: (value) => validateField(controller, value?.trim() ?? ''),
      onChanged: (_) {
        if (provider == 'auto') {
          // An edited endpoint must not be sent through the Bridge's fixed
          // model allowlist, or inherit credentials for a different host.
          _drafts['auto'] = current.copy();
          setState(() {
            provider = 'custom';
            key.clear();
            embeddingKey.clear();
            embeddingBase.clear();
            remember = false;
            feedback = '';
          });
        } else if (feedback.isNotEmpty) {
          setState(() => feedback = '');
        }
      },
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
  Widget build(BuildContext context) {
    super.build(context);
    final saveButton = TextButton(
      onPressed: testing || saving ? null : save,
      child: Text(saving ? '保存中' : '保存'),
    );
    final form = SafeArea(
      child: Form(
        key: _form,
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: AbsorbPointer(
            absorbing: saving,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  value: provider,
                  decoration: const InputDecoration(labelText: '接口类型'),
                  items: const [
                    DropdownMenuItem(
                      value: 'auto',
                      child: Text('自动 · Bridge / LiteLLM'),
                    ),
                    DropdownMenuItem(value: 'ollama', child: Text('Ollama')),
                    DropdownMenuItem(
                      value: 'deepseek',
                      child: Text('DeepSeek'),
                    ),
                    DropdownMenuItem(
                      value: 'custom',
                      child: Text('OpenAI 兼容接口'),
                    ),
                  ],
                  onChanged: testing ? null : (v) => preset(v!),
                ),
                field('API 地址', base),
                Row(
                  children: [
                    Expanded(child: field('模型 ID', model)),
                    if (provider != 'auto')
                      IconButton(
                        tooltip: '获取模型列表',
                        onPressed: testing ? null : () => test(list: true),
                        icon: const Icon(Icons.list_alt),
                      ),
                  ],
                ),
                if (feedback.isNotEmpty && listing) Text(feedback),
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
                if (provider != 'auto') ...[
                  field('独立 Embedding API 地址（可选）', embeddingBase),
                  field('Embedding API Key（仅本次会话）', embeddingKey, secret: true),
                ],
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
                        for (final n in ({
                          64,
                          128,
                          256,
                          512,
                          1024,
                          2048,
                          tokens,
                        }.toList()..sort()))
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
                        for (final n in ({
                          4096,
                          8192,
                          16384,
                          32768,
                          65536,
                          contextWindow,
                        }.toList()..sort()))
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
                        for (final n in ({
                          5,
                          10,
                          15,
                          25,
                          40,
                          60,
                          90,
                          timeout,
                        }.toList()..sort()))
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
                if (feedback.isNotEmpty && !listing)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(feedback),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return PopScope(
      canPop: !saving,
      child: widget.embedded
          ? Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 2, 8, 0),
                  child: Row(
                    children: [
                      const Expanded(child: Text('Jarvis 与智能分类共用此接口')),
                      saveButton,
                    ],
                  ),
                ),
                Expanded(child: form),
              ],
            )
          : Scaffold(
              appBar: AppBar(
                title: const Text('LLM 配置'),
                actions: [saveButton],
              ),
              body: form,
            ),
    );
  }
}
