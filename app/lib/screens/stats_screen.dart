import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/codex_client.dart';

enum _Granularity { hour, day, week, month }

class StatsScreen extends StatefulWidget {
  final CodexClient client;
  const StatsScreen({super.key, required this.client});

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  bool _loading = true;
  String? _error;
  _Granularity _granularity = _Granularity.day;

  int _totalMessages = 0;
  int _userMessages = 0;
  int _assistantMessages = 0;
  int _totalThreads = 0;
  int _activeThreads = 0;
  int _pinnedThreads = 0;
  int _totalProjects = 0;
  int _tokensUsed = 0;
  int _tokInput = 0;
  int _tokCachedInput = 0;
  int _tokCacheWrite = 0;
  int _tokOutput = 0;
  int _tokReasoning = 0;
  int _onlineHosts = 0;
  int _hostsResponded = 0;

  // Fun metrics
  int _nightCount = 0;
  int _nightPct = 0;
  int _currentStreak = 0;
  int _longestStreak = 0;
  String _peakDay = '';
  int _peakDayTotal = 0;
  int _weekdayTotal = 0;
  int _weekendTotal = 0;
  String _latestActiveTime = '';
  int _activeDays = 0;

  final List<int> _hourly = List.filled(24, 0);
  final List<int> _weekdays = List.filled(7, 0);
  List<_BarPoint> _daily = const [];
  List<_BarPoint> _weekly = const [];
  List<_BarPoint> _monthly = const [];
  List<_RankItem> _providers = const [];
  List<_RankItem> _models = const [];
  List<_RankItem> _efforts = const [];
  List<_RankItem> _topProjects = const [];
  List<_ThreadRank> _topThreads = const [];
  List<_HostSummary> _hostSummaries = const [];

  @override
  void initState() {
    super.initState();
    _loadStats();
  }

  Future<void> _loadStats() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    final hosts = widget.client.hostList;
    final online = hosts.where((h) => h.online).toList();
    int totalMsg = 0, userMsg = 0, assistantMsg = 0;
    int totalThr = 0, activeThr = 0, pinnedThr = 0, totalProj = 0, tokSum = 0;
    int tokIn = 0, tokCachedIn = 0, tokCacheWr = 0, tokOut = 0, tokReas = 0;
    int responded = 0;
    int nightCount = 0, curStreak = 0, longStreak = 0, wdTotal = 0, weTotal = 0, actDays = 0;
    String peakDay = '', latestTime = '';
    int peakDayTotal = 0;

    final hourly = List<int>.filled(24, 0);
    final weekdays = List<int>.filled(7, 0);
    final dailyMap = <String, _BarPoint>{};
    final weeklyMap = <String, _BarPoint>{};
    final monthlyMap = <String, _BarPoint>{};
    final provMap = <String, _RankItem>{};
    final modelMap = <String, _RankItem>{};
    final effortMap = <String, _RankItem>{};
    final projMap = <String, _RankItem>{};
    final threadsList = <_ThreadRank>[];
    final hostSummaries = <_HostSummary>[];

    void addBar(Map<String, _BarPoint> map, String key, String label, int u, int a) {
      final prev = map[key];
      if (prev == null) {
        map[key] = _BarPoint(key: key, label: label, user: u, assistant: a);
      } else {
        map[key] = _BarPoint(
          key: key,
          label: label,
          user: prev.user + u,
          assistant: prev.assistant + a,
        );
      }
    }

    void addRank(Map<String, _RankItem> map, String name, int count, int tokens) {
      if (name.isEmpty) return;
      final prev = map[name];
      if (prev == null) {
        map[name] = _RankItem(name: name, count: count, tokens: tokens);
      } else {
        map[name] = _RankItem(
          name: name,
          count: prev.count + count,
          tokens: prev.tokens + tokens,
        );
      }
    }

    String weekKeyFor(DateTime dt) {
      final mon = dt.subtract(Duration(days: dt.weekday - 1));
      return '${mon.year.toString().padLeft(4, '0')}-${mon.month.toString().padLeft(2, '0')}-${mon.day.toString().padLeft(2, '0')}';
    }

