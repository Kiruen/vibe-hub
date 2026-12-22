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
      final data = jsonDecode(row) as Map<String, dynamic>;
      final id = data['id'] as String;
      result.add(
        DraftClip(
          id: id,
          source: data['source'] as String,
          text: data['text'] as String,
          attachments: await _attachments.load('clip:$id'),
        ),
      );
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
    final ok = await prefs.setStringList(_field, [
      jsonEncode({'id': id, 'text': clip.text, 'source': clip.source}),
      ...rows,
    ]);
    if (!ok) {
      await _attachments.save('clip:$id', []);
      throw StateError('剪贴板保存失败');
    }
  });

  Future<void> remove(String id) => _serial(() async {
    final prefs = await SharedPreferences.getInstance();
    final rows = prefs.getStringList(_field) ?? [];
    final ok = await prefs.setStringList(
      _field,
      rows.where((row) => jsonDecode(row)['id'] != id).toList(),
    );
    if (!ok) throw StateError('剪贴板删除失败');
    await _attachments.save('clip:$id', []);
  });
}
