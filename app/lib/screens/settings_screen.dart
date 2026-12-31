import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../jarvis/model_settings.dart';
import '../jarvis/session.dart';
import '../models/codex_models.dart';
import '../services/codex_client.dart';
import '../services/app_updater.dart';
import '../services/eink_mode.dart';
import '../services/floating_ball_service.dart';
import 'eink_desk_dashboard.dart';
import '../widgets/host_backup_card.dart';
import '../widgets/update_dialog.dart';
import 'events_settings_screen.dart';
import 'quick_commands_screen.dart';
import 'stats_screen.dart';

class SettingsScreen extends StatefulWidget {
  final CodexClient client;
  final bool openAi;

  const SettingsScreen({super.key, required this.client, this.openAi = false});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _directUrlsCtrl;
  late final TextEditingController _relayCtrl;
  late final TextEditingController _tokenCtrl;
  late final Future<PackageInfo> _packageInfo = PackageInfo.fromPlatform();
  bool _obscureToken = true;
  bool? _blockAutoCompact;
  bool _autoCompactHookInstalled = false;
  bool _autoCompactLoading = false;
  bool _autoCompactSaving = false;
  bool _savingConnection = false;
  String? _autoCompactHostId;
  String? _autoCompactError;
  bool _autoCheckUpdates = true;
  int _checkIntervalMinutes = AppUpdater.defaultCheckIntervalMinutes;
  bool _checkingUpdate = false;
  int _lastRelayFileMb = 0;
  int? _relayFileMbPreview;

  @override
  void initState() {
    super.initState();
    _directUrlsCtrl = TextEditingController(
      text: widget.client.directUrls.join('\n'),
    );
    _relayCtrl = TextEditingController(text: widget.client.relayUrl);
    _tokenCtrl = TextEditingController(text: widget.client.token);
    _lastRelayFileMb = widget.client.maxRelayFileMb;
    widget.client.addListener(_onClientChanged);
    _loadAutoCompactGuard();
    AppUpdater.isAutoCheckEnabled()
        .then((v) {
          if (mounted) setState(() => _autoCheckUpdates = v);
        })
        .catchError((_) {});
    AppUpdater.getCheckIntervalMinutes()
        .then((v) {
          if (mounted) setState(() => _checkIntervalMinutes = v);
        })
        .catchError((_) {});
  }

  void _onClientChanged() {
    if (!mounted) return;
    if (_autoCompactHostId == null || _autoCompactHostId!.isEmpty) {
      final hid = widget.client.defaultHostId ?? '';
      if (hid.isNotEmpty) {
        _loadAutoCompactGuard(hostIdOverride: hid);
      }
    }
    if (widget.client.maxRelayFileMb != _lastRelayFileMb) {
      _lastRelayFileMb = widget.client.maxRelayFileMb;
      _relayFileMbPreview = null;
    }
  }

  Future<void> _pickCheckIntervalMinutes() async {
    final result = await showDialog<int>(
      context: context,
      builder: (_) => _CheckIntervalDialog(initialMinutes: _checkIntervalMinutes),
    );
    if (result != null && mounted) {
      try {
        await AppUpdater.setCheckIntervalMinutes(result);
        if (!mounted) return;
        setState(() => _checkIntervalMinutes = result);
        _toast('已设为每 $result 分钟检查一次');
      } catch (e) {
        if (mounted) _toast('保存失败：$e');
      }
    }
  }

  static String _formatCount(int n) {
    final s = n.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return buf.toString();
  }

  static String _formatCompactChars(int n) {
    if (n >= 100000000) return '${(n / 100000000).toStringAsFixed(2)}亿';
    if (n >= 1000000) return '${(n / 10000).toStringAsFixed(0)}万';
    if (n >= 10000) return '${(n / 10000).toStringAsFixed(1)}万';
    return _formatCount(n);
  }