    for (final h in hosts) {
      final localThreads = h.threads.values.toList();
      if (!h.online) {
        totalThr += localThreads.length;
        activeThr += localThreads.where((t) => t.isActive).length;
        pinnedThr += localThreads.where((t) => t.pinned).length;
        totalProj += h.projects.length;
        totalMsg += h.messageCount;
        hostSummaries.add(_HostSummary(
          name: h.name,
          online: false,
          projects: h.projects.length,
          threads: localThreads.length,
          messages: h.messageCount,
          tokens: 0,
        ));
        continue;
      }

      try {
        final res = await widget.client.fetchHostStats(h.id);
        responded++;
        final totals = (res['totals'] is Map)
            ? Map<String, dynamic>.from(res['totals'] as Map)
            : const <String, dynamic>{};
        final hm = _toInt(totals['messages']);
        final hu = _toInt(totals['userMessages']);
        final ha = _toInt(totals['assistantMessages']);
        final ht = _toInt(totals['threads'], fallback: localThreads.length);
        final hact = _toInt(totals['activeThreads'],
            fallback: localThreads.where((t) => t.isActive).length);
        final hpin = _toInt(totals['pinnedThreads'],
            fallback: localThreads.where((t) => t.pinned).length);
        final hp = _toInt(totals['projects'], fallback: h.projects.length);
        final htok = _toInt(totals['tokensUsed']);
        if (totals['tokenBreakdown'] is Map) {
          final tb = totals['tokenBreakdown'] as Map;
          tokIn += _toInt(tb['input']);
          tokCachedIn += _toInt(tb['cachedInput']);
          tokCacheWr += _toInt(tb['cacheWrite']);
          tokOut += _toInt(tb['output']);
          tokReas += _toInt(tb['reasoning']);
        }

        totalMsg += hm;
        userMsg += hu;
        assistantMsg += ha;
        totalThr += ht;
        activeThr += hact;
        pinnedThr += hpin;
        totalProj += hp;
        tokSum += htok;

        if (res['fun'] is Map) {
          final f = res['fun'] as Map;
          nightCount += _toInt(f['nightCount']);
          curStreak = math.max(curStreak, _toInt(f['currentStreak']));
          longStreak = math.max(longStreak, _toInt(f['longestStreak']));
          wdTotal += _toInt(f['weekdayTotal']);
          weTotal += _toInt(f['weekendTotal']);
          actDays = math.max(actDays, _toInt(f['activeDays']));
          if (f['latestActiveTime'] != null && f['latestActiveTime'].toString().isNotEmpty) {
            latestTime = f['latestActiveTime'].toString();
          }
          if (f['peakDay'] is Map) {
            final pd = f['peakDay'] as Map;
            final pt = _toInt(pd['total']);
            if (pt > peakDayTotal) {
              peakDayTotal = pt;
              peakDay = (pd['day'] ?? '').toString();
            }
          }
        }

        final rawHourly = res['hourly'];
        if (rawHourly is List) {
          for (var i = 0; i < 24 && i < rawHourly.length; i++) {
            hourly[i] += _toInt(rawHourly[i]);
          }
        }
        final rawWeekdays = res['weekdays'];
        if (rawWeekdays is List) {
          for (var i = 0; i < 7 && i < rawWeekdays.length; i++) {
            weekdays[i] += _toInt(rawWeekdays[i]);
          }
        }
        for (final raw in (res['daily'] as List?) ?? const []) {
          if (raw is Map) {
            final day = (raw['day'] ?? '').toString();
            if (day.isEmpty) continue;
            final label = day.length >= 10 ? day.substring(5) : day;
            addBar(dailyMap, day, label, _toInt(raw['user']), _toInt(raw['assistant']));
          }
        }
        for (final raw in (res['weekly'] as List?) ?? const []) {
          if (raw is Map) {
            final key = (raw['key'] ?? raw['label'] ?? '').toString();
            final label = (raw['label'] ?? key).toString();
            if (key.isEmpty) continue;
            addBar(weeklyMap, key, label, _toInt(raw['user']), _toInt(raw['assistant']));
          }
        }
        for (final raw in (res['monthly'] as List?) ?? const []) {
          if (raw is Map) {
            final key = (raw['key'] ?? raw['label'] ?? '').toString();
            final label = (raw['label'] ?? key).toString();
            if (key.isEmpty) continue;
            addBar(monthlyMap, key, label, _toInt(raw['user']), _toInt(raw['assistant']));
          }
        }
        for (final raw in (res['providers'] as List?) ?? const []) {
          if (raw is Map) {
            addRank(provMap, (raw['name'] ?? '').toString().trim().toLowerCase(),
                _toInt(raw['threads']), _toInt(raw['tokens']));
          }
        }
        for (final raw in (res['models'] as List?) ?? const []) {
          if (raw is Map) {
            addRank(modelMap, (raw['name'] ?? '').toString(),
                _toInt(raw['threads']), _toInt(raw['tokens']));
          }
        }
        for (final raw in (res['reasoningEfforts'] as List?) ?? const []) {
          if (raw is Map) {
            addRank(effortMap, (raw['name'] ?? '').toString(),
                _toInt(raw['threads']), _toInt(raw['tokens']));
          }
        }
        for (final raw in (res['topProjects'] as List?) ?? const []) {
          if (raw is Map) {
            addRank(projMap, (raw['name'] ?? '').toString(),
                _toInt(raw['threads']), _toInt(raw['tokens']));
          }
        }
        for (final raw in (res['topThreads'] as List?) ?? const []) {
          if (raw is Map) {
            threadsList.add(_ThreadRank(
              hostName: h.name,
              title: (raw['title'] ?? '未命名会话').toString(),
              model: (raw['model'] ?? '').toString(),
              provider: (raw['provider'] ?? '').toString(),
              tokens: _toInt(raw['tokens']),
            ));
          }
        }
        hostSummaries.add(_HostSummary(
          name: h.name,
          online: true,
          projects: hp,
          threads: ht,
          messages: hm,
          tokens: htok,
        ));
      } catch (_) {
        // Fallback to local cached metadata if host Bridge doesn't support stats.get yet
        totalThr += localThreads.length;
        activeThr += localThreads.where((t) => t.isActive).length;
        pinnedThr += localThreads.where((t) => t.pinned).length;
        totalProj += h.projects.length;
        totalMsg += h.messageCount;
        for (final t in localThreads) {
          addRank(provMap, t.provider, 1, 0);
          final dt = DateTime.fromMillisecondsSinceEpoch(t.updatedAt * 1000);
          hourly[dt.hour] += 1;
          weekdays[dt.weekday - 1] += 1;
          if (dt.weekday <= 5) {
            wdTotal += 1;
          } else {
            weTotal += 1;
          }
          final day =
              '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
          addBar(dailyMap, day, day.substring(5), 0, 1);
          final wkKey = weekKeyFor(dt);
          addBar(weeklyMap, wkKey, wkKey.substring(5), 0, 1);
          final mo = day.substring(0, 7);
          addBar(monthlyMap, mo, mo, 0, 1);
        }
        hostSummaries.add(_HostSummary(
          name: h.name,
          online: true,
          projects: h.projects.length,
          threads: localThreads.length,
          messages: h.messageCount,
          tokens: 0,
        ));
      }
    }

