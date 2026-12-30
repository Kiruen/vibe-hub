import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/codex_models.dart';

class HistoryMessage {
  const HistoryMessage({
    required this.id,
    required this.kind,
    required this.text,
    this.title,
    this.detail,
    this.status = 'completed',
    this.createdAt = 0,
    this.attachmentCount = 0,
    this.model,
  });

  final String id;
  final String kind;
  final String text;
  final String? title;
  final String? detail;
  final String status;
  final int createdAt; // unix seconds
  final int attachmentCount;
  final String? model;

  String get roleGroup {
    switch (kind) {
      case 'user':
        return 'user';
      case 'assistant':
        return 'assistant';
      case 'reasoning':
      case 'tool':
      case 'plan':
      case 'subagent':
        return 'tool';
      default:
        return 'system';
    }
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind,
    'text': text,
    if (title != null && title!.isNotEmpty) 'title': title,
    if (detail != null && detail!.isNotEmpty) 'detail': detail,
    if (status.isNotEmpty) 'status': status,
    if (createdAt > 0) 'createdAt': createdAt,
    if (attachmentCount > 0) 'attachmentCount': attachmentCount,
    if (model != null && model!.isNotEmpty) 'model': model,
  };

  factory HistoryMessage.fromJson(Map<String, dynamic> json) => HistoryMessage(
    id: (json['id'] ?? '').toString(),
    kind: (json['kind'] ?? 'system').toString(),
    text: (json['text'] ?? '').toString(),
    title: json['title']?.toString(),
    detail: json['detail']?.toString(),
    status: (json['status'] ?? 'completed').toString(),
    createdAt: _toInt(json['createdAt']),
    attachmentCount: _toInt(json['attachmentCount']),
    model: json['model']?.toString(),
  );

  factory HistoryMessage.fromChatItem(ChatItem item, {String? model}) {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return HistoryMessage(
      id: item.id,
      kind: item.kind,
      text: item.text,
      title: item.title,
      detail: item.detail,
      status: item.status,
      createdAt: item.createdAt > 0 ? item.createdAt : nowSec,
      attachmentCount: item.attachments.length,
      model: model,
    );
  }

  static int _toInt(Object? raw) =>
      raw is num && raw.isFinite ? raw.toInt() : 0;
}

class HistoryThreadSummary {
  const HistoryThreadSummary({
    required this.hostId,
    required this.hostLabel,
    required this.threadId,
    required this.title,
    this.projectId,
    this.projectName,
    this.provider,
    this.model,
    this.cwd,
    this.messageCount = 0,
    this.charCount = 0,
    this.firstMessageAt = 0,
    this.lastMessageAt = 0,
    this.lastPreview = '',
    this.sizeBytes = 0,
    this.archivedAt = 0,
  });

  final String hostId;
  final String hostLabel;
  final String threadId;
  final String title;
  final String? projectId;
  final String? projectName;
  final String? provider;
  final String? model;
  final String? cwd;
  final int messageCount;
  final int charCount;
  final int firstMessageAt; // unix seconds
  final int lastMessageAt; // unix seconds
  final String lastPreview;
  final int sizeBytes;
  final int archivedAt; // unix seconds

  String get key => '${hostId}::$threadId';

  Map<String, dynamic> toJson() => {
    'hostId': hostId,
    'hostLabel': hostLabel,
    'threadId': threadId,
    'title': title,
    if (projectId != null && projectId!.isNotEmpty) 'projectId': projectId,
    if (projectName != null && projectName!.isNotEmpty) 'projectName': projectName,
    if (provider != null && provider!.isNotEmpty) 'provider': provider,
    if (model != null && model!.isNotEmpty) 'model': model,
    if (cwd != null && cwd!.isNotEmpty) 'cwd': cwd,
    'messageCount': messageCount,
    'charCount': charCount,
    'firstMessageAt': firstMessageAt,
    'lastMessageAt': lastMessageAt,
    'lastPreview': lastPreview,
    'sizeBytes': sizeBytes,
    'archivedAt': archivedAt,
  };

