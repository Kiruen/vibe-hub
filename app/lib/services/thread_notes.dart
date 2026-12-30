import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/codex_models.dart';
import 'attachment_drafts.dart';

/// Distinguishes regular notebook entries from starred favorites.
/// Both share the same storage engine, scopes, attachments, and anchors,
/// while persisting under completely separate preference prefixes.
enum NoteKind {
  note,
  favorite;

  bool get isFavorite => this == NoteKind.favorite;

  String get prefix =>
      isFavorite ? ThreadNotesStore.favPrefix : ThreadNotesStore._prefix;

  String get globalKey =>
      isFavorite ? ThreadNotesStore.favGlobalKey : ThreadNotesStore.globalKey;

  String get scopePrefix => isFavorite ? 'vibe_favs_scope:' : 'vibe_notes_scope:';

  String get mediaPrefix => isFavorite ? 'fav_' : 'note_';

  String get noun => isFavorite ? '收藏' : '笔记';

  String get bookName => isFavorite ? '收藏夹' : '笔记本';
}

/// An inline chat annotation tying a note or favorite back to its source message.
class ChatInlineAnnotation {
  const ChatInlineAnnotation({
    required this.kind,
    required this.note,
  });

  final NoteKind kind;
  final ThreadNote note;

  String get id => note.id;
  String get excerpt => (note.sourceExcerpt ?? '').trim();
  String get itemId => (note.sourceItemId ?? '').trim();
}

/// The storage key is authoritative, even when a host or chat is no longer listed.
class NoteScope {
  const NoteScope._(
    this.key,
    this.hostId,
    this.threadId, [
    this.projectId,
    this.kind = NoteKind.note,
  ]);

  const NoteScope.global({NoteKind kind = NoteKind.note})
    : this._(
        kind == NoteKind.favorite
            ? ThreadNotesStore.favGlobalKey
            : ThreadNotesStore.globalKey,
        null,
        null,
        null,
        kind,
      );

  NoteScope.thread(String hostId, String threadId, {NoteKind kind = NoteKind.note})
    : this._(
        ThreadNotesStore.storageKey(hostId, threadId, kind: kind),
        hostId,
        threadId,
        null,
        kind,
      );

  NoteScope.machine(String hostId, {NoteKind kind = NoteKind.note})
    : this._(
        '${kind.scopePrefix}m:${Uri.encodeComponent(hostId)}',
        hostId,
        null,
        null,
        kind,
      );

  NoteScope.project(String hostId, String projectId, {NoteKind kind = NoteKind.note})
    : this._(
        '${kind.scopePrefix}p:${Uri.encodeComponent(hostId)}:${Uri.encodeComponent(projectId)}',
        hostId,
        null,
        projectId,
        kind,
      );

  factory NoteScope.fromKey(String key, Iterable<String> hostIds, {NoteKind? kind}) {
    final resolvedKind = kind ??
        (key.startsWith(ThreadNotesStore.favPrefix)
            ? NoteKind.favorite
            : NoteKind.note);
    if (key == resolvedKind.globalKey) return NoteScope.global(kind: resolvedKind);
    if (key.startsWith(resolvedKind.scopePrefix)) {
      final parts = key.split(':');
      try {
        if (parts.length == 3 && parts[1] == 'm') {
          final hid = Uri.decodeComponent(parts[2]);
          if (hid.isNotEmpty) return NoteScope.machine(hid, kind: resolvedKind);
        }
        if (parts.length == 4 && parts[1] == 'p') {
          final hid = Uri.decodeComponent(parts[2]);
          final pid = Uri.decodeComponent(parts[3]);
          if (hid.isNotEmpty && pid.isNotEmpty) {
            return NoteScope.project(hid, pid, kind: resolvedKind);
          }
        }
      } on FormatException {
        // Retain the original key for rows from older clients.
      }
      return NoteScope._(key, null, null, null, resolvedKind);
    }
    if (!key.startsWith(resolvedKind.prefix)) {
      return NoteScope._(key, null, null, null, resolvedKind);
    }
    final suffix = key.substring(resolvedKind.prefix.length);
    // Legacy keys use an unescaped underscore for both IDs and the separator.
    var split = -1;
    for (final id in hostIds) {
      if (id.isNotEmpty && id.length > split && suffix.startsWith('${id}_')) {
        split = id.length;
      }
    }
    if (split < 0) split = suffix.indexOf('_');
    if (split <= 0 || split == suffix.length - 1) {
      return NoteScope._(key, null, null, null, resolvedKind);
    }
    return NoteScope._(
      key,
      suffix.substring(0, split),
      suffix.substring(split + 1),
      null,
      resolvedKind,
    );
  }

