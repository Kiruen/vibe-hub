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
    if (Platform.isAndroid) {
      final dir = await mediaChannel.invokeMethod<String>('draftDir');
      if (dir != null && dir.isNotEmpty) return dir;
      throw const FileSystemException('无法获取附件缓存目录');
    }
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
    final validRows = <String>[];
    var pruned = false;
    for (final row in rows) {
      try {
        final decoded = jsonDecode(row);
        if (decoded is! Map) {
          pruned = true;
          continue;
        }
        final id = decoded['id'];
        final kind = decoded['kind'];
        final name = decoded['name'];
        final mime = decoded['mime'];
        if (id is! String ||
            kind is! String ||
            name is! String ||
            mime is! String ||
            !RegExp(r'^vh-[0-9]+-[0-9]+$').hasMatch(id)) {
          pruned = true;
          continue;
        }
        final file = File('$dir/$id');
        if (!await file.exists()) {
          pruned = true;
          continue;
        }
        final att = PendingAttachment(
          kind: kind,
          name: name,
          mime: mime,
          bytes: await file.readAsBytes(),
        );
        _ids[att] = id;
        result.add(att);
        validRows.add(row);
      } catch (_) {
        pruned = true;
      }
    }
    if (pruned) {
      if (validRows.isEmpty) {
        await prefs.remove('attachments:$key');
      } else {
        await prefs.setStringList('attachments:$key', validRows);
      }
    }
    return result;
  });

  Future<void> move(String from, String to) => _serial(() async {
    final prefs = await SharedPreferences.getInstance();
    final rows = prefs.getStringList('attachments:$from');
    if (rows == null || rows.isEmpty || from == to) return;
    if (prefs.getStringList('attachments:$to')?.isNotEmpty == true ||
        !await prefs.setStringList('attachments:$to', rows)) {
      throw const FileSystemException('无法写入目标项目');
    }
    final removed = await prefs.remove('attachments:$from');
    if (!removed) {
      await prefs.remove('attachments:$to');
      throw const FileSystemException('清理原附件索引失败');
    }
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
      final newlyCreated = <String>[];
      try {
        for (final att in snapshot) {
          var id = _ids[att];
          if (id == null || !await File('$dir/$id').exists()) {
            id =
                'vh-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}';
            final tmp = File('$dir/$id.tmp');
            await tmp.writeAsBytes(att.bytes, flush: true);
            await tmp.rename('$dir/$id');
            newlyCreated.add(id);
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
        if (!ok) throw const FileSystemException('保存附件失败');
      } catch (_) {
        for (final id in newlyCreated) {
          final f = File('$dir/$id');
          if (await f.exists()) {
            await f.delete().catchError((_) => f);
          }
        }
        rethrow;
      }
      for (final row in old) {
        try {
          final decoded = jsonDecode(row);
          final id = decoded is Map ? decoded['id'] : null;
          if (id is String &&
              !retained.contains(id) &&
              RegExp(r'^vh-[0-9]+-[0-9]+$').hasMatch(id)) {
            final file = File('$dir/$id');
            if (await file.exists()) {
              await file.delete().catchError((_) => file);
            }
          }
        } catch (_) {}
      }
    });
  }
}
