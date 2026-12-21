class Attention {
  String words = '贾维斯,Jarvis';
  bool requireWake = true, confirmWake = true, filter = true, follow = true;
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
  String? accept(
    String raw,
    double confidence,
    DateTime now, {
    required bool pending,
  }) {
    final s = raw.trim().replaceFirst(RegExp(r'[。！？!?]+$'), '');
    final addressed = wake.hasMatch(s);
    final q = s.replaceFirst(wake, '').trim();
    if (q.isEmpty || q.length > 600) return null;
    final confirmed = q == '确认执行';
    if (filter &&
        confidence >= 0 &&
        confidence < (confirmed ? confirmMin : min))
      return null;
    if (confirmed) return (addressed || !confirmWake) && pending ? q : null;
    if (addressed || !requireWake) return q;
    if (!follow ||
        lastReply == null ||
        now.difference(lastReply!).inSeconds >= seconds)
      return null;
    if (pending) return q == '取消' ? q : null;
    return RegExp(r'^(再详细点|第[一二三四五六七八九1-9]个|取消)$').hasMatch(q) ? q : null;
  }
}
