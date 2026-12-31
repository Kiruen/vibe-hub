import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/codex_models.dart';
import '../screens/settings_screen.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';

class ConnectionSheet extends StatefulWidget {
  final CodexClient client;

  const ConnectionSheet({super.key, required this.client});

  @override
  State<ConnectionSheet> createState() => _ConnectionSheetState();
}

class _ConnectionSheetState extends State<ConnectionSheet> {
  bool _showAdvanced = false;
  bool _loadingQuotas = false;
  final Map<String, Map<String, dynamic>> _quotas = {};
  static final _quotaPctRe = RegExp(r'(\d+(?:\.\d+)?)%');
  late final TextEditingController _directCtrl;
  late final TextEditingController _relayCtrl;
  late final TextEditingController _tokenCtrl;

  @override
  void initState() {
    super.initState();
    _directCtrl = TextEditingController(text: widget.client.directUrl);
    _relayCtrl = TextEditingController(text: widget.client.relayUrl);
    _tokenCtrl = TextEditingController(text: widget.client.token);
    for (final h in widget.client.hostList) {
      final cached = widget.client.getCachedHostQuota(h.id);
      if (cached != null) _quotas[h.id] = cached;
    }
    _refreshQuotas(force: false);
  }

  Future<void> _refreshQuotas({bool force = false}) async {
    if (_loadingQuotas) return;
    setState(() => _loadingQuotas = true);
    final hosts = widget.client.hostList.where((h) => h.online).toList();
    await Future.wait(hosts.map((h) async {
      try {
        final q = await widget.client.fetchHostQuota(h.id, force: force);
        if (mounted) {
          setState(() => _quotas[h.id] = q);
        }
      } catch (_) {}
    }));
    if (mounted) setState(() => _loadingQuotas = false);
  }

  static String _fmtInt(int n) {
    final s = n.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return buf.toString();
  }

  static String _fmtChars(int n) {
    if (n >= 100000000) return '${(n / 100000000).toStringAsFixed(2)}亿';
    if (n >= 1000000) return '${(n / 10000).toStringAsFixed(0)}万';
    if (n >= 10000) return '${(n / 10000).toStringAsFixed(1)}万';
    return _fmtInt(n);
  }

  String _formatResetTime(dynamic ts) {
    if (ts is! num || !ts.isFinite || ts <= 0) return '';
    final ms = (ts < 1e12 ? ts * 1000 : ts).toInt();
    final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    final mm = dt.month.toString().padLeft(2, '0');
    final dd = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mi = dt.minute.toString().padLeft(2, '0');
    return '$mm/$dd $hh:$mi 重置';
  }