  final String key;
  final String? hostId;
  final String? threadId;
  final String? projectId;
  final NoteKind kind;
  bool get isGlobal => key == kind.globalKey;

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
    this.mediaKey,
    this.attachmentCount = 0,
    this.sourceItemId,
    this.sourceExcerpt,
    this.sourceOrdinal,
    this.sourceCreatedAt,
    this.sourceRole,
  });

  final String id;
  final String text;
  final int createdAt; // unix ms
  final int updatedAt; // unix ms
  final String? mediaKey;
  final int attachmentCount;
  final String? sourceItemId;
  final String? sourceExcerpt;
  final int? sourceOrdinal;
  final int? sourceCreatedAt;
  final String? sourceRole;

  bool get hasSource =>
      (sourceItemId?.isNotEmpty ?? false) || (sourceExcerpt?.trim().isNotEmpty ?? false);

  String get anchorExcerpt =>
      (sourceExcerpt?.trim().isNotEmpty ?? false) ? sourceExcerpt!.trim() : text.trim();

  factory ThreadNote.fromJson(Map<String, dynamic> json) => ThreadNote(
    id: (json['id'] ?? '').toString(),
    text: (json['text'] ?? '').toString(),
    createdAt: _timestamp(json['createdAt']),
    updatedAt: _timestamp(json['updatedAt']),
    mediaKey: json['mediaKey'] is String ? json['mediaKey'] as String : null,
    attachmentCount: max(0, _timestamp(json['attachmentCount'])),
    sourceItemId: json['sourceItemId'] is String && (json['sourceItemId'] as String).isNotEmpty
        ? json['sourceItemId'] as String
        : null,
    sourceExcerpt: json['sourceExcerpt'] is String && (json['sourceExcerpt'] as String).isNotEmpty
        ? json['sourceExcerpt'] as String
        : null,
    sourceOrdinal: json['sourceOrdinal'] is num && (json['sourceOrdinal'] as num).isFinite
        ? (json['sourceOrdinal'] as num).toInt()
        : null,
    sourceCreatedAt: json['sourceCreatedAt'] is num && (json['sourceCreatedAt'] as num).isFinite
        ? (json['sourceCreatedAt'] as num).toInt()
        : null,
    sourceRole: json['sourceRole'] is String && (json['sourceRole'] as String).isNotEmpty
        ? json['sourceRole'] as String
        : null,
  );

  static int _timestamp(Object? value) =>
      value is num && value.isFinite ? value.toInt() : 0;

  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    if (mediaKey != null) 'mediaKey': mediaKey,
    if (attachmentCount > 0) 'attachmentCount': attachmentCount,
    if (sourceItemId != null) 'sourceItemId': sourceItemId,
    if (sourceExcerpt != null) 'sourceExcerpt': sourceExcerpt,
    if (sourceOrdinal != null) 'sourceOrdinal': sourceOrdinal,
    if (sourceCreatedAt != null) 'sourceCreatedAt': sourceCreatedAt,
    if (sourceRole != null) 'sourceRole': sourceRole,
  };
}

class ThreadNotesStore {
  ThreadNotesStore({
    this.kind = NoteKind.note,
    AttachmentDrafts? media,
  }) : media = media ?? AttachmentDrafts.shared;

  static final shared = ThreadNotesStore(kind: NoteKind.note);
  static final favorites = ThreadNotesStore(kind: NoteKind.favorite);

  static ThreadNotesStore forKind(NoteKind kind) =>
      kind == NoteKind.favorite ? favorites : shared;

  final NoteKind kind;
  final AttachmentDrafts media;

  /// Incremented after every successful add / update / remove mutation.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static const _prefix = 'vibe_notes_';
  static const favPrefix = 'vibe_favs_';
  static const globalKey = '${_prefix}_global';
  static const favGlobalKey = '${favPrefix}_global';

  static String storageKey(
    String hostId,
    String threadId, {
    NoteKind kind = NoteKind.note,
  }) => '${kind.prefix}${hostId}_$threadId';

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
        throw StateError('${kind.noun}格式异常，未覆盖原数据');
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

  void _notify() {
    changes.value++;
  }

