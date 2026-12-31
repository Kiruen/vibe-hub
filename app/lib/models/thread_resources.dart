import 'codex_models.dart';

enum ResourceType {
  web('网址'),
  image('图片'),
  media('影音'),
  file('文件'),
  thread('会话'),
  html('交互页'),
  email('邮箱');

  const ResourceType(this.label);
  final String label;
}

class ThreadResource {
  ThreadResource(
    this.name,
    this.target,
    this.type,
    this.itemId,
    this.before,
    this.attachment,
  );
  String name;
  final String target;
  final ResourceType type;
  final String itemId;
  final int? before;
  final ChatAttachment? attachment;
  final aliases = <String>{};
  bool matches(String q) =>
      q.isEmpty ||
      name.toLowerCase().contains(q) ||
      target.toLowerCase().contains(q) ||
      aliases.any((s) => s.toLowerCase().contains(q));
}

final _definitions = RegExp(
  r'^ {0,3}\[([^\]\n]+)\]:\s*(?:<([^>\n]+)>|(\S+))',
  multiLine: true,
);
final _links = RegExp(
  r'!?\[([^\]\n]*)\]\((<[^>\n]+>|(?:[^()\n]|\([^()\n]*\))+)\)'
  r'|\uE200url\uE202([^\uE201\uE202]+)\uE202([^\uE201]+)\uE201'
  r'''|(?:https?://|mailto:|(?:thread|chatgpt|file|t3-html)://|www\.)[^\s<>"'`\]，。！？；、）》]+'''
  r'''|(?<![\w:/\\])(?:[A-Za-z]:[\\/]|/)[^\s<>"'`\]，。！？；、）》]*\.[a-zA-Z0-9]{1,12}(?::\d+)?(?!\w)''',
  caseSensitive: false,
);
final _end = RegExp(r'[.,;:!?]+$');
final _scheme = RegExp(r'^[a-z][a-z0-9+.-]+:', caseSensitive: false);
final _image = RegExp(r'\.(png|jpe?g|gif|webp|bmp|svg|avif|heic)$');
final _media = RegExp(
  r'\.(mp4|m4v|mov|webm|mkv|ogv|mp3|wav|ogg|m4a|flac|aac)$',
);

class ResourceIndex {
  final entries = <Object, ThreadResource>{};
  final _seen = <String>{};

  void add(
    String target, {
    String name = '',
    String itemId = '',
    int? before,
    ChatAttachment? attachment,
    bool image = false,
  }) {
    target = target.trim();
    if (target.startsWith('#')) return;
    target = target.replaceFirstMapped(
      RegExp(r'^(https?://|mailto:|www\.)', caseSensitive: false),
      (m) => m[0]!.toLowerCase(),
    );
    if (target.startsWith('www.')) target = 'https://$target';
    final inline = target.startsWith('data:') || target.isEmpty;
    if (inline && attachment == null) return;
    if (inline) target = '';
    final scheme = _scheme.stringMatch(target)?.toLowerCase();
    if (scheme != null &&
        scheme.length > 2 &&
        !const {
          'https:',
          'http:',
          'file:',
          'mailto:',
          'thread:',
          'chatgpt:',
          't3-html:',
        }.contains(scheme)) {
      return;
    }
    final Object key = inline ? attachment! : target;
    final old = entries[key];
    if (old != null) {
      if (name.isNotEmpty && name != old.name) {
        old.aliases.add(name);
        if (old.name == target) old.name = name;
      }
      return;
    }
    final path = (inline ? name : target)
        .split(RegExp('[?#]'))
        .first
        .toLowerCase();
    final type = switch (scheme) {
      'mailto:' => ResourceType.email,
      'thread:' || 'chatgpt:' => ResourceType.thread,
      't3-html:' => ResourceType.html,
      _ when _media.hasMatch(path) => ResourceType.media,
      _ when image || attachment?.isImage == true || _image.hasMatch(path) =>
        ResourceType.image,
      _ when attachment != null => ResourceType.file,
      'http:' || 'https:' => ResourceType.web,
      _ => ResourceType.file,
    };
    entries[key] = ThreadResource(
      name.isEmpty ? target : name,
      target,
      type,
      itemId,
      before,
      attachment,
    );
  }

  void scan(List<ChatItem> items, {int? before}) {
    for (final item in items.reversed) {
      if (item.id.isNotEmpty && !_seen.add(item.id)) continue;
      void collect(
        String url,
        String name, {
        ChatAttachment? attachment,
        bool image = false,
      }) => add(
        url,
        name: name,
        itemId: item.id,
        before: before,
        attachment: attachment,
        image: image,
      );
      for (final a in item.attachments) {
        collect(
          a.path?.isNotEmpty == true ? a.path! : a.url ?? '',
          a.name,
          attachment: a,
        );
      }
      for (final change in item.changes) {
        collect(change.path, change.name);
      }
      for (final text in [
        item.text,
        item.title ?? '',
        item.detail ?? '',
        ...item.annotations,
      ]) {
        for (final ref in _definitions.allMatches(text)) {
          collect(ref[2] ?? ref[3]!, ref[1]!);
        }
        for (final m in _links.allMatches(text)) {
          var url = m[2] ?? m[4] ?? m[0]!;
          if (m[2] != null) {
            url = url.replaceFirst(RegExp(r'\s+"[^"]*"$'), '');
            if (url.startsWith('<') && url.endsWith('>')) {
              url = url.substring(1, url.length - 1);
            }
          } else if (m[4] == null) {
            url = url.replaceFirst(_end, '');
            var balance =
                '('.allMatches(url).length - ')'.allMatches(url).length;
            while (balance < 0 && url.endsWith(')')) {
              url = url.substring(0, url.length - 1);
              balance++;
            }
          }
          collect(url, m[1] ?? m[3] ?? '', image: m[0]!.startsWith('!'));
        }
      }
    }
  }
}
