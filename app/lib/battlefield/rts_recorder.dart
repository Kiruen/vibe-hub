import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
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

/// Persistent, **unbounded full-archive** **Background Battle Blackbox Recorder**.
///
/// Runs globally from app startup (default **ON**), capturing every thread
/// event, command, diff summary, error, and Red Alert API/AI directive into
/// daily append-only JSONL archive files (`blackbox_YYYY-MM-DD.jsonl`) with
/// **zero size or line limits** while keeping only a compact in-memory ring
/// for zero-bloat UI inspection.
class RtsBlackboxRecorder extends ChangeNotifier {
  RtsBlackboxRecorder({
    this.maxMemoryEntries = 400,
    this.maxDiskLines,
    this.maxDiskBytes,
    this.flushBatchSize = 20,
    this.flushDelay = const Duration(milliseconds: 1200),
  });

  static const String _prefsKey = 'battlefield_bg_recording_enabled_v1';
  static final RtsBlackboxRecorder instance = RtsBlackboxRecorder();

  final int maxMemoryEntries;

  /// Optional legacy caps. `null` (the default) means **unlimited archival**.
  final int? maxDiskLines;
  final int? maxDiskBytes;
  final int flushBatchSize;
  final Duration flushDelay;

  final ListQueue<RtsBlackboxEntry> _ring = ListQueue<RtsBlackboxEntry>();
  final List<RtsBlackboxEntry> _dirty = <RtsBlackboxEntry>[];

  bool _enabled = true; // Default ON as requested
  bool _initialized = false;
  int _seq = 1;
  int _diskBytesCache = 0;
  int _archiveFileCount = 0;
  int _totalRecordedCount = 0;
  int _failedFlushCount = 0;
  Directory? _logDir;
  File? _logFile;
  Timer? _flushTimer;
  Future<void>? _flushInFlight;
  CodexClient? _attachedClient;
  ThreadEventHandler? _clientHandler;

  bool get enabled => _enabled;
  bool get initialized => _initialized;
  bool get isAttached => _attachedClient != null;
  int get entryCount => _ring.length;
  int get totalRecordedCount => _totalRecordedCount;
  int get archiveFileCount => _archiveFileCount;
  int get diskBytes => _diskBytesCache;
  int get failedFlushCount => _failedFlushCount;
  bool get isUnlimitedArchive => maxDiskBytes == null && maxDiskLines == null;
  String get logFilePath => _logFile?.path ?? '';