  Widget _statChip(String label, String value, Color accent) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF1C1C22),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFF2B2B34), width: 0.8),
        ),
        child: Column(
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                maxLines: 1,
                style: TextStyle(
                  color: accent,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 10.5),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _manualCheckUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final info = await AppUpdater.checkForUpdate(manual: true);
      if (!mounted) return;
      if (info != null) {
        await showUpdateDialog(context, info);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('当前已是最新版本', style: TextStyle(color: Colors.white)),
            backgroundColor: Color(0xFF27272E),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('检查更新失败：$e', style: const TextStyle(color: Color(0xFFFEE2E2))),
          backgroundColor: const Color(0xFF3B1A1F),
        ),
      );
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _loadAutoCompactGuard({String? hostIdOverride}) async {
    final hostId = hostIdOverride ??
        (_autoCompactHostId?.isNotEmpty == true
            ? _autoCompactHostId!
            : (widget.client.defaultHostId ?? ''));
    if (hostId.isEmpty) return;
    setState(() {
      _autoCompactLoading = true;
      _autoCompactError = null;
      _autoCompactHostId = hostId;
    });
    try {
      final res = await widget.client.getCodexAutoCompactGuard(hostId);
      if (!mounted || _autoCompactHostId != hostId) return;
      setState(() {
        _blockAutoCompact = res['blockAutoCompact'] == true;
        _autoCompactHookInstalled = res['hookInstalled'] == true;
        _autoCompactLoading = false;
      });
    } catch (e) {
      if (!mounted || _autoCompactHostId != hostId) return;
      setState(() {
        _autoCompactLoading = false;
        _autoCompactError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _toggleAutoCompactGuard(bool enabled) async {
    final hostId = _autoCompactHostId?.isNotEmpty == true
        ? _autoCompactHostId!
        : (widget.client.defaultHostId ?? '');
    if (hostId.isEmpty || _autoCompactSaving) return;
    setState(() {
      _autoCompactSaving = true;
      _autoCompactError = null;
    });
    try {
      final res = await widget.client.setCodexAutoCompactGuard(hostId, enabled);
      if (!mounted) return;
      setState(() {
        _blockAutoCompact = res['blockAutoCompact'] == true;
        _autoCompactHookInstalled = res['hookInstalled'] == true;
        _autoCompactSaving = false;
      });
      _toast(
        enabled
            ? '已拦截当前主机自动压缩（手动 /compact 仍可用）'
            : '已允许当前主机自动压缩',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _autoCompactSaving = false;
        _autoCompactError = e.toString().replaceFirst('Exception: ', '');
      });
      _toast('切换失败: $_autoCompactError');
    }
  }

  @override
  void dispose() {
    widget.client.removeListener(_onClientChanged);
    _directUrlsCtrl.dispose();
    _relayCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg) {
    HapticFeedback.lightImpact();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: const TextStyle(color: Colors.white)),
        duration: const Duration(seconds: 2),
        backgroundColor: const Color(0xFF27272E),
      ),
    );
  }

  Future<void> _saveConnection() async {
    if (_savingConnection) return;
    final urls = _directUrlsCtrl.text
        .split(RegExp(r'[\n,]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final relay = _relayCtrl.text.trim();
    if (urls.isEmpty && relay.isEmpty) {
      _toast('请至少填写一个直连地址或中转服务地址');
      return;
    }
    setState(() => _savingConnection = true);
    try {
      await widget.client.updateSettings(
        newDirectUrls: urls,
        newRelayUrl: relay,
        newToken: _tokenCtrl.text.trim(),
      );
      if (mounted) _toast('连接配置已保存并重新连接');
    } catch (e) {
      if (mounted) _toast('保存连接配置失败：$e');
    } finally {
      if (mounted) setState(() => _savingConnection = false);
    }
  }

  void _showImportDialog() {
    showDialog<void>(
      context: context,
      builder: (_) => _ImportConfigDialog(
        client: widget.client,
        onImported: () {
          if (!mounted) return;
          _directUrlsCtrl.text = widget.client.directUrls.join('\n');
          _relayCtrl.text = widget.client.relayUrl;
          _toast('配置与元数据已导入并同步云端');
        },
        onError: (msg) {
          if (mounted) _toast('导入失败: $msg');
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.client,
      builder: (context, _) {
        final c = widget.client;
        final onlineHosts = c.hostList.where((h) => h.online).length;
        return DefaultTabController(
          length: 7,
          initialIndex: widget.openAi ? 5 : 0,
          child: Scaffold(
            backgroundColor: Colors.black,
            appBar: AppBar(
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
              title: const Text(
                '设置',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
              centerTitle: true,
              bottom: const TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelColor: Colors.white,
                unselectedLabelColor: Color(0xFF8E8E93),
                indicatorColor: Color(0xFFA5B4FC),
                indicatorSize: TabBarIndicatorSize.label,
                labelPadding: EdgeInsets.symmetric(horizontal: 14),
                labelStyle: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
                dividerColor: Color(0xFF232328),
                tabs: [
                  Tab(text: '连接'),
                  Tab(text: '显示'),
                  Tab(text: '备份'),
                  Tab(text: '文件'),
                  Tab(text: '联动'),
                  Tab(text: 'AI'),
                  Tab(text: '关于'),
                ],
              ),
            ),
            body: TabBarView(
              children: [
                _settingsTab('connection', [
                  _sectionTitle('连接与路由'),
                  _card(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1F1F24),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              _modeBtn(c, ConnectionMode.auto, '自动降级'),
                              _modeBtn(c, ConnectionMode.direct, '仅直连'),
                              _modeBtn(c, ConnectionMode.relay, '仅中转'),
                            ],
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _inputField(
                              'Tailscale 直连主机列表（每行一个地址）',
                              _directUrlsCtrl,
                              maxLines: 3,
                            ),
                            const SizedBox(height: 12),
                            _inputField('HTTPS 中转服务地址', _relayCtrl),
                            const SizedBox(height: 12),
                            _inputField(
                              '访问令牌 (Token)',
                              _tokenCtrl,
                              obscure: _obscureToken,
                              suffix: IconButton(
                                icon: Icon(
                                  _obscureToken
                                      ? Icons.visibility_off_outlined
                                      : Icons.visibility_outlined,
                                  size: 18,
                                  color: const Color(0xFF8E8E93),
                                ),
                                onPressed: () => setState(
                                  () => _obscureToken = !_obscureToken,
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton(
                                onPressed: _savingConnection ? null : _saveConnection,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.white,
                                  foregroundColor: Colors.black,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                child: Text(
                                  _savingConnection ? '正在保存…' : '保存连接配置并重连',
                                  style: const TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ]),
                _settingsTab('display', [
                  _sectionTitle('显示与交互'),
                  _card(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.bolt_rounded,
                            color: Color(0xFFFBBF24), size: 21),
                        title: const Text(
                          '快捷指令管理',
                          style: TextStyle(color: Colors.white, fontSize: 14.5),
                        ),
                        subtitle: const Text(
                          '自定义常用提示词，支持分类、排序与划选/笔记本一键保存',
                          style: TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 12,
                          ),
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded,
                            color: Color(0xFF71717A)),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const QuickCommandsScreen(),
                            ),
                          );
                        },
                      ),
                      const Divider(color: Color(0xFF232328), height: 1),
                      SwitchListTile.adaptive(
                        activeColor: const Color(0xFFA5B4FC),
                        title: const Text(
                          '精确时间显示（年月日时分秒）',
                          style: TextStyle(color: Colors.white, fontSize: 14.5),
                        ),
                        subtitle: const Text(
                          '关闭时显示相对时间，也可直接点击列表时间秒切',
                          style: TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 12,
                          ),
                        ),
                        value: c.exactTime,
                        onChanged: (v) {
                          HapticFeedback.selectionClick();
                          c.setExactTime(v);
                        },
                      ),
                      const Divider(color: Color(0xFF232328), height: 1),
                      SwitchListTile.adaptive(
                        activeColor: const Color(0xFFA5B4FC),
                        title: const Text(
                          '墨水屏模式（仅本机）',
                          style: TextStyle(color: Colors.white, fontSize: 14.5),
                        ),
                        subtitle: const Text(
                          '白底纯黑字、去动画残影、照片反色保护、整页翻页；不同步到其他设备',
                          style: TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 12,
                          ),
                        ),
                        value: c.einkMode,
                        onChanged: (v) {
                          HapticFeedback.selectionClick();
                          c.setEinkMode(v);
                        },
                      ),
                      if (c.einkMode) ...[
                        const Divider(color: Color(0xFF232328), height: 1),
                        SwitchListTile.adaptive(
                          activeColor: const Color(0xFFA5B4FC),
                          title: const Text(
                            '音量键整页翻页',
                            style: TextStyle(color: Colors.white, fontSize: 14.5),
                          ),
                          subtitle: const Text(
                            '在对话列表与聊天页中用音量加/减键零动画整页跳翻',
                            style: TextStyle(
                              color: Color(0xFF71717A),
                              fontSize: 12,
                            ),
                          ),
                          value: c.einkVolumePaging,
                          onChanged: (v) {
                            HapticFeedback.selectionClick();
                            c.setEinkVolumePaging(v);
                          },
                        ),
                        const Divider(color: Color(0xFF232328), height: 1),
                        ListTile(
                          title: const Text(
                            '打开桌边常驻看板',
                            style: TextStyle(color: Colors.white, fontSize: 14.5),
                          ),
                          subtitle: const Text(
                            '大号时钟、电量、在线主机与额度；支持一键切换常亮/2分/10分/30分并覆盖锁屏',
                            style: TextStyle(
                              color: Color(0xFF71717A),
                              fontSize: 12,
                            ),
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            color: Color(0xFF71717A),
                          ),
                          onTap: () {
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    EinkDeskDashboardScreen(client: c),
                              ),
                            );
                          },
                        ),
                      ],
                      const Divider(color: Color(0xFF232328), height: 1),
                      SwitchListTile.adaptive(
                        activeColor: const Color(0xFFA5B4FC),
                        title: const Text(
                          '演示模式（虚拟数据）',
                          style: TextStyle(color: Colors.white, fontSize: 14.5),
                        ),
                        subtitle: const Text(
                          '展示虚构主机与对话，便于宣传截屏/录屏',
                          style: TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 12,
                          ),
                        ),
                        value: c.demoMode,
                        onChanged: (v) {
                          HapticFeedback.selectionClick();
                          c.setDemoMode(v);
                        },
                      ),
                      const Divider(color: Color(0xFF232328), height: 1),
                      ListenableBuilder(
                        listenable: FloatingBallService.of(c),
                        builder: (ctx, _) {
                          final fb = FloatingBallService.of(c);
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SwitchListTile.adaptive(
                                activeColor: const Color(0xFF2DD4BF),
                                title: const Text(
                                  '桌面悬浮球与一级仪表盘',
                                  style: TextStyle(
                                      color: Colors.white, fontSize: 14.5),
                                ),
                                subtitle: Text(
                                  fb.allowed
                                      ? '点击展开主机/对话仪表；长按静止对 Jarvis 说话，松开发送，上滑取消'
                                      : '需授予「显示在其他应用上层」权限后启用',
                                  style: const TextStyle(
                                    color: Color(0xFF71717A),
                                    fontSize: 12,
                                  ),
                                ),
                                value: fb.enabled,
                                onChanged: (v) async {
                                  HapticFeedback.selectionClick();
                                  final ok = await fb.setEnabled(v);
                                  if (!ok && v && ctx.mounted) {
                                    ScaffoldMessenger.of(ctx).showSnackBar(
                                      const SnackBar(
                                        content: Text('请在系统设置中允许 VibeHub 显示悬浮窗，返回后再次开启', style: TextStyle(color: Colors.white)),
                                        backgroundColor: Color(0xFF27272E),
                                      ),
                                    );
                                  }
                                },
                              ),
                              if (!fb.allowed)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: OutlinedButton.icon(
                                      onPressed: () => fb.requestPermission(),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: const Color(0xFF2DD4BF),
                                        side: const BorderSide(color: Color(0xFF2DD4BF)),
                                      ),
                                      icon: const Icon(Icons.layers_rounded, size: 16),
                                      label: const Text('去授权悬浮窗权限'),
                                    ),
                                  ),
                                ),
                              if (fb.allowed) ...[
                                const Divider(color: Color(0xFF232328), height: 1),
                                SwitchListTile.adaptive(
                                  activeColor: const Color(0xFF2DD4BF),
                                  dense: true,
                                  title: const Text(
                                    '长按悬浮球对 Jarvis 说话',
                                    style: TextStyle(color: Colors.white, fontSize: 13.5),
                                  ),
                                  subtitle: const Text(
                                    '静止按住触发外圈进度后说话，松开发送，上滑取消',
                                    style: TextStyle(color: Color(0xFF71717A), fontSize: 11.5),
                                  ),
                                  value: fb.jarvisHoldEnabled,
                                  onChanged: (v) {
                                    HapticFeedback.selectionClick();
                                    fb.updateSettings(jarvisHoldEnabled: v);
                                  },
                                ),
                                if (fb.jarvisHoldEnabled)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            const Text(
                                              '长按触发时长',
                                              style: TextStyle(color: Color(0xFFD4D4D8), fontSize: 12.5),
                                            ),
                                            const Spacer(),
                                            Text(
                                              '${fb.holdActivationMs} ms',
                                              style: const TextStyle(color: Color(0xFF2DD4BF), fontSize: 12.5),
                                            ),
                                          ],
                                        ),
                                        Slider(
                                          value: fb.holdActivationMs.toDouble(),
                                          min: 350,
                                          max: 900,
                                          divisions: 11,
                                          activeColor: const Color(0xFF2DD4BF),
                                          inactiveColor: const Color(0xFF2A2A32),
                                          onChanged: (v) => fb.updateSettings(
                                            holdActivationMs: v.round(),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                SwitchListTile.adaptive(
                                  activeColor: const Color(0xFF2DD4BF),
                                  dense: true,
                                  title: const Text(
                                    '震动反馈',
                                    style: TextStyle(color: Colors.white, fontSize: 13.5),
                                  ),
                                  subtitle: const Text(
                                    '长按外圈出现与触发/取消说话时轻震提醒',
                                    style: TextStyle(color: Color(0xFF71717A), fontSize: 11.5),
                                  ),
                                  value: fb.hapticEnabled,
                                  onChanged: (v) {
                                    HapticFeedback.selectionClick();
                                    fb.updateSettings(hapticEnabled: v);
                                  },
                                ),
                                SwitchListTile.adaptive(
                                  activeColor: const Color(0xFF2DD4BF),
                                  dense: true,
                                  title: const Text(
                                    '拖动后自动贴边',
                                    style: TextStyle(color: Colors.white, fontSize: 13.5),
                                  ),
                                  subtitle: const Text(
                                    '关闭后悬浮球会停留在松手位置',
                                    style: TextStyle(color: Color(0xFF71717A), fontSize: 11.5),
                                  ),
                                  value: fb.edgeSnapEnabled,
                                  onChanged: (v) {
                                    HapticFeedback.selectionClick();
                                    fb.updateSettings(edgeSnapEnabled: v);
                                  },
                                ),
                                const Divider(color: Color(0xFF232328), height: 1),
                                SwitchListTile.adaptive(
                                  activeColor: const Color(0xFF2DD4BF),
                                  dense: true,
                                  title: const Text(
                                    'Jarvis 字幕悬浮窗',
                                    style: TextStyle(color: Colors.white, fontSize: 13.5),
                                  ),
                                  subtitle: const Text(
                                    '显示实时听写、回复与状态，支持自由拖动（可拖出屏幕边界）',
                                    style: TextStyle(color: Color(0xFF71717A), fontSize: 11.5),
                                  ),
                                  value: fb.jarvisWindowEnabled,
                                  onChanged: (v) {
                                    HapticFeedback.selectionClick();
                                    fb.updateSettings(jarvisWindowEnabled: v);
                                  },
                                ),
                                if (fb.jarvisWindowEnabled)
                                  SwitchListTile.adaptive(
                                    activeColor: const Color(0xFF2DD4BF),
                                    dense: true,
                                    title: const Text(
                                      '常驻显示 Jarvis 字幕窗',
                                      style: TextStyle(color: Colors.white, fontSize: 13.5),
                                    ),
                                    subtitle: const Text(
                                      '开启后待命时也保留小窗；关闭则仅在说话/回复时弹出',
                                      style: TextStyle(color: Color(0xFF71717A), fontSize: 11.5),
                                    ),
                                    value: fb.jarvisWindowPinned,
                                    onChanged: (v) {
                                      HapticFeedback.selectionClick();
                                      fb.updateSettings(jarvisWindowPinned: v);
                                    },
                                  ),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          const Text(
                                            '悬浮球大小',
                                            style: TextStyle(color: Color(0xFFD4D4D8), fontSize: 12.5),
                                          ),
                                          const Spacer(),
                                          Text(
                                            '${fb.ballSizeDp} dp',
                                            style: const TextStyle(color: Color(0xFF2DD4BF), fontSize: 12.5),
                                          ),
                                        ],
                                      ),
                                      Slider(
                                        value: fb.ballSizeDp.toDouble(),
                                        min: 48,
                                        max: 76,
                                        divisions: 14,
                                        activeColor: const Color(0xFF2DD4BF),
                                        inactiveColor: const Color(0xFF2A2A32),
                                        onChanged: (v) => fb.updateSettings(
                                          ballSizeDp: v.round(),
                                        ),
                                      ),
                                      Row(
                                        children: [
                                          const Text(
                                            '悬浮球透明度',
                                            style: TextStyle(color: Color(0xFFD4D4D8), fontSize: 12.5),
                                          ),
                                          const Spacer(),
                                          Text(
                                            '${(fb.ballOpacity * 100).round()}%',
                                            style: const TextStyle(color: Color(0xFF2DD4BF), fontSize: 12.5),
                                          ),
                                        ],
                                      ),
                                      Slider(
                                        value: fb.ballOpacity,
                                        min: 0.45,
                                        max: 1.0,
                                        divisions: 11,
                                        activeColor: const Color(0xFF2DD4BF),
                                        inactiveColor: const Color(0xFF2A2A32),
                                        onChanged: (v) => fb.updateSettings(
                                          ballOpacity: double.parse(v.toStringAsFixed(2)),
                                        ),
                                      ),
                                      Row(
                                        children: [
                                          const Text(
                                            '悬浮仪表字体',
                                            style: TextStyle(color: Color(0xFFD4D4D8), fontSize: 12.5),
                                          ),
                                          const Spacer(),
                                          Text(
                                            '${fb.panelFontPercent}%',
                                            style: const TextStyle(color: Color(0xFF2DD4BF), fontSize: 12.5),
                                          ),
                                        ],
                                      ),
                                      Semantics(
                                        label: '悬浮仪表字体',
                                        child: Slider(
                                          value: fb.panelFontPercent.toDouble(),
                                          min: 85,
                                          max: 125,
                                          divisions: 8,
                                          activeColor: const Color(0xFF2DD4BF),
                                          inactiveColor: const Color(0xFF2A2A32),
                                          semanticFormatterCallback: (v) => '${v.round()}%',
                                          onChanged: (v) => fb.updateSettings(panelFontPercent: v.round()),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      if (fb.enabled)
                                        OutlinedButton.icon(
                                          onPressed: () => fb.togglePanel(),
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: const Color(0xFF2DD4BF),
                                            side: const BorderSide(color: Color(0xFF3F3F46)),
                                          ),
                                          icon: const Icon(Icons.dashboard_outlined, size: 16),
                                          label: const Text('展开一级面板'),
                                        ),
                                      OutlinedButton.icon(
                                        onPressed: () {
                                          HapticFeedback.selectionClick();
                                          fb.resetPosition();
                                        },
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: const Color(0xFFD4D4D8),
                                          side: const BorderSide(color: Color(0xFF3F3F46)),
                                        ),
                                        icon: const Icon(Icons.restart_alt_rounded, size: 16),
                                        label: const Text('重置位置'),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _sectionTitle('额度与上下文 Handoff'),
                  _card(
                    children: [
                      SwitchListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                        title: const Text(
                          '后台自动查询额度',
                          style: TextStyle(color: Color(0xFFD4D4D8), fontSize: 13.5),
                        ),
                        subtitle: const Text(
                          '按缓存周期自动更新在线主机额度，打开模型面板即看',
                          style: TextStyle(color: Color(0xFF71717A), fontSize: 11.5),
                        ),
                        value: c.quotaAutoRefresh,
                        activeColor: const Color(0xFF2DD4BF),
                        onChanged: (v) async {
                          HapticFeedback.selectionClick();
                          try {
                            await c.setQuotaAutoRefresh(v);
                            if (mounted) {
                              setState(() {});
                              _toast(v ? '已开启后台自动查询额度' : '已关闭后台自动查询额度');
                            }
                          } catch (e) {
                            if (mounted) _toast('设置失败：$e');
                          }
                        },
                      ),
                      const Divider(color: Color(0xFF232328), height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                const Text(
                                  '额度缓存时间',
                                  style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                                ),
                                for (final entry in const <int, String>{
                                  30: '30秒',
                                  60: '1分钟',
                                  120: '2分钟',
                                  300: '5分钟',
                                  600: '10分钟',
                                }.entries)
                                  ChoiceChip(
                                    label: Text(entry.value, style: const TextStyle(fontSize: 11)),
                                    visualDensity: VisualDensity.compact,
                                    selected: c.quotaCacheSeconds == entry.key,
                                    selectedColor: const Color(0xFF2DD4BF).withValues(alpha: 0.2),
                                    onSelected: (_) async {
                                      HapticFeedback.selectionClick();
                                      try {
                                        await c.setQuotaCacheSeconds(entry.key);
                                        if (mounted) setState(() {});
                                      } catch (e) {
                                        if (mounted) _toast('设置失败：$e');
                                      }
                                    },
                                  ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                const Text(
                                  'Handoff 阈值（Token）',
                                  style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                                ),
                                for (final entry in const <int, String>{
                                  0: '关闭',
                                  60000: '60k',
                                  100000: '100k',
                                  120000: '120k',
                                  160000: '160k',
                                  200000: '200k',
                                }.entries)
                                  ChoiceChip(
                                    label: Text(entry.value, style: const TextStyle(fontSize: 11)),
                                    visualDensity: VisualDensity.compact,
                                    selected: c.contextThresholdTokens == entry.key,
                                    selectedColor: const Color(0xFFF59E0B).withValues(alpha: 0.24),
                                    onSelected: (_) async {
                                      HapticFeedback.selectionClick();
                                      try {
                                        await c.setContextThreshold(tokens: entry.key);
                                        if (mounted) setState(() {});
                                      } catch (e) {
                                        if (mounted) _toast('设置失败：$e');
                                      }
                                    },
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                const Text(
                                  'Handoff 阈值（百分比）',
                                  style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                                ),
                                for (final entry in const <int, String>{
                                  0: '关闭',
                                  50: '50%',
                                  60: '60%',
                                  70: '70%',
                                  80: '80%',
                                  85: '85%',
                                }.entries)
                                  ChoiceChip(
                                    label: Text(entry.value, style: const TextStyle(fontSize: 11)),
                                    visualDensity: VisualDensity.compact,
                                    selected: c.contextThresholdPercent == entry.key,
                                    selectedColor: const Color(0xFFF59E0B).withValues(alpha: 0.24),
                                    onSelected: (_) async {
                                      HapticFeedback.selectionClick();
                                      try {
                                        await c.setContextThreshold(percent: entry.key);
                                        if (mounted) setState(() {});
                                      } catch (e) {
                                        if (mounted) _toast('设置失败：$e');
                                      }
                                    },
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _sectionTitle('独立缩放控制（50%–150% 自由连续调节）'),
                  _card(
                    children: [
                      _scaleControlTile(
                        title: '界面元素（全局 UI）',
                        subtitle: '顶栏、按钮、标签、弹窗与设置页文字（与列表/对话互不叠加）',
                        value: c.uiScale,
                        onChanged: c.setUiScale,
                      ),
                      const Divider(color: Color(0xFF232328), height: 1),
                      _scaleControlTile(
                        title: '对话列表（大厅密度）',
                        subtitle: '调小可一屏查看更多对话条目，同时按比例缩放字体、圆点与行距',
                        value: c.listScale,
                        onChanged: c.setListScale,
                        preview: Container(
                          width: double.infinity,
                          padding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8 * c.listScale,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF101014),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: const Color(0xFF232328),
                              width: 0.7,
                            ),
                          ),
                          child: MediaQuery(
                            data: MediaQuery.of(context).copyWith(
                              textScaler: TextScaler.linear(
                                MediaQuery.textScalerOf(context).scale(1) *
                                    c.listScale,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  '预览：彻底修复 vibe-hub 问题',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                SizedBox(height: 3 * c.listScale),
                                const Text(
                                  '168  Capable  2026-12-26 18:05:37',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Color(0xFF71717A),
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const Divider(color: Color(0xFF232328), height: 1),
                      _scaleControlTile(
                        title: '对话内容（消息与代码）',
                        subtitle: '独立调节聊天区内消息气泡、Markdown 与代码块文字大小',
                        value: c.chatScale,
                        onChanged: c.setChatScale,
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _sectionTitle('自动上下文压缩守卫'),
                  _card(
                    children: [
                      if (c.hostList.length > 1)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final h in c.hostList)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ChoiceChip(
                                      label: Text(
                                        c.hostShortLabel(h.id),
                                        style: const TextStyle(fontSize: 11.5),
                                      ),
                                      visualDensity: VisualDensity.compact,
                                      selected: h.id == (_autoCompactHostId ?? c.defaultHostId),
                                      onSelected: (_) => _loadAutoCompactGuard(hostIdOverride: h.id),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      SwitchListTile.adaptive(
                        activeColor: const Color(0xFFA5B4FC),
                        title: const Text(
                          '拦截自动压缩（PreCompact）',
                          style: TextStyle(color: Colors.white, fontSize: 14.5),
                        ),
                        subtitle: Text(
                          _autoCompactLoading
                              ? '正在读取当前主机状态…'
                              : _autoCompactError != null
                                  ? '读取失败：$_autoCompactError'
                                  : (_autoCompactHostId ?? '').isEmpty
                                      ? '等待主机连接后自动读取'
                                      : _autoCompactHookInstalled
                                          ? '触发自动压缩时停止当前回合；手动 /compact 仍可用'
                                          : '开启后自动安装 PreCompact 守卫（首次需在主机中信任钩子）',
                          style: TextStyle(
                            color: _autoCompactError != null
                                ? const Color(0xFFF87171)
                                : const Color(0xFF71717A),
                            fontSize: 12,
                          ),
                        ),
                        value: _blockAutoCompact ?? false,
                        onChanged: (_autoCompactLoading || _autoCompactSaving || (_autoCompactHostId ?? '').isEmpty)
                            ? null
                            : (v) {
                                HapticFeedback.selectionClick();
                                _toggleAutoCompactGuard(v);
                              },
                      ),
                      if (_autoCompactError != null || (_autoCompactHostId ?? '').isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              onPressed: _autoCompactLoading ? null : () => _loadAutoCompactGuard(),
                              icon: const Icon(Icons.refresh_rounded, size: 15),
                              label: const Text('重试读取', style: TextStyle(fontSize: 12)),
                            ),
                          ),
                        ),
                    ],
                  ),
                ]),
                _settingsTab('backup', [
                  _sectionTitle('云端备份与配置迁移'),
                  _card(
                    children: [
                      ListTile(
                        leading: const Icon(
                          Icons.cloud_upload_outlined,
                          color: Color(0xFF34D399),
                          size: 21,
                        ),
                        title: const Text(
                          '一键备份到云端',
                          style: TextStyle(color: Colors.white, fontSize: 14.5),
                        ),
                        subtitle: const Text(
                          '将所有备注、标签、置顶、未读与别名备份至中转服务',
                          style: TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 12,
                          ),
                        ),
                        onTap: () {
                          final ok = c.backupToCloud();
                          _toast(ok ? '已发送备份请求，请稍候云端确认' : '中转未连接，无法备份');
                        },
                      ),
                      const Divider(color: Color(0xFF232328), height: 1),
                      ListTile(
                        leading: const Icon(
                          Icons.cloud_download_outlined,
                          color: Color(0xFF60A5FA),
                          size: 21,
                        ),
                        title: const Text(
                          '从云端恢复',
                          style: TextStyle(color: Colors.white, fontSize: 14.5),
                        ),
                        subtitle: const Text(
                          '拉取云端最新元数据并同步到本地',
                          style: TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 12,
                          ),
                        ),
                        onTap: () {
                          final ok = c.restoreFromCloud();
                          _toast(ok ? '已发送恢复请求，请稍候云端同步' : '中转未连接，无法恢复');
                        },
                      ),
                      const Divider(color: Color(0xFF232328), height: 1),
                      ListTile(
                        leading: const Icon(
                          Icons.ios_share_rounded,
                          color: Color(0xFFA5B4FC),
                          size: 20,
                        ),
                        title: const Text(
                          '导出配置 JSON',
                          style: TextStyle(color: Colors.white, fontSize: 14.5),
                        ),
                        subtitle: const Text(
                          '复制全部配置与标记到剪贴板（不含访问令牌）',
                          style: TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 12,
                          ),
                        ),
                        onTap: () {
                          Clipboard.setData(
                            ClipboardData(text: c.exportConfigJson()),
                          );
                          _toast('配置 JSON 已复制到剪贴板');
                        },
                      ),
                      const Divider(color: Color(0xFF232328), height: 1),
                      ListTile(
                        leading: const Icon(
                          Icons.download_rounded,
                          color: Color(0xFFFBBF24),
                          size: 21,
                        ),
                        title: const Text(
                          '导入配置 JSON',
                          style: TextStyle(color: Colors.white, fontSize: 14.5),
                        ),
                        subtitle: const Text(
                          '粘贴导出的 JSON 配置快速迁移或恢复',
                          style: TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 12,
                          ),
                        ),
                        onTap: _showImportDialog,
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  _sectionTitle('各端对话热快照备份与恢复'),
                  HostBackupCard(client: widget.client),
                ]),
                _settingsTab('files', [
                  _sectionTitle('跨主机文件透传与缓存'),
                  _card(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(
                                  Icons.swap_horiz_rounded,
                                  color: Color(0xFF60A5FA),
                                  size: 20,
                                ),
                                const SizedBox(width: 10),
                                const Expanded(
                                  child: Text(
                                    '单文件透传上限',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 14.5,
                                    ),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1D3557),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    '${_relayFileMbPreview ?? c.maxRelayFileMb} MB',
                                    style: const TextStyle(
                                      color: Color(0xFF93C5FD),
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              '跨主机 @ 引用图片/音视频/文件或拉取 ChatGPT 附件时的单文件大小上限（超出将自动跳过并注明）',
                              style: TextStyle(
                                color: Color(0xFF71717A),
                                fontSize: 12,
                              ),
                            ),
                            SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                activeTrackColor: const Color(0xFF3B82F6),
                                inactiveTrackColor: const Color(0xFF27272A),
                                thumbColor: const Color(0xFF60A5FA),
                                overlayColor: const Color(
                                  0xFF3B82F6,
                                ).withValues(alpha: 0.18),
                                trackHeight: 3,
                              ),
                              child: Slider(
                                value: (_relayFileMbPreview ?? c.maxRelayFileMb).toDouble().clamp(2, 50),
                                min: 2,
                                max: 50,
                                divisions: 24,
                                label: '${_relayFileMbPreview ?? c.maxRelayFileMb} MB',
                                onChanged: (v) {
                                  setState(() => _relayFileMbPreview = v.round());
                                },
                                onChangeEnd: (v) {
                                  final rounded = v.round();
                                  _lastRelayFileMb = rounded;
                                  setState(() => _relayFileMbPreview = null);
                                  c.setMaxRelayFileMb(rounded);
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Divider(color: Color(0xFF232328), height: 1),
                      ListTile(
                        leading: const Icon(
                          Icons.folder_zip_outlined,
                          color: Color(0xFF34D399),
                          size: 21,
                        ),
                        title: const Text(
                          '管理各主机上下文缓存文件',
                          style: TextStyle(color: Colors.white, fontSize: 14.5),
                        ),
                        subtitle: const Text(
                          '查看或清理各主机上下文缓存目录中落盘的跨主机附件（7 天自动过期）',
                          style: TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 12,
                          ),
                        ),
                        trailing: const Icon(
                          Icons.chevron_right_rounded,
                          color: Color(0xFF71717A),
                        ),
                        onTap: () => _openBundleManagerSheet(c),
                      ),
                    ],
                  ),
                ]),
                _settingsTab('events', [
                  _sectionTitle('事件总线与 CapClip / CapRecord 联动'),
                  _card(
                    children: [
                      ListTile(
                        leading: const Icon(
                          Icons.sensors_rounded,
                          color: Color(0xFFA78BFA),
                          size: 21,
                        ),
                        title: const Text(
                          '事件产生、嗅探与 Webhook 管理',
                          style: TextStyle(color: Colors.white, fontSize: 14.5),
                        ),
                        subtitle: const Text(
                          'AI 对话有实质性动静时自动产生完整上下文事件（JSONL / SSE / Webhook）',
                          style: TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 12,
                          ),
                        ),
                        trailing: const Icon(
                          Icons.chevron_right_rounded,
                          color: Color(0xFF71717A),
                        ),
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => EventsSettingsScreen(client: c),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ]),
                _AiSettingsTab(client: c),
                _settingsTab('about', [
                  _sectionTitle('关于 VibeHub'),
                  _card(
                    children: [
                      InkWell(
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => StatsScreen(client: c),
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Text(
                                    '运行状态',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const Spacer(),
                                  const Text(
                                    '详细统计',
                                    style: TextStyle(
                                      color: Color(0xFF2DD4BF),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  const Icon(
                                    Icons.chevron_right_rounded,
                                    size: 16,
                                    color: Color(0xFF2DD4BF),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  _statChip('主机', '$onlineHosts/${c.hostList.length}', const Color(0xFF34D399)),
                                  const SizedBox(width: 6),
                                  _statChip('项目', _formatCount(c.allHostProjects.length), const Color(0xFF60A5FA)),
                                  const SizedBox(width: 6),
                                  _statChip('对话', _formatCount(c.allThreads.length), const Color(0xFFA5B4FC)),
                                ],
                              ),
                              if (c.totalMessageCount > 0 || c.totalCharCount > 0) ...[
                                const SizedBox(height: 6),
                                Row(
                                  children: [
                                    if (c.totalMessageCount > 0)
                                      _statChip('消息句', _formatCount(c.totalMessageCount), const Color(0xFFFBBF24)),
                                    if (c.totalMessageCount > 0 && c.totalCharCount > 0)
                                      const SizedBox(width: 6),
                                    if (c.totalCharCount > 0)
                                      _statChip('总字数', _formatCompactChars(c.totalCharCount), const Color(0xFF38BDF8)),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const Divider(color: Color(0xFF232328), height: 1),
                      ListTile(
                        title: const Text(
                          '版本',
                          style: TextStyle(color: Colors.white, fontSize: 14.5),
                        ),
                        trailing: FutureBuilder<PackageInfo>(
                          future: _packageInfo,
                          builder: (context, snapshot) {
                            final info = snapshot.data;
                            var label = '读取中…';
                            if (info != null && info.version.isNotEmpty) {
                              final build = info.buildNumber;
                              label = 'VibeHub v${info.version}';
                              if (build.isNotEmpty) label += ' ($build)';
                            } else if (snapshot.connectionState == ConnectionState.done) {
                              label = '暂不可用';
                            }
                            return Text(
                              label,
                              style: const TextStyle(
                                color: Color(0xFF8E8E93),
                                fontSize: 12.5,
                              ),
                            );
                          },
                        ),
                      ),
                      const Divider(color: Color(0xFF232328), height: 1),
                      SwitchListTile.adaptive(
                        activeColor: const Color(0xFF2DD4BF),
                        dense: true,
                        title: const Text(
                          '自动检查更新',
                          style: TextStyle(color: Colors.white, fontSize: 14),
                        ),
                        subtitle: Text(
                          '从 GitHub Releases 检查新版本 APK（每 $_checkIntervalMinutes 分钟最多一次）',
                          style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 11.5),
                        ),
                        value: _autoCheckUpdates,
                        onChanged: (v) async {
                          HapticFeedback.selectionClick();
                          setState(() => _autoCheckUpdates = v);
                          try {
                            await AppUpdater.setAutoCheckEnabled(v);
                          } catch (e) {
                            if (mounted) {
                              setState(() => _autoCheckUpdates = !v);
                              _toast('保存失败：$e');
                            }
                          }
                        },
                      ),
                      if (_autoCheckUpdates)
                        ListTile(
                          dense: true,
                          title: const Text(
                            '检查频率',
                            style: TextStyle(color: Colors.white, fontSize: 14),
                          ),
                          subtitle: const Text(
                            '自定义自动检查更新的间隔时间（分钟）',
                            style: TextStyle(color: Color(0xFF9CA3AF), fontSize: 11.5),
                          ),
                          trailing: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: const Color(0xFF1C1C22),
                              borderRadius: BorderRadius.circular(99),
                              border: Border.all(color: const Color(0xFF2DD4BF).withValues(alpha: 0.45)),
                            ),
                            child: Text(
                              '$_checkIntervalMinutes 分钟',
                              style: const TextStyle(
                                color: Color(0xFF2DD4BF),
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                          onTap: _pickCheckIntervalMinutes,
                        ),
                      ListTile(
                        dense: true,
                        title: const Text(
                          '检查并下载更新',
                          style: TextStyle(color: Colors.white, fontSize: 14),
                        ),
                        subtitle: const Text(
                          '直接下载 GitHub Release APK 并覆盖安装',
                          style: TextStyle(color: Color(0xFF9CA3AF), fontSize: 11.5),
                        ),
                        trailing: _checkingUpdate
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Color(0xFF2DD4BF),
                                ),
                              )
                            : const Icon(
                                Icons.download_rounded,
                                color: Color(0xFF2DD4BF),
                                size: 20,
                              ),
                        onTap: _manualCheckUpdate,
                      ),
                    ],
                  ),
                ]),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _settingsTab(String id, List<Widget> children) => ListView(
    key: PageStorageKey<String>('settings-$id'),
    physics: EinkTheme.scrollPhysicsFor(context),
    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
    children: children,
  );

  Future<void> _openBundleManagerSheet(CodexClient c) async {
    final hosts = c.hostList;
    if (hosts.isEmpty) {
      _toast('暂无可用主机');
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141417),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => _BundleManagerSheet(client: c, onToast: _toast),
    );
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 6, bottom: 8),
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

  Widget _scaleControlTile({
    required String title,
    required String subtitle,
    required double value,
    required ValueChanged<double> onChanged,
    Widget? preview,
  }) {
    final pct = (value * 100).round();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '$title：$pct%',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if ((value - 1.0).abs() >= 0.01)
                TextButton(
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    onChanged(1.0);
                  },
                  child: const Text(
                    '重置 100%',
                    style: TextStyle(color: Color(0xFFA5B4FC), fontSize: 12),
                  ),
                ),
            ],
          ),
          Text(
            subtitle,
            style: const TextStyle(color: Color(0xFF71717A), fontSize: 12),
          ),
          Slider(
            value: value.clamp(0.5, 1.5),
            min: 0.5,
            max: 1.5,
            divisions: 100,
            activeColor: const Color(0xFFA5B4FC),
            inactiveColor: const Color(0xFF27272A),
            label: '$pct%',
            onChanged: onChanged,
          ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [0.65, 0.75, 0.85, 1.0, 1.15, 1.3].map((preset) {
              final selected = (value - preset).abs() < 0.01;
              return ChoiceChip(
                label: Text(
                  '${(preset * 100).round()}%',
                  style: TextStyle(
                    color: selected ? Colors.white : const Color(0xFFA1A1AA),
                    fontSize: 11.5,
                  ),
                ),
                selected: selected,
                selectedColor: const Color(0xFF312E81),
                backgroundColor: const Color(0xFF1C1C20),
                side: BorderSide(
                  color: selected
                      ? const Color(0xFFA5B4FC)
                      : const Color(0xFF2E2E34),
                  width: 0.8,
                ),
                onSelected: (_) {
                  HapticFeedback.selectionClick();
                  onChanged(preset);
                },
              );
            }).toList(),
          ),
          if (preview != null) ...[
            const SizedBox(height: 10),
            preview,
          ],
        ],
      ),
    );
  }

  Widget _modeBtn(CodexClient c, ConnectionMode m, String label) {
    final selected = c.mode == m;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          c.setMode(m);
        },
        child: AnimatedContainer(
          duration: EinkTheme.animDurationFor(
            context,
            const Duration(milliseconds: 150),
          ),
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: selected ? const Color(0xFF34343B) : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              color: selected ? Colors.white : const Color(0xFF8E8E93),
              fontSize: 13,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _inputField(
    String label,
    TextEditingController ctrl, {
    int maxLines = 1,
    bool obscure = false,
    Widget? suffix,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: Color(0xFF8E8E93), fontSize: 12),
        ),
        const SizedBox(height: 5),
        TextField(
          controller: ctrl,
          maxLines: obscure ? 1 : maxLines,
          obscureText: obscure,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontFamily: 'monospace',
          ),
          decoration: InputDecoration(
            filled: true,
            fillColor: const Color(0xFF1C1C20),
            suffixIcon: suffix,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ],
    );
  }
}

class _AiSettingsTab extends StatefulWidget {
  const _AiSettingsTab({required this.client});

  final CodexClient client;

  @override
  State<_AiSettingsTab> createState() => _AiSettingsTabState();
}

class _AiSettingsTabState extends State<_AiSettingsTab> {
  late final _session = JarvisSession.of(widget.client);
  late final _ready = _session.loadGatewaySettings();

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
        future: _ready,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return const Center(child: Text('读取 AI 接口配置失败'));
          }
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          return JarvisModelSettings(_session, embedded: true);
        },
      );
}

class _CheckIntervalDialog extends StatefulWidget {
  final int initialMinutes;
  const _CheckIntervalDialog({required this.initialMinutes});

  @override
  State<_CheckIntervalDialog> createState() => _CheckIntervalDialogState();
}

class _CheckIntervalDialogState extends State<_CheckIntervalDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: '${widget.initialMinutes}');
  String? _errorText;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final parsed = int.tryParse(_ctrl.text.trim());
    if (parsed == null || parsed < 1 || parsed > 10080) {
      setState(() => _errorText = '请输入 1 至 10080 之间的整数');
      return;
    }
    Navigator.of(context).pop(parsed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('自定义检查频率'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '输入自动检查 GitHub Releases 更新的间隔（分钟，1 - 10080）：',
            style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12.5),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _ctrl,
            keyboardType: TextInputType.number,
            autofocus: true,
            style: const TextStyle(color: Colors.white, fontSize: 15),
            onChanged: (_) {
              if (_errorText != null) setState(() => _errorText = null);
            },
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              suffixText: '分钟',
              suffixStyle: const TextStyle(color: Color(0xFFA1A1AA)),
              errorText: _errorText,
              filled: true,
              fillColor: const Color(0xFF23232A),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFF3F3F46)),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [30, 60, 120, 240, 720]
                .map(
                  (m) => ActionChip(
                    label: Text('$m 分钟',
                        style: const TextStyle(color: Colors.white, fontSize: 11.5)),
                    backgroundColor: widget.initialMinutes == m
                        ? const Color(0xFF134E4A)
                        : const Color(0xFF23232A),
                    side: BorderSide(
                      color: widget.initialMinutes == m
                          ? const Color(0xFF2DD4BF)
                          : const Color(0xFF3F3F46),
                    ),
                    onPressed: () => Navigator.of(context).pop(m),
                  ),
                )
                .toList(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消', style: TextStyle(color: Color(0xFFA1A1AA))),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF2DD4BF),
            foregroundColor: const Color(0xFF0A1414),
          ),
          onPressed: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _ImportConfigDialog extends StatefulWidget {
  final CodexClient client;
  final VoidCallback onImported;
  final ValueChanged<String> onError;

  const _ImportConfigDialog({
    required this.client,
    required this.onImported,
    required this.onError,
  });

  @override
  State<_ImportConfigDialog> createState() => _ImportConfigDialogState();
}

class _ImportConfigDialogState extends State<_ImportConfigDialog> {
  final _ctrl = TextEditingController();
  bool _importing = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_importing) return;
    setState(() => _importing = true);
    try {
      await widget.client.importConfigJson(_ctrl.text.trim());
      if (mounted) Navigator.pop(context);
      widget.onImported();
    } catch (e) {
      if (mounted) setState(() => _importing = false);
      widget.onError(e.toString().replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: const Color(0xFF18181B),
      title: const Text(
        '导入配置 JSON',
        style: TextStyle(color: Colors.white, fontSize: 16),
      ),
      content: TextField(
        controller: _ctrl,
        maxLines: 7,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontFamily: 'monospace',
        ),
        decoration: InputDecoration(
          hintText: '粘贴导出的 JSON 配置…',
          hintStyle: const TextStyle(color: Color(0xFF8E8E93)),
          filled: true,
          fillColor: const Color(0xFF111114),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide.none,
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _importing ? null : () => Navigator.pop(context),
          child: const Text('取消', style: TextStyle(color: Color(0xFFA1A1AA))),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.white,
            foregroundColor: Colors.black,
          ),
          onPressed: _importing ? null : _submit,
          child: Text(_importing ? '导入中…' : '导入'),
        ),
      ],
    );
  }
}

