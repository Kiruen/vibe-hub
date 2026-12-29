import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';
import '../services/codex_client.dart';

/// Durable, bounded outbox for authenticated Bridge diagnostics, independent
/// of whether the Jarvis screen is visible.
class JarvisJournal {
  JarvisJournal(this.client);
  final CodexClient client;
  final _outbox = <Map<String, dynamic>>[];
  late SharedPreferences _prefs;
  late String _device;
  bool _ready = false, _flushing = false;
  int _sequence = 0;
  Future<void> _writes = Future.value();
  bool _writeQueued = false;
  Future<void>? _initializing;
  Timer? _retry;

  void dispose() {
    _retry?.cancel();
    _retry = null;
  }

  Future<void> init(List<(String, String)> history) =>
      _initializing ??= _load(history);

  Future<void> _load(List<(String, String)> history) async {
    _prefs = await SharedPreferences.getInstance();
    _device =
        _prefs.getString('j.journalDevice') ??
        Random.secure().nextInt(1 << 31).toRadixString(16);
    await _prefs.setString('j.journalDevice', _device);
    try {
      _outbox.addAll(
        (jsonDecode(_prefs.getString('j.journalOutbox') ?? '[]') as List)
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row)),
      );
    } catch (_) {}
    // Older bridges reject speech-start and only count newly inserted ids.
    for (final event in _outbox) {
      if (event['kind'] == 'speech-start') event['kind'] = 'recognized';
    }
    _ready = true;
    if (!(_prefs.getBool('j.journalImported') ?? false)) {
      for (final row in history.reversed) {
        record(
          'import',
          request: row.$1 == '我' ? row.$2 : '',
          response: row.$1 == '我' ? '' : row.$2,
          reason: 'previous-local-log',
        );
      }
      await _writes;
      await _prefs.setBool('j.journalImported', true);
    }
    unawaited(flush());
  }

  void record(
    String kind, {
    String request = '',
    String response = '',
    String reason = '',
    String target = '',
    int? elapsedMs,
    double? confidence,
  }) {
    if (!_ready) return;
    final now = DateTime.now();
    _outbox.add({
      'id': '$_device-${now.microsecondsSinceEpoch}-${_sequence++}',
      'at': now.millisecondsSinceEpoch,
      'kind': kind == 'speech-start' ? 'recognized' : kind,
      'request': request,
      'response': response,
      'reason': kind == 'speech-start' ? 'speech-start:$reason' : reason,
      'target': target,
      if (elapsedMs != null) 'elapsedMs': elapsedMs,
      if (confidence != null) 'confidence': confidence,
    });
    if (_outbox.length > 1000) _outbox.removeRange(0, _outbox.length - 1000);
    unawaited(_persist());
    if (client.hostList.any((h) => h.online)) {
      unawaited(flush());
    }
  }

  Future<void> _persist() {
    if (_writeQueued) return _writes;
    _writeQueued = true;
    _writes = _writes.catchError((_) {}).then((_) async {
      _writeQueued = false;
      await _prefs.setString('j.journalOutbox', jsonEncode(_outbox));
    });
    return _writes;
  }

  Future<void> flush() async {
    if (!_ready || _flushing || _outbox.isEmpty) return;
    _flushing = true;
    try {
      while (_outbox.isNotEmpty) {
        final batch = _outbox.take(60).toList();
        final hosts = client.hostList.where((h) => h.online).toList()
          ..sort((a, b) => a.id.compareTo(b.id));
        var sent = false;
        for (final host in hosts) {
          try {
            final response = await client.request(
              host.id,
              'jarvis.journal.append',
              {'events': batch},
              timeout: const Duration(seconds: 3),
            );
            if (response['accepted'] != batch.length) {
              final recent = await client.request(
                host.id,
                'jarvis.journal.read',
                {'limit': 200},
                timeout: const Duration(seconds: 3),
              );
              final ids = (recent['items'] as List)
                  .whereType<Map>()
                  .map((r) => r['id'])
                  .toSet();
              if (!batch.every((row) => ids.contains(row['id']))) continue;
            }
            sent = true;
            break;
          } catch (_) {}
        }
        if (!sent) break;
        final ids = batch.map((e) => e['id']).toSet();
        _outbox.removeWhere((e) => ids.contains(e['id']));
        await _persist();
      }
    } finally {
      _flushing = false;
      _retry?.cancel();
      if (_outbox.isNotEmpty) {
        _retry = Timer(const Duration(seconds: 15), () => unawaited(flush()));
      }
    }
  }
}
