import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/codex_client.dart';

/// Compact structured record persisted by [RtsBlackboxRecorder].
///
/// Designed for zero-bloat debugging & replay inspection: stores timestamps,
/// event verbs, concise metadata summaries, and optional tiny payload fields
/// (never raw prompts, secrets, or large tool stdout).
class RtsBlackboxEntry {
  const RtsBlackboxEntry({
    required this.seq,
    required this.ts,
    required this.source,
    required this.verb,
    required this.summary,
    this.ok = true,
    this.hostId,
    this.threadId,
    this.entityId,
    this.payload,
  });

  final int seq;
  final int ts;
  final String source; // 'bg' | 'live' | 'api' | 'ai' | 'ui' | 'sys'
  final String verb;
  final String summary;
  final bool ok;
  final String? hostId;
  final String? threadId;
  final String? entityId;
  final Map<String, dynamic>? payload;

  Map<String, dynamic> toJson() => {
        'seq': seq,
        'ts': ts,
        'src': source,
        'verb': verb,
        'msg': summary,
        'ok': ok,
        if (hostId != null && hostId!.isNotEmpty) 'host': hostId,
        if (threadId != null && threadId!.isNotEmpty) 'thread': threadId,
        if (entityId != null && entityId!.isNotEmpty) 'ent': entityId,
        if (payload != null && payload!.isNotEmpty) 'data': payload,
      };

  static RtsBlackboxEntry? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final verb = raw['verb']?.toString() ?? '';
    final msg = raw['msg']?.toString() ?? '';
    if (verb.isEmpty && msg.isEmpty) return null;
    return RtsBlackboxEntry(
      seq: (raw['seq'] as num?)?.toInt() ?? 0,
      ts: (raw['ts'] as num?)?.toInt() ?? 0,
      source: raw['src']?.toString() ?? 'bg',
      verb: verb,
      summary: msg,
      ok: raw['ok'] is bool ? raw['ok'] as bool : true,
      hostId: raw['host']?.toString(),
      threadId: raw['thread']?.toString(),
      entityId: raw['ent']?.toString(),
      payload: raw['data'] is Map
          ? Map<String, dynamic>.from(raw['data'] as Map)
          : null,
    );
  }
}

/// Persistent, bounded, ultra-lightweight **Background Battle Blackbox Recorder**.
///
/// Runs globally from app startup (default **ON**), capturing thread events,
/// battle state transitions, errors, and Red Alert API/AI commands into a
/// rolling JSONL log file even when the user is **NOT** inside
/// `BattlefieldScreen`.
class RtsBlackboxRecorder extends ChangeNotifier {
  RtsBlackboxRecorder({
    this.maxMemoryEntries = 300,
    this.maxDiskLines = 3000,
    this.maxDiskBytes = 1024 * 1024, // 1 MB hard cap
    this.flushBatchSize = 20,
    this.flushDelay = const Duration(milliseconds: 1200),
  });

  static const String _prefsKey = 'battlefield_bg_recording_enabled_v1';
  static final RtsBlackboxRecorder instance = RtsBlackboxRecorder();

  final int maxMemoryEntries;
  final int maxDiskLines;
  final int maxDiskBytes;
  final int flushBatchSize;
  final Duration flushDelay;

  final ListQueue<RtsBlackboxEntry> _ring = ListQueue<RtsBlackboxEntry>();
  final List<RtsBlackboxEntry> _dirty = <RtsBlackboxEntry>[];

  bool _enabled = true; // Default ON as requested
  bool _initialized = false;
  int _seq = 1;
  int _diskBytesCache = 0;
  File? _logFile;
  Timer? _flushTimer;
  Future<void>? _flushInFlight;
  CodexClient? _attachedClient;
  ThreadEventHandler? _clientHandler;

  bool get enabled => _enabled;
  bool get initialized => _initialized;
  bool get isAttached => _attachedClient != null;
  int get entryCount => _ring.length;
  int get diskBytes => _diskBytesCache;
  String get logFilePath => _logFile?.path ?? '';

