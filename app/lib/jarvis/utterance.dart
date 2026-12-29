/// NLS can emit several sentence-final events within one spoken request.
class Utterance {
  String _text = '';
  double _confidence = -1;
  double get confidence => _confidence;
  static final _end = RegExp(r'[，。！？；,.!? ]+$');
  static final _incompleteRe = RegExp(
    r'(我记得有一个任务是|有个任务是|有一个任务是|我想问|我想说|我想知道|我想看|帮我|请帮我看一下|那个|就是|然后|还有一个|是关于|关于|因为|比如|以及|(?<!饱)和|被|手机上|电脑上|机器上|服务器上)$',
  );
  static final _noisePunctRe = RegExp(r'[\s，,。！？、.!?；;：:…]');
  static final _repeatNoiseRe = RegExp(r'^(.{1,5})\1{2,}$');
  static final _digitsOnlyRe = RegExp(r'^\d+$');
  static final _cancelsRe = RegExp(r'^(?:(?:请|帮我)?取消|算了|不用了|不要)$');
  static final _echoNormRe = RegExp(r'[^a-z0-9\u3400-\u9fff]');

  String get text => _text;
  bool get isEmpty => _text.isEmpty;
  bool get incomplete => isIncomplete(_text);
  static bool isIncomplete(String text) =>
      _incompleteRe.hasMatch(text.replaceFirst(_end, '')) ||
      text.replaceFirst(_end, '').endsWith('就是说');

  static bool shouldAnnounce(String text) =>
      !isIncomplete(text) &&
      RegExp(r'任务|会话|对话|项目|主机|机器|进展|进度|额度|用量|配额|变更|文件|队列|排队|运行|确认执行|效果怎么样|^(?:请|帮我)?(?:查|看|找|打开|播报|汇报)').hasMatch(text);

  void add(String value, {double confidence = -1}) {
    final next = value.trim();
    if (next.isEmpty) return;
    if (confidence >= 0 && (_confidence < 0 || confidence < _confidence)) {
      _confidence = confidence;
    }
    _text = _append(_text, next);
  }

  String take() {
    final result = _text;
    clear();
    return result;
  }

  void clear() {
    _text = '';
    _confidence = -1;
  }

  static final _nonTask = RegExp(
    r'^(?:[嗯呃啊哦唔诶额哈哎欸呀啦喂]+|好的?|行|对|是的|没事|谢谢(?:你)?|拜拜|你们?好[呀吗啊]?|没多少钱|多少钱|hello|hi|thank(?:s|you)|whois(?:she|he)|howareyou)$',
    caseSensitive: false,
  );

  static bool noise(String text) {
    final value = text.replaceAll(_noisePunctRe, '');
    if (value.isEmpty || _nonTask.hasMatch(value) || RegExp(r'^喂+你们?好[呀吗啊]?$').hasMatch(value)) return true;
    if (_digitsOnlyRe.hasMatch(value)) return false;
    return _repeatNoiseRe.hasMatch(value);
  }

  static String? joinTail(String previous,String next) {
    final first=previous.replaceFirst(_end,'');
    final second=next.replaceFirst(_end,'');
    if(second=='行' && first.endsWith('运'))return '$first$next';
    return null;
  }

  static String _append(String previous, String next) {
    final joined=joinTail(previous,next);
    if(joined!=null)return joined;
    final first = previous.replaceFirst(_end, '');
    final second = next.replaceFirst(_end, '');
    if (first.isEmpty) return next;
    if (first.endsWith(second)) return previous;
    // Some engines resend the entire utterance as a corrected final.
    if (first.length >= 3 && second.startsWith(first)) return next;
    return '$first，$next';
  }

  static bool cancels(String text) =>
      _cancelsRe.hasMatch(text.replaceFirst(_end, ''));

  static String mergeRequest(String previous, String next) {
    if (previous.isEmpty ||
        cancels(next) ||
        next.startsWith('我问的是') ||
        next.startsWith('我说的是') ||
        next.startsWith('不对，') ||
        next.startsWith('不是这个') ||
        next.startsWith('换一个')) {
      return next;
    }
    return _append(previous, next);
  }

  static bool echoes(String recognized, String reply) {
    String normalize(String value) =>
        value.toLowerCase().replaceAll(_echoNormRe, '');
    final input = normalize(recognized), output = normalize(reply);
    if (input.isEmpty) return true;
    if (input.length < 3) return output.contains(input);
    if (output.contains(input)) return true;
    final grams = [
      for (int i = 1; i < input.length; i++) input.substring(i - 1, i + 1),
    ];
    return grams.where(output.contains).length / grams.length >= .8;
  }
}
