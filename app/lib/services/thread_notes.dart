import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// The storage key is authoritative, even when a host or chat is no longer listed.
class NoteScope {
  const NoteScope._(this.key, this.hostId, this.threadId);
  const NoteScope.global() : this._(ThreadNotesStore.globalKey, null, null);
  NoteScope.thread(String hostId, String threadId)
    : this._(ThreadNotesStore.storageKey(hostId, threadId), hostId, threadId);

  factory NoteScope.fromKey(String key, Iterable<String> hostIds) {
    if (key == ThreadNotesStore.globalKey) return const NoteScope.global();
    if (!key.startsWith(ThreadNotesStore._prefix)) {
      return NoteScope._(key, null, null);
    }
    final suffix = key.substring(ThreadNotesStore._prefix.length);
    // Legacy keys use an unescaped underscore for both IDs and the separator.
    var split = -1;
    for (final id in hostIds) {
      if (id.isNotEmpty && id.length > split && suffix.startsWith('${id}_')) {
        split = id.length;
      }
    }
    if (split < 0) split = suffix.indexOf('_');
    if (split <= 0 || split == suffix.length - 1) {
      return NoteScope._(key, null, null);
    }
    return NoteScope._(
      key,
      suffix.substring(0, split),
      suffix.substring(split + 1),
    );
  }

  final String key;
  final String? hostId;
  final String? threadId;
  bool get isGlobal => key == ThreadNotesStore.globalKey;

  @override
  bool operator ==(Object other) => other is NoteScope && other.key == key;
  @override
  int get hashCode => key.hashCode;
}

class ThreadNote {
  const ThreadNote({
    required this.id,
    required this.text,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String text;
  final int createdAt; // unix ms
  final int updatedAt; // unix ms

  factory ThreadNote.fromJson(Map<String, dynamic> json) => ThreadNote(
    id: (json['id'] ?? '').toString(),
    text: (json['text'] ?? '').toString(),
    createdAt: _timestamp(json['createdAt']),
    updatedAt: _timestamp(json['updatedAt']),
  );

  static int _timestamp(Object? value) =>
      value is num && value.isFinite ? value.toInt() : 0;

  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };
}

class ThreadNotesStore {
  ThreadNotesStore();

  static final shared = ThreadNotesStore();
  static const _prefix = 'vibe_notes_';
  static const globalKey = '${_prefix}_global';

  static String storageKey(String hostId, String threadId) =>
      '$_prefix${hostId}_$threadId';

  // Both entry points can modify the same preference before the first write returns.
  static final _pending = <String, Future<void>>{};
  Future<T> _change<T>(
    String key,
    Future<T> Function(SharedPreferences, List<String>) change,
  ) async {
    final previous = _pending[key] ?? Future<void>.value();
    final operation = previous.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      final value = prefs.get(key);
      if (value != null && (value is! List || value.any((e) => e is! String))) {
        throw StateError('笔记格式异常，未覆盖原数据');
      }
      return change(
        prefs,
        value is List ? List<String>.from(value) : <String>[],
      );
    });
    final done = operation.then<void>((_) {}, onError: (Object _) {});
    _pending[key] = done;
    try {
      return await operation;
    } finally {
      if (_pending[key] == done) _pending.remove(key);
    }
  }

  Future<Map<String, List<ThreadNote>>> listAll() async {
    await Future.wait(_pending.values.toList());
    final prefs = await SharedPreferences.getInstance();
    final out = <String, List<ThreadNote>>{};
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_prefix)) continue;
      final items = _read(prefs, key);
      if (items.isNotEmpty) {
        out[key] = items;
      }
    }
    return out;
  }

  Future<List<ThreadNote>> list(String key) async {
    await _pending[key];
    return _read(await SharedPreferences.getInstance(), key);
  }

  Map<String, dynamic>? _decode(String raw) {
    try {
      final value = jsonDecode(raw);
      if (value is Map<String, dynamic>) return value;
    } on FormatException {
      // Keep unreadable rows untouched so edits to other notes never erase them.
    }
    return null;
  }

  List<ThreadNote> _read(SharedPreferences prefs, String key) {
    final rows = prefs.get(key);
    if (rows is! List) return [];
    final notes = <ThreadNote>[];
    for (final raw in rows.whereType<String>()) {
      final decoded = _decode(raw);
      if (decoded == null) continue;
      final n = ThreadNote.fromJson(decoded);
      if (n.id.isNotEmpty && n.text.trim().isNotEmpty) notes.add(n);
    }
    return notes;
  }

  Future<ThreadNote?> add(String key, String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    return _change(key, (prefs, rows) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final note = ThreadNote(
        id: '$now-${Random.secure().nextInt(1 << 30)}',
        text: trimmed,
        createdAt: now,
        updatedAt: now,
      );
      rows.insert(0, jsonEncode(note.toJson()));
      await _save(prefs, key, rows);
      return note;
    });
  }

  Future<void> update(String key, String id, String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    await _change(key, (prefs, rows) async {
      for (var i = 0; i < rows.length; i++) {
        final row = _decode(rows[i]);
        if (row == null || row['id']?.toString() != id) continue;
        row['text'] = trimmed;
        row['updatedAt'] = DateTime.now().millisecondsSinceEpoch;
        rows[i] = jsonEncode(row);
        await _save(prefs, key, rows);
        return;
      }
      throw StateError('笔记已不存在');
    });
  }

  Future<void> remove(String key, String id) =>
      _change(key, (prefs, rows) async {
        final index = rows.indexWhere(
          (raw) => _decode(raw)?['id']?.toString() == id,
        );
        if (index < 0) return;
        rows.removeAt(index);
        await _save(prefs, key, rows);
      });

  Future<void> _save(
    SharedPreferences prefs,
    String key,
    List<String> rows,
  ) async {
    final ok = rows.isEmpty
        ? await prefs.remove(key)
        : await prefs.setStringList(key, rows);
    if (!ok) throw StateError('笔记保存失败');
  }
}
