import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/codex_models.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';
import '../services/eink_weather.dart';
import '../widgets/connection_sheet.dart';
import 'chat_screen.dart';

/// High-contrast E-ink desk dashboard designed to stay open beside the keyboard
/// without dropping back to the stock lock screen.
///
/// Styled in dark-palette tokens so [EinkTheme.outerFilter] renders it as a
/// crisp pure-white canvas with pure-black typography and zero ghosting.
class EinkDeskDashboardScreen extends StatefulWidget {
  final CodexClient client;
  final void Function(String hostId)? onSelectHost;
  final VoidCallback? onShowAllThreads;

  const EinkDeskDashboardScreen({
    super.key,
    required this.client,
    this.onSelectHost,
    this.onShowAllThreads,
  });

  /// Computes the delay until just past the next wall-clock minute boundary
  /// so the `HH:mm` clock flips accurately with half the wakeups of a 30s poll.
  @visibleForTesting
  static Duration nextMinuteDelay(DateTime now) {
    final msIntoMinute = now.second * 1000 + now.millisecond;
    final remainingMs = 60000 - msIntoMinute + 120;
    return Duration(milliseconds: remainingMs.clamp(120, 60120));
  }

  /// Compact signature covering only the client fields displayed on this
  /// dashboard, preventing unrelated WebSocket updates from repainting E-ink.
  @visibleForTesting
  static String buildSignature(CodexClient c) {
    final buf = StringBuffer()
      ..write(c.einkDeskTimeoutMinutes)
      ..write('|')
      ..write(c.allThreads.length)
      ..write('|');
    final hosts = c.hosts.values.toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    for (final h in hosts) {
      buf
        ..write(h.id)
        ..write(':')
        ..write(h.name)
        ..write(':')
        ..write(h.online ? 1 : 0)
        ..write(':')
        ..write(h.projects.length)
        ..write(':')
        ..write(c.transportForHost(h.id).index)
        ..write(':');
      final q = c.getCachedHostQuota(h.id);
      if (q != null) {
        final codex = q['codex'];
        if (codex is Map) {
          buf
            ..write(codex['loggedIn'])
            ..write(',')
            ..write(codex['planType'])
            ..write(',')
            ..write(codex['primaryUsedPct'])
            ..write(',')
            ..write(codex['secondaryUsedPct']);
        }
        buf.write('/');
        final agy = q['antigravity'];
        if (agy is Map) {
          buf
            ..write(agy['loggedIn'])
            ..write(',')
            ..write(((agy['lines'] as List?) ?? const []).join('~'));
        }
      }
      buf.write(';');
    }
    for (final t in c.allThreads) {
      if (t.isArchived || !t.isActive) continue;
      if (c.transportForHost(t.hostId) == ActiveTransport.disconnected) {
        continue;
      }
      final alias = c.getThreadMeta(t.hostId, t.id).alias ?? t.title;
      buf
        ..write(t.hostId)
        ..write('#')
        ..write(t.id)
        ..write('=')
        ..write(alias)
        ..write(';');
    }
    return buf.toString();
  }

  @override
  State<EinkDeskDashboardScreen> createState() =>
      _EinkDeskDashboardScreenState();
}