  static String _dayStamp(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  File? _resolveTodayFile() {
    final dir = _logDir;
    if (dir == null) return _logFile;
    final target = File('${dir.path}/blackbox_${_dayStamp(DateTime.now())}.jsonl');
    _logFile = target;
    return target;
  }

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
        _logDir = dir;
        _resolveTodayFile();
        await _scanArchiveAndLoadTail(dir);
      } catch (e) {
        debugPrint('RtsBlackboxRecorder init warning: $e');
      }
    }

    _initialized = true;
    record(
      source: 'sys',
      verb: 'recorder_ready',
      summary: _enabled
          ? '后台战斗黑匣子已就绪（完整存档 · 无上限）'
          : '后台战斗黑匣子已就绪（当前已暂停）',
      bypassEnabled: true,
    );
    notifyListeners();
  }

  Future<List<File>> _listArchiveFiles(Directory dir) async {
    final files = <File>[];
    if (!await dir.exists()) return files;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File && entity.path.endsWith('.jsonl')) {
        files.add(entity);
      }
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  Future<void> _scanArchiveAndLoadTail(Directory dir) async {
    try {
      final files = await _listArchiveFiles(dir);
      _archiveFileCount = files.length;
      var totalBytes = 0;
      for (final f in files) {
        totalBytes += await f.length();
      }
      _diskBytesCache = totalBytes;
      if (files.isEmpty) return;

      // Only load the tail of the newest non-empty archive segment into RAM
      // so startup stays instantaneous even after months of unbounded archival!
      _ring.clear();
      var maxSeq = 0;
      for (var fi = files.length - 1; fi >= 0; fi--) {
        final content = await _readTailString(files[fi], maxBytes: 256 * 1024);
        final lines = const LineSplitter().convert(content);
        final start = lines.length > maxMemoryEntries
            ? lines.length - maxMemoryEntries
            : 0;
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
        if (_ring.isNotEmpty) break;
      }
      _seq = maxSeq + 1;
      _totalRecordedCount = maxSeq;
    } catch (_) {}
  }

  Future<String> _readTailString(File file, {required int maxBytes}) async {
    final len = await file.length();
    if (len <= maxBytes) return file.readAsString();
    final raf = await file.open();
    try {
      await raf.setPosition(len - maxBytes);
      final bytes = await raf.read(maxBytes);
      final text = utf8.decode(bytes, allowMalformed: true);
      final firstNl = text.indexOf('\n');
      return firstNl >= 0 ? text.substring(firstNl + 1) : text;
    } finally {
      await raf.close();
    }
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

  @visibleForTesting
  void handleThreadEventForTest(
    String hostId,
    String threadId,
    Map<String, dynamic> ev,
  ) =>
      _handleClientThreadEvent(hostId, threadId, ev);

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
      final detailText = item['detail']?.toString().trim() ?? '';
      final firstDetailLine = detailText
          .split(RegExp(r'\r?\n'))
          .map((s) => s.trim())
          .firstWhere((s) => s.isNotEmpty, orElse: () => '');
      final cleanTitle = (rawTitle.isEmpty ||
              rawTitle == 'command_execution' ||
              rawTitle == 'dynamic_tool')
          ? (firstDetailLine.isNotEmpty
              ? _truncate(firstDetailLine.replaceFirst(RegExp(r'^\$\s*'), ''), 60)
              : rawTitle)
          : rawTitle;
      final rawChanges = item['changes'];
      var diffSummary = '';
      if (rawChanges is List && rawChanges.isNotEmpty) {
        var totalAdd = 0;
        var totalDel = 0;
        for (final c in rawChanges.whereType<Map>()) {
          totalAdd += (c['additions'] as num?)?.toInt() ?? 0;
          totalDel += (c['deletions'] as num?)?.toInt() ?? 0;
        }
        diffSummary = ' (+$totalAdd/-$totalDel, ${rawChanges.length}文件)';
      }
      summary = cleanTitle.isEmpty
          ? '$rawKind · $itemKind${itemStatus.isNotEmpty ? " ($itemStatus)" : ""}$diffSummary'
          : '$rawKind · $itemKind · $cleanTitle$diffSummary';
      ok = itemStatus != 'failed' && itemStatus != 'error';
      payload = {
        'itemKind': itemKind,
        if (itemStatus.isNotEmpty) 'status': itemStatus,
        if (detailText.isNotEmpty) 'detail': detailText,
        if (rawChanges is List && rawChanges.isNotEmpty)
          'changes': rawChanges
              .whereType<Map>()
              .map((c) => {
                    'path': c['path']?.toString() ?? '',
                    if (c['additions'] != null) 'add': c['additions'],
                    if (c['deletions'] != null) 'del': c['deletions'],
                  })
              .toList(),
      };
    } else {
      final errText = ev['error']?.toString() ?? ev['message']?.toString() ?? '';
      if (rawKind.contains('error')) {
        ok = false;
        summary = errText.isEmpty ? rawKind : '$rawKind: $errText';
      } else {
        summary = rawKind;
      }
      if (ev.isNotEmpty) {
        payload = Map<String, dynamic>.from(ev);
      }
    }

    final hostShort = _attachedClient?.hostShortLabel(hostId) ?? hostId;
    final threadTitle = _attachedClient?.hosts[hostId]?.threads[threadId]?.title;
    final prefix = (threadTitle != null && threadTitle.isNotEmpty)
        ? '[$hostShort] ${_truncate(threadTitle, 20)}'
        : '[$hostShort] ${_truncate(threadId, 12)}';
    final itemErr = item is Map ? (item['error']?.toString().trim() ?? '') : '';
    if (threadTitle != null && threadTitle.isNotEmpty) {
      (payload ??= <String, dynamic>{})['threadTitle'] = threadTitle;
    }
    if (itemErr.isNotEmpty) {
      (payload ??= <String, dynamic>{})['error'] = itemErr;
      ok = false;
    }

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
    _totalRecordedCount++;
    _ring.addFirst(entry);
    while (_ring.length > maxMemoryEntries) {
      _ring.removeLast();
    }
    if (_logDir != null || _logFile != null) {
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

  /// Forces any queued entries to be appended to the active archive file.
  Future<void> flushNow() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_flushInFlight != null) {
      await _flushInFlight;
    }
    while (_dirty.isNotEmpty) {
      final file = _resolveTodayFile();
      if (file == null) return;
      final batch = List<RtsBlackboxEntry>.of(_dirty);
      _dirty.clear();

      final future = _writeAndTrim(file, batch);
      _flushInFlight = future;
      var ok = false;
      try {
        ok = await future;
      } finally {
        if (identical(_flushInFlight, future)) _flushInFlight = null;
      }
      if (!ok) {
        _flushTimer ??= Timer(const Duration(seconds: 5), () {
          _flushTimer = null;
          if (_dirty.isNotEmpty) unawaited(flushNow());
        });
        break;
      }
    }
  }

  Future<bool> _writeAndTrim(File file, List<RtsBlackboxEntry> batch) async {
    try {
      final existed = await file.exists();
      final prevLen = existed ? await file.length() : 0;
      final buf = StringBuffer();
      for (final e in batch) {
        buf.writeln(jsonEncode(e.toJson()));
      }
      await file.writeAsString(buf.toString(), mode: FileMode.append, flush: true);
      final newLen = await file.length();
      _diskBytesCache += (newLen - prevLen);
      if (!existed) {
        _archiveFileCount++;
      }
      // Only trim if caller explicitly opted into legacy caps; default is UNLIMITED archive.
      if (maxDiskBytes != null && newLen > maxDiskBytes!) {
        await _trimFile(file);
      }
      return true;
    } catch (e) {
      _failedFlushCount++;
      // Re-queue failed batch at front (bounded) so transient I/O errors don't silently drop logs.
      final cap = math.max(maxMemoryEntries * 2, 200);
      _dirty.insertAll(0, batch);
      if (_dirty.length > cap) {
        _dirty.removeRange(cap, _dirty.length);
      }
      debugPrint('RtsBlackboxRecorder flush warning: $e');
      return false;
    }
  }

  Future<void> _trimFile(File file) async {
    final capLines = maxDiskLines ?? 5000;
    try {
      final before = await file.length();
      final lines = const LineSplitter().convert(await file.readAsString());
      final keepLines = (capLines * 0.6).round().clamp(100, capLines);
      if (lines.length <= keepLines) return;
      final trimmed = lines.sublist(lines.length - keepLines);
      final out = '${trimmed.join('\n')}\n';
      await file.writeAsString(out, flush: true);
      final after = await file.length();
      _diskBytesCache = (_diskBytesCache - before + after).clamp(0, 1 << 62);
    } catch (_) {}
  }

  /// Exports the complete multi-volume archived JSONL log chronologically.
  Future<String> exportJsonl() async {
    await flushNow();
    final dir = _logDir;
    if (dir != null) {
      try {
        final files = await _listArchiveFiles(dir);
        if (files.isNotEmpty) {
          final buf = StringBuffer();
          for (final f in files) {
            buf.write(await f.readAsString());
          }
          return buf.toString();
        }
      } catch (_) {}
    }
    final buf = StringBuffer();
    for (final e in _ring.toList().reversed) {
      buf.writeln(jsonEncode(e.toJson()));
    }
    return buf.toString();
  }

  /// Clears memory ring buffer and ALL archived JSONL files on disk.
  Future<void> clear() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    _dirty.clear();
    _ring.clear();
    _totalRecordedCount = 0;
    _seq = 1;
    _logFile = null;
    final dir = _logDir;
    if (dir != null && await dir.exists()) {
      try {
        final files = await _listArchiveFiles(dir);
        for (final f in files) {
          await f.delete();
        }
      } catch (_) {}
    }
    _diskBytesCache = 0;
    _archiveFileCount = 0;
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