    final totalHr = hourly.fold<int>(0, (a, b) => a + b);
    final derivedNight = nightCount > 0
        ? nightCount
        : (hourly[22] + hourly[23] + hourly[0] + hourly[1] + hourly[2] + hourly[3] + hourly[4]);
    final nightPct = totalHr > 0 ? ((derivedNight / totalHr) * 100).round() : 0;

    final sortedDaily = dailyMap.values.toList()..sort((a, b) => a.key.compareTo(b.key));
    final sortedWeekly = weeklyMap.values.toList()..sort((a, b) => a.key.compareTo(b.key));
    final sortedMonthly = monthlyMap.values.toList()..sort((a, b) => a.key.compareTo(b.key));
    final sortedProv = provMap.values.toList()
      ..sort((a, b) => b.tokens != a.tokens ? b.tokens.compareTo(a.tokens) : b.count.compareTo(a.count));
    final sortedModels = modelMap.values.toList()
      ..sort((a, b) => b.tokens != a.tokens ? b.tokens.compareTo(a.tokens) : b.count.compareTo(a.count));
    final sortedEfforts = effortMap.values.toList()
      ..sort((a, b) => b.tokens != a.tokens ? b.tokens.compareTo(a.tokens) : b.count.compareTo(a.count));
    final sortedProj = projMap.values.toList()
      ..sort((a, b) => b.tokens != a.tokens ? b.tokens.compareTo(a.tokens) : b.count.compareTo(a.count));
    threadsList.sort((a, b) => b.tokens.compareTo(a.tokens));