  factory HistoryThreadSummary.fromJson(Map<String, dynamic> json) =>
      HistoryThreadSummary(
        hostId: (json['hostId'] ?? '').toString(),
        hostLabel: (json['hostLabel'] ?? json['hostId'] ?? '').toString(),
        threadId: (json['threadId'] ?? '').toString(),
        title: (json['title'] ?? '').toString(),
        projectId: json['projectId']?.toString(),
        projectName: json['projectName']?.toString(),
        provider: json['provider']?.toString(),
        model: json['model']?.toString(),
        cwd: json['cwd']?.toString(),
        messageCount: HistoryMessage._toInt(json['messageCount']),
        charCount: HistoryMessage._toInt(json['charCount']),
        firstMessageAt: HistoryMessage._toInt(json['firstMessageAt']),
        lastMessageAt: HistoryMessage._toInt(json['lastMessageAt']),
        lastPreview: (json['lastPreview'] ?? '').toString(),
        sizeBytes: HistoryMessage._toInt(json['sizeBytes']),
        archivedAt: HistoryMessage._toInt(json['archivedAt']),
      );
}

class HistorySearchHit {
  const HistorySearchHit({required this.thread, required this.message});
  final HistoryThreadSummary thread;
  final HistoryMessage message;
}

class HistoryStats {
  const HistoryStats({
    required this.threadCount,
    required this.messageCount,
    this.charCount = 0,
    required this.totalBytes,
  });
  final int threadCount;
  final int messageCount;
  final int charCount;
  final int totalBytes;
}

/// Automatically persists detailed message history per conversation on disk so
/// every thread can be browsed, searched, and exported like a chat archive
/// (including while hosts are offline).
class ChatHistoryStore {
  ChatHistoryStore._();
  static final ChatHistoryStore shared = ChatHistoryStore._();

  static const int _maxMessagesPerThread = 5000;
  static const int _maxDetailChars = 16000;
  static const int _maxTextChars = 64000;

  Directory? _overrideDir;
  Directory? _cachedDir;
  Map<String, HistoryThreadSummary>? _index;
  final Map<String, Timer> _flushTimers = {};
  final Map<String, _PendingArchive> _pending = {};
  Future<void> _serial = Future.value();

  @visibleForTesting
  void setTestDirectory(Directory? dir) {
    for (final t in _flushTimers.values) {
      t.cancel();
    }
    _flushTimers.clear();
    _pending.clear();
    _overrideDir = dir;
    _cachedDir = null;
    _index = null;
  }

