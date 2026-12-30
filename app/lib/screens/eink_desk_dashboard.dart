import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/codex_models.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';

/// High-contrast E-ink desk dashboard designed to stay open beside the keyboard
/// without dropping back to the stock lock screen.
///
/// Styled in dark-palette tokens so [EinkTheme.outerFilter] renders it as a
/// crisp pure-white canvas with pure-black typography and zero ghosting.
class EinkDeskDashboardScreen extends StatefulWidget {
  final CodexClient client;

  const EinkDeskDashboardScreen({super.key, required this.client});

  @override
  State<EinkDeskDashboardScreen> createState() =>
      _EinkDeskDashboardScreenState();
}

class _EinkDeskDashboardScreenState extends State<EinkDeskDashboardScreen> {
  static const List<int> _timeoutOptions = <int>[0, 2, 10, 30];

  Timer? _tickTimer;
  Timer? _sleepTimer;
  DateTime _now = DateTime.now();
  DateTime? _lastQuotaRefresh;
  int _batteryLevel = -1;
  bool _batteryCharging = false;
  bool _keepScreenOn = true;
  DateTime? _sleepAt;

  @override
  void initState() {
    super.initState();
    widget.client.addListener(_onClientChanged);
    _applyTimeoutPolicy(resetTimer: true);
    _refreshBattery();
    _refreshQuotasIfNeeded(force: false);
    _tickTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      final now = DateTime.now();
      setState(() => _now = now);
      _refreshBattery();
      _refreshQuotasIfNeeded(force: false);
    });
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _sleepTimer?.cancel();
    widget.client.removeListener(_onClientChanged);
    unawaited(
      EinkPageDispatcher.instance.setDeskDashboard(
        showOverLock: false,
        keepScreenOn: false,
      ),
    );
    super.dispose();
  }

  void _onClientChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _applyTimeoutPolicy({required bool resetTimer}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    final mins = widget.client.einkDeskTimeoutMinutes;
    if (mins <= 0) {
      _keepScreenOn = true;
      _sleepAt = null;
    } else if (resetTimer) {
      _keepScreenOn = true;
      _sleepAt = DateTime.now().add(Duration(minutes: mins));
      _sleepTimer = Timer(Duration(minutes: mins), () {
        if (!mounted) return;
        setState(() {
          _keepScreenOn = false;
          _sleepAt = null;
        });
        unawaited(
          EinkPageDispatcher.instance.setDeskDashboard(
            showOverLock: true,
            keepScreenOn: false,
          ),
        );
      });
    }
    unawaited(
      EinkPageDispatcher.instance.setDeskDashboard(
        showOverLock: true,
        keepScreenOn: _keepScreenOn,
      ),
    );
  }

  Future<void> _selectTimeout(int minutes) async {
    await widget.client.setEinkDeskTimeoutMinutes(minutes);
    if (!mounted) return;
    setState(() {
      _applyTimeoutPolicy(resetTimer: true);
    });
  }

  Future<void> _refreshBattery() async {
    final info = await EinkPageDispatcher.instance.getBatteryInfo();
    if (!mounted || info == null) return;
    final level = (info['level'] as num?)?.toInt() ?? -1;
    final charging = info['charging'] == true;
    if (level != _batteryLevel || charging != _batteryCharging) {
      setState(() {
        _batteryLevel = level;
        _batteryCharging = charging;
      });
    }
  }

  void _refreshQuotasIfNeeded({required bool force}) {
    final now = DateTime.now();
    if (!force &&
        _lastQuotaRefresh != null &&
        now.difference(_lastQuotaRefresh!).inSeconds < 90) {
      return;
    }
    _lastQuotaRefresh = now;
    for (final h in widget.client.hosts.values) {
      if (h.online) {
        unawaited(
          widget.client
              .fetchHostQuota(h.id, force: force)
              .catchError((_) => <String, dynamic>{}),
        );
      }
    }
  }

  void _handleManualRefresh() {
    setState(() {
      _now = DateTime.now();
      if (widget.client.einkDeskTimeoutMinutes > 0) {
        _applyTimeoutPolicy(resetTimer: true);
      }
    });
    _refreshBattery();
    _refreshQuotasIfNeeded(force: true);
  }

  static String _weekdayZh(int weekday) {
    const names = <String>['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return names[(weekday - 1).clamp(0, 6)];
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    final c = widget.client;
    final hosts = c.hosts.values.toList()
      ..sort((a, b) {
        if (a.online != b.online) return a.online ? -1 : 1;
        return a.name.compareTo(b.name);
      });
    final onlineCount = hosts.where((h) => h.online).length;
    final totalProjects = hosts.fold<int>(0, (s, h) => s + h.projects.length);
    final activeThreads = c.allThreads
        .where((t) =>
            !t.isArchived &&
            t.isActive &&
            c.transportForHost(t.hostId) != ActiveTransport.disconnected)
        .toList();

    final remainingMin = _sleepAt == null
        ? null
        : ((_sleepAt!.difference(_now).inSeconds + 59) ~/ 60).clamp(0, 999);

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _handleManualRefresh,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Top status strip
                Row(
                  children: [
                    Text(
                      '${_now.month}月${_now.day}日 ${_weekdayZh(_now.weekday)}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.white, width: 1.0),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '$onlineCount/${hosts.length} 在线',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const Spacer(),
                    if (_batteryLevel >= 0)
                      Text(
                        '${_batteryCharging ? "⚡" : ""}$_batteryLevel%',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    const SizedBox(width: 10),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => Navigator.of(context).maybePop(),
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.white, width: 1.0),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(
                          Icons.close_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 16),

                // Big crisp digital clock
                Center(
                  child: Text(
                    '${_two(_now.hour)}:${_two(_now.minute)}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 88,
                      height: 1.0,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 2,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),

                const SizedBox(height: 14),

                // Dynamic keep-screen-on chips
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (final mins in _timeoutOptions) ...[
                      _TimeoutChip(
                        label: mins == 0 ? '常亮' : '$mins分',
                        selected: c.einkDeskTimeoutMinutes == mins,
                        onTap: () => _selectTimeout(mins),
                      ),
                      if (mins != _timeoutOptions.last) const SizedBox(width: 8),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                Center(
                  child: Text(
                    c.einkDeskTimeoutMinutes == 0
                        ? '当前保持常亮（已防自动锁屏）'
                        : (_keepScreenOn
                            ? '保持亮屏约 ${remainingMin ?? c.einkDeskTimeoutMinutes} 分钟，轻触重置'
                            : '已释放常亮，交由系统休眠'),
                    style: const TextStyle(
                      color: Color(0xFFA1A1AA),
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),

                const SizedBox(height: 14),
                const Divider(color: Colors.white, height: 1, thickness: 1.0),
                const SizedBox(height: 12),

                // Running tasks section
                Row(
                  children: [
                    const Text(
                      '运行中任务',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '项目 $totalProjects · 对话 ${c.allThreads.length}',
                      style: const TextStyle(
                        color: Color(0xFFA1A1AA),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (activeThreads.isEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: const Color(0xFF71717A),
                        width: 1.0,
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text(
                      '当前无运行中任务 · 待命中',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  )
                else
                  ...activeThreads.take(3).map(
                        (t) => Container(
                          margin: const EdgeInsets.only(bottom: 7),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            border: Border.all(color: Colors.white, width: 1.0),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            children: [
                              const Text(
                                '●',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  c.getThreadMeta(t.hostId, t.id).alias ??
                                      t.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                c.hostShortLabel(t.hostId),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                const SizedBox(height: 12),

                // Hosts & quotas section
                const Text(
                  '主机与额度',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView.separated(
                    physics: const ClampingScrollPhysics(),
                    itemCount: hosts.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, idx) => _buildHostCard(c, hosts[idx]),
                  ),
                ),

                const SizedBox(height: 6),
                Center(
                  child: Text(
                    '轻触空白处刷新 · 上次刷新 ${_two(_now.hour)}:${_two(_now.minute)} · 返回键退出',
                    style: const TextStyle(
                      color: Color(0xFFA1A1AA),
                      fontSize: 11.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHostCard(CodexClient c, CodexHost h) {
    final quota = c.getCachedHostQuota(h.id);
    final codex = quota?['codex'] is Map
        ? Map<String, dynamic>.from(quota!['codex'] as Map)
        : null;
    final agy = quota?['antigravity'] is Map
        ? Map<String, dynamic>.from(quota!['antigravity'] as Map)
        : null;
    final agyLines = ((agy?['lines'] as List?) ?? const [])
        .map((e) => e.toString())
        .where((s) => s.trim().isNotEmpty)
        .toList();

    final primaryPct = codex?['primaryUsedPct'] is num
        ? (codex!['primaryUsedPct'] as num).toDouble().clamp(0.0, 100.0)
        : null;
    final secondaryPct = codex?['secondaryUsedPct'] is num
        ? (codex!['secondaryUsedPct'] as num).toDouble().clamp(0.0, 100.0)
        : null;

    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        border: Border.all(
          color: h.online ? Colors.white : const Color(0xFF71717A),
          width: 1.0,
        ),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '${c.hostShortLabel(h.id)} (${h.name})',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              Text(
                h.online ? '在线' : '离线',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          if (primaryPct != null) ...[
            const SizedBox(height: 8),
            _EinkQuotaBar(label: 'Codex 5h', usedPct: primaryPct),
          ],
          if (secondaryPct != null) ...[
            const SizedBox(height: 6),
            _EinkQuotaBar(label: 'Codex 7d', usedPct: secondaryPct),
          ],
          if (agyLines.isNotEmpty) ...[
            const SizedBox(height: 6),
            ...agyLines.take(2).map(
                  (line) => Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      line,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
          ],
          if (primaryPct == null && secondaryPct == null && agyLines.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                h.online ? '额度待刷新（轻触屏幕拉取）' : '主机离线',
                style: const TextStyle(
                  color: Color(0xFFA1A1AA),
                  fontSize: 12,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TimeoutChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _TimeoutChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? Colors.white : Colors.black,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white, width: 1.0),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.black : Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _EinkQuotaBar extends StatelessWidget {
  final String label;
  final double usedPct;

  const _EinkQuotaBar({required this.label, required this.usedPct});

  @override
  Widget build(BuildContext context) {
    final ratio = (usedPct / 100.0).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            Text(
              '已用 ${usedPct.toStringAsFixed(0)}%',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        Container(
          height: 7,
          decoration: BoxDecoration(
            border: Border.all(color: Colors.white, width: 1.0),
            borderRadius: BorderRadius.circular(3),
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: ratio,
              child: Container(color: Colors.white),
            ),
          ),
        ),
      ],
    );
  }
}
