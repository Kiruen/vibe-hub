import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_hub/jarvis/attention.dart';

void main() {
  final now = DateTime.now();
  late Attention a;
  setUp(() => a = Attention());
  String? heard(String s, [double score = 1]) =>
      a.accept(s, score, now, pending: true);
  test('noise and unaddressed confirmations ignored', () {
    for (final s in ['你好', '确认执行', '我在跟贾维斯说话', '行', '好']) {
      expect(heard(s), isNull);
    }
    expect(heard('贾维斯，确认执行', .5), isNull);
    expect(heard('Jarvis 确认执行。'), '确认执行');
  });
  test('custom words and loose toggles', () {
    a.words = '小管家，助手+';
    expect(heard('助手+，查一下'), '查一下');
    a.requireWake = false;
    expect(heard('查一下'), '查一下');
    expect(heard('确认执行'), isNull);
    a.confirmWake = false;
    a.filter = false;
    expect(heard('确认执行', .2), '确认执行');
  });
  test('short followup window', () {
    a.lastReply = now;
    expect(a.accept('第二个', 1, now, pending: false), '第二个');
    a.follow = false;
    expect(a.accept('第二个', 1, now, pending: false), isNull);
  });
}