class _EinkDeskDashboardScreenState extends State<EinkDeskDashboardScreen>
    with WidgetsBindingObserver {
  static const List<int> _timeoutOptions = <int>[0, 2, 10, 30];
  static const Duration _quotaRefreshInterval = Duration(seconds: 180);
  static final RegExp _quotaPctRe = RegExp(r'(\d+(?:\.\d+)?)%');

  Timer? _tickTimer;
  Timer? _sleepTimer;
  DateTime _now = DateTime.now();
  DateTime? _lastQuotaRefresh;
  int _batteryLevel = -1;
  bool _batteryCharging = false;
  bool _keepScreenOn = true;
  bool _resumed = true;
  String _lastClientSignature = '';
  DateTime? _sleepAt;
  EinkWeatherData? _weather;
  bool _weatherLoading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final life = WidgetsBinding.instance.lifecycleState;
    _resumed = life == null || life == AppLifecycleState.resumed;
    _lastClientSignature =
        EinkDeskDashboardScreen.buildSignature(widget.client);
    widget.client.addListener(_onClientChanged);
    _applyTimeoutPolicy(resetTimer: true);
    if (_resumed) {
      _refreshBattery();
      _loadAndRefreshWeather();
      _refreshQuotasIfNeeded(force: false);
      _scheduleNextMinuteTick();
    } else {
      unawaited(_loadCachedWeatherOnly());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_resumed) return;
      _resumed = true;
      final now = DateTime.now();
      setState(() => _now = now);
      _refreshBattery();
      _refreshWeatherIfNeeded(force: false);
      _refreshQuotasIfNeeded(force: false);
      _scheduleNextMinuteTick();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _resumed = false;
      _tickTimer?.cancel();
      _tickTimer = null;
    }
  }

  void _scheduleNextMinuteTick() {
    _tickTimer?.cancel();
    _tickTimer = null;
    if (!mounted || !_resumed) return;
    final delay = EinkDeskDashboardScreen.nextMinuteDelay(DateTime.now());
    _tickTimer = Timer(delay, () {
      if (!mounted || !_resumed) return;
      final now = DateTime.now();
      if (now.minute != _now.minute ||
          now.hour != _now.hour ||
          now.day != _now.day) {
        setState(() => _now = now);
      }
      _refreshBattery();
      _refreshWeatherIfNeeded(force: false);
      _refreshQuotasIfNeeded(force: false);
      _scheduleNextMinuteTick();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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
    final nextSig = EinkDeskDashboardScreen.buildSignature(widget.client);
    if (nextSig == _lastClientSignature) return;
    _lastClientSignature = nextSig;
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
    if (!force && !_resumed) return;
    final now = DateTime.now();
    if (!force &&
        _lastQuotaRefresh != null &&
        now.difference(_lastQuotaRefresh!) < _quotaRefreshInterval) {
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
    _refreshWeatherIfNeeded(force: true);
    _refreshQuotasIfNeeded(force: true);
  }

  Future<void> _loadCachedWeatherOnly() async {
    final cached = await EinkWeatherService.loadCached();
    if (!mounted || cached == null) return;
    setState(() => _weather = cached);
  }

  Future<void> _loadAndRefreshWeather() async {
    await _loadCachedWeatherOnly();
    if (!mounted || !_resumed) return;
    await _refreshWeatherIfNeeded(force: false);
  }

  Future<void> _refreshWeatherIfNeeded({required bool force}) async {
    if (_weatherLoading || (!force && !_resumed)) return;
    _weatherLoading = true;
    try {
      final data = await EinkWeatherService.fetchIfNeeded(force: force);
      if (!mounted) return;
      if (data != null) {
        setState(() => _weather = data);
      }
    } finally {
      _weatherLoading = false;
    }
  }

  void _openWeatherSheet() {
    HapticFeedback.selectionClick();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _EinkWeatherSheet(
        initialData: _weather,
        onRefresh: () => EinkWeatherService.fetchIfNeeded(force: true),
        onUpdated: (data) {
          if (mounted) setState(() => _weather = data);
        },
      ),
    );
  }

  void _openConnections() {
    HapticFeedback.selectionClick();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ConnectionSheet(client: widget.client),
    );
  }

  void _openThread(CodexThread thread) {
    HapticFeedback.selectionClick();
    widget.client.markThreadRead(thread);
    widget.client.recordProjectUsage(thread.hostId, thread.projectId);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(client: widget.client, thread: thread),
      ),
    );
  }

  void _showAllThreads() {
    HapticFeedback.selectionClick();
    if (widget.onShowAllThreads != null) {
      widget.onShowAllThreads!();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _selectHost(String hostId) {
    HapticFeedback.selectionClick();
    if (widget.onSelectHost != null) {
      widget.onSelectHost!(hostId);
    } else {
      _openConnections();
    }
  }

  void _openSystemAction(String target) {
    HapticFeedback.selectionClick();
    unawaited(
      EinkPageDispatcher.instance.openSystemAction(target).then((ok) {
        if (!ok && mounted) {
          _handleManualRefresh();
        }
      }),
    );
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
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _openSystemAction('calendar'),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          '${_now.month}月${_now.day}日 ${_weekdayZh(_now.weekday)}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _openConnections,
                      child: Container(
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
                    ),
                    const Spacer(),
                    if (_batteryLevel >= 0)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _openSystemAction('battery'),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: 4,
                            horizontal: 2,
                          ),
                          child: Text(
                            '${_batteryCharging ? "⚡" : ""}$_batteryLevel%',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(width: 10),
                    Semantics(
                      button: true,
                      label: '清残影',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => EinkFlashOverlay.flash(context),
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            border: Border.all(color: Colors.white, width: 1.0),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(
                            Icons.layers_clear_outlined,
                            color: Colors.white,
                            size: 18,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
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

                const SizedBox(height: 12),

                // Big crisp digital clock (isolated repaint boundary for E-ink)
                RepaintBoundary(
                  child: Center(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _openSystemAction('clock'),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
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
                    ),
                  ),
                ),

                const SizedBox(height: 6),

                // Near-zero-power weather strip (fixed city, no GPS, 45m throttle)
                Center(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _openWeatherSheet,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      child: Text(
                        _weather?.compactLine ?? '点击设置天气城市（零 GPS 省电）',
                        style: TextStyle(
                          color: _weather != null
                              ? Colors.white
                              : const Color(0xFFA1A1AA),
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 8),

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
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _showAllThreads,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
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
                  ),
                ),
                const SizedBox(height: 8),
                if (activeThreads.isEmpty)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _showAllThreads,
                    child: Container(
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
                      child: const Row(
                        children: [
                          Expanded(
                            child: Text(
                              '当前无运行中任务 · 待命中',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            color: Color(0xFFA1A1AA),
                            size: 18,
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  ...activeThreads.take(3).map(
                        (t) => GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _openThread(t),
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 7),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              border:
                                  Border.all(color: Colors.white, width: 1.0),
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
                                const SizedBox(width: 2),
                                const Icon(
                                  Icons.chevron_right_rounded,
                                  color: Colors.white,
                                  size: 17,
                                ),
                              ],
                            ),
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
                  child: RepaintBoundary(
                    child: ListView.separated(
                      physics: const ClampingScrollPhysics(),
                      itemCount: hosts.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, idx) => _buildHostCard(c, hosts[idx]),
                    ),
                  ),
                ),

                const SizedBox(height: 6),
                Center(
                  child: Text(
                    '轻触元素跳转 · 空白处刷新 ${_two(_now.hour)}:${_two(_now.minute)} · 返回键退出',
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

    final codexLoggedIn = codex?['loggedIn'] != false;
    final primaryPct = codexLoggedIn && codex?['primaryUsedPct'] is num
        ? (codex!['primaryUsedPct'] as num).toDouble().clamp(0.0, 100.0)
        : null;
    final secondaryPct = codexLoggedIn && codex?['secondaryUsedPct'] is num
        ? (codex!['secondaryUsedPct'] as num).toDouble().clamp(0.0, 100.0)
        : null;
    final hasCodexBars = primaryPct != null || secondaryPct != null;
    final showAgy = agy?['loggedIn'] != false && agyLines.isNotEmpty;
    final planType = codex?['planType']?.toString().trim() ?? '';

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
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _selectHost(h.id),
            child: Row(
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
                if (planType.isNotEmpty) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: const Color(0xFF71717A),
                        width: 0.9,
                      ),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      planType.toUpperCase(),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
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
          ),
          if (hasCodexBars || showAgy)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _openConnections,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (primaryPct != null) ...[
                    const SizedBox(height: 8),
                    _EinkQuotaBar(label: 'Codex 5h', usedPct: primaryPct),
                  ],
                  if (secondaryPct != null) ...[
                    const SizedBox(height: 6),
                    _EinkQuotaBar(label: 'Codex 7d', usedPct: secondaryPct),
                  ],
                  if (showAgy) ...[
                    if (hasCodexBars)
                      const Padding(
                        padding: EdgeInsets.only(top: 9, bottom: 3),
                        child: Divider(
                          color: Color(0xFF71717A),
                          height: 1,
                          thickness: 0.8,
                        ),
                      ),
                    ...agyLines.map((line) {
                      final parts =
                          line.split('\t').map((s) => s.trim()).toList();
                      if (parts.length >= 3) {
                        final rawGroup = parts[0];
                        final rawWin = parts[1];
                        final pctMatch = _quotaPctRe.firstMatch(parts[2]);
                        if (pctMatch != null) {
                          final rem =
                              double.tryParse(pctMatch.group(1)!) ?? 0.0;
                          final used = (100.0 - rem).clamp(0.0, 100.0);
                          final grp = rawGroup.toLowerCase().contains('gemini')
                              ? 'Gemini'
                              : (rawGroup.toLowerCase().contains('claude')
                                  ? 'Claude / GPT'
                                  : rawGroup);
                          final win = rawWin.toLowerCase().contains('five')
                              ? '5h'
                              : (rawWin.toLowerCase().contains('week')
                                  ? '7d'
                                  : rawWin);
                          return Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: _EinkQuotaBar(
                              label: '$grp $win',
                              usedPct: used,
                            ),
                          );
                        }
                      }
                      return Padding(
                        padding: const EdgeInsets.only(top: 4),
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
                      );
                    }),
                  ],
                ],
              ),
            ),
          if (!hasCodexBars && !showAgy)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _openConnections,
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  h.online ? '额度待刷新（轻触打开连接与额度）' : '主机离线（轻触查看连接）',
                  style: const TextStyle(
                    color: Color(0xFFA1A1AA),
                    fontSize: 12,
                  ),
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
    final clamped = usedPct.clamp(0.0, 100.0);
    final ratio = clamped / 100.0;
    final remStr = (100.0 - clamped).clamp(0.0, 100.0).toStringAsFixed(2);
    final usedStr = clamped.toStringAsFixed(2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '剩 $remStr% (已用 $usedStr%)',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        Container(
          height: 6,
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

class _EinkWeatherSheet extends StatefulWidget {
  final EinkWeatherData? initialData;
  final Future<EinkWeatherData?> Function() onRefresh;
  final void Function(EinkWeatherData data) onUpdated;

  const _EinkWeatherSheet({
    required this.initialData,
    required this.onRefresh,
    required this.onUpdated,
  });

  @override
  State<_EinkWeatherSheet> createState() => _EinkWeatherSheetState();
}

class _EinkWeatherSheetState extends State<_EinkWeatherSheet> {
  EinkWeatherData? _data;
  bool _loading = false;
  bool _editing = false;
  String? _error;
  final TextEditingController _cityCtrl = TextEditingController();
  final TextEditingController _coordCtrl = TextEditingController();
  List<EinkWeatherSearchResult> _results = const [];

  @override
  void initState() {
    super.initState();
    _data = widget.initialData;
    _editing = _data == null;
    _prefillLocation();
  }

  Future<void> _prefillLocation() async {
    final loc = await EinkWeatherService.loadLocation();
    if (!mounted || loc == null) return;
    _cityCtrl.text = loc.city;
    _coordCtrl.text =
        '${loc.lat.toStringAsFixed(4)},${loc.lon.toStringAsFixed(4)}';
  }

  @override
  void dispose() {
    _cityCtrl.dispose();
    _coordCtrl.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final res = await widget.onRefresh();
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res != null) {
        _data = res;
        widget.onUpdated(res);
      } else {
        _error = '拉取失败，请检查网络或城市设置';
      }
    });
  }

  Future<void> _saveCoordsOrSearch() async {
    final cityText = _cityCtrl.text.trim();
    final coordText = _coordCtrl.text.trim().replaceAll('，', ',');
    if (coordText.isNotEmpty) {
      final parts = coordText.split(',');
      final lat = parts.length == 2 ? double.tryParse(parts[0].trim()) : null;
      final lon = parts.length == 2 ? double.tryParse(parts[1].trim()) : null;
      if (lat == null || lon == null || lat.abs() > 90 || lon.abs() > 180) {
        setState(() => _error = '坐标格式应为：纬度,经度（例如 31.2304,121.4737）');
        return;
      }
      final name = cityText.isEmpty ? '当前位置' : cityText;
      setState(() {
        _loading = true;
        _error = null;
      });
      await EinkWeatherService.saveLocation(
        EinkWeatherLocation(city: name, lat: lat, lon: lon),
      );
      final res = await EinkWeatherService.fetchIfNeeded(force: true);
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (res != null) {
          _data = res;
          _editing = false;
          _results = const [];
          widget.onUpdated(res);
        } else {
          _error = '已保存坐标，但拉取天气失败，请稍后重试';
        }
      });
      return;
    }

    if (cityText.isEmpty) {
      setState(() => _error = '请输入城市名或纬度,经度');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _results = const [];
    });
    final found = await EinkWeatherService.searchCity(cityText);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _results = found;
      if (found.isEmpty) {
        _error = '未找到匹配城市，可填入坐标「纬度,经度」直连';
      }
    });
  }

  Future<void> _pickResult(EinkWeatherSearchResult r) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    await EinkWeatherService.saveLocation(
      EinkWeatherLocation(city: r.displayName, lat: r.lat, lon: r.lon),
    );
    final res = await EinkWeatherService.fetchIfNeeded(force: true);
    if (!mounted) return;
    _cityCtrl.text = r.displayName;
    _coordCtrl.text =
        '${r.lat.toStringAsFixed(4)},${r.lon.toStringAsFixed(4)}';
    setState(() {
      _loading = false;
      _results = const [];
      if (res != null) {
        _data = res;
        _editing = false;
        widget.onUpdated(res);
      } else {
        _error = '已保存城市，但拉取天气失败';
      }
    });
  }

  static String _dayLabel(int index, String dateStr) {
    if (index == 0) return '今天';
    if (index == 1) return '明天';
    if (index == 2) return '后天';
    return dateStr;
  }

  static String _fmtTime(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final hh = dt.hour.toString().padLeft(2, '0');
    final mi = dt.minute.toString().padLeft(2, '0');
    return '$hh:$mi';
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Container(
      padding: EdgeInsets.fromLTRB(18, 14, 18, 18 + bottomInset),
      decoration: const BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        border: Border(top: BorderSide(color: Colors.white, width: 1.0)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
            Row(
              children: [
                Text(
                  _data != null ? '${_data!.city}天气' : '天气设置',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                if (_data != null)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _loading ? null : _refresh,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.white, width: 1.0),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        _loading ? '刷新中…' : '刷新',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                const SizedBox(width: 8),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() {
                    _editing = !_editing;
                    _error = null;
                  }),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: _editing ? Colors.white : Colors.black,
                      border: Border.all(color: Colors.white, width: 1.0),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      _editing ? '完成' : '改城市',
                      style: TextStyle(
                        color: _editing ? Colors.black : Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (!_editing && _data != null) ...[
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    '${_data!.tempC.toStringAsFixed(1)}°',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 44,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    _data!.condition,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '更新 ${_fmtTime(_data!.updatedAtMs)}',
                    style: const TextStyle(
                      color: Color(0xFFA1A1AA),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '体感 ${_data!.apparentC.toStringAsFixed(1)}°C · 湿度 ${_data!.humidity}% · 风 ${_data!.windKmh.toStringAsFixed(1)} km/h',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              if (_data!.days.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Divider(
                  color: Color(0xFF71717A),
                  height: 1,
                  thickness: 0.8,
                ),
                const SizedBox(height: 8),
                for (var i = 0; i < _data!.days.length; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 48,
                          child: Text(
                            _dayLabel(i, _data!.days[i].date),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            EinkWeatherService.conditionZh(
                              _data!.days[i].weatherCode,
                            ),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        Text(
                          '降水 ${_data!.days[i].precipProb}%',
                          style: const TextStyle(
                            color: Color(0xFFA1A1AA),
                            fontSize: 12,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          '${_data!.days[i].minC.round()}° ~ ${_data!.days[i].maxC.round()}°',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
            if (_editing) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _cityCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 14),
                decoration: const InputDecoration(
                  labelText: '城市名称',
                  labelStyle: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12),
                  hintText: '例如：上海 / 北京 / Beijing',
                  hintStyle: TextStyle(color: Color(0xFF71717A), fontSize: 13),
                  enabledBorder: OutlineInputBorder(
                    borderSide: BorderSide(color: Colors.white, width: 1.0),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderSide: BorderSide(color: Colors.white, width: 1.5),
                  ),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _coordCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 14),
                decoration: const InputDecoration(
                  labelText: '坐标（可选，精准推荐：纬度,经度）',
                  labelStyle: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12),
                  hintText: '留空则按城市名搜索',
                  hintStyle: TextStyle(color: Color(0xFF71717A), fontSize: 13),
                  enabledBorder: OutlineInputBorder(
                    borderSide: BorderSide(color: Color(0xFF71717A), width: 1.0),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderSide: BorderSide(color: Colors.white, width: 1.5),
                  ),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _loading ? null : _saveCoordsOrSearch,
                child: Container(
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _loading ? '处理中…' : '保存 / 搜索城市',
                    style: const TextStyle(
                      color: Colors.black,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              if (_results.isNotEmpty) ...[
                const SizedBox(height: 8),
                ..._results.map(
                  (r) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _pickResult(r),
                    child: Container(
                      margin: const EdgeInsets.only(top: 6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.white, width: 0.9),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${r.label} (${r.lat.toStringAsFixed(2)}, ${r.lon.toStringAsFixed(2)})',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 12),
            const Text(
              '仅亮屏打开看板时每 45 分钟拉取 · 零 GPS · 零后台耗电 · Open-Meteo',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 11),
            ),
          ],
        ),
        ),
      ),
    );
  }
}
