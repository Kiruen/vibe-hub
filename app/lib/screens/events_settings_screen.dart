import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/codex_client.dart';

class EventsSettingsScreen extends StatefulWidget {
  final CodexClient client;
  const EventsSettingsScreen({super.key, required this.client});

  @override
  State<EventsSettingsScreen> createState() => _EventsSettingsScreenState();
}

class _EventsSettingsScreenState extends State<EventsSettingsScreen> {
  String _selectedHostId = '';
  bool _loading = true;
  bool _saving = false;
  bool _testing = false;
  bool _obscureSecret = true;
  int _loadSeq = 0;
  String? _error;

  Map<String, dynamic> _config = {};
  Map<String, dynamic> _stats = {};
  List<Map<String, dynamic>> _recent = [];
  String _jsonlPath = '';
  String _pollUrl = '';
  String _sseUrl = '';

  final TextEditingController _webhookUrlCtrl = TextEditingController();
  final TextEditingController _webhookSecretCtrl = TextEditingController();

  static const _eventLabels = <String, (String, String)>{
    'user.message': ('用户发送消息', '记录提问原文、附件与项目上下文'),
    'assistant.reply': ('AI 回复完成', '记录完整回复正文、模型档位与近期上下文'),
    'turn.completed': ('轮次执行完成', '每轮对话结束触发，适合汇总归档'),
    'turn.failed': ('轮次执行失败', '记录错误详情，方便告警或排查'),
    'file.changed': ('代码/文件变更', '记录修改的文件路径与增删行数'),
    'thread.created': ('新建或分支对话', '创建新对话或对话分支时触发'),
    'prompt.waiting': ('等待用户审批/输入', 'AI 请求授权或确认时触发'),
  };

  @override
  void initState() {
    super.initState();
    widget.client.addListener(_onClientChanged);
    _autoSelectHostIfNeeded(initial: true);
  }

  void _onClientChanged() {
    if (!mounted) return;
    _autoSelectHostIfNeeded(initial: false);
  }