  Widget _quotaBar(String label, double pct, dynamic resetAt) {
    final color = pct >= 90
        ? const Color(0xFFEF4444)
        : (pct >= 70 ? const Color(0xFFFBBF24) : const Color(0xFF34D399));
    final resetStr = _formatResetTime(resetAt);
    final remStr = (100.0 - pct).clamp(0.0, 100.0).toStringAsFixed(2);
    final usedStr = pct.clamp(0.0, 100.0).toStringAsFixed(2);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(label,
                  style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 11.5)),
              const Spacer(),
              Text(
                '剩 $remStr% (已用 $usedStr%)${resetStr.isNotEmpty ? " · $resetStr" : ""}',
                style: TextStyle(
                  color: color,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (pct / 100.0).clamp(0.0, 1.0),
              minHeight: 5,
              backgroundColor: const Color(0xFF27272A),
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuotasSection(CodexClient c) {
    final onlineHosts = c.hostList.where((h) => h.online).toList();
    if (onlineHosts.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Row(
          children: [
            const Text(
              '各主机 AI 额度',
              style: TextStyle(
                color: Color(0xFF8E8E93),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            TextButton(
              onPressed: _loadingQuotas ? null : () => _refreshQuotas(force: true),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 32),
              ),
              child: Text(
                _loadingQuotas ? '刷新中…' : '刷新额度',
                style: const TextStyle(
                  color: Color(0xFF60A5FA),
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...onlineHosts.map((h) {
          final q = _quotas[h.id];
          final codex = q?['codex'] is Map
              ? Map<String, dynamic>.from(q!['codex'] as Map)
              : null;
          final agy = q?['antigravity'] is Map
              ? Map<String, dynamic>.from(q!['antigravity'] as Map)
              : null;
          final agyLines = ((agy?['lines'] as List?) ?? const [])
              .map((e) => e.toString())
              .toList();
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF1A1A1E),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFF27272A), width: 0.8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: c.hostColor(h.id),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${c.hostShortLabel(h.id)} (${h.name})',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    if (codex != null &&
                        (codex['planType']?.toString().isNotEmpty ?? false))
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: const Color(0xFF27272A),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          codex['planType'].toString().toUpperCase(),
                          style: const TextStyle(
                            color: Color(0xFFA1A1AA),
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
                if (q == null)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text('正在查询额度…',
                        style: TextStyle(color: Color(0xFF71717A), fontSize: 11.5)),
                  )
                else ...[
                  if (codex?['loggedIn'] == true) ...[
                    if (codex?['primaryUsedPct'] is num)
                      _quotaBar(
                        'Codex 5小时窗口',
                        (codex!['primaryUsedPct'] as num).toDouble(),
                        codex['primaryResetAt'],
                      ),
                    if (codex?['secondaryUsedPct'] is num)
                      _quotaBar(
                        'Codex 7天周额度',
                        (codex!['secondaryUsedPct'] as num).toDouble(),
                        codex['secondaryResetAt'],
                      ),
                  ] else
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text('Codex / ChatGPT：未登录 OAuth',
                          style: TextStyle(color: Color(0xFF71717A), fontSize: 11.5)),
                    ),
                  if (agy?['loggedIn'] == true && agyLines.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.only(top: 10, bottom: 2),
                      child: Divider(color: Color(0xFF27272A), height: 1),
                    ),
                    ...agyLines.map((line) {
                      final parts = line.split('\t').map((s) => s.trim()).toList();
                      if (parts.length >= 3) {
                        final rawGroup = parts[0];
                        final rawWin = parts[1];
                        final pctMatch = _quotaPctRe.firstMatch(parts[2]);
                        if (pctMatch != null) {
                          final rem = double.tryParse(pctMatch.group(1)!) ?? 0.0;
                          final used = (100.0 - rem).clamp(0.0, 100.0);
                          final grp = rawGroup.toLowerCase().contains('gemini')
                              ? 'Gemini'
                              : (rawGroup.toLowerCase().contains('claude')
                                  ? 'Claude / GPT'
                                  : rawGroup);
                          final win = rawWin.toLowerCase().contains('five')
                              ? '5小时窗口'
                              : (rawWin.toLowerCase().contains('week')
                                  ? '7天周额度'
                                  : rawWin);
                          int? resetSec;
                          if (parts.length >= 4 && parts[3].isNotEmpty) {
                            final dt = DateTime.tryParse(parts[3]);
                            if (dt != null) {
                              resetSec = dt.millisecondsSinceEpoch ~/ 1000;
                            }
                          }
                          return _quotaBar('$grp $win', used, resetSec);
                        }
                      }
                      return Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          line,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Color(0xFFA1A1AA), fontSize: 11.5),
                        ),
                      );
                    }),
                  ],
                ],
              ],
            ),
          );
        }),
      ],
    );
  }

  @override
  void dispose() {
    _directCtrl.dispose();
    _relayCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  Color _dotColor(ActiveTransport t) {
    switch (t) {
      case ActiveTransport.direct:
        return const Color(0xFF34D399);
      case ActiveTransport.relay:
        return const Color(0xFF60A5FA);
      case ActiveTransport.connecting:
        return const Color(0xFFFBBF24);
      case ActiveTransport.disconnected:
        return const Color(0xFFEF4444);
    }
  }

  String _statusText(CodexClient c) {
    final rtt = c.rttMs != null ? ' · ${c.rttMs}ms' : '';
    switch (c.transport) {
      case ActiveTransport.direct:
        return 'Tailscale 直连$rtt';
      case ActiveTransport.relay:
        return '1.15 中转服务$rtt';
      case ActiveTransport.connecting:
        return '正在连接…';
      case ActiveTransport.disconnected:
        return '未连接';
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.client,
      builder: (context, _) {
        final c = widget.client;
        final bottomInset = MediaQuery.of(context).viewInsets.bottom;

        final sysBottom = MediaQuery.of(context).padding.bottom;
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.88,
          ),
          child: Container(
            decoration: const BoxDecoration(
              color: Color(0xFF141416),
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            ),
            padding: EdgeInsets.fromLTRB(20, 12, 20, 28 + bottomInset + sysBottom),
            child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: const Color(0xFF3A3A3C),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: _dotColor(c.transport),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '连接通道',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _statusText(c),
                            style: const TextStyle(
                              color: Color(0xFFA1A1AA),
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        c.reconnectNow();
                      },
                      style: TextButton.styleFrom(
                        foregroundColor: const Color(0xFFA5B4FC),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                      ),
                      child: const Text('重连'),
                    ),
                    IconButton(
                      tooltip: '完整设置',
                      icon: const Icon(Icons.settings_outlined,
                          color: Color(0xFFA1A1AA), size: 20),
                      onPressed: () {
                        Navigator.pop(context);
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => SettingsScreen(client: c),
                          ),
                        );
                      },
                    ),
                  ],
                ),
                if (c.lastError != null && !c.isConnected) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF2A1417),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      c.lastError!,
                      style: const TextStyle(
                        color: Color(0xFFFCA5A5),
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                const Text(
                  '路由策略',
                  style: TextStyle(
                    color: Color(0xFF8E8E93),
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1F1F23),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      _modeBtn(c, ConnectionMode.auto, '自动降级'),
                      _modeBtn(c, ConnectionMode.direct, '仅直连'),
                      _modeBtn(c, ConnectionMode.relay, '仅中转'),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  '自动模式同时维持多台主机的 Tailscale 直连长连接与 HTTPS 中转兜底，切换主机仅切换视图上下文，绝不断线。',
                  style: TextStyle(color: Color(0xFF71717A), fontSize: 12),
                ),
                const SizedBox(height: 18),
                if (c.hostList.isNotEmpty) ...[
                  const Text(
                    '已连接主机',
                    style: TextStyle(
                      color: Color(0xFF8E8E93),
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...c.hostList.map((h) => Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1C1C1E),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: h.online
                                        ? const Color(0xFF34D399)
                                        : const Color(0xFF636366),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                const Icon(Icons.desktop_windows_rounded,
                                    size: 16, color: Color(0xFFD4D4D8)),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    h.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  h.online ? '在线' : '离线',
                                  style: TextStyle(
                                    color: h.online
                                        ? const Color(0xFF34D399)
                                        : const Color(0xFF71717A),
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Padding(
                              padding: const EdgeInsets.only(left: 18),
                              child: Text(
                                [
                                  '${h.projects.length} 项目',
                                  '${_fmtInt(h.threads.length)} 对话',
                                  if (h.messageCount > 0) '${_fmtInt(h.messageCount)} 句',
                                  if (h.charCount > 0) '${_fmtChars(h.charCount)} 字',
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFFA1A1AA),
                                  fontSize: 12,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                          ],
                        ),
                      )),
                ],
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => setState(() => _showAdvanced = !_showAdvanced),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        const Text(
                          '节点地址与令牌设置',
                          style: TextStyle(
                            color: Color(0xFFA1A1AA),
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const Spacer(),
                        Icon(
                          _showAdvanced
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          color: const Color(0xFF8E8E93),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_showAdvanced) ...[
                  const SizedBox(height: 8),
                  _field('Tailscale 直连地址', _directCtrl),
                  const SizedBox(height: 10),
                  _field('1.15 中转地址', _relayCtrl),
                  const SizedBox(height: 10),
                  _field('访问令牌 (Token)', _tokenCtrl, obscure: true),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () async {
                        HapticFeedback.mediumImpact();
                        await c.updateSettings(
                          newDirectUrl: _directCtrl.text,
                          newRelayUrl: _relayCtrl.text,
                          newToken: _tokenCtrl.text,
                        );
                        if (context.mounted) Navigator.pop(context);
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: const Text(
                        '保存并重连',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
                _buildQuotasSection(c),
                const SizedBox(height: 10),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  activeColor: const Color(0xFFA5B4FC),
                  title: const Text(
                    '精确时间显示（年月日时分秒）',
                    style: TextStyle(color: Colors.white, fontSize: 13.5),
                  ),
                  subtitle: const Text(
                    '关闭时显示简洁相对时间，也可直接点击列表右侧时间切换',
                    style: TextStyle(color: Color(0xFF71717A), fontSize: 11.5),
                  ),
                  value: c.exactTime,
                  onChanged: (v) {
                    HapticFeedback.selectionClick();
                    c.setExactTime(v);
                  },
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  activeColor: const Color(0xFFA5B4FC),
                  title: const Text(
                    '演示模式（虚拟数据）',
                    style: TextStyle(color: Colors.white, fontSize: 13.5),
                  ),
                  subtitle: const Text(
                    '开启后展示虚构主机与对话，方便直接截屏/录屏宣传',
                    style: TextStyle(color: Color(0xFF71717A), fontSize: 11.5),
                  ),
                  value: c.demoMode,
                  onChanged: (v) {
                    HapticFeedback.selectionClick();
                    c.setDemoMode(v);
                  },
                ),
                const SizedBox(height: 8),
                const Text(
                  '配置与元数据备份',
                  style: TextStyle(
                    color: Color(0xFF8E8E93),
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _backupBtn(
                      icon: Icons.cloud_upload_outlined,
                      label: '备份到云端',
                      onTap: () {
                        final ok = c.backupToCloud();
                        _toast(context, ok ? '已一键备份到云端中转服务' : '中转未连接，无法备份');
                      },
                    ),
                    _backupBtn(
                      icon: Icons.cloud_download_outlined,
                      label: '从云端恢复',
                      onTap: () {
                        final ok = c.restoreFromCloud();
                        _toast(context, ok ? '已从云端同步最新配置与标记' : '中转未连接，无法恢复');
                      },
                    ),
                    _backupBtn(
                      icon: Icons.ios_share_rounded,
                      label: '导出配置',
                      onTap: () {
                        final jsonStr = c.exportConfigJson();
                        Clipboard.setData(ClipboardData(text: jsonStr));
                        _toast(context, '配置 JSON 已复制到剪贴板（不含令牌）');
                      },
                    ),
                    _backupBtn(
                      icon: Icons.download_rounded,
                      label: '导入配置',
                      onTap: () => _showImportDialog(context, c),
                    ),
                  ],
                ),
              ],
            ),
          ),
          ),
        );
      },
    );
  }

  void _toast(BuildContext context, String msg) {
    HapticFeedback.lightImpact();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: const TextStyle(color: Colors.white)),
        duration: const Duration(seconds: 2),
        backgroundColor: const Color(0xFF27272E),
      ),
    );
  }

  Widget _backupBtn({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: const Color(0xFF1C1C20),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFF2D2D33), width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: const Color(0xFFA5B4FC)),
            const SizedBox(width: 6),
            Text(
              label,
              style: const TextStyle(color: Color(0xFFE4E4E7), fontSize: 12.5),
            ),
          ],
        ),
      ),
    );
  }

  void _showImportDialog(BuildContext context, CodexClient c) {
    final ctrl = TextEditingController();
    var busy = false;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF18181B),
          title: const Text('导入配置 JSON',
              style: TextStyle(color: Colors.white, fontSize: 16)),
          content: TextField(
            controller: ctrl,
            maxLines: 6,
            style: const TextStyle(
                color: Colors.white, fontSize: 12, fontFamily: 'monospace'),
            decoration: InputDecoration(
              hintText: '粘贴导出的 JSON 配置…',
              hintStyle: const TextStyle(color: Color(0xFF71717A)),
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
              onPressed: busy ? null : () => Navigator.pop(ctx),
              child: const Text('取消', style: TextStyle(color: Color(0xFFA1A1AA))),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: Colors.black,
              ),
              onPressed: busy
                  ? null
                  : () async {
                      setDialogState(() => busy = true);
                      try {
                        await c.importConfigJson(ctrl.text.trim());
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (context.mounted) _toast(context, '配置与元数据已导入并同步');
                      } catch (e) {
                        if (ctx.mounted) setDialogState(() => busy = false);
                        if (context.mounted) {
                          _toast(
                            context,
                            '导入失败: ${e.toString().replaceFirst("Exception: ", "")}',
                          );
                        }
                      }
                    },
              child: Text(busy ? '导入中…' : '导入'),
            ),
          ],
        ),
      ),
    ).whenComplete(ctrl.dispose);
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
            const Duration(milliseconds: 160),
          ),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: selected ? const Color(0xFF343438) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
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

  Widget _field(String label, TextEditingController ctrl,
      {bool obscure = false}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(color: Color(0xFF8E8E93), fontSize: 12)),
        const SizedBox(height: 4),
        TextField(
          controller: ctrl,
          obscureText: obscure,
          style: const TextStyle(color: Colors.white, fontSize: 13),
          decoration: InputDecoration(
            filled: true,
            fillColor: const Color(0xFF1C1C1E),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
