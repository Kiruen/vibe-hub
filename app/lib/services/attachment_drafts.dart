import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/codex_models.dart';

const mediaChannel = MethodChannel('com.capable.vibe_hub/app');

class AttachmentDrafts {
  AttachmentDrafts({this.root});
  final String? root;
  static final shared = AttachmentDrafts();
  final _ids = Expando<String>();
  Future<void> _tail = Future.value();

  Future<String> _root() async {
    if (root != null) return root!;
    if (Platform.isAndroid) return (await mediaChannel.invokeMethod<String>('draftDir'))!;
    final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? Directory.systemTemp.path;
    final base = Platform.isWindows ? (Platform.environment['LOCALAPPDATA'] ?? home)
        : Platform.isMacOS ? '$home/Library/Application Support'
        : (Platform.environment['XDG_DATA_HOME'] ?? '$home/.local/share');
    return (await Directory('$base/VibeHub/attachments').create(recursive: true)).path;
  }
  Future<T> _serial<T>(Future<T> Function() op) {
    final next = _tail.then((_) => op());
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<List<PendingAttachment>> load(String key) => _serial(() async {
    final prefs = await SharedPreferences.getInstance();
    final rows = prefs.getStringList('attachments:$key') ?? [];
    final result = <PendingAttachment>[];
    if (rows.isEmpty) return result;
    final dir = await _root();
    for (final row in rows) {
      final data = jsonDecode(row);
      final id = data['id'] as String;
      if (!RegExp(r'^vh-[0-9]+-[0-9]+$').hasMatch(id)) continue;
      final file = File('$dir/$id');
      if (!await file.exists()) continue;
      final att = PendingAttachment(
        kind: data['kind'],
        name: data['name'],
        mime: data['mime'],
        bytes: await file.readAsBytes(),
      );
      _ids[att] = id;
      result.add(att);
    }
    return result;
  });

  Future<void> move(String from, String to) => _serial(() async {
    final prefs = await SharedPreferences.getInstance();
    final rows = prefs.getStringList('attachments:$from');
    if (rows == null || rows.isEmpty || from == to) return;
    if (prefs.getStringList('attachments:$to')?.isNotEmpty == true ||
        !await prefs.setStringList('attachments:$to', rows)) {
      throw FileSystemException('无法写入目标项目');
    }
    await prefs.remove('attachments:$from');
  });

  Future<void> save(String key, List<PendingAttachment> items) {
    final snapshot = List.of(items);
    return _serial(() async {
      final prefs = await SharedPreferences.getInstance();
      final field = 'attachments:$key';
      final old = prefs.getStringList(field) ?? [];
      if (old.isEmpty && snapshot.isEmpty) return;
      final dir = await _root();
      final rows = <String>[];
      final retained = <String>{};
      for (final att in snapshot) {
        var id = _ids[att];
        if (id == null || !await File('$dir/$id').exists()) {
          id =
              'vh-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}';
          await File('$dir/$id').writeAsBytes(att.bytes, flush: true);
          _ids[att] = id;
        }
        retained.add(id);
        rows.add(
          jsonEncode({
            'id': id,
            'kind': att.kind,
            'name': att.name,
            'mime': att.mime,
          }),
        );
      }
      // Publish only after the files are durable, then remove unreferenced copies.
      final ok = rows.isEmpty
          ? await prefs.remove(field)
          : await prefs.setStringList(field, rows);
      if (!ok) throw FileSystemException('保存附件失败');
      for (final row in old) {
        final id = jsonDecode(row)['id'] as String;
        if (!retained.contains(id) &&
            RegExp(r'^vh-[0-9]+-[0-9]+$').hasMatch(id)) {
          final file = File('$dir/$id');
          if (await file.exists()) await file.delete();
        }
      }
    });
  }
}
