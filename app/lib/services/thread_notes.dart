import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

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
        createdAt: json['createdAt'] is num ? (json['createdAt'] as num).toInt() : 0,
        updatedAt: json['updatedAt'] is num ? (json['updatedAt'] as num).toInt() : 0,
      );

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

  static String storageKey(String hostId, String threadId) => '$_prefix${hostId}_$threadId';

  Future<Map<String, List<ThreadNote>>> listAll() async {
    final prefs = await SharedPreferences.getInstance();
    final out = <String, List<ThreadNote>>{};
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_prefix)) continue;
      final items = await list(key);
      if (items.isNotEmpty) {
        out[key] = items;
      }
    }
    return out;
  }

  Future<List<ThreadNote>> list(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final rows = prefs.getStringList(key) ?? const [];
    final notes = <ThreadNote>[];
    for (final raw in rows) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final n = ThreadNote.fromJson(decoded);
          if (n.id.isNotEmpty && n.text.trim().isNotEmpty) {
            notes.add(n);
          }
        }
      } catch (_) {}
    }
    return notes;
  }

  Future<ThreadNote?> add(String key, String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final prefs = await SharedPreferences.getInstance();
    final existing = await list(key);
    final now = DateTime.now().millisecondsSinceEpoch;
    final note = ThreadNote(
      id: '$now-${Random.secure().nextInt(1 << 20)}',
      text: trimmed,
      createdAt: now,
      updatedAt: now,
    );
    await prefs.setStringList(
      key,
      [note, ...existing].map((n) => jsonEncode(n.toJson())).toList(),
    );
    return note;
  }

  Future<void> update(String key, String id, String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now().millisecondsSinceEpoch;
    final next = (await list(key)).map((n) {
      if (n.id != id) return n;
      return ThreadNote(
        id: n.id,
        text: trimmed,
        createdAt: n.createdAt,
        updatedAt: now,
      );
    }).toList();
    await prefs.setStringList(
      key,
      next.map((n) => jsonEncode(n.toJson())).toList(),
    );
  }

  Future<void> remove(String key, String id) async {
    final prefs = await SharedPreferences.getInstance();
    final next = (await list(key)).where((n) => n.id != id).toList();
    if (next.isEmpty) {
      await prefs.remove(key);
    } else {
      await prefs.setStringList(
        key,
        next.map((n) => jsonEncode(n.toJson())).toList(),
      );
    }
  }
}