  /// Initializes storage & loads persisted toggle state (default `true`).
  /// Safe to call repeatedly.
  Future<void> init({Directory? storageDirOverride}) async {
    if (_initialized && storageDirOverride == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getBool(_prefsKey);
      if (saved != null) _enabled = saved;
    } catch (_) {
      // Keep default ON if SharedPreferences unavailable (e.g. isolated test).
    }

    if (!kIsWeb) {
      try {
        final base = storageDirOverride ?? await getApplicationSupportDirectory();
        final dir = Directory('${base.path}/battlefield_logs');
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        final file = File('${dir.path}/blackbox.jsonl');
        _logFile = file;
        await _loadTailFromDisk(file);
      } catch (e) {
        debugPrint('RtsBlackboxRecorder init warning: $e');
      }
    }

    _initialized = true;
    record(
      source: 'sys',
      verb: 'recorder_ready',
      summary: _enabled ? '后台战斗黑匣子已就绪（默认开启）' : '后台战斗黑匣子已就绪（当前已暂停）',
      bypassEnabled: true,
    );
    notifyListeners();
  }

  Future<void> _loadTailFromDisk(File file) async {
    if (!await file.exists()) {
      _diskBytesCache = 0;
      return;
    }
    try {
      final len = await file.length();
      _diskBytesCache = len;
      final content = await file.readAsString();
      final lines = const LineSplitter().convert(content);
      final start = lines.length > maxMemoryEntries
          ? lines.length - maxMemoryEntries
          : 0;
      _ring.clear();
      var maxSeq = 0;
      for (var i = lines.length - 1; i >= start; i--) {
        final line = lines[i].trim();
        if (line.isEmpty) continue;
        try {
          final entry = RtsBlackboxEntry.fromJson(jsonDecode(line));
          if (entry != null) {
            _ring.addLast(entry);
            if (entry.seq > maxSeq) maxSeq = entry.seq;
          }
        } catch (_) {}
      }
      _seq = maxSeq + 1;
    } catch (_) {}
  }

  /// Attaches globally to [CodexClient] so events are recorded even when
  /// `BattlefieldScreen` is NOT open.
  void attachToClient(CodexClient client) {
    if (identical(_attachedClient, client)) return;
    detachFromClient();
    _attachedClient = client;
    _clientHandler = _handleClientThreadEvent;
    client.addThreadEventListener(_clientHandler!);
    if (_enabled) {
      record(
        source: 'bg',
        verb: 'bg_attached',
        summary: '已挂载后台全局事件录制器',
      );
    }
    notifyListeners();
  }

  void detachFromClient() {
    if (_attachedClient != null && _clientHandler != null) {
      _attachedClient!.removeThreadEventListener(_clientHandler!);
    }
    _attachedClient = null;
    _clientHandler = null;
  }

  void _handleClientThreadEvent(
    String hostId,
    String threadId,
    Map<String, dynamic> ev,
  ) {
    if (!_enabled) return;
    final rawKind = ev['kind']?.toString() ?? 'event';
    final item = ev['item'];
    String summary;
    Map<String, dynamic>? payload;
    var ok = true;

    if (item is Map) {
      final itemKind = item['kind']?.toString() ?? 'item';
      final itemStatus = item['status']?.toString() ?? '';
      final rawTitle = (item['title'] ?? item['command'] ?? item['name'] ?? '')
          .toString()
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      final shortTitle = rawTitle.length > 72
          ? '${rawTitle.substring(0, 72)}…'
          : rawTitle;
      summary = shortTitle.isEmpty
          ? '$rawKind · $itemKind${itemStatus.isNotEmpty ? " ($itemStatus)" : ""}'
          : '$rawKind · $itemKind · $shortTitle';
      ok = itemStatus != 'failed' && itemStatus != 'error';
      payload = {
        'itemKind': itemKind,
        if (itemStatus.isNotEmpty) 'status': itemStatus,
      };
    } else {
      final errText = ev['error']?.toString() ?? ev['message']?.toString() ?? '';
      if (rawKind.contains('error')) {
        ok = false;
        final shortErr = errText.length > 80 ? '${errText.substring(0, 80)}…' : errText;
        summary = shortErr.isEmpty ? rawKind : '$rawKind: $shortErr';
      } else {
        summary = rawKind;
      }
    }

    final hostShort = _attachedClient?.hostShortLabel(hostId) ?? hostId;
    final threadTitle = _attachedClient?.hosts[hostId]?.threads[threadId]?.title;
    final prefix = (threadTitle != null && threadTitle.isNotEmpty)
        ? '[$hostShort] ${_truncate(threadTitle, 20)}'
        : '[$hostShort] ${_truncate(threadId, 12)}';

    record(
      source: 'bg',
      verb: rawKind,
      summary: '$prefix · $summary',
      ok: ok,
      hostId: hostId,
      threadId: threadId,
      payload: payload,
    );
  }

  String _truncate(String s, int max) =>
      s.length <= max ? s : '${s.substring(0, max)}…';

