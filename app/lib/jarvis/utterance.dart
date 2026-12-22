/// NLS can emit several sentence-final events within one spoken request.
class Utterance {
  String _text = '';

  String get text => _text;
  bool get isEmpty => _text.isEmpty;
  bool get incomplete => RegExp(
    r'(我记得有一个任务是|有个任务是|有一个任务是|我想问|我想说|那个|就是|然后|还有一个|是关于|关于|因为|比如|以及|和)$',
  ).hasMatch(_text.replaceFirst(RegExp(r'[，。！？；,.!? ]+$'), ''));

  void add(String value) {
    final next = value.trim();
    if (next.isEmpty) return;
    if (_text.isEmpty) {
      _text = next;
    } else if (next != _text) {
      _text = '${_text.replaceFirst(RegExp(r'[。！？!?]+$'), '')}，$next';
    }
  }

  String take() {
    final result = _text;
    clear();
    return result;
  }

  void clear() => _text = '';

  static bool echoes(String recognized, String reply) {
    String normalize(String value) =>
        value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u3400-\u9fff]'), '');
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
