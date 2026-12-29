import 'utterance.dart';
import 'live_queries.dart';

class Attention {
  String words = '贾维斯,Jarvis';
  bool requireWake = true, confirmWake = true, filter = true, follow = true;
  bool guardIncomplete = true;
  double min = .65, confirmMin = .85;
  int seconds = 12;
  static final _sepRe = RegExp('[,，、]');
  static final _alphaEndRe = RegExp(r'[a-zA-Z]$');
  static final _trailPunctRe = RegExp(r'[。！？!?]+$');
  static final _rangeOrScopeRe = RegExp(r'^(讨论范围|检索范围|范围|只看|仅看|恢复默认范围|重置范围)');
  static final _followUpRe = RegExp(
    r'^(再详细点|第[一二三四五六七八九1-9]个|还有呢|还有哪些|下一批|继续列出|继续列|更多任务|昨天|今天|前天|有哪些|列出来|展开|对不对|再说一遍|说重点|简短点|详细点)(呢|吗|吧)?$|^(那|那么|它|他|她|这个|刚才|再看|换成|近|最近|过去|为什么|怎么|还差|现在|做完|完成|继续|接着|只说|直接|你看一下|我问的是|我问的|帮我看|看一下|具体).{0,100}$',
  );

  List<String> get names {
    final list = words
        .split(_sepRe)
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return list.isEmpty ? ['贾维斯'] : list;
  }

  String? _cachedWords;
  late RegExp _wake;
  RegExp get wake {
    if (_cachedWords == words) return _wake;
    final sorted = names..sort((a, b) => b.length.compareTo(a.length));
    final tokens = sorted.map(
      (word) =>
          RegExp.escape(word) +
          (_alphaEndRe.hasMatch(word) ? r'(?![a-zA-Z])' : ''),
    );
    _cachedWords = words;
    return _wake = RegExp(
      '^(?:${tokens.join('|')})[\\s，,。:：！!？?]*',
      caseSensitive: false,
    );
  }

  DateTime? lastReply;
  DateTime? wakeAt;
  String lastReason = '';
  bool _recent(DateTime? at, DateTime now) =>
      at != null && !now.isBefore(at) && now.difference(at).inSeconds < seconds;

  // Previewing partial ASR must not consume a wake or arm a confirmation.
  bool canInterrupt(
    String raw,
    double confidence,
    DateTime now, {
    required bool pending,
  }) {
    final reason = lastReason;
    final previous = wakeAt;
    final accepted = accept(raw, confidence, now, pending: pending);
    final woken = lastReason == '已唤醒，请继续说';
    wakeAt = previous;
    lastReason = reason;
    if (accepted == '确认执行' && (confidence < 0 || confidence < confirmMin)) {
      return false;
    }
    return accepted != null || woken;
  }

  static final _smallTalk = RegExp(
    r'^(?:那(?:么|个)?|他|她|你|我|我们|他们|现在|今晚|今天|明天|刚才|一起|还|去|要|想|，|,|\s)*(?:吃(?:饭|什么|啥|了吗|点)|喝(?:水|什么)|睡觉|下班|回家|买菜|打车|天气|几点了|干嘛|去哪|在家|在干嘛)',
  );

  String? accept(
    String raw,
    double confidence,
    DateTime now, {
    required bool pending,
    bool continuing = false,
  }) {
    final s = raw.trim().replaceFirst(_trailPunctRe, '');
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
    if (guardIncomplete &&
        (Utterance.noise(q) || (!addressed && _smallTalk.hasMatch(q)))) {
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
      wakeAt = null;
      if ((addressed || !confirmWake) && pending) return q;
      lastReason = '确认需要唤醒词和待执行操作';
      return null;
    }
    final recentlyWoken = _recent(wakeAt, now);
    wakeAt = null;
    if (addressed || !requireWake || recentlyWoken) return q;
    if (!follow || !_recent(lastReply, now)) {
      lastReason = '未匹配唤醒词';
      return null;
    }
    if (continuing && !pending) return q;
    if (_rangeOrScopeRe.hasMatch(q) || Utterance.cancels(q)) {
      return q;
    }
    if (pending) {
      lastReason = '待确认操作，请说确认执行或取消';
      return null;
    }
    lastReason = '未匹配追问';
    return _followUpRe.hasMatch(q) || LiveQuery.count(q) != null || LiveQuery.runningList(q) ? q : null;
  }
}