  /// Turns background recording ON or OFF and persists the setting.
  Future<void> setEnabled(bool next) async {
    if (_enabled == next) return;
    if (!next) {
      record(
        source: 'sys',
        verb: 'recorder_paused',
        summary: '用户已暂停后台录制',
        bypassEnabled: true,
      );
      _enabled = false;
    } else {
      _enabled = true;
      record(
        source: 'sys',
        verb: 'recorder_resumed',
        summary: '用户已开启后台录制',
        bypassEnabled: true,
      );
    }
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefsKey, _enabled);
    } catch (_) {}
    await flushNow();
  }

  /// Appends a structured event entry into the in-memory ring and batched disk queue.
  void record({
    required String source,
    required String verb,
    required String summary,
    bool ok = true,
    String? hostId,
    String? threadId,
    String? entityId,
    Map<String, dynamic>? payload,
    bool bypassEnabled = false,
  }) {
    if (!_enabled && !bypassEnabled) return;
    final entry = RtsBlackboxEntry(
      seq: _seq++,
      ts: DateTime.now().millisecondsSinceEpoch,
      source: source,
      verb: verb,
      summary: summary,
      ok: ok,
      hostId: hostId,
      threadId: threadId,
      entityId: entityId,
      payload: payload,
    );
    _ring.addFirst(entry);
    while (_ring.length > maxMemoryEntries) {
      _ring.removeLast();
    }
    if (_logFile != null) {
      _dirty.add(entry);
      if (_dirty.length >= flushBatchSize) {
        unawaited(flushNow());
      } else {
        _flushTimer ??= Timer(flushDelay, () {
          _flushTimer = null;
          unawaited(flushNow());
        });
      }
    }
    notifyListeners();
  }

  /// Newest-first snapshot of recent recorded entries.
  List<RtsBlackboxEntry> recentEntries({int limit = 200}) {
    if (limit <= 0) return const [];
    return _ring.take(limit).toList();
  }

  /// Forces any queued entries to be flushed to disk and trimmed if over cap.
  Future<void> flushNow() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_flushInFlight != null) {
      await _flushInFlight;
    }
    final file = _logFile;
    if (file == null || _dirty.isEmpty) return;

    final batch = List<RtsBlackboxEntry>.of(_dirty);
    _dirty.clear();

    final future = _writeAndTrim(file, batch);
    _flushInFlight = future;
    try {
      await future;
    } finally {
      if (identical(_flushInFlight, future)) _flushInFlight = null;
    }
  }

  Future<void> _writeAndTrim(File file, List<RtsBlackboxEntry> batch) async {
    try {
      final buf = StringBuffer();
      for (final e in batch) {
        buf.writeln(jsonEncode(e.toJson()));
      }
      await file.writeAsString(buf.toString(), mode: FileMode.append, flush: true);
      final len = await file.length();
      _diskBytesCache = len;
      if (len > maxDiskBytes) {
        await _trimFile(file);
      }
    } catch (e) {
      debugPrint('RtsBlackboxRecorder flush warning: $e');
    }
  }

  Future<void> _trimFile(File file) async {
    try {
      final lines = const LineSplitter().convert(await file.readAsString());
      final keepLines = (maxDiskLines * 0.6).round().clamp(100, maxDiskLines);
      if (lines.length <= keepLines) return;
      final trimmed = lines.sublist(lines.length - keepLines);
      final out = '${trimmed.join('\n')}\n';
      await file.writeAsString(out, flush: true);
      _diskBytesCache = await file.length();
    } catch (_) {}
  }

  /// Exports the full rolling JSONL log text (flushes pending writes first).
  Future<String> exportJsonl() async {
    await flushNow();
    final file = _logFile;
    if (file != null && await file.exists()) {
      try {
        return await file.readAsString();
      } catch (_) {}
    }
    final buf = StringBuffer();
    for (final e in _ring.toList().reversed) {
      buf.writeln(jsonEncode(e.toJson()));
    }
    return buf.toString();
  }

  /// Clears both memory ring buffer and rolling disk file.
  Future<void> clear() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    _dirty.clear();
    _ring.clear();
    final file = _logFile;
    if (file != null && await file.exists()) {
      try {
        await file.writeAsString('', flush: true);
      } catch (_) {}
    }
    _diskBytesCache = 0;
    notifyListeners();
  }

  /// Human-readable disk usage label (`0 B`, `12.4 KB`, `0.85 MB`).
  String formatDiskSize() {
    final b = _diskBytesCache;
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  @override
  void dispose() {
    _flushTimer?.cancel();
    detachFromClient();
    super.dispose();
  }
}