    if (!mounted) return;
    setState(() {
      _loading = false;
      _onlineHosts = online.length;
      _hostsResponded = responded;
      _totalMessages = totalMsg;
      _userMessages = userMsg;
      _assistantMessages = assistantMsg;
      _totalThreads = totalThr;
      _activeThreads = activeThr;
      _pinnedThreads = pinnedThr;
      _totalProjects = totalProj;
      _tokensUsed = tokSum;
      _tokInput = tokIn;
      _tokCachedInput = tokCachedIn;
      _tokCacheWrite = tokCacheWr;
      _tokOutput = tokOut;
      _tokReasoning = tokReas;
      _nightCount = derivedNight;
      _nightPct = nightPct;
      _currentStreak = curStreak;
      _longestStreak = longStreak;
      _peakDay = peakDay;
      _peakDayTotal = peakDayTotal;
      _weekdayTotal = wdTotal;
      _weekendTotal = weTotal;
      _latestActiveTime = latestTime;
      _activeDays = actDays > 0 ? actDays : dailyMap.length;
      for (var i = 0; i < 24; i++) {
        _hourly[i] = hourly[i];
      }
      for (var i = 0; i < 7; i++) {
        _weekdays[i] = weekdays[i];
      }
      _daily = sortedDaily;
      _weekly = sortedWeekly;
      _monthly = sortedMonthly;
      _providers = sortedProv;
      _models = sortedModels.take(8).toList();
      _efforts = sortedEfforts;
      _topProjects = sortedProj.take(8).toList();
      _topThreads = threadsList.take(8).toList();
      _hostSummaries = hostSummaries;
    });
  }

  static int _toInt(dynamic v, {int fallback = 0}) {
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? fallback;
  }

  static String _fmtNum(int n) {
    final s = n.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return buf.toString();
  }

  static String _fmtTokens(int n) {
    if (n >= 1000000000) return '${(n / 1000000000).toStringAsFixed(2)}B';
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '$n';
  }

  List<_BarPoint> get _activeSeries {
    switch (_granularity) {
      case _Granularity.hour:
        return List.generate(
          24,
          (h) => _BarPoint(
            key: '$h',
            label: h.toString().padLeft(2, '0'),
            user: 0,
            assistant: _hourly[h],
          ),
        );
      case _Granularity.day:
        return _daily;
      case _Granularity.week:
        return _weekly;
      case _Granularity.month:
        return _monthly;
    }
  }

  @override
  Widget build(BuildContext context) {
    final avgPerThread = _totalThreads > 0 && _totalMessages > 0
        ? (_totalMessages / _totalThreads).toStringAsFixed(1)
        : '—';
    final replyRatio = _userMessages > 0
        ? '1 : ${(_assistantMessages / _userMessages).toStringAsFixed(1)}'
        : '—';
    final peakHourIdx = _hourly.indexWhere((e) => e == _hourly.reduce(math.max));
    final peakHourVal = peakHourIdx >= 0 ? _hourly[peakHourIdx] : 0;

    return DefaultTabController(
      length: 4,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          surfaceTintColor: Colors.transparent,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
            onPressed: () => Navigator.of(context).pop(),
          ),
          title: const Text(
            '活动与 Token 统计',
            style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w600),
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh_rounded, color: Color(0xFFA1A1AA)),
              onPressed: _loading ? null : _loadStats,
            ),
          ],
          bottom: const TabBar(
            indicatorColor: Color(0xFF2DD4BF),
            labelColor: Color(0xFF5EEAD4),
            unselectedLabelColor: Color(0xFF9CA3AF),
            dividerColor: Color(0xFF23232B),
            tabs: [
              Tab(text: '总览'),
              Tab(text: '趋势'),
              Tab(text: '排行'),
              Tab(text: '趣味'),
            ],
          ),
        ),
        body: Column(
          children: [
            if (_loading)
              const LinearProgressIndicator(
                minHeight: 2,
                color: Color(0xFF2DD4BF),
                backgroundColor: Color(0xFF1E293B),
              ),
            Expanded(
              child: TabBarView(
                children: [
                  _buildOverviewTab(avgPerThread, replyRatio),
                  _buildTrendsTab(peakHourIdx, peakHourVal),
                  _buildRankingTab(),
                  _buildFunTab(replyRatio),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showTokenBreakdownSheet() {
    final hasDetail = _tokInput > 0 || _tokOutput > 0;
    final hitRate = _tokInput > 0
        ? '${((_tokCachedInput / _tokInput) * 100).toStringAsFixed(1)}%'
        : '—';
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF14151A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF3F3F46),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                children: [
                  const Icon(Icons.bolt_rounded, color: Color(0xFFFBBF24), size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Token 阶段明细',
                      style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                  ),
                  Text(
                    _tokensUsed > 0 ? _fmtTokens(_tokensUsed) : '—',
                    style: const TextStyle(color: Color(0xFFFBBF24), fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                hasDetail
                    ? '总计 ${_fmtNum(_tokensUsed)} · 缓存命中率 $hitRate'
                    : '当前主机 Bridge 尚未返回分阶段明细，请确认电脑端 Bridge 已重启至最新版本后下拉刷新。',
                style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 12.5, height: 1.4),
              ),
              if (hasDetail) ...[
                const SizedBox(height: 14),
                _buildRankBars([
                  _RankItem(name: '输入 (Input)', count: 0, tokens: _tokInput),
                  _RankItem(name: '缓存读取 (Cached)', count: 0, tokens: _tokCachedInput),
                  if (_tokCacheWrite > 0) _RankItem(name: '缓存写入 (Write)', count: 0, tokens: _tokCacheWrite),
                  _RankItem(name: '输出 (Output)', count: 0, tokens: _tokOutput),
                  if (_tokReasoning > 0) _RankItem(name: '推理输出 (Reasoning)', count: 0, tokens: _tokReasoning),
                ], const [
                  Color(0xFF60A5FA),
                  Color(0xFF2DD4BF),
                  Color(0xFF818CF8),
                  Color(0xFFFBBF24),
                  Color(0xFFF472B6),
                ]),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOverviewTab(String avgPerThread, String replyRatio) {
    return RefreshIndicator(
      color: const Color(0xFF2DD4BF),
      backgroundColor: const Color(0xFF18181C),
      onRefresh: _loadStats,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
        children: [
          if (_error != null)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF3B1A1F),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(_error!, style: const TextStyle(color: Color(0xFFFEE2E2), fontSize: 12.5)),
            ),
          Row(
            children: [
              _heroCard(
                title: '累计消息',
                value: _totalMessages > 0 ? _fmtNum(_totalMessages) : '—',
                sub: _userMessages > 0
                    ? '问 ${_fmtNum(_userMessages)} · 答 ${_fmtNum(_assistantMessages)}'
                    : '实时聚合',
                accent: const Color(0xFF2DD4BF),
                icon: Icons.chat_bubble_outline_rounded,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: GestureDetector(
                  onTap: _showTokenBreakdownSheet,
                  child: Row(
                    children: [
                      _heroCard(
                        title: 'Token 总消耗',
                        value: _tokensUsed > 0 ? _fmtTokens(_tokensUsed) : '—',
                        sub: _tokensUsed > 0 ? '点击查看阶段明细 ›' : '等待 Bridge 统计',
                        accent: const Color(0xFFFBBF24),
                        icon: Icons.bolt_rounded,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _miniKpi('对话', _fmtNum(_totalThreads), const Color(0xFFA5B4FC)),
              const SizedBox(width: 8),
              _miniKpi('运行中', '$_activeThreads', const Color(0xFF34D399)),
              const SizedBox(width: 8),
              _miniKpi('项目', _fmtNum(_totalProjects), const Color(0xFF60A5FA)),
              const SizedBox(width: 8),
              _miniKpi('均句/会话', avgPerThread, const Color(0xFFF472B6)),
            ],
          ),
          if (_tokInput > 0 || _tokOutput > 0) ...[
            const SizedBox(height: 14),
            _sectionCard(
              title: 'Token 阶段明细',
              subtitle: _tokInput > 0
                  ? '缓存命中率 ${((_tokCachedInput / _tokInput) * 100).toStringAsFixed(1)}%'
                  : '来自本地 Codex rollout 统计',
              child: _buildRankBars([
                _RankItem(name: '输入 (Input)', count: 0, tokens: _tokInput),
                _RankItem(name: '缓存读取 (Cached)', count: 0, tokens: _tokCachedInput),
                if (_tokCacheWrite > 0) _RankItem(name: '缓存写入 (Write)', count: 0, tokens: _tokCacheWrite),
                _RankItem(name: '输出 (Output)', count: 0, tokens: _tokOutput),
                if (_tokReasoning > 0) _RankItem(name: '推理输出 (Reasoning)', count: 0, tokens: _tokReasoning),
              ], const [
                Color(0xFF60A5FA),
                Color(0xFF2DD4BF),
                Color(0xFF818CF8),
                Color(0xFFFBBF24),
                Color(0xFFF472B6),
              ]),
            ),
          ],
          const SizedBox(height: 14),
          if (_providers.isNotEmpty) ...[
            _sectionCard(
              title: 'Provider 分布',
              subtitle: '问答比 $replyRatio · 共 ${_providers.length} 种 Provider',
              child: _buildRankBars(_providers, const [
                Color(0xFF2DD4BF),
                Color(0xFF60A5FA),
                Color(0xFFA5B4FC),
                Color(0xFFFBBF24),
                Color(0xFFF472B6),
              ]),
            ),
            const SizedBox(height: 14),
          ],
          _sectionCard(
            title: '主机明细',
            subtitle: '在线 $_onlineHosts/${_hostSummaries.length} · 实时统计已接入 $_hostsResponded 台 · 置顶 $_pinnedThreads',
            child: Column(
              children: _hostSummaries.map((h) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: h.online ? const Color(0xFF34D399) : const Color(0xFF71717A),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          h.name,
                          style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w500),
                        ),
                      ),
                      Text(
                        '${h.projects}项目 · ${h.threads}对话'
                        '${h.messages > 0 ? ' · ${_fmtNum(h.messages)}句' : ''}'
                        '${h.tokens > 0 ? ' · ${_fmtTokens(h.tokens)}' : ''}',
                        style: const TextStyle(
                          color: Color(0xFFA1A1AA),
                          fontSize: 11.5,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTrendsTab(int peakHourIdx, int peakHourVal) {
    final weekdayPoints = const ['一', '二', '三', '四', '五', '六', '日'];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
      children: [
        _sectionCard(
          title: '活动时间分布',
          subtitle: _granularity == _Granularity.hour && peakHourVal > 0
              ? '最活跃时段：${peakHourIdx.toString().padLeft(2, '0')}:00（${_fmtNum(peakHourVal)}）'
              : _granularity == _Granularity.day
                  ? (_daily.isEmpty ? '全部历史（蓝=提问，青=回复）' : '全部历史 ${_daily.first.label} ~ ${_daily.last.label} · 共 ${_daily.length} 天（蓝=提问，青=回复）')
                  : _granularity == _Granularity.week
                      ? '按周聚合趋势'
                      : '按月聚合 · 全部历史（左滑看更早）',
          trailing: _buildGranularitySwitch(),
          child: _InteractiveBarChart(
            points: _activeSeries,
            isHourly: _granularity == _Granularity.hour,
            height: 205,
            scrollable: _granularity != _Granularity.hour,
            emptyText: '暂无该粒度的数据',
            showSplit: _granularity != _Granularity.hour,
            key: ValueKey('trend-${_granularity.name}'),
          ),
        ),
        const SizedBox(height: 14),
        _sectionCard(
          title: '星期活跃分布',
          subtitle: '周一 ~ 周日的活跃频率对比 · 点击柱子查看数值',
          child: _InteractiveBarChart(
            points: List.generate(
              7,
              (i) => _BarPoint(
                key: '周${weekdayPoints[i]}',
                label: weekdayPoints[i],
                user: 0,
                assistant: _weekdays[i],
              ),
            ),
            isHourly: false,
            height: 165,
            scrollable: false,
            showSplit: false,
          ),
        ),
      ],
    );
  }

  Widget _buildRankingTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
      children: [
        if (_models.isNotEmpty) ...[
          _sectionCard(
            title: '模型 Token 排行',
            subtitle: '按实际 tokens_used 排序 Top ${_models.length}',
            child: _buildRankBars(_models, const [
              Color(0xFFFBBF24),
              Color(0xFFFB923C),
              Color(0xFFA5B4FC),
              Color(0xFF60A5FA),
              Color(0xFF2DD4BF),
            ]),
          ),
          const SizedBox(height: 14),
        ],
        if (_efforts.isNotEmpty) ...[
          _sectionCard(
            title: '推理强度分布',
            subtitle: '按 reasoning_effort 统计 Token 与会话数',
            child: _buildRankBars(_efforts, const [
              Color(0xFFF472B6),
              Color(0xFFA5B4FC),
              Color(0xFF60A5FA),
              Color(0xFF2DD4BF),
            ]),
          ),
          const SizedBox(height: 14),
        ],
        if (_topProjects.isNotEmpty) ...[
          _sectionCard(
            title: '最活跃项目 Top ${_topProjects.length}',
            subtitle: '按 Token 与会话数综合排序',
            child: _buildRankBars(_topProjects, const [
              Color(0xFF60A5FA),
              Color(0xFF818CF8),
              Color(0xFF2DD4BF),
              Color(0xFF34D399),
              Color(0xFFFBBF24),
            ]),
          ),
          const SizedBox(height: 14),
        ],
        if (_topThreads.isNotEmpty)
          _sectionCard(
            title: 'Token 最高对话 Top ${_topThreads.length}',
            subtitle: '展示消耗最高的会话明细',
            child: Column(
              children: List.generate(_topThreads.length, (i) {
                final t = _topThreads[i];
                return Padding(
                  padding: EdgeInsets.only(bottom: i == _topThreads.length - 1 ? 0 : 10),
                  child: Row(
                    children: [
                      Container(
                        width: 22,
                        height: 22,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: i < 3
                              ? const Color(0xFFFBBF24).withValues(alpha: 0.18)
                              : const Color(0xFF23232A),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '${i + 1}',
                          style: TextStyle(
                            color: i < 3 ? const Color(0xFFFBBF24) : const Color(0xFFA1A1AA),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white, fontSize: 13),
                            ),
                            Text(
                              [t.hostName, if (t.model.isNotEmpty) t.model].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _fmtTokens(t.tokens),
                        style: const TextStyle(
                          color: Color(0xFFFBBF24),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ),
          ),
      ],
    );
  }

  Widget _buildFunTab(String replyRatio) {
    final totalWeek = _weekdayTotal + _weekendTotal;
    final wdPct = totalWeek > 0 ? ((_weekdayTotal / totalWeek) * 100).round() : 0;
    final wePct = totalWeek > 0 ? 100 - wdPct : 0;
    final avgTokPerThread = _totalThreads > 0 && _tokensUsed > 0
        ? _fmtTokens(_tokensUsed ~/ _totalThreads)
        : '—';

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
      children: [
        Row(
          children: [
            _heroCard(
              title: '夜猫子指数',
              value: '$_nightPct%',
              sub: '22:00-05:00 共 ${_fmtNum(_nightCount)} 次',
              accent: const Color(0xFFA5B4FC),
              icon: Icons.nightlight_round,
            ),
            const SizedBox(width: 10),
            _heroCard(
              title: '最长连胜',
              value: _longestStreak > 0 ? '$_longestStreak 天' : '—',
              sub: '当前连胜 $_currentStreak 天',
              accent: const Color(0xFFFB923C),
              icon: Icons.local_fire_department_rounded,
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            _heroCard(
              title: '最高产单日',
              value: _peakDayTotal > 0 ? _fmtNum(_peakDayTotal) : '—',
              sub: _peakDay.isNotEmpty ? _peakDay : '暂无纪录',
              accent: const Color(0xFF2DD4BF),
              icon: Icons.emoji_events_rounded,
            ),
            const SizedBox(width: 10),
            _heroCard(
              title: '话痨比例',
              value: replyRatio,
              sub: '提问 : AI 回复',
              accent: const Color(0xFFF472B6),
              icon: Icons.record_voice_over_rounded,
            ),
          ],
        ),
        const SizedBox(height: 14),
        _sectionCard(
          title: '工作日 vs 周末',
          subtitle: '工作日 $wdPct%（${_fmtNum(_weekdayTotal)}） · 周末 $wePct%（${_fmtNum(_weekendTotal)}）',
          child: ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: SizedBox(
              height: 14,
              child: Row(
                children: [
                  Expanded(
                    flex: math.max(1, wdPct),
                    child: Container(color: const Color(0xFF60A5FA)),
                  ),
                  Expanded(
                    flex: math.max(1, wePct),
                    child: Container(color: const Color(0xFFF472B6)),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        _sectionCard(
          title: '更多趣味指标',
          subtitle: '基于真实本地会话与 SQLite 记录聚合',
          child: Column(
            children: [
              _funRow('单会话平均 Token', avgTokPerThread, const Color(0xFFFBBF24)),
              _funRow('累计活跃天数', '$_activeDays 天', const Color(0xFF34D399)),
              _funRow('最近活跃时刻', _latestActiveTime.isNotEmpty ? _latestActiveTime : '—', const Color(0xFF60A5FA)),
              _funRow('置顶收藏会话', '$_pinnedThreads 个', const Color(0xFFA5B4FC)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _funRow(String label, String value, Color accent) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(label, style: const TextStyle(color: Color(0xFFE4E4E7), fontSize: 13)),
          ),
          Text(
            value,
            style: TextStyle(
              color: accent,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGranularitySwitch() {
    final items = const [
      (_Granularity.hour, '时'),
      (_Granularity.day, '日'),
      (_Granularity.week, '周'),
      (_Granularity.month, '月'),
    ];
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: const Color(0xFF1F1F26),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF2E2E38), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: items.map((item) {
          final active = _granularity == item.$1;
          return GestureDetector(
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _granularity = item.$1);
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: active ? const Color(0xFF2DD4BF) : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                item.$2,
                style: TextStyle(
                  color: active ? const Color(0xFF0A1414) : const Color(0xFFA1A1AA),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _heroCard({
    required String title,
    required String value,
    required String sub,
    required Color accent,
    required IconData icon,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              accent.withValues(alpha: 0.14),
              const Color(0xFF141418),
            ],
          ),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: accent.withValues(alpha: 0.3), width: 0.9),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 15, color: accent),
                const SizedBox(width: 6),
                Text(title, style: const TextStyle(color: Color(0xFFE4E4E7), fontSize: 12)),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.w800,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 3),
            Text(
              sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }

  Widget _miniKpi(String label, String value, Color accent) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF141418),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFF26262E), width: 0.8),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: TextStyle(
                color: accent,
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 10.5)),
          ],
        ),
      ),
    );
  }

  Widget _sectionCard({
    required String title,
    required String subtitle,
    Widget? trailing,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF141418),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF26262E), width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 11),
                    ),
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                trailing,
              ],
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }

  Widget _buildRankBars(List<_RankItem> items, List<Color> palette) {
    final useTokens = items.any((e) => e.tokens > 0);
    final maxVal = items.fold<int>(
      1,
      (m, e) => math.max(m, useTokens ? e.tokens : e.count),
    );
    return Column(
      children: List.generate(items.length, (i) {
        final item = items[i];
        final val = useTokens ? item.tokens : item.count;
        final ratio = (val / maxVal).clamp(0.03, 1.0);
        final color = palette[i % palette.length];
        return Padding(
          padding: EdgeInsets.only(bottom: i == items.length - 1 ? 0 : 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w500),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    useTokens
                        ? '${_fmtTokens(item.tokens)} · ${item.count}会话'
                        : '${item.count} 会话',
                    style: const TextStyle(
                      color: Color(0xFFA1A1AA),
                      fontSize: 11.5,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: LinearProgressIndicator(
                  value: ratio,
                  minHeight: 7,
                  color: color,
                  backgroundColor: const Color(0xFF23232B),
                ),
              ),
            ],
          ),
        );
      }),
    );
  }
}

class _BarPoint {
  final String key;
  final String label;
  final int user;
  final int assistant;
  int get total => user + assistant;
  const _BarPoint({required this.key, required this.label, required this.user, required this.assistant});
}

class _RankItem {
  final String name;
  final int count;
  final int tokens;
  const _RankItem({required this.name, required this.count, required this.tokens});
}

class _ThreadRank {
  final String hostName;
  final String title;
  final String model;
  final String provider;
  final int tokens;
  const _ThreadRank({
    required this.hostName,
    required this.title,
    required this.model,
    required this.provider,
    required this.tokens,
  });
}

class _HostSummary {
  final String name;
  final bool online;
  final int projects;
  final int threads;
  final int messages;
  final int tokens;
  const _HostSummary({
    required this.name,
    required this.online,
    required this.projects,
    required this.threads,
    required this.messages,
    required this.tokens,
  });
}

class _InteractiveBarChart extends StatefulWidget {
  final List<_BarPoint> points;
  final bool isHourly;
  final double height;
  final bool scrollable;
  final bool showSplit;
  final String emptyText;

  const _InteractiveBarChart({
    super.key,
    required this.points,
    required this.isHourly,
    required this.height,
    required this.scrollable,
    required this.showSplit,
    this.emptyText = '暂无数据',
  });

  @override
  State<_InteractiveBarChart> createState() => _InteractiveBarChartState();
}

class _InteractiveBarChartState extends State<_InteractiveBarChart> {
  int? _selectedIdx;

  @override
  void didUpdateWidget(covariant _InteractiveBarChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_selectedIdx != null && _selectedIdx! >= widget.points.length) {
      _selectedIdx = null;
    }
  }

  String _fmtInt(int n) {
    final s = n.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return buf.toString();
  }

  @override
  Widget build(BuildContext context) {
    final pts = widget.points;
    if (pts.isEmpty) {
      return SizedBox(
        height: widget.height,
        child: Center(
          child: Text(
            widget.emptyText,
            style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 12.5),
          ),
        ),
      );
    }

    final sel = (_selectedIdx != null && _selectedIdx! < pts.length)
        ? pts[_selectedIdx!]
        : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sel != null)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0xFF1D222D),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: const Color(0xFF2DD4BF).withValues(alpha: 0.45),
                width: 0.8,
              ),
            ),
            child: Row(
              children: [
                Text(
                  widget.isHourly ? '${sel.label}:00' : sel.key,
                  style: const TextStyle(
                    color: Color(0xFF2DD4BF),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.showSplit
                        ? '总计 ${_fmtInt(sel.total)}（问 ${_fmtInt(sel.user)} · 答 ${_fmtInt(sel.assistant)}）'
                        : '总计 ${_fmtInt(sel.total)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                GestureDetector(
                  onTap: () => setState(() => _selectedIdx = null),
                  child: const Padding(
                    padding: EdgeInsets.only(left: 4),
                    child: Icon(Icons.close_rounded,
                        size: 14, color: Color(0xFF9CA3AF)),
                  ),
                ),
              ],
            ),
          ),
        SizedBox(
          height: widget.height,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final minBarW = widget.isHourly ? 18.0 : 28.0;
              final targetW = widget.scrollable
                  ? math.max(constraints.maxWidth, pts.length * minBarW)
                  : constraints.maxWidth;
              final chart = GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (details) {
                  final slotW = targetW / pts.length;
                  final idx = (details.localPosition.dx / slotW)
                      .floor()
                      .clamp(0, pts.length - 1);
                  setState(() {
                    _selectedIdx = _selectedIdx == idx ? null : idx;
                  });
                },
                child: SizedBox(
                  width: targetW,
                  height: widget.height,
                  child: CustomPaint(
                    painter: _StackedBarPainter(
                      points: pts,
                      isHourly: widget.isHourly,
                      selectedIndex: _selectedIdx,
                    ),
                  ),
                ),
              );
              if (!widget.scrollable || targetW <= constraints.maxWidth) {
                return chart;
              }
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                reverse: true,
                physics: const BouncingScrollPhysics(),
                child: chart,
              );
            },
          ),
        ),
      ],
    );
  }
}

class _StackedBarPainter extends CustomPainter {
  final List<_BarPoint> points;
  final bool isHourly;
  final int? selectedIndex;

  _StackedBarPainter({
    required this.points,
    required this.isHourly,
    this.selectedIndex,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    const topPad = 20.0;
    const bottomPad = 22.0;
    final chartH = size.height - topPad - bottomPad;
    final maxVal = points.fold<int>(1, (m, p) => math.max(m, p.total));
    final slotW = size.width / points.length;
    final barW = math.max(3.0, math.min(20.0, slotW * 0.68));

    final gridPaint = Paint()
      ..color = const Color(0xFF23232B)
      ..strokeWidth = 0.8;
    for (var i = 0; i <= 3; i++) {
      final y = topPad + chartH * (i / 3);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final hasSelection = selectedIndex != null && selectedIndex! < points.length;
    final labelStep = points.length <= 8
        ? 1
        : points.length <= 16
            ? 2
            : isHourly
                ? 4
                : 5;

    for (var i = 0; i < points.length; i++) {
      final p = points[i];
      final isSel = hasSelection && i == selectedIndex;
      final alpha = hasSelection && !isSel ? 0.38 : 1.0;
      final userPaint = Paint()
        ..color = const Color(0xFF60A5FA).withValues(alpha: alpha);
      final aiPaint = Paint()
        ..color = const Color(0xFF2DD4BF).withValues(alpha: alpha);

      final cx = slotW * i + slotW / 2;
      final totalH = (p.total / maxVal) * chartH;
      final userH = (p.user / maxVal) * chartH;
      final aiH = math.max(0.0, totalH - userH);

      final bottom = topPad + chartH;
      if (aiH > 0) {
        final rect = RRect.fromRectAndCorners(
          Rect.fromLTWH(cx - barW / 2, bottom - aiH, barW, aiH),
          topLeft: p.user == 0 ? const Radius.circular(3) : Radius.zero,
          topRight: p.user == 0 ? const Radius.circular(3) : Radius.zero,
        );
        canvas.drawRRect(rect, aiPaint);
      }
      if (userH > 0) {
        final rect = RRect.fromRectAndCorners(
          Rect.fromLTWH(cx - barW / 2, bottom - aiH - userH, barW, userH),
          topLeft: const Radius.circular(3),
          topRight: const Radius.circular(3),
        );
        canvas.drawRRect(rect, userPaint);
      }

      if (isSel && totalH > 0) {
        final highlight = RRect.fromRectAndCorners(
          Rect.fromLTWH(cx - barW / 2 - 1, bottom - totalH - 1, barW + 2, totalH + 1),
          topLeft: const Radius.circular(4),
          topRight: const Radius.circular(4),
        );
        canvas.drawRRect(
          highlight,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.85)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2,
        );
        final valTp = TextPainter(
          text: TextSpan(
            text: _fmtShort(p.total),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10,
              fontWeight: FontWeight.w700,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final double vx = (cx - valTp.width / 2)
            .clamp(0.0, math.max(0.0, size.width - valTp.width))
            .toDouble();
        valTp.paint(canvas, Offset(vx, math.max(0.0, bottom - totalH - valTp.height - 3)));
      }

      if (isSel || i % labelStep == 0 || i == points.length - 1) {
        final tp = TextPainter(
          text: TextSpan(
            text: p.label,
            style: TextStyle(
              color: isSel ? Colors.white : const Color(0xFF9CA3AF),
              fontSize: 9.5,
              fontWeight: isSel ? FontWeight.w700 : FontWeight.normal,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(cx - tp.width / 2, bottom + 5));
      }
    }

    if (!hasSelection) {
      final peakTp = TextPainter(
        text: TextSpan(
          text: '峰值 ${_fmtShort(maxVal)}',
          style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 10),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      peakTp.paint(canvas, Offset(size.width - peakTp.width, 0));
    }
  }

  static String _fmtShort(int n) {
    if (n >= 10000) return '${(n / 10000).toStringAsFixed(1)}万';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '$n';
  }

  @override
  bool shouldRepaint(covariant _StackedBarPainter old) =>
      old.points != points ||
      old.isHourly != isHourly ||
      old.selectedIndex != selectedIndex;
}
