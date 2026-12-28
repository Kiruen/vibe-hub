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
  bool allowed = false;
  bool enabled = false;
  bool jarvisHoldEnabled = true;
  int holdActivationMs = 520;
  bool hapticEnabled = true;
  bool edgeSnapEnabled = true;
  int ballSizeDp = 60;
  double ballOpacity = 0.92;
  bool jarvisWindowEnabled = true;
  bool jarvisWindowPinned = false;
  Timer? _syncTimer;

  void Function(String hostId, String threadId)? onOpenThread;
  VoidCallback? onOpenJarvis;
  String? activeChatKey;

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
    _syncTimer?.cancel();
    if (_attached) {
      client.removeListener(_scheduleSync);
      jarvis.removeListener(_onJarvisChanged);
      _attached = false;
    }
    super.dispose();
  }

  Future<void> refreshStatus() async {
    try {
      final a = await _channel.invokeMethod<bool>('isAllowed') ?? false;
      final e = await _channel.invokeMethod<bool>('isEnabled') ?? false;
      var changed = (a != allowed || e != enabled);
      allowed = a;
      enabled = e;
      final cfg = await _channel.invokeMethod<Map<Object?, Object?>>('getSettings');
      if (cfg != null) {
        final nextJarvis = cfg['jarvisHoldEnabled'] as bool? ?? jarvisHoldEnabled;
        final nextHold = (cfg['holdActivationMs'] as num?)?.toInt().clamp(350, 900) ?? holdActivationMs;
        final nextHaptic = cfg['hapticEnabled'] as bool? ?? hapticEnabled;
        final nextSnap = cfg['edgeSnapEnabled'] as bool? ?? edgeSnapEnabled;
        final nextSize = (cfg['ballSizeDp'] as num?)?.toInt().clamp(48, 76) ?? ballSizeDp;
        final nextOpacity = (cfg['ballOpacity'] as num?)?.toDouble().clamp(0.45, 1.0) ?? ballOpacity;
        final nextJWin = cfg['jarvisWindowEnabled'] as bool? ?? jarvisWindowEnabled;
        final nextJPin = cfg['jarvisWindowPinned'] as bool? ?? jarvisWindowPinned;
        if (nextJarvis != jarvisHoldEnabled ||
            nextHold != holdActivationMs ||
            nextHaptic != hapticEnabled ||
            nextSnap != edgeSnapEnabled ||
            nextSize != ballSizeDp ||
            (nextOpacity - ballOpacity).abs() > 0.001 ||
            nextJWin != jarvisWindowEnabled ||
            nextJPin != jarvisWindowPinned) {
          jarvisHoldEnabled = nextJarvis;
          holdActivationMs = nextHold;
          hapticEnabled = nextHaptic;
          edgeSnapEnabled = nextSnap;
          ballSizeDp = nextSize;
          ballOpacity = nextOpacity;
          jarvisWindowEnabled = nextJWin;
          jarvisWindowPinned = nextJPin;
          changed = true;
        }
      }
      if (changed) notifyListeners();
      if (enabled) await pushSnapshotNow();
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
    bool? jarvisWindowEnabled,
    bool? jarvisWindowPinned,
  }) async {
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
    } catch (_) {}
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
    if (!enabled) return;
    if (_syncTimer?.isActive == true) return;
    _syncTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(pushSnapshotNow());
    });
  }

  void _onJarvisChanged() {
    if (!enabled) return;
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
    _scheduleSync();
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
      final shortLabel = h.name.contains('-')
          ? h.name.split('-').last
          : (h.name.length > 6 ? h.name.substring(0, 6) : h.name);
      hostsPayload.add({
        'id': h.id,
        'label': shortLabel,
        'online': isOnline,
        'rttMs': rtt,
        'mode': t == ActiveTransport.direct
            ? '直连'
            : (t == ActiveTransport.relay ? '中转' : '离线'),
      });
    }

    final threads = client.allThreads
        .where((t) => !client.getThreadMeta(t.hostId, t.id).hidden)
        .toList();
    int activeCount = 0;
    int unreadCount = 0;
    for (final t in threads) {
      if (t.isActive) activeCount++;
      if (client.isThreadUnread(t)) unreadCount++;
    }

    // Prioritize running threads, then unread, then most recently updated
    threads.sort((a, b) {
      if (a.isActive != b.isActive) return a.isActive ? -1 : 1;
      final aUnread = client.isThreadUnread(a);
      final bUnread = client.isThreadUnread(b);
      if (aUnread != bUnread) return aUnread ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });

    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final threadsPayload = threads.take(4).map((t) {
      String elapsed = '';
      final since = t.activeSince;
      if (t.isActive && since != null && since > 0) {
        final sec = (nowSec - since).clamp(0, 86400);
        elapsed = sec >= 60 ? '${sec ~/ 60}m${sec % 60}s' : '${sec}s';
      }
      final meta = client.getThreadMeta(t.hostId, t.id);
      final alias = meta.alias?.trim() ?? '';
      final title = alias.isNotEmpty
          ? alias
          : (t.title.trim().isNotEmpty ? t.title.trim() : t.preview.trim());
      final hName = client.hosts[t.hostId]?.name ?? t.hostId;
      final hostLabel = hName.contains('-') ? hName.split('-').last : hName;
      return {
        'hostId': t.hostId,
        'threadId': t.id,
        'title': title.isNotEmpty ? title : '未命名对话',
        'hostLabel': hostLabel,
        'active': t.isActive,
        'unread': client.isThreadUnread(t),
        'elapsed': elapsed,
      };
    }).toList();

    return {
      'onlineHosts': onlineHosts,
      'totalHosts': hostList.length,
      'activeCount': activeCount,
      'unreadCount': unreadCount,
      'bestRttMs': bestRtt,
      'hosts': hostsPayload,
      'threads': threadsPayload,
      'jarvisStatus': jarvis.status,
      'jarvisReply': jarvis.reply,
      'jarvisActive': jarvis.active,
    };
  }

  Future<void> pushSnapshotNow() async {
    if (!enabled) return;
    try {
      await _channel.invokeMethod<void>('updateSnapshot', buildSnapshot());
    } catch (_) {}
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onPermissionChanged':
        final ok = call.arguments == true;
        if (ok != allowed) {
          allowed = ok;
          notifyListeners();
        }
        await refreshStatus();
      case 'onJarvisHoldStart':
        await jarvis.startPushToTalk();
      case 'onJarvisHoldRelease':
        await jarvis.finishPushToTalk();
      case 'onJarvisHoldCancel':
        jarvis.cancelPushToTalk();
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
