import 'utterance.dart';

class Attention {
  String words = '贾维斯,Jarvis';
  bool requireWake = true, confirmWake = true, filter = true, follow = true;
  bool guardIncomplete = true;
  double min = .65, confirmMin = .85;
  int seconds = 12;
  List<String> get names {
    final list = words
        .split(RegExp('[,，、]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return list.isEmpty ? ['贾维斯'] : list;
  }

  RegExp get wake {
    final sorted = names..sort((a, b) => b.length.compareTo(a.length));
    return RegExp(
      '^(?:' + sorted.map(RegExp.escape).join('|') + r')[\s，,。:：！!]*',
      caseSensitive: false,
    );
  }

  DateTime? lastReply;
  DateTime? wakeAt;
  String lastReason = '';
  String? accept(
    String raw,
    double confidence,
    DateTime now, {
    required bool pending,
    bool continuing = false,
  }) {
    final s = raw.trim().replaceFirst(RegExp(r'[。！？!?]+$'), '');
    final addressed = wake.hasMatch(s);
    final q = s.replaceFirst(wake, '').trim();
    lastReason = '';
    if (q.isEmpty) {
      if (addressed && (!filter || confidence < 0 || confidence >= min)) {
        wakeAt = now;
        lastReason = '已唤醒，请继续说';
      }
      return null;
    }
    if (guardIncomplete && Utterance.noise(q)) {
      lastReason = '重复或无效语音';
      return null;
    }
    if (q.length > 600) {
      lastReason = '识别内容过长';
      return null;
    }
    final confirmed = q == '确认执行';
    if (filter &&
        confidence >= 0 &&
        confidence < (confirmed ? confirmMin : min)) {
      lastReason = '识别置信度不足';
      return null;
    }
    if (confirmed) {
      if ((addressed || !confirmWake) && pending) return q;
      lastReason = '确认需要唤醒词和待执行操作';
      return null;
    }
    final recentlyWoken =
        wakeAt != null && now.difference(wakeAt!).inSeconds < seconds;
    wakeAt = null;
    if (addressed || !requireWake || recentlyWoken) return q;
    if (continuing && follow && !pending) return q;
    if (follow &&
        lastReply != null &&
        now.difference(lastReply!).inSeconds < seconds &&
        RegExp(r'^(讨论范围|检索范围|范围|只看|仅看|恢复默认范围|重置范围)').hasMatch(q))
      return q;
    if (!follow ||
        lastReply == null ||
        now.difference(lastReply!).inSeconds >= seconds) {
      lastReason = '未匹配唤醒词';
      return null;
    }
    lastReason = '未匹配追问';
    if (pending) return q == '取消' ? q : null;
    return RegExp(
          r'^(再详细点|第[一二三四五六七八九1-9]个|取消|还有呢|还有哪些|下一批|继续列出|继续列|更多任务|昨天|今天|前天|有哪些|列出来|展开|对不对)$|^(那|那么|它|他|她|这个|刚才|再看|换成|近|过去|为什么|怎么|还差|现在|做完|完成|继续|接着|只说|直接|你看一下|我问的是|我问的|帮我看|看一下|具体).{0,100}$',
        ).hasMatch(q)
        ? q
        : null;
  }
}
