import 'codex_models.dart';
import 'preview_path.dart';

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
    this.timestamp,
    this.sourceTarget,
    this.sourceLabel,
  );
  String name;
  final String target;
  final ResourceType type;
  final int timestamp;
  String get timeLabel => timestamp == 0
      ? '时间未知'
      : DateTime.fromMillisecondsSinceEpoch(
          timestamp,
        ).toString().substring(0, 19);
  final String itemId;
  final int? before;
  final ChatAttachment? attachment;
  final String sourceTarget;
  final String sourceLabel;
  bool get isVideo =>
      attachment?.mime?.startsWith('video/') == true ||
      _video.hasMatch(
        Uri.tryParse(target)?.path.toLowerCase() ?? target.toLowerCase(),
      ) ||
      (target.isEmpty && _video.hasMatch(name.toLowerCase()));
  bool isSourceLink(String raw) {
    final path = previewPath(raw);
    return path == target ||
        (RegExp(r'^[a-z]:/', caseSensitive: false).hasMatch(path) &&
            path.toLowerCase() == target.toLowerCase());
  }

  bool isSourceAttachment(ChatAttachment candidate) {
    final source = attachment;
    return source != null &&
        (identical(source, candidate) ||
            (source.name == candidate.name &&
                source.path == candidate.path &&
                source.url == candidate.url));
  }

  final aliases = <String>{};
  bool matches(String q) =>
      q.isEmpty ||
      timeLabel.contains(q) ||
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
final _video = RegExp(r'\.(mp4|m4v|mov|webm|mkv|ogv)$');

// PowerShell casts and array calls also use [label](expression).
// Validate inferred Markdown only; explicit attachments and diffs are trusted sources.
final _pathStart = RegExp(
  r'^(?:[a-z]:[\\/]|/|\.{1,2}[\\/])',
  caseSensitive: false,
);
final _relativeFile = RegExp(
  r'\.[a-z][a-z0-9_-]{0,15}(?:[:#?].*)?$',
  caseSensitive: false,
);
bool _isResourceLink(String value) {
  final s = value.trim();
  if (s.isEmpty || s.startsWith('#') || s.startsWith(r'$')) return false;
  if (_scheme.hasMatch(s) || _pathStart.hasMatch(s)) return true;
  if (RegExp(r'[\x00-\x1f*|<>]|\s[-+=/]\s').hasMatch(s)) return false;
  return _relativeFile.hasMatch(s) ||
      s.contains('/') ||
      s.contains('\\') ||
      const {'README', 'Dockerfile', 'LICENSE', 'Makefile'}.contains(s);
}

class ResourceIndex {
  final entries = <Object, ThreadResource>{};
  final _seen = <String>{};

  void add(
    String target, {
    String name = '',
    String itemId = '',
    int createdAt = 0,
    int? before,
    ChatAttachment? attachment,
    bool image = false,
  }) {
    final raw = target.trim();
    target = previewPath(raw);
    final ms = createdAt < 100000000000 ? createdAt * 1000 : createdAt;
    final timestamp = ms > 0 && ms < 253402300800000 ? ms : 0;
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
    final windows = RegExp(r'^[A-Za-z]:/').hasMatch(target);
    final Object key = inline
        ? attachment!
        : windows
        ? target.toLowerCase()
        : target;
    final old = entries[key];
    if (old != null && old.timestamp >= timestamp) {
      if (raw != target) old.aliases.add(raw);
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
    final basename = windows || target.startsWith('/')
        ? target.split('/').last
        : target;
    final resource = ThreadResource(
      name.isEmpty || name == raw
          ? (basename.isEmpty ? target : basename)
          : name,
      target,
      type,
      itemId,
      before,
      attachment,
      timestamp,
      raw,
      name,
    );
    if (raw != target) resource.aliases.add(raw);
    if (old != null) {
      resource.aliases
        ..addAll(old.aliases)
        ..add(old.name);
    }
    entries[key] = resource;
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
        createdAt: item.createdAt,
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
          final value = ref[2] ?? ref[3]!;
          if (_isResourceLink(value)) collect(value, ref[1]!);
        }
        for (final m in _links.allMatches(text)) {
          var url = m[2] ?? m[4] ?? m[0]!;
          if (m[2] != null) {
            url = url.replaceFirst(RegExp(r'\s+"[^"]*"$'), '');
            if (url.startsWith('<') && url.endsWith('>')) {
              url = url.substring(1, url.length - 1);
            }
            if (!_isResourceLink(url)) continue;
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
