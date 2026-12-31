import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/codex_client.dart';
import '../services/eink_mode.dart';
import '../jarvis/controls.dart';
import '../widgets/page_action_button.dart';

enum _Granularity { minute, hour, day, week, month }

class StatsScreen extends StatefulWidget {
  final CodexClient client;
  final int initialTab;
  const StatsScreen({super.key, required this.client, this.initialTab = 0});

  static Iterable<PageAction> navigation(BuildContext context, CodexClient client) sync* {
    String open(int tab) {
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => StatsScreen(client: client, initialTab: tab),
      ));
      return tab == 2 ? '已打开用量排行。' : '已打开活动统计。';
    }
    yield PageAction('打开活动统计', () => open(0), aliases: const ['打开统计','查看用量统计']);
    yield PageAction('打开用量排行', () => open(2), aliases: const ['打开目录用量排行','打开项目排行','打开模型排行']);
  }

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  bool _loading = true;
  bool _requestInFlight = false;
  String? _error;
  _Granularity _granularity = _Granularity.day;

  int _totalMessages = 0;
  int _userMessages = 0;
  int _assistantMessages = 0;
  int _totalChars = 0;
  int _userChars = 0;
  int _assistantChars = 0;
  int _automationMessages = 0;
  int _automationChars = 0;
  int _systemMessages = 0;
  int _systemChars = 0;
  int _wrapperChars = 0;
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
  int _tokenThreads = 0;
  bool _tokenAverageAvailable = true;
  int _detailedThreads = 0;
  int _detailedTokens = 0;
  int _cacheRateInput = 0;
  int _cacheRateRead = 0;
  final _stageThreads = <String, int>{};
  final _unknownStages = <String>{};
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
  final List<int> _hourlyUser = List.filled(24, 0);
  bool _hasHourlySplit = false;
  final List<int> _weekdays = List.filled(7, 0);
  List<_BarPoint> _minuteSeries = const [];
  List<_BarPoint> _hourlySeries = const [];
  final Map<String, Map<String, _BarPoint>> _minuteByHost = {};
  final Map<String, Map<String, _BarPoint>> _hourByHost = {};
  final Map<String, String?> _minuteBefore = {};
  final Map<String, String?> _hourBefore = {};
  final Map<String, bool> _minuteHasMore = {};
  final Map<String, bool> _hourHasMore = {};
  bool _loadingMoreMinute = false;
  bool _loadingMoreHour = false;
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
    JarvisControls.of(widget.client).bind(this, _actions);
    _loadStats();
  }

  @override
  void dispose() {
    JarvisControls.of(widget.client).unbind(this);
    super.dispose();
  }

  Iterable<PageAction> _actions() sync* {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    String rank(List<_RankItem> rows) {
      if (_loading) return '还在加载统计。';
      if (rows.isEmpty) return '这次没查到用量数据。';
      return '按用量排，${rows.take(3).map((e) => "${e.name}，${_fmtNum(e.tokens)}个Token").join("；")}。';
    }
    yield PageAction('播报目录用量排行', () => rank(_topProjects),
        aliases: const ['项目排行','哪个目录用量最高','目录用量排行']);
    yield PageAction('播报模型排行', () => rank(_models), aliases: const ['模型排行','哪个模型用得最多']);
  }

  Future<void> _loadStats() async {
    if (_requestInFlight) return;
    _requestInFlight = true;
    setState(() {
      _loading = true;
      _error = null;
    });

    final hosts = widget.client.hostList;
    final online = hosts.where((h) => h.online).toList();
    final pending = {
      for (final h in online)
        h.id: widget.client.fetchHostStats(h.id)
            .then<Map<String, dynamic>?>((data) => data['totals'] is Map ? data : null)
            .catchError((Object _) => null),
    };
    int totalMsg = 0, userMsg = 0, assistantMsg = 0;
    int totalChars = 0, userChars = 0, assistantChars = 0;
    int autoMsg = 0, autoChars = 0, sysMsg = 0, sysChars = 0, wrapChars = 0;
    int totalThr = 0, activeThr = 0, pinnedThr = 0, totalProj = 0, tokSum = 0;
    int tokIn = 0, tokCachedIn = 0, tokCacheWr = 0, tokOut = 0, tokReas = 0;
    int responded = 0;
    int curStreak = 0, longStreak = 0, wdTotal = 0, weTotal = 0;
    int tokenThreads = 0, detailedThreads = 0, detailedTokens = 0;
    bool tokenAverageAvailable = true;
    int cacheRateInput = 0, cacheRateRead = 0, latestTs = 0;
    final stageThreads = <String, int>{};
    final unknownStages = <String>{};
    String peakDay = '', latestTime = '';
    int peakDayTotal = 0;

    final hourly = List<int>.filled(24, 0);
    final hourlyUser = List<int>.filled(24, 0);
    var hasHourlySplit = true;
    final weekdays = List<int>.filled(7, 0);
    final minuteByHost = <String, Map<String, _BarPoint>>{};
    final hourByHost = <String, Map<String, _BarPoint>>{};
    final minuteBefore = <String, String?>{};
    final hourBefore = <String, String?>{};
    final minuteHasMore = <String, bool>{};
    final hourHasMore = <String, bool>{};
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

    void addRank(Map<String, _RankItem> map, String name, int count, int tokens, {String? identity}) {
      if (name.isEmpty) return;
      final key = identity ?? name;
      final prev = map[key];
      if (prev == null) {
        map[key] = _RankItem(name: name, count: count, tokens: tokens);
      } else {
        map[key] = _RankItem(
          name: name,
          count: prev.count + count,
          tokens: prev.tokens + tokens,
        );
      }
    }

    for (final h in hosts) {
      final localThreads = h.threads.values.where((t) => !t.isArchived).toList();
      if (!h.online) {
        totalThr += localThreads.length;
        pinnedThr += localThreads.where((t) => t.pinned).length;
        totalProj += h.projects.length;
        totalMsg += h.messageCount;
        totalChars += h.charCount;
        hostSummaries.add(_HostSummary(
          name: h.name,
          online: false,
          projects: h.projects.length,
          threads: localThreads.length,
          messages: h.messageCount,
          chars: h.charCount,
          tokens: 0,
        ));
        continue;
      }

      try {
        final res = await pending[h.id];
        if (res == null) throw StateError('Host statistics unavailable');
        responded++;
        final totals = (res['totals'] is Map)
            ? Map<String, dynamic>.from(res['totals'] as Map)
            : const <String, dynamic>{};
        final hm = _toInt(totals['messages'], fallback: h.messageCount);
        final hu = _toInt(totals['userMessages']);
        final ha = _toInt(totals['assistantMessages']);
        final hch = _toInt(totals['chars'], fallback: h.charCount);
        final huch = _toInt(totals['userChars']);
        final hach = _toInt(totals['assistantChars']);
        autoMsg += _toInt(totals['automationMessages']);
        autoChars += _toInt(totals['automationChars']);
        sysMsg += _toInt(totals['systemMessages']);
        sysChars += _toInt(totals['systemChars']);
        wrapChars += _toInt(totals['wrapperChars']);
        final ht = _toInt(totals['threads'], fallback: localThreads.length);
        final hact = totals.containsKey('activeThreads') && totals['activeThreads'] != null
            ? _toInt(totals['activeThreads'])
            : localThreads.where((t) => t.isActive).length;
        final hpin = _toInt(totals['pinnedThreads'],
            fallback: localThreads.where((t) => t.pinned).length);
        final hp = _toInt(totals['projects'], fallback: h.projects.length);
        final htok = _toInt(totals['tokensUsed']);
        final hostTokenThreads = _toInt(totals['tokenThreads']);
        tokenThreads += hostTokenThreads;
        if (htok > 0 && hostTokenThreads == 0) tokenAverageAvailable = false;
        if (totals['tokenBreakdown'] is Map) {
          final tb = totals['tokenBreakdown'] as Map;
          tokIn += _toInt(tb['input']);
          tokCachedIn += _toInt(tb['cachedInput']);
          tokCacheWr += _toInt(tb['cacheWrite']);
          tokOut += _toInt(tb['output']);
          tokReas += _toInt(tb['reasoning']);
          detailedThreads += _toInt(tb['detailedThreads']);
          detailedTokens += _toInt(tb['total']);
          cacheRateInput += _toInt(tb['cacheRateInput']);
          cacheRateRead += _toInt(tb['cacheRateRead']);
          final counts = tb['stageThreads'];
          for (final key in const ['input', 'cachedInput', 'cacheWrite', 'output', 'reasoning']) {
            final count = counts is Map ? counts[key] : null;
            if (count is num) {
              stageThreads.update(key, (n) => n + count.toInt(), ifAbsent: () => count.toInt());
            } else if (_toInt(tb[key]) > 0) {
              unknownStages.add(key);
            }
          }
        }

        totalMsg += hm;
        userMsg += hu;
        assistantMsg += ha;
        totalChars += hch;
        userChars += huch;
        assistantChars += hach;
        totalThr += ht;
        activeThr += hact;
        pinnedThr += hpin;
        totalProj += hp;
        tokSum += htok;

        if (res['fun'] is Map) {
          final f = res['fun'] as Map;
          latestTs = math.max(latestTs, _toInt(f['latestActivityAt']));
        }

        final rawHourly = res['hourly'];
        final rawHourlyUser = res['hourlyUser'];
        if (rawHourly is List) {
          for (var i = 0; i < 24 && i < rawHourly.length; i++) {
            final count = math.max(0, _toInt(rawHourly[i]));
            hourly[i] += count;
            if (rawHourlyUser is List && i < rawHourlyUser.length) {
              hourlyUser[i] += _toInt(rawHourlyUser[i]).clamp(0, count);
            } else if (count > 0) {
              hasHourlySplit = false;
            }
          }
        }
        final rawWeekdays = res['weekdays'];
        if (rawWeekdays is List) {
          for (var i = 0; i < 7 && i < rawWeekdays.length; i++) {
            weekdays[i] += _toInt(rawWeekdays[i]);
          }
        }
        for (final raw in _statsList(res['daily'])) {
          if (raw is Map) {
            final day = (raw['day'] ?? '').toString();
            if (day.isEmpty) continue;
            final label = day.length >= 10 ? day.substring(5) : day;
            addBar(dailyMap, day, label, _toInt(raw['user']), _toInt(raw['assistant']));
          }
        }
        final hostHours = <String, _BarPoint>{};
        for (final raw in _statsList(res['hourlySeries'])) {
          if (raw is Map) {
            final key = (raw['key'] ?? '').toString();
            if (key.isEmpty) continue;
            final label = (raw['label'] ?? (key.length >= 13 ? key.substring(5, 13) : key)).toString();
            addBar(hostHours, key, label, _toInt(raw['user']), _toInt(raw['assistant']));
          }
        }
        if (hostHours.isNotEmpty) {
          hourByHost[h.id] = hostHours;
          final oldest = (hostHours.keys.toList()..sort()).first;
          hourBefore[h.id] = oldest;
          hourHasMore[h.id] = res['hourlySeriesHasMore'] == true;
        }
        final hostMinutes = <String, _BarPoint>{};
        for (final raw in _statsList(res['minuteSeries'])) {
          if (raw is Map) {
            final key = (raw['key'] ?? '').toString();
            if (key.isEmpty) continue;
            final label = (raw['label'] ?? (key.length >= 16 ? key.substring(11, 16) : key)).toString();
            addBar(hostMinutes, key, label, _toInt(raw['user']), _toInt(raw['assistant']));
          }
        }
        if (hostMinutes.isNotEmpty) {
          minuteByHost[h.id] = hostMinutes;
          final oldest = (hostMinutes.keys.toList()..sort()).first;
          minuteBefore[h.id] = oldest;
          minuteHasMore[h.id] = res['minuteSeriesHasMore'] == true;
        }
        for (final raw in _statsList(res['weekly'])) {
          if (raw is Map) {
            final key = (raw['key'] ?? raw['label'] ?? '').toString();
            final label = (raw['label'] ?? key).toString();
            if (key.isEmpty) continue;
            addBar(weeklyMap, key, label, _toInt(raw['user']), _toInt(raw['assistant']));
          }
        }
        for (final raw in _statsList(res['monthly'])) {
          if (raw is Map) {
            final key = (raw['key'] ?? raw['label'] ?? '').toString();
            final label = (raw['label'] ?? key).toString();
            if (key.isEmpty) continue;
            addBar(monthlyMap, key, label, _toInt(raw['user']), _toInt(raw['assistant']));
          }
        }
        for (final raw in _statsList(res['providers'])) {
          if (raw is Map) {
            addRank(provMap, (raw['name'] ?? '').toString().trim().toLowerCase(),
                _toInt(raw['threads']), _toInt(raw['tokens']));
          }
        }
        for (final raw in _statsList(res['models'])) {
          if (raw is Map) {
            addRank(modelMap, (raw['name'] ?? '').toString(),
                _toInt(raw['threads']), _toInt(raw['tokens']));
          }
        }
        for (final raw in _statsList(res['reasoningEfforts'])) {
          if (raw is Map) {
            addRank(effortMap, (raw['name'] ?? '').toString(),
                _toInt(raw['threads']), _toInt(raw['tokens']));
          }
        }
        for (final raw in _statsList(res['topProjects'])) {
          if (raw is Map) {
            addRank(projMap, (raw['name'] ?? '').toString(),
                _toInt(raw['threads']), _toInt(raw['tokens']),
                identity: '${h.id}:${raw['key'] ?? raw['name']}');
          }
        }
        for (final raw in _statsList(res['topThreads'])) {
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
          chars: hch,
          tokens: htok,
        ));
      } catch (_) {
        // Fallback to local cached metadata if host Bridge doesn't support stats.get yet
        totalThr += localThreads.length;
        activeThr += localThreads.where((t) => t.isActive).length;
        pinnedThr += localThreads.where((t) => t.pinned).length;
        totalProj += h.projects.length;
        totalMsg += h.messageCount;
        totalChars += h.charCount;
        hostSummaries.add(_HostSummary(
          name: h.name,
          online: true,
          projects: h.projects.length,
          threads: localThreads.length,
          messages: h.messageCount,
          chars: h.charCount,
          tokens: 0,
          isFallback: true,
        ));
      }
    }

    final totalHr = hourly.fold<int>(0, (a, b) => a + b);
    final derivedNight = hourly[22] + hourly[23] + hourly[0] + hourly[1] + hourly[2] + hourly[3] + hourly[4];
    final nightPct = totalHr > 0 ? ((derivedNight / totalHr) * 100).round() : 0;

    final sortedDaily = dailyMap.values.toList()..sort((a, b) => a.key.compareTo(b.key));
    wdTotal = weekdays.take(5).fold(0, (a, b) => a + b);
    weTotal = weekdays.skip(5).fold(0, (a, b) => a + b);
    final today = DateTime.now();
    final calendarToday = DateTime.utc(today.year, today.month, today.day);
    DateTime? previousDay;
    var streak = 0;
    for (final point in sortedDaily.where((point) => point.total > 0)) {
      final day = DateTime.tryParse('${point.key}T00:00:00Z');
      if (day == null || day.isAfter(calendarToday)) continue;
      streak = previousDay != null && day.difference(previousDay).inDays == 1 ? streak + 1 : 1;
      previousDay = day;
      longStreak = math.max(longStreak, streak);
      if (point.total >= peakDayTotal) {
        peakDay = point.key;
        peakDayTotal = point.total;
      }
    }
    if (previousDay != null && calendarToday.difference(previousDay).inDays <= 1) curStreak = streak;
    if (latestTs > 0) {
      final latest = DateTime.fromMillisecondsSinceEpoch(latestTs);
      latestTime = latest.toIso8601String().substring(0, 16).replaceFirst('T', ' ');
    }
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
      _requestInFlight = false;
      _error = hosts.isEmpty ? '暂无已连接主机'
          : responded < hosts.length ? '已取得 $responded/${hosts.length} 台主机的详细统计，汇总可能不完整。' : null;
      _onlineHosts = online.length;
      _hostsResponded = responded;
      _totalMessages = totalMsg;
      _userMessages = userMsg;
      _assistantMessages = assistantMsg;
      _totalChars = totalChars;
      _userChars = userChars;
      _assistantChars = assistantChars;
      _automationMessages = autoMsg;
      _automationChars = autoChars;
      _systemMessages = sysMsg;
      _systemChars = sysChars;
      _wrapperChars = wrapChars;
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
      _tokenThreads = tokenThreads;
      _tokenAverageAvailable = tokenAverageAvailable;
      _detailedThreads = detailedThreads;
      _detailedTokens = detailedTokens;
      _cacheRateInput = cacheRateInput;
      _cacheRateRead = cacheRateRead;
      _stageThreads..clear()..addAll(stageThreads);
      _unknownStages..clear()..addAll(unknownStages);
      _nightCount = derivedNight;
      _nightPct = nightPct;
      _currentStreak = curStreak;
      _longestStreak = longStreak;
      _peakDay = peakDay;
      _peakDayTotal = peakDayTotal;
      _weekdayTotal = wdTotal;
      _weekendTotal = weTotal;
      _latestActiveTime = latestTime;
      _activeDays = sortedDaily.where((point) => point.total > 0).length;
      _hasHourlySplit = hasHourlySplit;
      for (var i = 0; i < 24; i++) {
        _hourly[i] = hourly[i];
        _hourlyUser[i] = hourlyUser[i];
      }
      for (var i = 0; i < 7; i++) {
        _weekdays[i] = weekdays[i];
      }
      _daily = sortedDaily;
      _weekly = sortedWeekly;
      _monthly = sortedMonthly;
      _hourByHost
        ..clear()
        ..addAll(hourByHost);
      _minuteByHost
        ..clear()
        ..addAll(minuteByHost);
      _hourBefore
        ..clear()
        ..addAll(hourBefore);
      _minuteBefore
        ..clear()
        ..addAll(minuteBefore);
      _hourHasMore
        ..clear()
        ..addAll(hourHasMore);
      _minuteHasMore
        ..clear()
        ..addAll(minuteHasMore);
      _hourlySeries = _mergeHostSeries(_hourByHost);
      _minuteSeries = _mergeHostSeries(_minuteByHost);
      _loadingMoreHour = false;
      _loadingMoreMinute = false;
      _providers = sortedProv;
      _models = sortedModels.take(8).toList();
      _efforts = sortedEfforts;
      _topProjects = sortedProj.take(8).toList();
      _topThreads = threadsList.take(8).toList();
      _hostSummaries = hostSummaries;
    });
  }

  static List<dynamic> _statsList(Object? value) => value is List ? value : const [];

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

  static String _fmtChars(int n) {
    if (n >= 100000000) return '${(n / 100000000).toStringAsFixed(2)}亿';
    if (n >= 1000000) return '${(n / 10000).toStringAsFixed(0)}万';
    if (n >= 10000) return '${(n / 10000).toStringAsFixed(1)}万';
    return _fmtNum(n);
  }

  static List<_BarPoint> _mergeHostSeries(Map<String, Map<String, _BarPoint>> byHost) {
    final merged = <String, _BarPoint>{};
    for (final hostMap in byHost.values) {
      for (final entry in hostMap.entries) {
        final prev = merged[entry.key];
        final p = entry.value;
        if (prev == null) {
          merged[entry.key] = p;
        } else {
          merged[entry.key] = _BarPoint(
            key: p.key,
            label: p.label,
            user: prev.user + p.user,
            assistant: prev.assistant + p.assistant,
          );
        }
      }
    }
    return merged.values.toList()..sort((a, b) => a.key.compareTo(b.key));
  }

  Future<void> _loadMoreSeries(_Granularity granularity) async {
    final isMinute = granularity == _Granularity.minute;
    if (isMinute ? _loadingMoreMinute : _loadingMoreHour) return;
    final hasMoreMap = isMinute ? _minuteHasMore : _hourHasMore;
    final beforeMap = isMinute ? _minuteBefore : _hourBefore;
    final byHost = isMinute ? _minuteByHost : _hourByHost;
    final targets = hasMoreMap.entries
        .where((e) => e.value && (beforeMap[e.key]?.isNotEmpty ?? false))
        .map((e) => e.key)
        .toList();
    if (targets.isEmpty) return;

    setState(() {
      if (isMinute) {
        _loadingMoreMinute = true;
      } else {
        _loadingMoreHour = true;
      }
    });

    final g = isMinute ? 'minute' : 'hour';
    final results = await Future.wait(
      targets.map((hostId) async {
        try {
          final data = await widget.client.fetchHostStatsSeries(
            hostId,
            granularity: g,
            before: beforeMap[hostId],
            limit: 240,
          );
          return (hostId, data);
        } catch (_) {
          return (hostId, null);
        }
      }),
    );

    if (!mounted) return;
    setState(() {
      for (final (hostId, data) in results) {
        if (data == null) continue;
        final hostMap = byHost.putIfAbsent(hostId, () => {});
        String? oldest;
        for (final raw in _statsList(data['items'])) {
          if (raw is! Map) continue;
          final key = (raw['key'] ?? '').toString();
          if (key.isEmpty) continue;
          final fallbackLabel = isMinute
              ? (key.length >= 16 ? key.substring(11, 16) : key)
              : (key.length >= 13 ? key.substring(5, 13) : key);
          final label = (raw['label'] ?? fallbackLabel).toString();
          hostMap[key] = _BarPoint(
            key: key,
            label: label,
            user: _toInt(raw['user']),
            assistant: _toInt(raw['assistant']),
          );
          if (oldest == null || key.compareTo(oldest) < 0) oldest = key;
        }
        final nextBefore = (data['nextBefore'] ?? '').toString();
        final more = data['hasMore'] == true;
        hasMoreMap[hostId] = more;
        if (nextBefore.isNotEmpty) {
          beforeMap[hostId] = nextBefore;
        } else if (oldest != null) {
          beforeMap[hostId] = oldest;
        }
      }
      if (isMinute) {
        _minuteSeries = _mergeHostSeries(_minuteByHost);
        _loadingMoreMinute = false;
      } else {
        _hourlySeries = _mergeHostSeries(_hourByHost);
        _loadingMoreHour = false;
      }
    });
  }

  List<_BarPoint> get _activeSeries {
    switch (_granularity) {
      case _Granularity.minute:
        return _minuteSeries;
      case _Granularity.hour:
        return _hourlySeries;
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
      initialIndex: widget.initialTab,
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
            PageActionButton(
              client: widget.client,
              tooltip: '刷新统计',
              response: '正在刷新统计。',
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

  bool get _hasTokenDetail => _tokenStages.any((stage) => stage.tokens > 0);

  String get _tokenCoverage {
    final parts = <String>[
      if (_tokenThreads > 0 && _detailedThreads > 0) '明细覆盖 ${_fmtNum(_detailedThreads)}/${_fmtNum(_tokenThreads)} 个会话',
      if (_cacheRateInput > 0) '缓存命中率 ${(_cacheRateRead * 100 / _cacheRateInput).toStringAsFixed(1)}%',
    ];
    return parts.isEmpty ? '已读取的各引擎用量记录' : parts.join(' · ');
  }

  List<({String key, String name, int tokens, Color color, String note})> get _tokenStages => [
    (key: 'input', name: '输入', tokens: _tokInput, color: const Color(0xFF60A5FA), note: '输入 Token 包含缓存读取。'),
    (key: 'cachedInput', name: '缓存读取', tokens: _tokCachedInput, color: const Color(0xFF2DD4BF), note: '已计入输入 Token。'),
    (key: 'cacheWrite', name: '缓存写入', tokens: _tokCacheWrite, color: const Color(0xFFF472B6), note: '来自记录中单独上报的缓存写入。'),
    (key: 'output', name: '输出', tokens: _tokOutput, color: const Color(0xFF818CF8), note: '输出 Token 包含已上报的推理输出。'),
    (key: 'reasoning', name: '推理输出', tokens: _tokReasoning, color: const Color(0xFFFBBF24), note: '已计入输出 Token。'),
  ];

  Widget _buildTokenStages() {
    final stages = _tokenStages.where((stage) => stage.tokens > 0).toList();
    final max = stages.fold<int>(1, (value, stage) => math.max(value, stage.tokens));
    return Column(
      children: [
        for (final stage in stages)
          _metricBar(
            stage.name,
            [
              _fmtTokens(stage.tokens),
              if (_stageThreads[stage.key] case final count?) '${_fmtNum(count)} 会话${_unknownStages.contains(stage.key) ? '已确认' : ''}'
              else '会话数未知',
            ].join(' · '),
            stage.tokens / max,
            stage.color,
            () => _showMetric(stage.name,
                '${_fmtNum(stage.tokens)} Token\n${stage.note}'),
          ),
      ],
    );
  }

  void _showMetric(String title, String detail) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF202128),
        title: Text(title, style: const TextStyle(color: Colors.white)),
        content: SelectableText(detail, style: const TextStyle(color: Color(0xFFE4E4E7))),
        actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('关闭'))],
      ),
    );
  }

  void _showTokenBreakdownSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF14151A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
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
                _hasTokenDetail
                    ? '记录总量 ${_fmtNum(_tokensUsed)} · $_tokenCoverage'
                    : '当前没有可用的阶段明细。',
                style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 12.5, height: 1.4),
              ),
              if (_hasTokenDetail) ...[
                const SizedBox(height: 14),
                _buildTokenStages(),
                const SizedBox(height: 6),
                Text(
                  '${_detailedTokens > 0 ? '可拆解 ${_fmtNum(_detailedTokens)} Token。' : ''}'
                  '缓存读取包含在输入中，推理包含在输出中。',
                  style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 11.5),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatusBanner() {
    if (_error == null) return const SizedBox.shrink();
    final isWarning = _hostSummaries.isEmpty || _hostsResponded > 0;
    final bgColor = isWarning ? const Color(0xFF2B2412) : const Color(0xFF3B1A1F);
    final borderColor = isWarning
        ? const Color(0xFFFBBF24).withValues(alpha: 0.35)
        : const Color(0xFFF87171).withValues(alpha: 0.35);
    final textColor = isWarning ? const Color(0xFFFDE68A) : const Color(0xFFFEE2E2);
    final iconColor = isWarning ? const Color(0xFFFBBF24) : const Color(0xFFF87171);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor, width: 0.8),
      ),
      child: Row(
        children: [
          Icon(
            isWarning ? Icons.info_outline_rounded : Icons.error_outline_rounded,
            size: 16,
            color: iconColor,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _error!,
              style: TextStyle(color: textColor, fontSize: 12.5),
            ),
          ),
          TextButton(
            onPressed: _loading ? null : _loadStats,
            style: TextButton.styleFrom(
              foregroundColor: iconColor,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('重试', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }

  Widget _buildRefreshableList(List<Widget> children) {
    return RefreshIndicator(
      color: const Color(0xFF2DD4BF),
      backgroundColor: const Color(0xFF18181C),
      onRefresh: _loadStats,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
        children: children,
      ),
    );
  }

  Widget _buildOverviewTab(String avgPerThread, String replyRatio) {
    return _buildRefreshableList([
      _buildStatusBanner(),
      Row(
        children: [
          _heroCard(
            title: '累计消息',
            value: _totalMessages > 0 ? _fmtNum(_totalMessages) : '—',
            sub: _userMessages + _assistantMessages > 0
                ? '问 ${_fmtNum(_userMessages)} · 答 ${_fmtNum(_assistantMessages)}'
                : '实时聚合',
            accent: const Color(0xFF2DD4BF),
            icon: Icons.chat_bubble_outline_rounded,
          ),
          const SizedBox(width: 10),
          _heroCard(
            title: 'Token 总消耗',
            value: _tokensUsed > 0 ? _fmtTokens(_tokensUsed) : '—',
            sub: _tokensUsed > 0 ? '点击查看阶段明细 ›' : '等待 Bridge 统计',
            accent: const Color(0xFFFBBF24),
            icon: Icons.bolt_rounded,
            onTap: _showTokenBreakdownSheet,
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
      if (_totalChars > 0) ...[
        const SizedBox(height: 8),
        Row(
          children: [
            _miniKpi('总字数', _fmtChars(_totalChars), const Color(0xFF38BDF8)),
            const SizedBox(width: 8),
            _miniKpi('提问字', _userChars > 0 ? _fmtChars(_userChars) : '—', const Color(0xFF60A5FA)),
            const SizedBox(width: 8),
            _miniKpi('回答字', _assistantChars > 0 ? _fmtChars(_assistantChars) : '—', const Color(0xFF2DD4BF)),
            const SizedBox(width: 8),
            _miniKpi(
              '均字/句',
              _totalMessages > 0 ? _fmtNum((_totalChars / _totalMessages).round()) : '—',
              const Color(0xFFFBBF24),
            ),
          ],
        ),
        if (_automationMessages > 0 || _systemMessages > 0 || _wrapperChars > 0) ...[
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Text(
              [
                '仅计真实对话 · 已剔除',
                if (_automationMessages > 0)
                  '自动化 ${_fmtNum(_automationMessages)} 句 (${_fmtChars(_automationChars)} 字)',
                if (_systemMessages > 0)
                  '系统/注入 ${_fmtNum(_systemMessages)} 句 (${_fmtChars(_systemChars)} 字)',
                if (_wrapperChars > 0)
                  '包装文本 ${_fmtChars(_wrapperChars)} 字',
              ].join(' · '),
              style: const TextStyle(color: Color(0xFF71717A), fontSize: 10.5, height: 1.35),
            ),
          ),
        ],
      ],
      if (_hasTokenDetail) ...[
        const SizedBox(height: 14),
        _sectionCard(
          title: 'Token 阶段明细',
          subtitle: _tokenCoverage,
          child: _buildTokenStages(),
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
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: h.online ? const Color(0xFF34D399) : const Color(0xFF71717A),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                h.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w500),
                              ),
                            ),
                            if (h.isFallback) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF2B2412),
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(
                                    color: const Color(0xFFFBBF24).withValues(alpha: 0.4),
                                    width: 0.7,
                                  ),
                                ),
                                child: const Text(
                                  '缓存',
                                  style: TextStyle(color: Color(0xFFFDE68A), fontSize: 9.5, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          [
                            '${h.projects} 项目',
                            '${h.threads} 对话',
                            if (h.tokens > 0) _fmtTokens(h.tokens),
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFA1A1AA),
                            fontSize: 11.5,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        if (h.messages > 0 || h.chars > 0 || !h.online) ...[
                          const SizedBox(height: 2),
                          Text(
                            [
                              if (h.messages > 0) '${_fmtNum(h.messages)} 句',
                              if (h.chars > 0) '${_fmtChars(h.chars)} 字',
                              if (!h.online) '离线未计入运行中/趋势',
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFF71717A),
                              fontSize: 11,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
        ),
      ),
    ]);
  }

  Widget _buildTrendsTab(int peakHourIdx, int peakHourVal) {
    final weekdayPoints = const ['一', '二', '三', '四', '五', '六', '日'];
    final isMinute = _granularity == _Granularity.minute;
    final isHour = _granularity == _Granularity.hour;
    final hasMore = isMinute
        ? _minuteHasMore.values.any((v) => v)
        : isHour
            ? _hourHasMore.values.any((v) => v)
            : false;
    final loadingMore = isMinute ? _loadingMoreMinute : isHour ? _loadingMoreHour : false;

    String trendSubtitle() {
      switch (_granularity) {
        case _Granularity.minute:
          if (_minuteSeries.isEmpty) return '按分钟粒度 · 暂无数据（左滑可加载更多）';
          final suffix = hasMore ? ' · 左滑加载更早' : ' · 已到最早';
          return '${_minuteSeries.first.key} 至 ${_minuteSeries.last.key}$suffix';
        case _Granularity.hour:
          if (_hourlySeries.isEmpty) return '按小时粒度 · 暂无数据（左滑可加载更多）';
          final suffix = hasMore ? ' · 左滑加载更早' : ' · 已到最早';
          return '${_hourlySeries.first.key}:00 至 ${_hourlySeries.last.key}:00$suffix';
        case _Granularity.day:
          return _daily.isEmpty
              ? '暂无消息历史'
              : '${_daily.first.key} 至 ${_daily.last.key} · $_activeDays 个活跃日';
        case _Granularity.week:
          return '按周聚合趋势 · 左滑看更早';
        case _Granularity.month:
          return '按月聚合 · 全部历史（左滑看更早）';
      }
    }

    return _buildRefreshableList([
        _buildStatusBanner(),
        _sectionCard(
          title: '活动时间分布',
          subtitle: trendSubtitle(),
          trailing: _buildGranularitySwitch(),
          child: _InteractiveBarChart(
            points: _activeSeries,
            isHourly: false,
            height: 205,
            scrollable: true,
            emptyText: '暂无该粒度的数据',
            showSplit: true,
            hasMore: hasMore,
            loadingMore: loadingMore,
            onLoadMore: (isMinute || isHour) ? () => _loadMoreSeries(_granularity) : null,
            key: ValueKey('trend-${_granularity.name}'),
          ),
        ),
        const SizedBox(height: 14),
        _sectionCard(
          title: '24 小时活跃分布',
          subtitle: peakHourVal > 0
              ? '全历史时段汇总 · 最活跃 ${peakHourIdx.toString().padLeft(2, '0')}:00（${_fmtNum(peakHourVal)}）'
              : '全历史 00:00 ~ 23:00 活跃频率汇总',
          child: _InteractiveBarChart(
            points: List.generate(
              24,
              (h) => _BarPoint(
                key: '$h',
                label: h.toString().padLeft(2, '0'),
                user: _hasHourlySplit ? _hourlyUser[h] : 0,
                assistant: _hourly[h] - (_hasHourlySplit ? _hourlyUser[h] : 0),
              ),
            ),
            isHourly: true,
            height: 175,
            scrollable: false,
            showSplit: _hasHourlySplit,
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
    return _buildRefreshableList([
        _buildStatusBanner(),
        if (!_loading && _models.isEmpty && _efforts.isEmpty && _topProjects.isEmpty && _topThreads.isEmpty)
          const Center(child: Text('暂无排行数据', style: TextStyle(color: Color(0xFFA1A1AA)))),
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
    final avgTokPerThread = _tokenAverageAvailable && _tokenThreads > 0
        ? _fmtTokens(_tokensUsed ~/ _tokenThreads)
        : '—';

    return _buildRefreshableList([
        _buildStatusBanner(),
        Row(
          children: [
            _heroCard(
              title: '夜猫子指数',
              value: _hourly.every((count) => count == 0) ? '—' : '$_nightPct%',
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
              sub: _userChars > 0
                  ? '字数比 1 : ${(_assistantChars / _userChars).toStringAsFixed(1)}'
                  : '提问 : AI 回复',
              accent: const Color(0xFFF472B6),
              icon: Icons.record_voice_over_rounded,
            ),
          ],
        ),
        const SizedBox(height: 14),
        _sectionCard(
          title: '工作日 vs 周末',
          subtitle: '工作日 $wdPct%（${_fmtNum(_weekdayTotal)}） · 周末 $wePct%（${_fmtNum(_weekendTotal)}）',
          child: totalWeek == 0
              ? Container(
                  height: 18,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFF23232B),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: const Text(
                    '暂无数据',
                    style: TextStyle(color: Color(0xFF9CA3AF), fontSize: 10.5),
                  ),
                )
              : ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: SizedBox(
                    height: 14,
                    child: Row(
                      children: [
                        if (_weekdayTotal > 0) Expanded(
                          flex: _weekdayTotal,
                          child: Container(color: const Color(0xFF60A5FA)),
                        ),
                        if (_weekendTotal > 0) Expanded(
                          flex: _weekendTotal,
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
              _funRow('有用量会话的平均 Token', avgTokPerThread, const Color(0xFFFBBF24)),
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
      (_Granularity.minute, '分'),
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
              duration: EinkTheme.animDurationFor(
                context,
                const Duration(milliseconds: 160),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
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
    VoidCallback? onTap,
  }) {
    final radius = BorderRadius.circular(16);
    final body = Container(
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
        borderRadius: radius,
        border: Border.all(color: accent.withValues(alpha: 0.3), width: 0.9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFFE4E4E7), fontSize: 12),
                ),
              ),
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
    );
    return Expanded(
      child: onTap == null
          ? body
          : Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: radius,
                onTap: onTap,
                child: body,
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
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                maxLines: 1,
                style: TextStyle(
                  color: accent,
                  fontSize: 14.5,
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
    final useTokens = items.any((item) => item.tokens > 0);
    final max = items.fold<int>(
      1, (value, item) => math.max(value, useTokens ? item.tokens : item.count),
    );
    return Column(
      children: [
        for (final (i, item) in items.indexed)
          _metricBar(
            item.name,
            useTokens ? '${_fmtTokens(item.tokens)} · ${_fmtNum(item.count)} 会话'
                : '${_fmtNum(item.count)} 会话',
            (useTokens ? item.tokens : item.count) / max,
            palette[i % palette.length],
            () => _showMetric(item.name, '${_fmtNum(item.tokens)} Token\n${_fmtNum(item.count)} 个会话'),
          ),
      ],
    );
  }

  Widget _metricBar(String name, String value, double ratio, Color color, VoidCallback onTap) {
    return Semantics(
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(name, style: const TextStyle(
                      color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w500,
                    )),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(value, textAlign: TextAlign.end, style: const TextStyle(
                      color: Color(0xFFB4B4BE), fontSize: 11.5,
                      fontFeatures: [FontFeature.tabularFigures()],
                    )),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: LinearProgressIndicator(
                  value: ratio.clamp(0, 1),
                  minHeight: 7,
                  color: color,
                  backgroundColor: const Color(0xFF23232B),
                ),
              ),
            ],
          ),
        ),
      ),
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
  final int chars;
  final int tokens;
  final bool isFallback;
  const _HostSummary({
    required this.name,
    required this.online,
    required this.projects,
    required this.threads,
    required this.messages,
    this.chars = 0,
    required this.tokens,
    this.isFallback = false,
  });
}

class _InteractiveBarChart extends StatefulWidget {
  final List<_BarPoint> points;
  final bool isHourly;
  final double height;
  final bool scrollable;
  final bool showSplit;
  final String emptyText;
  final bool hasMore;
  final bool loadingMore;
  final VoidCallback? onLoadMore;

  const _InteractiveBarChart({
    super.key,
    required this.points,
    required this.isHourly,
    required this.height,
    required this.scrollable,
    required this.showSplit,
    this.emptyText = '暂无数据',
    this.hasMore = false,
    this.loadingMore = false,
    this.onLoadMore,
  });

  @override
  State<_InteractiveBarChart> createState() => _InteractiveBarChartState();
}

class _InteractiveBarChartState extends State<_InteractiveBarChart> {
  int? _selectedIdx;
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController()..addListener(_onScroll);
  }

  void _onScroll() {
    if (!widget.hasMore || widget.loadingMore || widget.onLoadMore == null) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.maxScrollExtent > 0 && pos.pixels >= pos.maxScrollExtent - 160) {
      widget.onLoadMore!();
    }
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _InteractiveBarChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    final i = _selectedIdx;
    if (i != null && i < oldWidget.points.length) {
      final key = oldWidget.points[i].key;
      final next = widget.points.indexWhere((point) => point.key == key);
      _selectedIdx = next < 0 ? null : next;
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
    if (pts.isEmpty || pts.every((point) => point.total == 0)) {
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
                  widget.isHourly
                      ? '${sel.label}:00'
                      : (sel.key.length == 13 && sel.key.contains(' ')
                          ? '${sel.key}:00'
                          : sel.key),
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
                controller: _scrollController,
                scrollDirection: Axis.horizontal,
                reverse: true,
                physics: EinkTheme.scrollPhysicsFor(context),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.loadingMore)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 12),
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Color(0xFF2DD4BF),
                          ),
                        ),
                      ),
                    chart,
                  ],
                ),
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
    final topPad = 20.0;
    final hasDayMarkers = points.any((p) => p.key.length >= 13 && p.key.contains(' '));
    final bottomPad = hasDayMarkers ? 36.0 : 22.0;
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

    final dayLinePaint = Paint()
      ..color = const Color(0xFF2DD4BF).withValues(alpha: 0.28)
      ..strokeWidth = 1.0;
    final drawnDateRanges = <({double left, double right})>[];
    String? prevDay;

    final hasSelection = selectedIndex != null && selectedIndex! < points.length;
    final labelStep = points.length <= 8
        ? 1
        : points.length <= 16
            ? 2
            : isHourly
                ? 4
                : 5;

    final pendingLabels = <({double x, TextPainter tp, bool isSel})>[];
    for (var i = 0; i < points.length; i++) {
      final p = points[i];
      if (hasDayMarkers && p.key.length >= 10) {
        final day = p.key.substring(0, 10);
        if (day != prevDay) {
          final isBoundary = prevDay != null;
          prevDay = day;
          final boundaryX = slotW * i;
          if (isBoundary) {
            canvas.drawLine(
              Offset(boundaryX, topPad),
              Offset(boundaryX, topPad + chartH + 2),
              dayLinePaint,
            );
          }
          final shortDay = day.substring(5); // MM-DD
          final dateTp = TextPainter(
            text: TextSpan(
              text: shortDay,
              style: const TextStyle(
                color: Color(0xFF5EEAD4),
                fontSize: 9.0,
                fontWeight: FontWeight.w600,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          final double dx = (boundaryX + 2.0)
              .clamp(0.0, math.max(0.0, size.width - dateTp.width))
              .toDouble();
          final right = dx + dateTp.width;
          final overlapsDate = drawnDateRanges.any(
            (r) => dx < r.right + 6.0 && right > r.left - 6.0,
          );
          if (!overlapsDate) {
            dateTp.paint(canvas, Offset(dx, topPad + chartH + 20));
            drawnDateRanges.add((left: dx, right: right));
          }
        }
      }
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
        final tickText = hasDayMarkers && p.key.length == 13
            ? '${p.key.substring(11, 13)}时'
            : p.label;
        final tp = TextPainter(
          text: TextSpan(
            text: tickText,
            style: TextStyle(
              color: isSel ? Colors.white : const Color(0xFF9CA3AF),
              fontSize: 9.5,
              fontWeight: isSel ? FontWeight.w700 : FontWeight.normal,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        pendingLabels.add((x: cx - tp.width / 2, tp: tp, isSel: isSel));
      }
    }

    final bottom = topPad + chartH;
    final drawnRanges = <({double left, double right})>[];
    const minLabelGap = 4.0;
    // Draw selected label first so adjacent ticks yield cleanly.
    pendingLabels.sort((a, b) => (b.isSel ? 1 : 0) - (a.isSel ? 1 : 0));
    for (final entry in pendingLabels) {
      final left = entry.x;
      final right = entry.x + entry.tp.width;
      final overlaps = drawnRanges.any(
        (r) => left < r.right + minLabelGap && right > r.left - minLabelGap,
      );
      if (overlaps && !entry.isSel) continue;
      entry.tp.paint(canvas, Offset(left, bottom + 5));
      drawnRanges.add((left: left, right: right));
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
