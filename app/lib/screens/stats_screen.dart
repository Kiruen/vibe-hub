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
  int _onlineHosts = 0;
  int _hostsResponded = 0;

  final List<int> _hourly = List.filled(24, 0);
  List<_BarPoint> _daily = const [];
  List<_BarPoint> _weekly = const [];
  List<_BarPoint> _monthly = const [];
  List<_RankItem> _providers = const [];
  List<_RankItem> _models = const [];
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
    int responded = 0;

    final hourly = List<int>.filled(24, 0);
    final dailyMap = <String, _BarPoint>{};
    final weeklyMap = <String, _BarPoint>{};
    final monthlyMap = <String, _BarPoint>{};
    final provMap = <String, _RankItem>{};
    final modelMap = <String, _RankItem>{};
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

        totalMsg += hm;
        userMsg += hu;
        assistantMsg += ha;
        totalThr += ht;
        activeThr += hact;
        pinnedThr += hpin;
        totalProj += hp;
        tokSum += htok;

        final rawHourly = res['hourly'];
        if (rawHourly is List) {
          for (var i = 0; i < 24 && i < rawHourly.length; i++) {
            hourly[i] += _toInt(rawHourly[i]);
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
            addRank(provMap, (raw['name'] ?? '').toString(),
                _toInt(raw['threads']), _toInt(raw['tokens']));
          }
        }
        for (final raw in (res['models'] as List?) ?? const []) {
          if (raw is Map) {
            addRank(modelMap, (raw['name'] ?? '').toString(),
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
          final day =
              '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
          addBar(dailyMap, day, day.substring(5), 0, 1);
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

    final sortedDaily = dailyMap.values.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final sortedWeekly = weeklyMap.values.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final sortedMonthly = monthlyMap.values.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final sortedProv = provMap.values.toList()
      ..sort((a, b) => b.tokens != a.tokens ? b.tokens.compareTo(a.tokens) : b.count.compareTo(a.count));
    final sortedModels = modelMap.values.toList()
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
      for (var i = 0; i < 24; i++) {
        _hourly[i] = hourly[i];
      }
      _daily = sortedDaily.length > 30 ? sortedDaily.sublist(sortedDaily.length - 30) : sortedDaily;
      _weekly = sortedWeekly.length > 12 ? sortedWeekly.sublist(sortedWeekly.length - 12) : sortedWeekly;
      _monthly = sortedMonthly.length > 12 ? sortedMonthly.sublist(sortedMonthly.length - 12) : sortedMonthly;
      _providers = sortedProv;
      _models = sortedModels.take(8).toList();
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
    final peakHourIdx = _hourly.indexWhere((e) => e == _hourly.reduce(math.max));
    final peakHourVal = peakHourIdx >= 0 ? _hourly[peakHourIdx] : 0;

    return Scaffold(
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
      ),
      body: RefreshIndicator(
        color: const Color(0xFF2DD4BF),
        backgroundColor: const Color(0xFF18181C),
        onRefresh: _loadStats,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
          children: [
            if (_loading)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: LinearProgressIndicator(
                  minHeight: 2,
                  color: Color(0xFF2DD4BF),
                  backgroundColor: Color(0xFF1E293B),
                ),
              ),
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
            // Hero KPI row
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
                _heroCard(
                  title: 'Token 总消耗',
                  value: _tokensUsed > 0 ? _fmtTokens(_tokensUsed) : '—',
                  sub: _tokensUsed > 0 ? _fmtNum(_tokensUsed) : '等待 Bridge 统计',
                  accent: const Color(0xFFFBBF24),
                  icon: Icons.bolt_rounded,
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
            const SizedBox(height: 16),

            // Time-series chart with granularity switcher
            _sectionCard(
              title: '活动时间分布',
              subtitle: _granularity == _Granularity.hour && peakHourVal > 0
                  ? '最活跃时段：${peakHourIdx.toString().padLeft(2, '0')}:00（${_fmtNum(peakHourVal)}）'
                  : _granularity == _Granularity.day
                      ? '近 30 天趋势（蓝=提问，青=回复）'
                      : _granularity == _Granularity.week
                          ? '按周聚合趋势'
                          : '按月聚合趋势',
              trailing: _buildGranularitySwitch(),
              child: SizedBox(
                height: 190,
                child: _activeSeries.isEmpty
                    ? const Center(
                        child: Text(
                          '暂无该粒度的数据',
                          style: TextStyle(color: Color(0xFF9CA3AF), fontSize: 12.5),
                        ),
                      )
                    : CustomPaint(
                        painter: _StackedBarPainter(
                          points: _activeSeries,
                          isHourly: _granularity == _Granularity.hour,
                        ),
                        child: const SizedBox.expand(),
                      ),
              ),
            ),
            const SizedBox(height: 14),

            // Providers
            if (_providers.isNotEmpty) ...[
              _sectionCard(
                title: 'Provider 分布',
                subtitle: '按会话数与 Token 消耗统计',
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

            // Models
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

            // Projects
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

            // Top threads
            if (_topThreads.isNotEmpty) ...[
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
              const SizedBox(height: 14),
            ],

            // Hosts breakdown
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

class _StackedBarPainter extends CustomPainter {
  final List<_BarPoint> points;
  final bool isHourly;

  _StackedBarPainter({required this.points, required this.isHourly});

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    const topPad = 18.0;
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

    final userPaint = Paint()..color = const Color(0xFF60A5FA);
    final aiPaint = Paint()..color = const Color(0xFF2DD4BF);
    final labelStep = points.length <= 8
        ? 1
        : points.length <= 16
            ? 2
            : isHourly
                ? 4
                : 5;

    for (var i = 0; i < points.length; i++) {
      final p = points[i];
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

      if (i % labelStep == 0 || i == points.length - 1) {
        final tp = TextPainter(
          text: TextSpan(
            text: p.label,
            style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 9.5),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(cx - tp.width / 2, bottom + 5));
      }
    }

    // Peak label at top right
    final peakTp = TextPainter(
      text: TextSpan(
        text: '峰值 ${_fmtShort(maxVal)}',
        style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 10),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    peakTp.paint(canvas, Offset(size.width - peakTp.width, 0));
  }

  static String _fmtShort(int n) {
    if (n >= 10000) return '${(n / 10000).toStringAsFixed(1)}万';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '$n';
  }

  @override
  bool shouldRepaint(covariant _StackedBarPainter old) =>
      old.points != points || old.isHourly != isHourly;
}