class _BundleManagerSheet extends StatefulWidget {
  final CodexClient client;
  final ValueChanged<String> onToast;

  const _BundleManagerSheet({required this.client, required this.onToast});

  @override
  State<_BundleManagerSheet> createState() => _BundleManagerSheetState();
}

class _BundleManagerSheetState extends State<_BundleManagerSheet> {
  late String _selectedHostId;
  bool _loading = true;
  bool _busy = false;
  int _loadSeq = 0;
  String? _errorText;
  String _baseDir = '';
  int _totalBytes = 0;
  List<Map<String, dynamic>> _bundles = const [];

  @override
  void initState() {
    super.initState();
    final hosts = widget.client.hostList;
    _selectedHostId = hosts
        .firstWhere((h) => h.online, orElse: () => hosts.first)
        .id;
    _loadBundles(_selectedHostId);
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  String _formatTime(int ms) {
    if (ms <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.month}-${dt.day} ${two(dt.hour)}:${two(dt.minute)}';
  }

  Future<void> _loadBundles(String hid) async {
    final seq = ++_loadSeq;
    setState(() {
      _loading = true;
      _errorText = null;
    });
    try {
      final res = await widget.client.listHostBundles(hid);
      if (!mounted || seq != _loadSeq || hid != _selectedHostId) return;
      final rawList = (res['bundles'] as List?) ?? const [];
      setState(() {
        _baseDir = (res['baseDir'] ?? '').toString();
        _totalBytes = (res['totalBytes'] as num?)?.toInt() ?? 0;
        _bundles = rawList
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq || hid != _selectedHostId) return;
      setState(() {
        _loading = false;
        _errorText = '$e';
      });
    }
  }

  Future<void> _confirmClearAll() async {
    if (_busy) return;
    final hid = _selectedHostId;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C20),
        title: const Text('清空全部缓存？',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: Text(
          '将删除该主机上全部 ${_bundles.length} 个上下文目录（共 ${_formatBytes(_totalBytes)}）。不影响原聊天记录。',
          style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 13.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dCtx, true),
            child: const Text('全部清空',
                style: TextStyle(color: Color(0xFFF87171))),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await widget.client.deleteHostBundle(hid, all: true);
      if (!mounted) return;
      widget.onToast('已清空该主机上下文缓存');
      await _loadBundles(hid);
    } catch (e) {
      if (mounted) widget.onToast('清空失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmDeleteOne(String id) async {
    if (_busy) return;
    final hid = _selectedHostId;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C20),
        title: const Text('删除此缓存？',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: Text(
          '将删除缓存目录 $id，不影响原聊天记录。',
          style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 13.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dCtx, true),
            child:
                const Text('删除', style: TextStyle(color: Color(0xFFF87171))),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await widget.client.deleteHostBundle(hid, id: id);
      if (!mounted) return;
      widget.onToast('已删除 $id');
      await _loadBundles(hid);
    } catch (e) {
      if (mounted) widget.onToast('删除失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.client;
    final hosts = c.hostList;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.82,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: const Color(0xFF3F3F46),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 14, 8),
              child: Row(
                children: [
                  const Icon(Icons.folder_zip_outlined,
                      color: Color(0xFF34D399), size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '上下文缓存文件管理',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (_bundles.isNotEmpty && !_loading)
                    TextButton.icon(
                      onPressed: _busy ? null : _confirmClearAll,
                      icon: const Icon(Icons.delete_sweep_outlined,
                          size: 16, color: Color(0xFFF87171)),
                      label: const Text('清空全部',
                          style: TextStyle(
                              color: Color(0xFFF87171), fontSize: 12.5)),
                    ),
                  IconButton(
                    onPressed: (_loading || _busy)
                        ? null
                        : () => _loadBundles(_selectedHostId),
                    icon: const Icon(Icons.refresh_rounded,
                        color: Color(0xFFA1A1AA), size: 19),
                    tooltip: '刷新',
                  ),
                ],
              ),
            ),
            if (hosts.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: hosts.map((h) {
                      final sel = h.id == _selectedHostId;
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(
                            '${c.hostShortLabel(h.id)}${h.online ? '' : ' (离线)'}',
                            style: TextStyle(
                              color: sel
                                  ? Colors.white
                                  : const Color(0xFFA1A1AA),
                              fontSize: 12.5,
                            ),
                          ),
                          selected: sel,
                          selectedColor: const Color(0xFF2563EB),
                          backgroundColor: const Color(0xFF1F1F24),
                          side: BorderSide.none,
                          onSelected: (_) {
                            setState(() => _selectedHostId = h.id);
                            _loadBundles(h.id);
                          },
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _baseDir.isEmpty ? '主机上下文缓存目录' : _baseDir,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF71717A),
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${_bundles.length} 项 · ${_formatBytes(_totalBytes)}',
                    style: const TextStyle(
                      color: Color(0xFF93C5FD),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(color: Color(0xFF232328), height: 1),
            Flexible(
              child: _loading
                  ? const Padding(
                      padding: EdgeInsets.all(36),
                      child: Center(
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFF60A5FA),
                        ),
                      ),
                    )
                  : _errorText != null
                      ? Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            '读取失败：$_errorText',
                            style: const TextStyle(
                              color: Color(0xFFF87171),
                              fontSize: 13,
                            ),
                          ),
                        )
                      : _bundles.isEmpty
                          ? const Padding(
                              padding: EdgeInsets.all(36),
                              child: Text(
                                '当前主机暂无落盘的上下文缓存文件',
                                style: TextStyle(
                                  color: Color(0xFF71717A),
                                  fontSize: 13.5,
                                ),
                              ),
                            )
                          : ListView.separated(
                              shrinkWrap: true,
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              itemCount: _bundles.length,
                              separatorBuilder: (_, __) => const Divider(
                                color: Color(0xFF232328),
                                height: 1,
                              ),
                              itemBuilder: (_, idx) {
                                final b = _bundles[idx];
                                final id = (b['id'] ?? '').toString();
                                final bytes =
                                    (b['totalBytes'] as num?)?.toInt() ?? 0;
                                final fileCount =
                                    (b['fileCount'] as num?)?.toInt() ?? 0;
                                final updatedAt =
                                    (b['updatedAt'] as num?)?.toInt() ?? 0;
                                final files =
                                    ((b['files'] as List?) ?? const [])
                                        .map((e) => e.toString())
                                        .toList();
                                return ListTile(
                                  dense: true,
                                  title: Text(
                                    id,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  subtitle: Text(
                                    '$fileCount 个文件 · ${_formatBytes(bytes)} · ${_formatTime(updatedAt)}'
                                    '${files.isNotEmpty ? '\n${files.take(4).join(', ')}${files.length > 4 ? ' …' : ''}' : ''}',
                                    style: const TextStyle(
                                      color: Color(0xFF8E8E93),
                                      fontSize: 11.5,
                                    ),
                                  ),
                                  trailing: IconButton(
                                    icon: const Icon(
                                      Icons.delete_outline_rounded,
                                      color: Color(0xFFF87171),
                                      size: 19,
                                    ),
                                    tooltip: '删除此缓存',
                                    onPressed: _busy
                                        ? null
                                        : () => _confirmDeleteOne(id),
                                  ),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
    );
  }
}