  Future<Map<String, List<ThreadNote>>> listAll() async {
    await Future.wait(_pending.values.toList());
    final prefs = await SharedPreferences.getInstance();
    final out = <String, List<ThreadNote>>{};
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(kind.prefix)) continue;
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
      if (n.id.isNotEmpty &&
          (n.text.trim().isNotEmpty || n.attachmentCount > 0 || n.mediaKey != null)) {
        notes.add(n);
      }
    }
    return notes;
  }

  String _newId() => '${DateTime.now().millisecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}';

  Future<List<PendingAttachment>> attachments(ThreadNote note) async =>
      note.mediaKey == null ? [] : media.load(note.mediaKey!);

  Future<String?> _saveMedia(List<PendingAttachment> files) async {
    if (files.isEmpty) return null;
    final key = '${kind.mediaPrefix}${_newId()}';
    await media.save(key, files.map((file) =>
        PendingAttachment(kind: file.kind, name: file.name, mime: file.mime, bytes: file.bytes)).toList());
    return key;
  }

  Future<void> _removeMedia(String? key) async {
    if (key == null) return;
    try {
      await media.save(key, []);
    } catch (e) {
      debugPrint('ThreadNotesStore._removeMedia($key) failed: $e');
    }
  }

  Future<ThreadNote?> add(
    String key,
    String text, {
    List<PendingAttachment> attachments = const [],
    String? sourceItemId,
    String? sourceExcerpt,
    int? sourceOrdinal,
    int? sourceCreatedAt,
    String? sourceRole,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty && attachments.isEmpty) return null;
    final created = await _change(key, (prefs, rows) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final mediaKey = await _saveMedia(attachments);
      final note = ThreadNote(
        id: _newId(),
        text: trimmed,
        createdAt: now,
        updatedAt: now,
        mediaKey: mediaKey,
        attachmentCount: attachments.length,
        sourceItemId: (sourceItemId?.isNotEmpty ?? false) ? sourceItemId : null,
        sourceExcerpt: (sourceExcerpt?.trim().isNotEmpty ?? false)
            ? sourceExcerpt!.trim()
            : null,
        sourceOrdinal: sourceOrdinal,
        sourceCreatedAt: sourceCreatedAt,
        sourceRole: (sourceRole?.isNotEmpty ?? false) ? sourceRole : null,
      );
      rows.insert(0, jsonEncode(note.toJson()));
      try { await _save(prefs, key, rows); }
      catch (_) { await _removeMedia(mediaKey); rethrow; }
      return note;
    });
    _notify();
    return created;
  }

  Future<void> update(String key, String id, String text, {List<PendingAttachment>? attachments}) async {
    final trimmed = text.trim();
    await _change(key, (prefs, rows) async {
      for (var i = 0; i < rows.length; i++) {
        final row = _decode(rows[i]);
        if (row == null || row['id']?.toString() != id) continue;
        final current = ThreadNote.fromJson(row);
        if (trimmed.isEmpty && (attachments?.length ?? current.attachmentCount) == 0) {
          rows.removeAt(i);
          await _save(prefs, key, rows);
          await _removeMedia(current.mediaKey);
          return;
        }
        final replacement = attachments == null ? null : await _saveMedia(attachments);
        if (attachments != null) {
          row['mediaKey'] = replacement;
          row['attachmentCount'] = attachments.length;
        }
        row['text'] = trimmed;
        row['updatedAt'] = DateTime.now().millisecondsSinceEpoch;
        rows[i] = jsonEncode(row);
        try { await _save(prefs, key, rows); }
        catch (_) { await _removeMedia(replacement); rethrow; }
        if (attachments != null) await _removeMedia(current.mediaKey);
        return;
      }
      throw StateError('${kind.noun}已不存在');
    });
    _notify();
  }

  Future<void> remove(String key, String id) async {
    await _change(key, (prefs, rows) async {
      Map<String, dynamic>? targetRow;
      var index = -1;
      for (var i = 0; i < rows.length; i++) {
        final decoded = _decode(rows[i]);
        if (decoded?['id']?.toString() == id) {
          targetRow = decoded;
          index = i;
          break;
        }
      }
      if (index < 0 || targetRow == null) return;
      final note = ThreadNote.fromJson(targetRow);
      rows.removeAt(index);
      await _save(prefs, key, rows);
      await _removeMedia(note.mediaKey);
    });
    _notify();
  }

  Future<void> _save(
    SharedPreferences prefs,
    String key,
    List<String> rows,
  ) async {
    final ok = rows.isEmpty
        ? await prefs.remove(key)
        : await prefs.setStringList(key, rows);
    if (!ok) throw StateError('${kind.noun}保存失败');
  }
}
