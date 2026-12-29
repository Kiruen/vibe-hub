import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/codex_models.dart';
import 'attachment_drafts.dart';

class DraftClip {
  const DraftClip({
    required this.text,
    required this.attachments,
    this.id = '',
    this.source = '',
  });

  final String text;
  final List<PendingAttachment> attachments;
  final String id;
  final String source;

  bool get isEmpty => text.trim().isEmpty && attachments.isEmpty;

  // Each draft owns its saved files. Never share attachment cache identities.
  List<PendingAttachment> copyAttachments() => attachments
      .map(
        (file) => PendingAttachment(
          kind: file.kind,
          name: file.name,
          mime: file.mime,
          bytes: file.bytes,
        ),
      )
      .toList();
}

class DraftClipboard {
  DraftClipboard({AttachmentDrafts? attachments})
    : _attachments = attachments ?? AttachmentDrafts.shared;

  static final shared = DraftClipboard();
  static const _field = 'vibe_draft_clipboard';
  static const _maxItems = 50;
  final AttachmentDrafts _attachments;
  Future<void> _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<List<DraftClip>> list() => _serial(() async {
    final prefs = await SharedPreferences.getInstance();
    final result = <DraftClip>[];
    for (final row in prefs.getStringList(_field) ?? []) {
      try {
        final decoded = jsonDecode(row);
        if (decoded is! Map) continue;
        final id = decoded['id'];
        final source = decoded['source'];
        final text = decoded['text'];
        if (id is! String || id.isEmpty) continue;
        final clip = DraftClip(
          id: id,
          source: source is String ? source : '',
          text: text is String ? text : '',
          attachments: await _attachments.load('clip:$id'),
        );
        if (!clip.isEmpty) result.add(clip);
      } catch (_) {}
    }
    return result;
  });

  Future<void> save(DraftClip clip) => _serial(() async {
    if (clip.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final id =
        '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}';
    await _attachments.save('clip:$id', clip.copyAttachments());
    final rows = prefs.getStringList(_field) ?? [];
    final all = [
      jsonEncode({'id': id, 'text': clip.text, 'source': clip.source}),
      ...rows,
    ];
    final kept = all.take(_maxItems).toList();
    final dropped = all.skip(_maxItems).toList();
    try {
      final ok = await prefs.setStringList(_field, kept);
      if (!ok) throw StateError('剪贴板保存失败');
    } catch (_) {
      await _attachments.save('clip:$id', []).catchError((_) {});
      rethrow;
    }
    for (final row in dropped) {
      try {
        final decoded = jsonDecode(row);
        final oldId = decoded is Map ? decoded['id'] : null;
        if (oldId is String && oldId.isNotEmpty) {
          await _attachments.save('clip:$oldId', []).catchError((_) {});
        }
      } catch (_) {}
    }
  });

  Future<void> remove(String id) => _serial(() async {
    final prefs = await SharedPreferences.getInstance();
    final rows = prefs.getStringList(_field) ?? [];
    var matched = false;
    final next = <String>[];
    for (final row in rows) {
      try {
        final decoded = jsonDecode(row);
        if (decoded is Map && decoded['id'] == id) {
          matched = true;
          continue;
        }
        next.add(row);
      } catch (_) {
        next.add(row);
      }
    }
    final ok = next.isEmpty
        ? await prefs.remove(_field)
        : await prefs.setStringList(_field, next);
    if (!ok) throw StateError('剪贴板删除失败');
    if (matched) {
      await _attachments.save('clip:$id', []).catchError((_) {});
    }
  });
}