  Future<Directory> _dir() async {
    if (_overrideDir != null) {
      if (!await _overrideDir!.exists()) {
        await _overrideDir!.create(recursive: true);
      }
      return _overrideDir!;
    }
    if (_cachedDir != null) return _cachedDir!;
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}chat_history');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cachedDir = dir;
    return dir;
  }

  String _safeFileName(String key) {
    final encoded = base64Url.encode(utf8.encode(key)).replaceAll('=', '');
    // Keep filenames safe even for very long thread IDs.
    if (encoded.length <= 120) return 't_$encoded.json';
    var h = 2166136261;
    for (final unit in key.codeUnits) {
      h ^= unit;
      h = (h * 16777619) & 0x7fffffff;
    }
    return 't_${encoded.substring(0, 80)}_${h.toRadixString(16)}.json';
  }

  Future<File> _indexFile() async {
    final d = await _dir();
    return File('${d.path}${Platform.pathSeparator}index.json');
  }

  Future<File> _threadFile(String key) async {
    final d = await _dir();
    return File('${d.path}${Platform.pathSeparator}${_safeFileName(key)}');
  }

  Future<Map<String, HistoryThreadSummary>> _loadIndex() async {
    if (_index != null) return _index!;
    final map = <String, HistoryThreadSummary>{};
    try {
      final f = await _indexFile();
      if (await f.exists()) {
        final raw = jsonDecode(await f.readAsString());
        if (raw is Map) {
          raw.forEach((k, v) {
            if (v is Map) {
              final s = HistoryThreadSummary.fromJson(Map<String, dynamic>.from(v));
              if (s.hostId.isNotEmpty && s.threadId.isNotEmpty) {
                map[s.key] = s;
              }
            }
          });
        }
      }
    } catch (_) {}
    _index = map;
    return map;
  }

  Future<void> _saveIndex(Map<String, HistoryThreadSummary> index) async {
    try {
      final f = await _indexFile();
      final payload = <String, dynamic>{};
      index.forEach((k, v) => payload[k] = v.toJson());
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(payload));
      if (await f.exists()) {
        await tmp.rename(f.path);
      } else {
        await tmp.rename(f.path);
      }
    } catch (_) {}
  }

  Future<T> _enqueue<T>(Future<T> Function() fn) {
    final completer = Completer<T>();
    _serial = _serial.then((_) async {
      try {
        completer.complete(await fn());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  /// Schedules a debounced background archive write for the given thread items.
  void recordThread({
    required String hostId,
    required String hostLabel,
    required String threadId,
    required String title,
    required Iterable<ChatItem> items,
    String? projectId,
    String? projectName,
    String? provider,
    String? model,
    String? cwd,
    bool immediate = false,
  }) {
    if (hostId.isEmpty || threadId.isEmpty) return;
    final key = '${hostId}::$threadId';
    final filtered = items
        .where((it) =>
            it.id.isNotEmpty &&
            !it.id.startsWith('local-') &&
            (it.text.trim().isNotEmpty ||
                (it.detail?.trim().isNotEmpty ?? false) ||
                it.attachments.isNotEmpty))
        .map((it) => HistoryMessage.fromChatItem(it, model: model))
        .toList();
    if (filtered.isEmpty) return;

    final existing = _pending[key];
    if (existing == null) {
      _pending[key] = _PendingArchive(
        hostId: hostId,
        hostLabel: hostLabel,
        threadId: threadId,
        title: title,
        projectId: projectId,
        projectName: projectName,
        provider: provider,
        model: model,
        cwd: cwd,
        messages: {for (final m in filtered) m.id: m},
      );
    } else {
      existing.title = title.isNotEmpty ? title : existing.title;
      existing.hostLabel = hostLabel.isNotEmpty ? hostLabel : existing.hostLabel;
      if (projectId != null && projectId.isNotEmpty) existing.projectId = projectId;
      if (projectName != null && projectName.isNotEmpty) existing.projectName = projectName;
      if (provider != null && provider.isNotEmpty) existing.provider = provider;
      if (model != null && model.isNotEmpty) existing.model = model;
      if (cwd != null && cwd.isNotEmpty) existing.cwd = cwd;
      for (final m in filtered) {
        existing.messages[m.id] = _mergeMessage(existing.messages[m.id], m);
      }
    }

    _flushTimers[key]?.cancel();
    if (immediate) {
      _flushTimers.remove(key);
      unawaited(flushKey(key));
    } else {
      _flushTimers[key] = Timer(const Duration(milliseconds: 800), () {
        _flushTimers.remove(key);
        unawaited(flushKey(key));
      });
    }
  }

  /// Cancels any pending debounce timer for [hostId]/[threadId] and flushes
  /// queued messages to disk immediately. Safe to call from `State.dispose()`.
  void flushThread(String hostId, String threadId) {
    if (hostId.isEmpty || threadId.isEmpty) return;
    final key = '${hostId}::$threadId';
    _flushTimers.remove(key)?.cancel();
    if (_pending.containsKey(key)) {
      unawaited(flushKey(key));
    }
  }

  Future<void> flushKey(String key) async {
    _flushTimers.remove(key)?.cancel();
    final batch = _pending.remove(key);
    if (batch == null) return;
    await _enqueue(() async {
      final File f;
      try {
        f = await _threadFile(key);
      } catch (_) {
        // Platform storage unavailable (e.g. unit/widget test without plugin).
        return;
      }
      final index = await _loadIndex();
      final merged = <String, HistoryMessage>{};
      if (await f.exists()) {
        try {
          final raw = jsonDecode(await f.readAsString());
          if (raw is List) {
            for (final entry in raw) {
              if (entry is Map) {
                final m = HistoryMessage.fromJson(Map<String, dynamic>.from(entry));
                if (m.id.isNotEmpty) merged[m.id] = m;
              }
            }
          }
        } catch (_) {}
      }
      for (final entry in batch.messages.entries) {
        merged[entry.key] = _clampMessage(_mergeMessage(merged[entry.key], entry.value));
      }
      var list = merged.values.toList();
      list.sort((a, b) {
        final c = a.createdAt.compareTo(b.createdAt);
        if (c != 0) return c;
        return a.id.compareTo(b.id);
      });
      if (list.length > _maxMessagesPerThread) {
        list = list.sublist(list.length - _maxMessagesPerThread);
      }
      final encoded = jsonEncode(list.map((e) => e.toJson()).toList());
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(encoded);
      await tmp.rename(f.path);

      int firstAt = 0;
      int lastAt = 0;
      int charCount = 0;
      String preview = '';
      for (final m in list) {
        if (m.createdAt > 0) {
          if (firstAt == 0 || m.createdAt < firstAt) firstAt = m.createdAt;
          if (m.createdAt > lastAt) lastAt = m.createdAt;
        }
        if (m.kind == 'user' || m.kind == 'assistant') {
          charCount += m.text.length;
        }
        if ((m.kind == 'user' || m.kind == 'assistant') && m.text.trim().isNotEmpty) {
          final clean = m.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          preview = clean.length > 120 ? '${clean.substring(0, 120)}…' : clean;
        }
      }
      if (preview.isEmpty && list.isNotEmpty) {
        final last = list.last;
        final clean = (last.title ?? last.text).replaceAll(RegExp(r'\s+'), ' ').trim();
        preview = clean.length > 120 ? '${clean.substring(0, 120)}…' : clean;
      }

      final prev = index[key];
      index[key] = HistoryThreadSummary(
        hostId: batch.hostId,
        hostLabel: batch.hostLabel,
        threadId: batch.threadId,
        title: batch.title.trim().isNotEmpty
            ? batch.title.trim()
            : (prev?.title.isNotEmpty == true ? prev!.title : '未命名对话'),
        projectId: batch.projectId ?? prev?.projectId,
        projectName: batch.projectName ?? prev?.projectName,
        provider: batch.provider ?? prev?.provider,
        model: batch.model ?? prev?.model,
        cwd: batch.cwd ?? prev?.cwd,
        messageCount: list.length,
        charCount: charCount,
        firstMessageAt: firstAt > 0 ? firstAt : (prev?.firstMessageAt ?? 0),
        lastMessageAt: lastAt > 0 ? lastAt : (prev?.lastMessageAt ?? 0),
        lastPreview: preview.isNotEmpty ? preview : (prev?.lastPreview ?? ''),
        sizeBytes: utf8.encode(encoded).length,
        archivedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
      await _saveIndex(index);
    });
  }

  Future<void> flushAll() async {
    final keys = _pending.keys.toList();
    for (final t in _flushTimers.values) {
      t.cancel();
    }
    _flushTimers.clear();
    for (final k in keys) {
      await flushKey(k);
    }
  }

  static HistoryMessage _mergeMessage(HistoryMessage? prev, HistoryMessage next) {
    if (prev == null) return next;
    final useText = (next.text.length >= prev.text.length ||
            (prev.status == 'streaming' && next.status != 'streaming'))
        ? next.text
        : prev.text;
    final useDetail = ((next.detail?.length ?? 0) >= (prev.detail?.length ?? 0))
        ? next.detail
        : prev.detail;
    final useCreatedAt = prev.createdAt > 0
        ? prev.createdAt
        : (next.createdAt > 0 ? next.createdAt : 0);
    return HistoryMessage(
      id: next.id,
      kind: next.kind.isNotEmpty ? next.kind : prev.kind,
      text: useText,
      title: (next.title?.isNotEmpty == true) ? next.title : prev.title,
      detail: useDetail,
      status: next.status == 'streaming' && prev.status == 'completed'
          ? prev.status
          : next.status,
      createdAt: useCreatedAt,
      attachmentCount: next.attachmentCount > prev.attachmentCount
          ? next.attachmentCount
          : prev.attachmentCount,
      model: (next.model?.isNotEmpty == true) ? next.model : prev.model,
    );
  }

  static HistoryMessage _clampMessage(HistoryMessage m) {
    final t = m.text.length > _maxTextChars
        ? '${m.text.substring(0, _maxTextChars)}\n…（历史归档已截断）'
        : m.text;
    final d = (m.detail != null && m.detail!.length > _maxDetailChars)
        ? '${m.detail!.substring(0, _maxDetailChars)}\n…（已截断）'
        : m.detail;
    if (identical(t, m.text) && identical(d, m.detail)) return m;
    return HistoryMessage(
      id: m.id,
      kind: m.kind,
      text: t,
      title: m.title,
      detail: d,
      status: m.status,
      createdAt: m.createdAt,
      attachmentCount: m.attachmentCount,
      model: m.model,
    );
  }

  Future<List<HistoryThreadSummary>> listThreads({String? hostId}) async {
    await flushAll();
    return _enqueue(() async {
      final index = await _loadIndex();
      var list = index.values.toList();
      if (hostId != null && hostId.isNotEmpty) {
        list = list.where((e) => e.hostId == hostId).toList();
      }
      list.sort((a, b) {
        final c = b.lastMessageAt.compareTo(a.lastMessageAt);
        if (c != 0) return c;
        return b.archivedAt.compareTo(a.archivedAt);
      });
      return list;
    });
  }

  Future<HistoryStats> totalStats() async {
    final list = await listThreads();
    var msgs = 0;
    var chars = 0;
    var bytes = 0;
    for (final s in list) {
      msgs += s.messageCount;
      chars += s.charCount;
      bytes += s.sizeBytes;
    }
    return HistoryStats(
      threadCount: list.length,
      messageCount: msgs,
      charCount: chars,
      totalBytes: bytes,
    );
  }

  Future<List<HistoryMessage>> loadMessages(String hostId, String threadId) async {
    await flushAll();
    return _enqueue(() async {
      final key = '${hostId}::$threadId';
      final f = await _threadFile(key);
      if (!await f.exists()) return const [];
      try {
        final raw = jsonDecode(await f.readAsString());
        if (raw is! List) return const [];
        return raw
            .whereType<Map>()
            .map((e) => HistoryMessage.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      } catch (_) {
        return const [];
      }
    });
  }

  Future<List<HistorySearchHit>> searchMessages({
    required String query,
    String? hostId,
    String? role, // null/all, user, assistant, tool
    int limit = 200,
  }) async {
    await flushAll();
    final q = query.trim().toLowerCase();
    return _enqueue(() async {
      final index = await _loadIndex();
      var threads = index.values.toList();
      if (hostId != null && hostId.isNotEmpty) {
        threads = threads.where((t) => t.hostId == hostId).toList();
      }
      threads.sort((a, b) => b.lastMessageAt.compareTo(a.lastMessageAt));

      final hits = <HistorySearchHit>[];
      for (final thread in threads) {
        final f = await _threadFile(thread.key);
        if (!await f.exists()) continue;
        List<dynamic> raw;
        try {
          final parsed = jsonDecode(await f.readAsString());
          if (parsed is! List) continue;
          raw = parsed;
        } catch (_) {
          continue;
        }
        final titleMatch = q.isNotEmpty && thread.title.toLowerCase().contains(q);
        for (var i = raw.length - 1; i >= 0; i--) {
          final entry = raw[i];
          if (entry is! Map) continue;
          final msg = HistoryMessage.fromJson(Map<String, dynamic>.from(entry));
          if (role != null && role.isNotEmpty && role != 'all' && msg.roleGroup != role) {
            continue;
          }
          if (q.isNotEmpty && !titleMatch) {
            final hay = '${msg.title ?? ''} ${msg.text} ${msg.detail ?? ''}'.toLowerCase();
            if (!hay.contains(q)) continue;
          }
          hits.add(HistorySearchHit(thread: thread, message: msg));
          if (hits.length >= limit) break;
        }
        if (hits.length >= limit) break;
      }
      hits.sort((a, b) => b.message.createdAt.compareTo(a.message.createdAt));
      return hits;
    });
  }

  Future<String> exportMarkdown(String hostId, String threadId) async {
    await flushAll();
    final key = '${hostId}::$threadId';
    final index = await _loadIndex();
    final summary = index[key];
    final messages = await loadMessages(hostId, threadId);
    final buf = StringBuffer();
    buf.writeln('# ${summary?.title ?? threadId}');
    buf.writeln();
    if (summary != null) {
      buf.writeln('- 主机：${summary.hostLabel} (`${summary.hostId}`)');
      if (summary.projectName?.isNotEmpty == true) {
        buf.writeln('- 项目：${summary.projectName}');
      }
      if (summary.model?.isNotEmpty == true) {
        buf.writeln('- 模型：${summary.model}');
      }
      final totalChars = messages
          .where((m) => m.kind == 'user' || m.kind == 'assistant')
          .fold<int>(0, (sum, m) => sum + m.text.length);
      buf.writeln('- 消息数：${messages.length}');
      if (totalChars > 0) {
        buf.writeln('- 字数：$totalChars');
      }
      buf.writeln();
    }
    for (final m in messages) {
      final ts = m.createdAt > 0
          ? DateTime.fromMillisecondsSinceEpoch(m.createdAt * 1000)
              .toLocal()
              .toString()
              .substring(0, 19)
          : '';
      final who = switch (m.kind) {
        'user' => '用户',
        'assistant' => '助手',
        'reasoning' => '思考',
        'tool' => m.title?.isNotEmpty == true ? '工具 · ${m.title}' : '工具',
        'subagent' => m.title?.isNotEmpty == true ? '子代理 · ${m.title}' : '子代理',
        _ => m.kind,
      };
      buf.writeln('## $who${ts.isNotEmpty ? ' · $ts' : ''}');
      buf.writeln();
      if (m.text.trim().isNotEmpty) {
        buf.writeln(m.text.trim());
        buf.writeln();
      }
      if (m.detail?.trim().isNotEmpty == true && m.kind != 'assistant') {
        buf.writeln('```');
        buf.writeln(m.detail!.trim());
        buf.writeln('```');
        buf.writeln();
      }
    }
    return buf.toString();
  }

  Future<void> deleteThread(String hostId, String threadId) async {
    final key = '${hostId}::$threadId';
    _flushTimers.remove(key)?.cancel();
    _pending.remove(key);
    await _enqueue(() async {
      final index = await _loadIndex();
      index.remove(key);
      final f = await _threadFile(key);
      if (await f.exists()) {
        await f.delete();
      }
      await _saveIndex(index);
    });
  }

  Future<void> clearAll() async {
    for (final t in _flushTimers.values) {
      t.cancel();
    }
    _flushTimers.clear();
    _pending.clear();
    await _enqueue(() async {
      final d = await _dir();
      if (await d.exists()) {
        await for (final entity in d.list()) {
          try {
            if (entity is File) await entity.delete();
          } catch (_) {}
        }
      }
      _index = {};
    });
  }
}

class _PendingArchive {
  _PendingArchive({
    required this.hostId,
    required this.hostLabel,
    required this.threadId,
    required this.title,
    this.projectId,
    this.projectName,
    this.provider,
    this.model,
    this.cwd,
    required this.messages,
  });

  final String hostId;
  String hostLabel;
  final String threadId;
  String title;
  String? projectId;
  String? projectName;
  String? provider;
  String? model;
  String? cwd;
  final Map<String, HistoryMessage> messages;
}