  void _autoSelectHostIfNeeded({required bool initial}) {
    final hosts = widget.client.hostList;
    if (_selectedHostId.isEmpty && hosts.isNotEmpty) {
      final picked = hosts.firstWhere((h) => h.online, orElse: () => hosts.first).id;
      if (initial) {
        _selectedHostId = picked;
      } else {
        setState(() => _selectedHostId = picked);
      }
      _load(syncControllers: true);
    } else if (initial) {
      _loading = false;
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    widget.client.removeListener(_onClientChanged);
    _webhookUrlCtrl.dispose();
    _webhookSecretCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg, style: const TextStyle(color: Colors.white)),
        backgroundColor: const Color(0xFF262628),
        duration: const Duration(seconds: 2),
      ));
  }

  void _applyState(Map<String, dynamic> res, {bool syncControllers = false}) {
    final cfg = res['config'] is Map
        ? Map<String, dynamic>.from(res['config'] as Map)
        : <String, dynamic>{};
    final st = res['stats'] is Map
        ? Map<String, dynamic>.from(res['stats'] as Map)
        : <String, dynamic>{};
    final rec = ((res['recent'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    setState(() {
      _config = cfg;
      _stats = st;
      _recent = rec;
      _jsonlPath = (res['jsonlPath'] ?? '').toString();
      _pollUrl = (res['pollUrl'] ?? '').toString();
      _sseUrl = (res['sseUrl'] ?? '').toString();
      if (syncControllers) {
        _webhookUrlCtrl.text = (cfg['webhookUrl'] ?? '').toString();
        _webhookSecretCtrl.text = (cfg['webhookSecret'] ?? '').toString();
      }
      _loading = false;
      _error = null;
    });
  }

  Future<void> _load({bool silent = false, bool syncControllers = false}) async {
    final hid = _selectedHostId;
    if (hid.isEmpty) return;
    final seq = ++_loadSeq;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final res = await widget.client.getEventsConfig(hid);
      if (!mounted || seq != _loadSeq || hid != _selectedHostId) return;
      _applyState(res, syncControllers: syncControllers);
    } catch (e) {
      if (!mounted || seq != _loadSeq || hid != _selectedHostId) return;
      if (silent) {
        _toast('刷新失败: ${e.toString().replaceFirst('Exception: ', '')}');
      } else {
        setState(() {
          _loading = false;
          _error = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<bool> _patchConfig(
    Map<String, dynamic> patch, {
    bool syncControllers = false,
  }) async {
    final hid = _selectedHostId;
    if (hid.isEmpty || _saving) return false;
    final seq = ++_loadSeq;
    setState(() => _saving = true);
    try {
      final res = await widget.client.setEventsConfig(hid, patch);
      if (!mounted || seq != _loadSeq || hid != _selectedHostId) {
        if (mounted) setState(() => _saving = false);
        return false;
      }
      _applyState(res, syncControllers: syncControllers);
      setState(() => _saving = false);
      return true;
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        _toast('保存失败: ${e.toString().replaceFirst('Exception: ', '')}');
      }
      return false;
    }
  }

  Future<void> _sendTest() async {
    if (_selectedHostId.isEmpty || _testing) return;
    HapticFeedback.selectionClick();
    setState(() => _testing = true);
    try {
      final res = await widget.client.sendTestEvent(_selectedHostId);
      final wh = res['webhookResult'];
      String msg = '测试事件已写入 JSONL 与实时流';
      if (wh is Map && wh['skipped'] != true) {
        msg += wh['ok'] == true
            ? ' · Webhook 推送成功 (HTTP ${wh['status']})'
            : ' · Webhook 失败 (${wh['error'] ?? wh['status']})';
      }
      _toast(msg);
      await _load(silent: true);
    } catch (e) {
      _toast('测试失败: ${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 6, bottom: 8, top: 18),
      child: Text(
        text,
        style: const TextStyle(
          color: Color(0xFF8E8E93),
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  Widget _card({required List<Widget> children}) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF141417),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFF232328), width: 0.8),
      ),
      child: Column(children: children),
    );
  }

  Widget _copyRow(String title, String value, IconData icon) {
    final hasValue = value.isNotEmpty;
    return ListTile(
      dense: true,
      leading: Icon(icon, color: const Color(0xFF60A5FA), size: 19),
      title: Text(title,
          style: const TextStyle(color: Colors.white, fontSize: 13.5)),
      subtitle: Text(
        hasValue ? value : '—',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
            color: Color(0xFF9CA3AF), fontSize: 11.5, fontFamily: 'monospace'),
      ),
      trailing: hasValue
          ? const Icon(Icons.copy_rounded, color: Color(0xFF9CA3AF), size: 16)
          : null,
      onTap: hasValue
          ? () async {
              HapticFeedback.selectionClick();
              try {
                await Clipboard.setData(ClipboardData(text: value));
                _toast('已复制 $title');
              } catch (e) {
                _toast('复制失败: $e');
              }
            }
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final hosts = widget.client.hostList;
    final enabled = _config['enabled'] == true;
    final jsonlEnabled = _config['jsonlEnabled'] == true;
    final webhookEnabled = _config['webhookEnabled'] == true;
    final eventTypes = _config['eventTypes'] is Map
        ? Map<String, dynamic>.from(_config['eventTypes'] as Map)
        : <String, dynamic>{};

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        surfaceTintColor: Colors.transparent,
        title: const Text(
          '事件总线 · CapClip 联动',
          style: TextStyle(
              color: Colors.white, fontSize: 17, fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            tooltip: '刷新状态',
            onPressed: _loading || _selectedHostId.isEmpty ? null : () => _load(),
            icon: const Icon(Icons.refresh_rounded, color: Color(0xFFA1A1AA)),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
        children: [
          if (hosts.length > 1)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: hosts.map((h) {
                  final sel = h.id == _selectedHostId;
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(
                        '${widget.client.hostShortLabel(h.id)}${h.online ? '' : ' (离线)'}',
                        style: TextStyle(
                          color: sel ? Colors.white : const Color(0xFFA1A1AA),
                          fontSize: 12.5,
                        ),
                      ),
                      selected: sel,
                      selectedColor: const Color(0xFF2563EB),
                      backgroundColor: const Color(0xFF1A1A1F),
                      side: BorderSide.none,
                      onSelected: (_) {
                        if (h.id == _selectedHostId) return;
                        setState(() => _selectedHostId = h.id);
                        _load(syncControllers: true);
                      },
                    ),
                  );
                }).toList(),
              ),
            ),
          if (_selectedHostId.isEmpty && !_loading)
            Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.cloud_off_rounded,
                      color: Color(0xFF71717A), size: 36),
                  const SizedBox(height: 10),
                  const Text(
                    '暂未检测到已连接主机，连接后将自动加载事件配置',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 13.5),
                  ),
                  const SizedBox(height: 14),
                  OutlinedButton.icon(
                    onPressed: () => _autoSelectHostIfNeeded(initial: false),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('重试连接'),
                  ),
                ],
              ),
            )
          else if (_loading)
            const Padding(
              padding: EdgeInsets.all(48),
              child: Center(
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Color(0xFF60A5FA)),
              ),
            )
          else if (_error != null)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '无法读取主机事件配置：$_error',
                    style: const TextStyle(
                        color: Color(0xFFF87171), fontSize: 13.5),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () => _load(syncControllers: true),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF60A5FA),
                      side: const BorderSide(color: Color(0xFF60A5FA)),
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('重试'),
                  ),
                ],
              ),
            )
          else ...[
            _sectionTitle('总控与运行统计'),
            _card(
              children: [
                SwitchListTile(
                  value: enabled,
                  activeColor: const Color(0xFF34D399),
                  title: const Text('启用 AI 对话事件产生',
                      style: TextStyle(color: Colors.white, fontSize: 14.5)),
                  subtitle: const Text(
                    '对话有任何实质性动静时自动产生完整上下文事件，供 CapClip 嗅探与 CapRecord 归档处理',
                    style: TextStyle(color: Color(0xFF71717A), fontSize: 12),
                  ),
                  onChanged: _saving
                      ? null
                      : (v) {
                          HapticFeedback.selectionClick();
                          _patchConfig({'enabled': v});
                        },
                ),
                const Divider(color: Color(0xFF232328), height: 1),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(
                    children: [
                      Expanded(
                          child: _statPill(
                              '累计产生', '${_stats['totalEmitted'] ?? 0}')),
                      Expanded(
                          child: _statPill(
                              'JSONL 落盘', '${_stats['jsonlWritten'] ?? 0}')),
                      Expanded(
                          child: _statPill(
                              'Webhook', '${_stats['webhookSent'] ?? 0}')),
                      Expanded(
                          child: _statPill(
                              'SSE 订阅', '${_stats['sseClients'] ?? 0}')),
                    ],
                  ),
                ),
              ],
            ),
            _sectionTitle('CapClip 嗅探通道（点击即可复制）'),
            _card(
              children: [
                SwitchListTile(
                  value: jsonlEnabled,
                  activeColor: const Color(0xFF60A5FA),
                  title: const Text('写入本地 JSONL 事件流',
                      style: TextStyle(color: Colors.white, fontSize: 14)),
                  subtitle: const Text(
                    '每条事件追加一行完整 JSON，CapClip 可直接监听文件变化',
                    style: TextStyle(color: Color(0xFF71717A), fontSize: 12),
                  ),
                  onChanged: _saving
                      ? null
                      : (v) {
                          HapticFeedback.selectionClick();
                          _patchConfig({'jsonlEnabled': v});
                        },
                ),
                const Divider(color: Color(0xFF232328), height: 1),
                _copyRow('JSONL 文件路径', _jsonlPath, Icons.description_outlined),
                const Divider(color: Color(0xFF232328), height: 1),
                _copyRow('实时 SSE 嗅探流', _sseUrl, Icons.sensors_rounded),
                const Divider(color: Color(0xFF232328), height: 1),
                _copyRow('HTTP 轮询接口', _pollUrl, Icons.http_rounded),
              ],
            ),
            _sectionTitle('Webhook 主动推送（直推 CapClip / CapRecord）'),
            _card(
              children: [
                SwitchListTile(
                  value: webhookEnabled,
                  activeColor: const Color(0xFFA78BFA),
                  title: const Text('启用 HTTP POST 主动推送',
                      style: TextStyle(color: Colors.white, fontSize: 14)),
                  subtitle: Text(
                    (_stats['lastWebhookError'] ?? '').toString().isNotEmpty
                        ? '上次失败：${_stats['lastWebhookError']}'
                        : '每次产生事件自动 POST 完整 JSON 到目标地址',
                    style: TextStyle(
                      color: (_stats['lastWebhookError'] ?? '')
                              .toString()
                              .isNotEmpty
                          ? const Color(0xFFF87171)
                          : const Color(0xFF71717A),
                      fontSize: 12,
                    ),
                  ),
                  onChanged: _saving
                      ? null
                      : (v) {
                          HapticFeedback.selectionClick();
                          _patchConfig({'webhookEnabled': v});
                        },
                ),
                const Divider(color: Color(0xFF232328), height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _webhookUrlCtrl,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontFamily: 'monospace'),
                        decoration: InputDecoration(
                          labelText: 'Webhook URL',
                          labelStyle: const TextStyle(
                              color: Color(0xFF8E8E93), fontSize: 12.5),
                          hintText: 'http://127.0.0.1:xxxx/api/events',
                          hintStyle: const TextStyle(color: Color(0xFF8E8E93)),
                          filled: true,
                          fillColor: const Color(0xFF1C1C20),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _webhookSecretCtrl,
                        obscureText: _obscureSecret,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontFamily: 'monospace'),
                        decoration: InputDecoration(
                          labelText: '可选密钥 (Bearer / X-Hub-Secret)',
                          labelStyle: const TextStyle(
                              color: Color(0xFF8E8E93), fontSize: 12.5),
                          suffixIcon: IconButton(
                            tooltip: _obscureSecret ? '显示密钥' : '隐藏密钥',
                            icon: Icon(
                              _obscureSecret
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              size: 18,
                              color: const Color(0xFF8E8E93),
                            ),
                            onPressed: () => setState(
                                () => _obscureSecret = !_obscureSecret),
                          ),
                          filled: true,
                          fillColor: const Color(0xFF1C1C20),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: ElevatedButton.icon(
                              onPressed: _saving
                                  ? null
                                  : () async {
                                      HapticFeedback.selectionClick();
                                      final url = _webhookUrlCtrl.text.trim();
                                      final secret =
                                          _webhookSecretCtrl.text.trim();
                                      if (url.isNotEmpty) {
                                        final uri = Uri.tryParse(url);
                                        if (uri == null ||
                                            (uri.scheme != 'http' &&
                                                uri.scheme != 'https') ||
                                            uri.host.isEmpty) {
                                          _toast(
                                              'Webhook URL 无效，请输入 http(s):// 地址');
                                          return;
                                        }
                                      }
                                      final ok = await _patchConfig({
                                        'webhookUrl': url,
                                        'webhookSecret': secret,
                                      }, syncControllers: true);
                                      if (ok) _toast('Webhook 配置已保存');
                                    },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF2563EB),
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10)),
                              ),
                              icon: const Icon(Icons.save_rounded, size: 16),
                              label: Text(_saving ? '保存中…' : '保存配置'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _testing ? null : _sendTest,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: const Color(0xFF34D399),
                                side:
                                    const BorderSide(color: Color(0xFF34D399)),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10)),
                              ),
                              icon: const Icon(Icons.bolt_rounded, size: 16),
                              label: Text(_testing ? '发送中…' : '发测试事件'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            _sectionTitle('触发事件类型'),
            _card(
              children: [
                for (final (i, entry) in _eventLabels.entries.indexed) ...[
                  if (i > 0) const Divider(color: Color(0xFF232328), height: 1),
                  SwitchListTile(
                    dense: true,
                    value: eventTypes[entry.key] != false,
                    activeColor: const Color(0xFF60A5FA),
                    title: Text(entry.value.$1,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 13.5)),
                    subtitle: Text(entry.value.$2,
                        style: const TextStyle(
                            color: Color(0xFF71717A), fontSize: 11.5)),
                    onChanged: _saving
                        ? null
                        : (v) {
                            HapticFeedback.selectionClick();
                            _patchConfig({
                              'eventTypes': {entry.key: v},
                            });
                          },
                  ),
                ],
              ],
            ),
            _sectionTitle('最近产生的事件（实时流）'),
            _card(
              children: _recent.isEmpty
                  ? const [
                      Padding(
                        padding: EdgeInsets.all(20),
                        child: Text(
                          '暂无事件，点击上方「发测试事件」或在任意对话发消息即可立即看到',
                          style: TextStyle(
                              color: Color(0xFF71717A), fontSize: 12.5),
                        ),
                      ),
                    ]
                  : [
                      for (int i = 0; i < _recent.length; i++) ...[
                        if (i > 0)
                          const Divider(color: Color(0xFF232328), height: 1),
                        ListTile(
                          dense: true,
                          title: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF1E293B),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  (_recent[i]['type'] ?? '').toString(),
                                  style: const TextStyle(
                                    color: Color(0xFF93C5FD),
                                    fontSize: 10.5,
                                    fontFamily: 'monospace',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  (_recent[i]['threadTitle'] ?? '').toString(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: Colors.white, fontSize: 13),
                                ),
                              ),
                            ],
                          ),
                          subtitle: Text(
                            (_recent[i]['summary'] ?? _recent[i]['text'] ?? '')
                                .toString(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Color(0xFF8E8E93), fontSize: 11.5),
                          ),
                        ),
                      ],
                    ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _statPill(String label, String val) {
    return Column(
      children: [
        Text(val,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w700)),
        const SizedBox(height: 2),
        Text(label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Color(0xFF71717A), fontSize: 11)),
      ],
    );
  }
}
