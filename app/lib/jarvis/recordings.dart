import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:collection';

// Same PCM timeline as the NLS socket. Do not write standby audio to disk.
class VoiceClips {
  final Directory root;
  final int capacity;
  VoiceClips(this.root, {this.capacity = 100});
  final _chunks = Queue<Uint8List>();
  int _end = 0, _size = 0;
  int _pressStart = 0;
  bool enabled = false;
  bool failed = false;
  Future<void> _writes = Future.value();
  Future<void> get settled => _writes;

  void reset() {
    _chunks.clear();
    _pressStart = _end = _size = 0;
  }

  void beginPress() => _pressStart = _end;

  // The ASR endpoint itself may be wrong. Keep the submitted audio, even
  // when the server never returned a final or split it across sentences.
  void keepPress(String transcript) {
    final begin = _pressStart.clamp(_end - _size, _end);
    final start = begin.clamp(_end - 32000 * 60, _end);
    keep(
      (start + 31) ~/ 32,
      _end ~/ 32,
      transcript.isEmpty ? '未收到完整转写' : transcript,
      -1,
    );
  }

  void feed(Uint8List bytes) {
    _end += bytes.length;
    if (!enabled || bytes.isEmpty) return;
    _chunks.add(bytes);
    _size += bytes.length;
    while (_size > 32000 * 65) {
      _size -= _chunks.removeFirst().length;
    }
  }

  void setEnabled(bool value) {
    enabled = value;
    _chunks.clear();
    _size = 0;
  }

  void keep(int beginMs, int endMs, String text, double confidence) {
    if (!enabled || beginMs < 0 || endMs <= beginMs || text.trim().isEmpty)
      return;
    final start = beginMs * 32, stop = endMs * 32;
    var cursor = _end - _size;
    if (start < cursor || stop > _end || stop - start > 32000 * 60) return;
    final wav = Uint8List(44 + stop - start);
    final header = ByteData.sublistView(wav);
    void tag(int offset, String s) =>
        wav.setRange(offset, offset + 4, s.codeUnits);
    void n(int offset, int v) => header.setUint32(offset, v, Endian.little);
    tag(0, 'RIFF');
    n(4, wav.length - 8);
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    n(16, 16);
    n(20, 65537);
    n(24, 16000);
    n(28, 32000);
    n(32, 16 << 16 | 2);
    tag(36, 'data');
    n(40, wav.length - 44);
    for (final bytes in _chunks) {
      final next = cursor + bytes.length;
      if (next > start && cursor < stop) {
        final a = cursor.clamp(start, stop), b = next.clamp(start, stop);
        wav.setRange(44 + a - start, 44 + b - start, bytes, a - cursor);
      }
      cursor = next;
      if (cursor >= stop) break;
    }
    final stamp = DateTime.now().microsecondsSinceEpoch;
    _writes = _writes
        .then((_) async {
          await root.create(recursive: true);
          final path = '${root.path}/$stamp';
          final file = File('$path.wav');
          try {
            await file.writeAsBytes(wav);
            await File('$path.json').writeAsString(
              jsonEncode({
                'text': text,
                'confidence': confidence,
                'ms': endMs - beginMs,
              }),
            );
          } catch (_) {
            if (await file.exists()) await file.delete();
            rethrow;
          }
          for (final f in (await _files()).skip(capacity)) {
            await _delete(f);
          }
          failed = false;
        })
        .catchError((_) {
          failed = true;
        });
  }

  Future<List<File>> _files() async {
    if (!await root.exists()) return [];
    final files = await root
        .list()
        .where((f) => f is File && f.path.endsWith('.wav'))
        .cast<File>()
        .toList();
    return files..sort((a, b) => b.path.compareTo(a.path));
  }

  Future<List<File>> files() async {
    await settled;
    return _files();
  }

  // Only for a private, local diagnostic build. Never log text, paths or PCM.
  Future<List<String>> diagnostics() async {
    final out = <String>[];
    final items = await files();
    out.add('clips=${items.length}');
    for (final file in items.take(16)) {
      final bytes = await file.readAsBytes();
      if (bytes.length < 46) continue;
      final data = ByteData.sublistView(bytes);
      var peak = 0, first = -1, last = -1;
      for (var i = 44; i + 1 < bytes.length; i += 2) {
        final amp = data.getInt16(i, Endian.little).abs();
        if (amp > peak) peak = amp;
        if (amp >= 500) {
          if (first < 0) first = (i - 44) ~/ 32;
          last = (i - 44) ~/ 32;
        }
      }
      final time = (await file.lastModified()).toLocal().toString().substring(
        11,
        19,
      );
      out.add(
        '$time ms=${(bytes.length - 44) ~/ 32} peak=$peak first=$first last=$last',
      );
    }
    return out;
  }

  File meta(File f) => File(f.path.replaceFirst(RegExp(r'\.wav$'), '.json'));
  Future<void> _delete(File f) async {
    for (final file in [f, meta(f)]) {
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> remove([File? f]) async {
    await settled;
    for (final file in f == null ? await _files() : [f]) {
      await _delete(file);
    }
  }
}
