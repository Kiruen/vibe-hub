import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../jarvis/session.dart';
import '../models/codex_models.dart';
import 'codex_client.dart';

/// Bridges live [CodexClient] telemetry and [JarvisSession] push-to-talk
/// to the Android system floating ball overlay (`vibe/floating_ball`).
class FloatingBallService extends ChangeNotifier {
  static const _channel = MethodChannel('vibe/floating_ball');
  static final _instances = Expando<FloatingBallService>();

  static FloatingBallService of(CodexClient client) =>
      _instances[client] ??= FloatingBallService._(client);

  FloatingBallService._(this.client) : jarvis = JarvisSession.of(client) {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  final CodexClient client;
  final JarvisSession jarvis;

  bool _attached = false;
  bool _disposed = false;
  bool allowed = false;
  bool enabled = false;
  bool jarvisHoldEnabled = true;
  int holdActivationMs = 520;
  bool hapticEnabled = true;
  bool edgeSnapEnabled = true;
  int ballSizeDp = 60;
  double ballOpacity = 0.92;
  int panelFontPercent = 100;
  bool jarvisWindowEnabled = true;
  bool jarvisWindowPinned = false;
  bool _screenInteractive = true;
  String _lastSnapshotSig = '';
  Timer? _syncTimer;
  Timer? _jarvisStateTimer;
  bool _pushInFlight = false;
  bool _pushPending = false;
  bool _pushPendingForce = false;

  void Function(String hostId, String threadId)? onOpenThread;
  VoidCallback? onOpenJarvis;
  String? _activeChatKey;
  String? get activeChatKey => _activeChatKey;
  set activeChatKey(String? key) {
    if (_activeChatKey == key) return;
    _activeChatKey = key;
    unawaited(pushSnapshotNow());
  }

  static String threadKey(String hostId, String threadId) => '$hostId::$threadId';

  Map<String, String> _threadAliases(List<CodexThread> threads) {
    final aliases = <String, String>{};
    final ambiguous = <String>{};
    for (final thread in threads.where((t) => t.id.startsWith('t3:') && !t.isArchived)) {
      final key = threadKey(thread.hostId, thread.id);
      for (final nativeId in thread.nativeThreadIds) {
        final nativeKey = threadKey(thread.hostId, nativeId);
        if (aliases.putIfAbsent(nativeKey, () => key) != key) {
          ambiguous.add(nativeKey);
        }
      }
    }
    ambiguous.forEach(aliases.remove);
    return aliases;
  }

  bool isCurrentThread(String hostId, String threadId) {
    final key = threadKey(hostId, threadId);
    final current = activeChatKey;
    if (key == current) return true;
    if (current == null) return false;
    final aliases = _threadAliases(client.allThreads);
    return (aliases[key] ?? key) == (aliases[current] ?? current);
  }

  void attach() {
    if (_attached) return;
    _attached = true;
    client.addListener(_scheduleSync);
    jarvis.addListener(_onJarvisChanged);
    unawaited(refreshStatus());
    unawaited(
      _channel.invokeMethod<void>('consumePendingLaunch').catchError((_) => null),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _syncTimer?.cancel();
    _jarvisStateTimer?.cancel();
    if (_attached) {
      client.removeListener(_scheduleSync);
      jarvis.removeListener(_onJarvisChanged);
      _attached = false;
    }
    try {
      _channel.setMethodCallHandler(null);
    } catch (_) {}
    super.dispose();
  }

  Future<void> refreshStatus() async {
    try {
      final a = await _channel.invokeMethod<bool>('isAllowed') ?? false;
      final e = await _channel.invokeMethod<bool>('isEnabled') ?? false;
      final interactive = await _channel.invokeMethod<bool>('isScreenInteractive') ?? true;
      _screenInteractive = interactive;
      if (_attached && !_disposed) {
        client.setPowerState(screenInteractive: interactive);
      }
      var changed = (a != allowed || e != enabled);
      allowed = a;
      enabled = e;
      final cfg = await _channel.invokeMethod<Map<Object?, Object?>>('getSettings');
      if (cfg != null) {
        final nextJarvis = cfg['jarvisHoldEnabled'] is bool
            ? cfg['jarvisHoldEnabled'] as bool
            : jarvisHoldEnabled;
        final nextHold = (cfg['holdActivationMs'] as num?)?.toInt().clamp(350, 900) ?? holdActivationMs;
        final nextHaptic = cfg['hapticEnabled'] is bool
            ? cfg['hapticEnabled'] as bool
            : hapticEnabled;
        final nextSnap = cfg['edgeSnapEnabled'] is bool
            ? cfg['edgeSnapEnabled'] as bool
            : edgeSnapEnabled;
        final nextSize = (cfg['ballSizeDp'] as num?)?.toInt().clamp(48, 76) ?? ballSizeDp;
        final nextOpacity = (cfg['ballOpacity'] as num?)?.toDouble().clamp(0.45, 1.0) ?? ballOpacity;
        final nextPanelFont = (cfg['panelFontPercent'] as num?)?.toInt().clamp(85, 125) ?? panelFontPercent;
        final nextJWin = cfg['jarvisWindowEnabled'] is bool
            ? cfg['jarvisWindowEnabled'] as bool
            : jarvisWindowEnabled;
        final nextJPin = cfg['jarvisWindowPinned'] is bool
            ? cfg['jarvisWindowPinned'] as bool
            : jarvisWindowPinned;
        if (nextJarvis != jarvisHoldEnabled ||
            nextHold != holdActivationMs ||
            nextHaptic != hapticEnabled ||
            nextSnap != edgeSnapEnabled ||
            nextSize != ballSizeDp ||
            (nextOpacity - ballOpacity).abs() > 0.001 ||
            nextPanelFont != panelFontPercent ||
            nextJWin != jarvisWindowEnabled ||
            nextJPin != jarvisWindowPinned) {
          jarvisHoldEnabled = nextJarvis;
          holdActivationMs = nextHold;
          hapticEnabled = nextHaptic;
          edgeSnapEnabled = nextSnap;
          ballSizeDp = nextSize;
          ballOpacity = nextOpacity;
          panelFontPercent = nextPanelFont;
          jarvisWindowEnabled = nextJWin;
          jarvisWindowPinned = nextJPin;
          changed = true;
        }
      }
      if (changed) notifyListeners();
      if (enabled) await pushSnapshotNow(force: true);
    } catch (_) {
      // Non-Android or platform channel unavailable (e.g. unit tests)
    }
  }

  Future<void> updateSettings({
    bool? jarvisHoldEnabled,
    int? holdActivationMs,
    bool? hapticEnabled,
    bool? edgeSnapEnabled,
    int? ballSizeDp,
    double? ballOpacity,
    int? panelFontPercent,
    bool? jarvisWindowEnabled,
    bool? jarvisWindowPinned,
  }) async {
    final prevJarvisHold = this.jarvisHoldEnabled;
    final prevHoldMs = this.holdActivationMs;
    final prevHaptic = this.hapticEnabled;
    final prevSnap = this.edgeSnapEnabled;
    final prevSize = this.ballSizeDp;
    final prevOpacity = this.ballOpacity;
    final prevPanelFont = this.panelFontPercent;
    final prevJWin = this.jarvisWindowEnabled;
    final prevJPin = this.jarvisWindowPinned;
    final payload = <String, dynamic>{};
    if (jarvisHoldEnabled != null) {
      this.jarvisHoldEnabled = jarvisHoldEnabled;
      payload['jarvisHoldEnabled'] = jarvisHoldEnabled;
    }
    if (holdActivationMs != null) {
      this.holdActivationMs = holdActivationMs.clamp(350, 900);
      payload['holdActivationMs'] = this.holdActivationMs;
    }
    if (hapticEnabled != null) {
      this.hapticEnabled = hapticEnabled;
      payload['hapticEnabled'] = hapticEnabled;
    }
    if (edgeSnapEnabled != null) {
      this.edgeSnapEnabled = edgeSnapEnabled;
      payload['edgeSnapEnabled'] = edgeSnapEnabled;
    }
    if (ballSizeDp != null) {
      this.ballSizeDp = ballSizeDp.clamp(48, 76);
      payload['ballSizeDp'] = this.ballSizeDp;
    }
    if (ballOpacity != null) {
      this.ballOpacity = ballOpacity.clamp(0.45, 1.0);
      payload['ballOpacity'] = this.ballOpacity;
    }
    if (panelFontPercent != null) {
      this.panelFontPercent = panelFontPercent.clamp(85, 125);
      payload['panelFontPercent'] = this.panelFontPercent;
    }
    if (jarvisWindowEnabled != null) {
      this.jarvisWindowEnabled = jarvisWindowEnabled;
      payload['jarvisWindowEnabled'] = jarvisWindowEnabled;
    }
    if (jarvisWindowPinned != null) {
      this.jarvisWindowPinned = jarvisWindowPinned;
      payload['jarvisWindowPinned'] = jarvisWindowPinned;
    }
    if (payload.isEmpty) return;
    notifyListeners();
    try {
      await _channel.invokeMethod<void>('updateSettings', payload);
    } catch (_) {
      this.jarvisHoldEnabled = prevJarvisHold;
      this.holdActivationMs = prevHoldMs;
      this.hapticEnabled = prevHaptic;
      this.edgeSnapEnabled = prevSnap;
      this.ballSizeDp = prevSize;
      this.ballOpacity = prevOpacity;
      this.panelFontPercent = prevPanelFont;
      this.jarvisWindowEnabled = prevJWin;
      this.jarvisWindowPinned = prevJPin;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> resetPosition() async {
    try {
      await _channel.invokeMethod<void>('resetPosition');
    } catch (_) {}
  }

  Future<void> requestPermission() async {
    try {
      await _channel.invokeMethod<void>('requestPermission');
    } catch (_) {}
  }

  Future<bool> setEnabled(bool next) async {
    try {
      if (next && !allowed) {
        await requestPermission();
        return false;
      }
      final ok = await _channel.invokeMethod<bool>('setEnabled', next) ?? false;
      enabled = ok;
      if (!ok) _syncTimer?.cancel();
      notifyListeners();
      if (ok) await pushSnapshotNow();
      return ok;
    } catch (_) {
      return false;
    }
  }

  Future<void> togglePanel() async {
    try {
      await _channel.invokeMethod<void>('togglePanel');
    } catch (_) {}
  }

  void _scheduleSync() {
    if (!enabled || !_screenInteractive) return;
    if (_syncTimer?.isActive == true) return;
    final delay = client.appResumed
        ? const Duration(milliseconds: 500)
        : const Duration(milliseconds: 1500);
    _syncTimer = Timer(delay, () {
      unawaited(pushSnapshotNow());
    });
  }

  void _onJarvisChanged() {
    if (!enabled || !_screenInteractive) return;
    if (_jarvisStateTimer?.isActive != true) {
      _pushJarvisState();
      _jarvisStateTimer = Timer(const Duration(milliseconds: 120), () {
        _jarvisStateTimer = null;
        if (!_disposed && enabled && _screenInteractive) {
          _pushJarvisState();
        }
      });
    }
    _scheduleSync();
  }

  void _pushJarvisState() {
    unawaited(
      _channel
          .invokeMethod<void>('setJarvisState', {
            'status': jarvis.status,
            'listening': jarvis.pushToTalkActive || jarvis.active,
            'speaking': jarvis.speaking,
            'busy': jarvis.busy,
            'partial': jarvis.partial,
            'heard': jarvis.heard,
            'reply': jarvis.reply,
            'feedback': jarvis.feedback,
          })
          .catchError((_) => null),
    );
  }

  Map<String, dynamic> buildSnapshot() {
    final hostList = client.hostList;
    int onlineHosts = 0;
    int? bestRtt;
    final hostsPayload = <Map<String, dynamic>>[];

    for (final h in hostList) {
      final t = client.transportForHost(h.id);
      final rtt = client.rttForHost(h.id);
      final isOnline = h.online || t == ActiveTransport.direct || t == ActiveTransport.relay;
      if (isOnline) {
        onlineHosts++;
        if (rtt != null && rtt >= 0 && (bestRtt == null || rtt < bestRtt)) {
          bestRtt = rtt;
        }
      }
      final shortLabel = client.hostShortLabel(h.id);
      hostsPayload.add({
        'id': h.id,
        'label': shortLabel,
        'name': h.name,
        'online': isOnline,
        'rttMs': rtt,
        'mode': t == ActiveTransport.direct
            ? '直连'
            : (t == ActiveTransport.relay ? '中转' : (isOnline ? '在线' : '离线')),
      });
    }

    hostsPayload.sort((a, b) => (a['online'] == b['online'])
        ? 0
        : (a['online'] == true ? -1 : 1));
    final threads = client.allThreads
        .where((t) => !t.isArchived && !client.getThreadMeta(t.hostId, t.id).hidden)
        .toList();
    final aliases = _threadAliases(threads);
    final groups = <String, List<CodexThread>>{};
    for (final thread in threads) {
      final key = threadKey(thread.hostId, thread.id);
      (groups[aliases[key] ?? key] ??= []).add(thread);
    }

    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final sorted = groups.entries.map((group) {
      final rows = group.value;
      final t = rows.firstWhere(
        (row) => threadKey(row.hostId, row.id) == group.key,
        orElse: () => rows.first,
      );
      final current = rows.any((row) => threadKey(row.hostId, row.id) == activeChatKey);
      final running = rows.any((row) => row.isActive);
      final unread = rows.any(client.isThreadUnread);
      final starts = rows.where((row) => row.isActive)
          .map((row) => row.activeSince ?? 0)
          .map((start) => start > 1000000000000 ? start ~/ 1000 : start)
          .where((start) => start > 0 && start <= now);
      final elapsed = starts.isEmpty ? '' : _elapsedLabel(now - starts.reduce((a, b) => a < b ? a : b));
      var alias = client.getThreadMeta(t.hostId, t.id).alias?.trim() ?? '';
      if (alias.isEmpty) {
        for (final row in rows) {
          final rowAlias = client.getThreadMeta(row.hostId, row.id).alias?.trim() ?? '';
          if (rowAlias.isNotEmpty) {
            alias = rowAlias;
            break;
          }
        }
      }
      final title = [alias, t.title.trim(), t.preview.trim(), '未命名会话']
          .firstWhere((value) => value.isNotEmpty);
      final updated = rows.map((row) => row.updatedDateTime.millisecondsSinceEpoch)
          .reduce((a, b) => a > b ? a : b);
      return (
        running: running,
        unread: unread,
        updated: updated,
        data: {
          'hostId': t.hostId,
          'threadId': t.id,
          'title': title,
          'hostLabel': client.hostShortLabel(t.hostId),
          'active': running,
          'unread': unread,
          'current': current,
          'elapsed': elapsed,
        },
      );
    }).toList()
      ..sort((a, b) {
        if (a.running != b.running) return a.running ? -1 : 1;
        if (a.unread != b.unread) return a.unread ? -1 : 1;
        return b.updated.compareTo(a.updated);
      });

    return {
      'onlineHosts': onlineHosts,
      'totalHosts': hostList.length,
      'activeCount': sorted.where((row) => row.running).length,
      'unreadCount': sorted.where((row) => row.unread).length,
      'bestRttMs': bestRtt,
      'hosts': hostsPayload,
      'threads': sorted.map((row) => row.data).toList(),
      'jarvisStatus': jarvis.status,
      'jarvisReply': jarvis.reply,
      'jarvisActive': jarvis.active,
    };
  }

  static String _elapsedLabel(int seconds) {
    if (seconds >= 86400) return '${seconds ~/ 86400}天${seconds ~/ 3600 % 24}小时';
    if (seconds >= 3600) return '${seconds ~/ 3600}小时${seconds ~/ 60 % 60}分';
    if (seconds >= 60) return '${seconds ~/ 60}分${seconds % 60}秒';
    return '$seconds秒';
  }

  Future<void> pushSnapshotNow({bool force = false}) async {
    if (_disposed || !enabled || !_screenInteractive) return;
    if (_pushInFlight) {
      _pushPending = true;
      if (force) _pushPendingForce = true;
      return;
    }
    _pushInFlight = true;
    try {
      final snap = buildSnapshot();
      final hosts = (snap['hosts'] as List?) ?? const [];
      final threads = (snap['threads'] as List?) ?? const [];
      final sig = StringBuffer()
        ..write(snap['onlineHosts'])..write('|')
        ..write(snap['totalHosts'])..write('|')
        ..write(snap['activeCount'])..write('|')
        ..write(snap['unreadCount'])..write('|')
        ..write(snap['bestRttMs'])..write('|')
        ..write(snap['jarvisStatus'])..write('|')
        ..write(snap['jarvisReply'])..write('|')
        ..write(snap['jarvisActive'])..write('|')
        ..write(hosts.length)..write('|')
        ..write(threads.length);
      for (final h in hosts) {
        if (h is Map) {
          sig..write('|H:')..write(h['id'])..write(':')..write(h['online'])
             ..write(':')..write(h['mode'])..write(':')..write(h['rttMs'])
             ..write(':')..write(h['label']);
        }
      }
      for (final item in threads) {
        if (item is Map) {
          sig..write('|')..write(item['hostId'])..write(':')..write(item['threadId'])
             ..write(':')..write(item['title'])..write(':')..write(item['hostLabel'])
             ..write(':')..write(item['active'])..write(':')..write(item['unread'])
             ..write(':')..write(item['current'])..write(':')..write(item['elapsed']);
        }
      }
      final nextSig = sig.toString();
      if (!force && nextSig == _lastSnapshotSig) return;
      await _channel.invokeMethod<void>('updateSnapshot', snap);
      _lastSnapshotSig = nextSig;
    } catch (_) {
    } finally {
      _pushInFlight = false;
      if (_pushPending && !_disposed && enabled && _screenInteractive) {
        final nextForce = _pushPendingForce;
        _pushPending = false;
        _pushPendingForce = false;
        unawaited(pushSnapshotNow(force: nextForce));
      } else {
        _pushPending = false;
        _pushPendingForce = false;
      }
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (_disposed) return;
    switch (call.method) {
      case 'onScreenInteractive':
        final map = call.arguments;
        final interactive = map is Map ? (map['interactive'] != false) : true;
        if (_screenInteractive != interactive) {
          _screenInteractive = interactive;
          client.setPowerState(screenInteractive: interactive);
          if (!interactive) {
            _syncTimer?.cancel();
    _jarvisStateTimer?.cancel();
          } else if (enabled) {
            await pushSnapshotNow(force: true);
          }
        }
      case 'onPermissionChanged':
        final ok = call.arguments == true;
        var changed = false;
        if (ok != allowed) {
          allowed = ok;
          changed = true;
        }
        if (!ok && enabled) {
          enabled = false;
          _syncTimer?.cancel();
          _jarvisStateTimer?.cancel();
          changed = true;
        }
        if (changed) notifyListeners();
        await refreshStatus();
      case 'onJarvisHoldStart':
        try {
          await jarvis.startPushToTalk();
        } catch (_) {}
      case 'onJarvisHoldRelease':
        try {
          await jarvis.finishPushToTalk();
        } catch (_) {}
      case 'onJarvisHoldCancel':
        try {
          jarvis.cancelPushToTalk();
        } catch (_) {}
      case 'onOpenJarvis':
        onOpenJarvis?.call();
      case 'onOpenThread':
        final map = call.arguments;
        if (map is Map) {
          final hid = map['hostId']?.toString() ?? '';
          final tid = map['threadId']?.toString() ?? '';
          if (hid.isNotEmpty && tid.isNotEmpty) {
            onOpenThread?.call(hid, tid);
          }
        }
    }
  }
}
