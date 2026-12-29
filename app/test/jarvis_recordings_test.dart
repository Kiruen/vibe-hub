import 'dart:io';
import 'dart:typed_data';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/jarvis/recordings.dart';

void main() {
  late Directory dir;
  late VoiceClips clips;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('jarvis-clips-');
    clips = VoiceClips(dir, capacity: 2);
  });
  tearDown(() async {
    await clips.settled;
    await dir.delete(recursive: true);
  });
  test(
    'NLS timestamps select exactly the original samples across frame boundaries',
    () async {
      clips.setEnabled(true);
      final audio = Uint8List.fromList(List.generate(9600, (i) => i % 251));
      for (var i = 0; i < 9600; i += 3200) {
        clips.feed(Uint8List.sublistView(audio, i, i + 3200));
      }
      clips.keep(38, 269, '多少项目正在运行', .87);
      final file = (await clips.files()).single;
      final wav = await file.readAsBytes();
      expect(ascii.decode(wav.take(4).toList()), 'RIFF');
      expect(ByteData.sublistView(wav).getUint32(24, Endian.little), 16000);
      expect(wav.sublist(44), audio.sublist(38 * 32, 269 * 32));
      expect(
        jsonDecode(await clips.meta(file).readAsString())['text'],
        '多少项目正在运行',
      );
      await clips.remove(file);
      expect(dir.listSync(), isEmpty);
    },
  );
  test(
    'disabled, out of range and cross-stream samples never persist',
    () async {
      clips.feed(Uint8List(3200));
      clips.keep(0, 100, 'ignored', 1);
      clips.setEnabled(true);
      clips.feed(Uint8List(3200));
      clips.keep(0, 200, 'mixed', 1);
      clips.keep(100, 201, 'future', 1);
      clips.reset();
      clips.keep(0, 100, 'old', 1);
      expect(await clips.files(), isEmpty);
    },
  );
  test(
    'PTT without final keeps actual tail but not standby or cancelled press',
    () async {
      clips.setEnabled(true);
      clips.feed(Uint8List(3200));
      clips.beginPress();
      clips.feed(Uint8List(3200));
      clips.beginPress();
      final pcm = Uint8List(6400)..last = 42;
      clips.feed(pcm);
      clips.keepPress('');
      final file = (await clips.files()).single;
      expect((await file.readAsBytes()).sublist(44), pcm);
      expect(await clips.meta(file).readAsString(), contains('未收到完整转写'));
    },
  );
  test('retention and clear include transcript sidecars', () async {
    clips.setEnabled(true);
    clips.feed(Uint8List(3200));
    for (var i = 0; i < 4; i++) {
      clips.keep(0, 100, '$i', 1);
      await clips.settled;
    }
    expect(await clips.files(), hasLength(2));
    expect(dir.listSync(), hasLength(4));
    await clips.remove();
    expect(dir.listSync(), isEmpty);
  });
}
