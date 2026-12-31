import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:markdown/markdown.dart' as md;

import '../models/thread_resources.dart';
import '../services/eink_mode.dart';
import '../services/thread_notes.dart';
import 'resource_source_flash.dart';

/// Preprocesses AI Markdown + LaTeX math + ChatGPT internal PUA tokens (`\uE200..\uE202`)
/// so formulas, links, citations, chart widgets, and CJK bold render cleanly.
String preprocessMarkdownForDisplay(String raw) {
  if (raw.isEmpty) return raw;
  var s = raw;

  // Desktop also uses Markdown image syntax to embed playable video files.
  s = s.replaceAllMapped(
    RegExp(
      r'!\[([^\]\n]*)\]\((<?[^)\n]+?\.(?:mp4|m4v|mov|webm|mkv|ogv)(?:\?[^)\n>]*)?>?)\)',
      caseSensitive: false,
    ),
    (match) {
      final title = match.group(1)!.trim();
      final target = match.group(2)!;
      return '[▶ ${title.isEmpty ? '播放视频' : title}](${target.startsWith('<') ? target : '<$target>'})';
    },
  );

  // 0a. ChatGPT internal URL tokens: \uE200url\uE202LABEL\uE202HREF\uE201 -> [LABEL](HREF)
  s = s.replaceAllMapped(
    RegExp('\uE200url\uE202([^\uE201\uE202]+)\uE202([^\uE201\uE202]+)\uE201'),
    (m) => '[${m.group(1)!.trim()}](${m.group(2)!.trim()})',
  );

  // 0b. ChatGPT internal cite / navlist / entity tokens: strip cleanly
  s = s.replaceAll(
    RegExp('\uE200(?:cite|navlist|search|filecite)\uE202[^\uE201]*\uE201'),
    '',
  );

  // 0c. ChatGPT internal genui chart widget JSON -> readable Markdown summary/table
  s = s.replaceAllMapped(
    RegExp('\uE200genui\uE202([^\uE201]*)\uE201'),
    (m) => _formatGenUiWidget(m.group(1) ?? ''),
  );

  // 0d. Strip any remaining stray OpenAI PUA delimiter glyphs (\uE200-\uE20F)
  s = s.replaceAll(RegExp('[\uE200-\uE20F]'), '');

  // 0e. ChatGPT interactive input fallback text -> sleek inline indicator
  s = s.replaceAll('[Input value unavailable]', '`⌨️ 交互输入项（网页端可编辑）`');

  // 0f. Strip Codex inline citation markers (`:codex-annotation{index="1" id="..."}`)
  if (s.contains(':codex-annotation{')) {
    s = s.replaceAll(RegExp(r':codex-annotation\{[^}\n]*\}'), '');
  }

  // 0g. Strip injected Antigravity <SYSTEM_MESSAGE> envelopes (with preamble or [Message] timestamp=)
  if (s.contains('<SYSTEM_MESSAGE>')) {
    s = s.replaceAllMapped(
      RegExp(
        r'(?:^[ \t]*The following is a <SYSTEM_MESSAGE> not actually sent by the user\.[^\n]*\r?\n\s*)?<SYSTEM_MESSAGE>\s*([\s\S]*?)(?:<\/SYSTEM_MESSAGE>|(?![\s\S]))',
        caseSensitive: false,
        multiLine: true,
      ),
      (m) {
        final full = m.group(0) ?? '';
        final body = (m.group(1) ?? '').trim();
        final hasPreamble =
            full.toLowerCase().contains('not actually sent by the user');
        final isEnvelope =
            RegExp(r'^\[Message\]\s+timestamp=', caseSensitive: false)
                .hasMatch(body);
        if (!hasPreamble && !isEnvelope) return full;
        if (!RegExp(r'<\/SYSTEM_MESSAGE>\s*$', caseSensitive: false)
                .hasMatch(full) &&
            !hasPreamble) {
          return full;
        }
        return '';
      },
    );
  }
  s = s.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();

  // 1. Convert \[ ... \] display math blocks into clean formatted formula blocks
  s = s.replaceAllMapped(RegExp(r'\\\[\s*([\s\S]*?)\s*\\\]'), (m) {
    final expr = _prettyLatex(m.group(1) ?? '');
    return '\n```math\n$expr\n```\n';
  });

  // 2. Convert \( ... \) inline math into clean inline code
  s = s.replaceAllMapped(RegExp(r'\\\(\s*([\s\S]*?)\s*\\\)'), (m) {
    final expr = _prettyLatex(m.group(1) ?? '');
    return '`$expr`';
  });

  // 3. Fix CJK bold edge-case like `**text (Foo) **。` where trailing space breaks CommonMark
  s = s.replaceAllMapped(RegExp(r'\*\*([^\n*]+?)\s+\*\*'), (m) {
    return '**${m.group(1)!.trim()}**';
  });

  return s;
}

String _formatGenUiWidget(String jsonStr) {
  try {
    final obj = jsonDecode(jsonStr);
    if (obj is Map && obj['charts_widget_v2'] is Map) {
      final content = obj['charts_widget_v2']['content'];
      if (content is Map) {
        final xKey = (content['xKey'] ?? 'x').toString();
        final series = ((content['series'] as List?) ?? const [])
            .whereType<Map>()
            .toList();
        final data = ((content['data'] as List?) ?? const [])
            .whereType<Map>()
            .toList();
        if (series.isNotEmpty && data.isNotEmpty) {
          final headers = [
            xKey,
            ...series.map((s) => (s['label'] ?? s['dataKey'] ?? '').toString()),
          ];
          final buf = StringBuffer('\n| ${headers.join(' | ')} |\n');
          buf.writeln('| ${headers.map((_) => '---').join(' | ')} |');
          for (final row in data.take(15)) {
            final cells = [
              (row[xKey] ?? '').toString(),
              ...series.map((s) {
                final dk = s['dataKey']?.toString() ?? '';
                final prefix = s['valuePrefix']?.toString() ?? '';
                final v = row[dk];
                return v != null ? '$prefix$v' : '-';
              }),
            ];
            buf.writeln('| ${cells.join(' | ')} |');
          }
          if (data.length > 15) {
            buf.writeln('\n*（共 ${data.length} 条数据，点右上角「网页继续」可看完整交互图表）*\n');
          }
          return buf.toString();
        }
      }
    }
  } catch (_) {}
  return '\n> 📊 交互式图表组件（点右上角「网页继续」可查看完整图表）\n';
}

String _prettyLatex(String input) {
  var expr = input.trim();
  for (var i = 0; i < 3; i++) {
    expr = expr.replaceAllMapped(
        RegExp(r'\\(?:boxed|text|mathrm|mathbf)\{([^{}]*)\}'),
        (m) => m.group(1) ?? '');
    expr = expr.replaceAllMapped(
        RegExp(r'\\frac\{([^{}]*)\}\{([^{}]*)\}'),
        (m) => '${m.group(1)} / ${m.group(2)}');
    expr = expr.replaceAllMapped(
        RegExp(r'\\sqrt\{([^{}]*)\}'), (m) => '√(${m.group(1)})');
  }
  const replacements = <String, String>{
    r'\approx': '≈',
    r'\times': '×',
    r'\div': '÷',
    r'\pm': '±',
    r'\le': '≤',
    r'\leq': '≤',
    r'\ge': '≥',
    r'\geq': '≥',
    r'\neq': '≠',
    r'\ne': '≠',
    r'\cdot': '·',
    r'\infty': '∞',
    r'\to': '→',
    r'\rightarrow': '→',
    r'\Rightarrow': '⇒',
    r'\alpha': 'α',
    r'\beta': 'β',
    r'\gamma': 'γ',
    r'\delta': 'δ',
    r'\pi': 'π',
    r'\theta': 'θ',
    r'\lambda': 'λ',
    r'\mu': 'μ',
    r'\sigma': 'σ',
    r'\omega': 'ω',
    r'\,': ' ',
    r'\;': ' ',
    r'\quad': '  ',
    r'\%': '%',
  };
  for (final e in replacements.entries) {
    expr = expr.replaceAll(e.key, e.value);
  }
  return expr.replaceAll(RegExp(r'\s+\n'), '\n').trim();
}

MarkdownStyleSheet codexMarkdownStyleSheet({double fontSize = 15.0}) {
  return MarkdownStyleSheet(
    p: TextStyle(
      color: const Color(0xFFF4F4F5),
      fontSize: fontSize,
      height: 1.55,
    ),
    h1: TextStyle(
      color: Colors.white,
      fontSize: fontSize + 5,
      fontWeight: FontWeight.w700,
      height: 1.4,
    ),
    h2: TextStyle(
      color: Colors.white,
      fontSize: fontSize + 3,
      fontWeight: FontWeight.w700,
      height: 1.4,
    ),
    h3: TextStyle(
      color: Colors.white,
      fontSize: fontSize + 1.5,
      fontWeight: FontWeight.w600,
      height: 1.4,
    ),
    strong: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
    listBullet: TextStyle(color: const Color(0xFFA1A1AA), fontSize: fontSize),
    code: TextStyle(
      color: const Color(0xFFE5E5EA),
      // Semi-transparent so TextSelection highlight underneath remains clearly visible
      backgroundColor: const Color(0x2EFFFFFF),
      fontFamily: 'monospace',
      fontSize: fontSize - 1.5,
    ),
    codeblockDecoration: BoxDecoration(
      color: const Color(0xFF141417),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: const Color(0xFF27272A)),
    ),
    codeblockPadding: const EdgeInsets.all(12),
    blockquoteDecoration: const BoxDecoration(
      border: Border(left: BorderSide(color: Color(0xFF3F3F46), width: 3)),
    ),
    blockquotePadding: const EdgeInsets.only(left: 12),
    tableBorder: TableBorder.all(color: const Color(0xFF2E2E34), width: 0.8),
    tableHead: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
    tableBody: TextStyle(color: const Color(0xFFE4E4E7), fontSize: fontSize - 1),
    a: const TextStyle(
      color: Color(0xFF60A5FA),
      decoration: TextDecoration.underline,
    ),
  );
}

// ============================================================
// Structured Rich Block Parser (SVG / Native Chart / Slider / Markdown)
// ============================================================

enum RichBlockKind { markdown, svg, chart, slider }

class RichBlock {
  final RichBlockKind kind;
  final String text;
  final Map<String, dynamic>? payload;

  const RichBlock(this.kind, this.text, {this.payload});
}

/// Splits raw AI/ChatGPT text into ordered native render blocks:
/// - `svg` (fenced ```svg or standalone `<svg ...>...</svg>`)
/// - `chart` (ChatGPT `\uE200genui\uE202{"charts_widget_v2":...}\uE201`)
/// - `slider` (ChatGPT interactive `> **Slider** ...` fallback blockquote)
/// - `markdown` (everything else, preprocessed cleanly)
List<RichBlock> parseRichMarkdownBlocks(String raw) {
  if (raw.isEmpty) return const [];

  final combined = RegExp(
    // 1. Fenced svg block: ```svg ... ```
    r'(```(?:svg|xml)\s*\n(<svg[\s\S]*?</svg>)\s*\n```)'
    // 2. Standalone inline <svg ...>...</svg>
    r'|(<svg\b[^>]*>[\s\S]*?</svg>)'
    // 3. ChatGPT genui chart widget token
    r'|(\uE200genui\uE202([^\uE201]*)\uE201)'
    // 4. ChatGPT interactive Slider fallback blockquote
    r'|((?:^|\n)(?:>[ \t]*\*\*Slider\*\*[^\n]*(?:\n>[ \t]*[^\n]*)*))',
    caseSensitive: false,
  );

  final blocks = <RichBlock>[];
  int cursor = 0;

  void addMarkdown(String segment) {
    final processed = preprocessMarkdownForDisplay(segment).trim();
    if (processed.isNotEmpty) {
      blocks.add(RichBlock(RichBlockKind.markdown, processed));
    }
  }

  for (final m in combined.allMatches(raw)) {
    if (m.start > cursor) {
      addMarkdown(raw.substring(cursor, m.start));
    }
    if (m.group(2) != null) {
      // Fenced SVG
      blocks.add(RichBlock(RichBlockKind.svg, m.group(2)!.trim()));
    } else if (m.group(3) != null) {
      // Inline SVG
      blocks.add(RichBlock(RichBlockKind.svg, m.group(3)!.trim()));
    } else if (m.group(5) != null) {
      // GenUI chart widget
      final parsed = _parseChartPayload(m.group(5)!);
      if (parsed != null) {
        blocks.add(RichBlock(RichBlockKind.chart, '', payload: parsed));
      } else {
        addMarkdown(m.group(0)!);
      }
    } else if (m.group(6) != null) {
      // ChatGPT interactive Slider blockquote
      final sliderPayload = _parseSliderBlock(m.group(6)!);
      if (sliderPayload != null) {
        blocks.add(RichBlock(RichBlockKind.slider, '', payload: sliderPayload));
      } else {
        addMarkdown(m.group(0)!);
      }
    }
    cursor = m.end;
  }

  if (cursor < raw.length) {
    addMarkdown(raw.substring(cursor));
  }

  return blocks;
}

Map<String, dynamic>? _parseChartPayload(String jsonStr) {
  try {
    final obj = jsonDecode(jsonStr);
    if (obj is Map && obj['charts_widget_v2'] is Map) {
      final content = obj['charts_widget_v2']['content'];
      if (content is Map) {
        final series = ((content['series'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        final data = ((content['data'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        if (series.isNotEmpty && data.isNotEmpty) {
          return {
            'chartType': (content['chartType'] ?? 'line').toString(),
            'xKey': (content['xKey'] ?? 'x').toString(),
            'series': series,
            'data': data,
          };
        }
      }
    }
  } catch (_) {}
  return null;
}

Map<String, dynamic>? _parseSliderBlock(String raw) {
  final lines = raw
      .split('\n')
      .map((l) => l.replaceFirst(RegExp(r'^\s*>\s?'), '').trim())
      .where((l) => l.isNotEmpty)
      .toList();
  double? minVal;
  double? maxVal;
  double step = 1;
  final labels = <String>[];

  for (final l in lines) {
    final rangeMatch = RegExp(
      r'\*\*Range:\*\*\s*(-?\d+(?:\.\d+)?)\s+to\s+(-?\d+(?:\.\d+)?)',
      caseSensitive: false,
    ).firstMatch(l);
    if (rangeMatch != null) {
      minVal = double.tryParse(rangeMatch.group(1)!);
      maxVal = double.tryParse(rangeMatch.group(2)!);
      continue;
    }
    final stepMatch = RegExp(
      r'\*\*Step:\*\*\s*(-?\d+(?:\.\d+)?)',
      caseSensitive: false,
    ).firstMatch(l);
    if (stepMatch != null) {
      step = double.tryParse(stepMatch.group(1)!) ?? 1;
      continue;
    }
    final scaleMatch = RegExp(
      r'\*\*Scale labels:\*\*\s*(.+)$',
      caseSensitive: false,
    ).firstMatch(l);
    if (scaleMatch != null) {
      final parts = scaleMatch.group(1)!.split('·');
      for (final p in parts) {
        final t = p.trim();
        if (t.isNotEmpty) {
          final arrow = t.split('—');
          labels.add(arrow.length > 1 ? arrow.last.trim() : t);
        }
      }
    }
  }

  if (minVal == null || maxVal == null || maxVal <= minVal) return null;
  return {
    'min': minVal,
    'max': maxVal,
    'step': step <= 0 ? 1.0 : step,
    'labels': labels,
  };
}

/// Sanitizes SVG markup for crisp dark-mode rendering via `flutter_svg`.
String prepareSvgForDarkTheme(String svg) {
  var out = svg.trim();
  // Replace CSS currentColor with bright off-white for dark canvas
  out = out.replaceAll('currentColor', '#F4F4F5');
  // Strip script/foreignObject tags and inline event handlers defensively
  out = out.replaceAll(RegExp(r'<script[\s\S]*?</script>', caseSensitive: false), '');
  out = out.replaceAll(RegExp(r'<script[^>]*/>', caseSensitive: false), '');
  out = out.replaceAll(RegExp(r'<foreignObject[\s\S]*?</foreignObject>', caseSensitive: false), '');
  out = out.replaceAll(RegExp(r'\s+on[a-z]+\s*=\s*(?:"[^"]*"|\x27[^\x27]*\x27|[^\s>]+)', caseSensitive: false), '');
  return out;
}

// ============================================================
// Inline Annotations (Favorites ★ & Notes 📖)
// ============================================================

const _annStart = '\uE300';
const _annSep = '\uE302';
const _annEnd = '\uE301';

Color annotationAccentColor(NoteKind kind, {required bool eink}) {
  if (eink) return Colors.black;
  return kind.isFavorite ? const Color(0xFFFBBF24) : const Color(0xFF60A5FA);
}

Widget annotationInlineIcon(
  NoteKind kind, {
  required bool eink,
  VoidCallback? onTap,
}) {
  final icon = Icon(
    kind.isFavorite ? Icons.star_rounded : Icons.menu_book_rounded,
    size: kind.isFavorite ? 13.5 : 12.5,
    color: annotationAccentColor(kind, eink: eink),
  );
  final wrapped = Padding(
    padding: const EdgeInsets.only(left: 2, right: 1),
    child: icon,
  );
  if (onTap == null) return wrapped;
  return GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: wrapped,
  );
}

typedef _TextMatch = ({int start, int end, ChatInlineAnnotation annotation, bool showIcon});

List<_TextMatch> _findPlainMatches(
  String text,
  List<ChatInlineAnnotation> annotations,
) {
  if (text.isEmpty || annotations.isEmpty) return const [];
  final sorted = List<ChatInlineAnnotation>.from(annotations)
    ..sort((a, b) => b.excerpt.length.compareTo(a.excerpt.length));
  final occupied = List<bool>.filled(text.length, false);
  final matches = <_TextMatch>[];

  bool canUse(int start, int end) {
    if (start < 0 || end > text.length || end <= start) return false;
    for (var i = start; i < end; i++) {
      if (occupied[i]) return false;
    }
    return true;
  }

  void markUsed(int start, int end) {
    for (var i = start; i < end; i++) {
      occupied[i] = true;
    }
  }

  for (final ann in sorted) {
    final excerpt = ann.excerpt;
    if (excerpt.isEmpty) continue;
    final exactIdx = text.indexOf(excerpt);
    if (exactIdx >= 0 && canUse(exactIdx, exactIdx + excerpt.length)) {
      markUsed(exactIdx, exactIdx + excerpt.length);
      matches.add((
        start: exactIdx,
        end: exactIdx + excerpt.length,
        annotation: ann,
        showIcon: true,
      ));
      continue;
    }
    // Fallback: match each non-empty line independently if selection wrapped.
    final lines = excerpt
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.length > 1) {
      final found = <(int, int)>[];
      var searchFrom = 0;
      for (final line in lines) {
        final idx = text.indexOf(line, searchFrom);
        if (idx >= 0 && canUse(idx, idx + line.length)) {
          markUsed(idx, idx + line.length);
          found.add((idx, idx + line.length));
          searchFrom = idx + line.length;
        }
      }
      for (var i = 0; i < found.length; i++) {
        matches.add((
          start: found[i].$1,
          end: found[i].$2,
          annotation: ann,
          showIcon: i == found.length - 1,
        ));
      }
    }
  }
  matches.sort((a, b) => a.start.compareTo(b.start));
  return matches;
}

/// Returns annotation IDs that matched inside plain text.
Set<String> matchedPlainAnnotationIds(
  String text,
  List<ChatInlineAnnotation> annotations,
) => _findPlainMatches(text, annotations).map((m) => m.annotation.id).toSet();

/// Plain text widget that underlines starred/noted snippets and appends a tiny
/// star (favorite) or notebook (note) icon that opens details on tap.
class AnnotatedPlainText extends StatefulWidget {
  const AnnotatedPlainText({
    super.key,
    required this.text,
    required this.style,
    this.annotations = const [],
    this.onTapAnnotation,
  });

  final String text;
  final TextStyle style;
  final List<ChatInlineAnnotation> annotations;
  final void Function(ChatInlineAnnotation annotation)? onTapAnnotation;

  @override
  State<AnnotatedPlainText> createState() => _AnnotatedPlainTextState();
}

class _AnnotatedPlainTextState extends State<AnnotatedPlainText> {
  final List<TapGestureRecognizer> _recognizers = [];

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    if (widget.annotations.isEmpty) {
      return Text(widget.text, style: widget.style);
    }
    final matches = _findPlainMatches(widget.text, widget.annotations);
    if (matches.isEmpty) {
      return Text(widget.text, style: widget.style);
    }
    final eink = EinkScope.isEnabled(context);
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final m in matches) {
      if (m.start > cursor) {
        spans.add(TextSpan(text: widget.text.substring(cursor, m.start)));
      }
      final accent = annotationAccentColor(m.annotation.kind, eink: eink);
      TapGestureRecognizer? recognizer;
      if (widget.onTapAnnotation != null) {
        recognizer = TapGestureRecognizer()
          ..onTap = () => widget.onTapAnnotation!(m.annotation);
        _recognizers.add(recognizer);
      }
      spans.add(TextSpan(
        text: widget.text.substring(m.start, m.end),
        style: widget.style.copyWith(
          decoration: TextDecoration.underline,
          decorationColor: accent,
          decorationThickness: 1.5,
        ),
        recognizer: recognizer,
      ));
      if (m.showIcon) {
        spans.add(WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: annotationInlineIcon(
            m.annotation.kind,
            eink: eink,
            onTap: widget.onTapAnnotation == null
                ? null
                : () => widget.onTapAnnotation!(m.annotation),
          ),
        ));
      }
      cursor = m.end;
    }
    if (cursor < widget.text.length) {
      spans.add(TextSpan(text: widget.text.substring(cursor)));
    }
    return Text.rich(TextSpan(style: widget.style, children: spans));
  }
}

/// Builds a compact regex that matches [needle] even when simple inline
/// Markdown formatting (`**`, `*`, `__`, `_`, `` ` ``, `~~`) wraps parts of it.
RegExp? _buildFlexibleInlineRegex(String needle) {
  final trimmed = needle.trim();
  if (trimmed.isEmpty || trimmed.length > 320) return null;
  const optFmt = r'(?:\*\*|\*|__|_|`|~~)*';
  final buf = StringBuffer();
  final chars = trimmed.runes.toList();
  for (var i = 0; i < chars.length; i++) {
    final ch = String.fromCharCode(chars[i]);
    if (ch == '\r') continue;
    if (ch == ' ' || ch == '\t' || ch == '\n') {
      while (i + 1 < chars.length) {
        final next = String.fromCharCode(chars[i + 1]);
        if (next == ' ' || next == '\t' || next == '\n' || next == '\r') {
          i++;
        } else {
          break;
        }
      }
      buf.write('$optFmt[ \\t]+$optFmt');
    } else {
      buf.write(RegExp.escape(ch));
      if (i + 1 < chars.length) {
        buf.write(optFmt);
      }
    }
  }
  try {
    return RegExp(buf.toString());
  } catch (_) {
    return null;
  }
}

/// Injects private inline annotation markers into Markdown prose outside fenced
/// code blocks and link destinations so [MarkdownBody] can underline them and
/// draw a small star or notebook icon right beside them.
({String markdown, Set<String> matchedIds}) injectInlineAnnotations(
  String markdown,
  List<ChatInlineAnnotation> annotations,
) {
  if (markdown.isEmpty || annotations.isEmpty) {
    return (markdown: markdown, matchedIds: const {});
  }
  final fenceRx = RegExp(r'^(`{3,}|~{3,})');
  final rawLines = markdown.split('\n');
  final isFenceLine = List<bool>.filled(rawLines.length, false);
  String? activeFence;
  for (var i = 0; i < rawLines.length; i++) {
    final trimmed = rawLines[i].trimLeft();
    final fm = fenceRx.firstMatch(trimmed);
    if (activeFence == null) {
      if (fm != null) {
        activeFence = fm.group(1)![0];
        isFenceLine[i] = true;
      }
    } else {
      isFenceLine[i] = true;
      if (fm != null && fm.group(1)![0] == activeFence) {
        activeFence = null;
      }
    }
  }

  final sorted = List<ChatInlineAnnotation>.from(annotations)
    ..sort((a, b) => b.excerpt.length.compareTo(a.excerpt.length));
  final matchedIds = <String>{};

  bool tryWrapInLines(String fragment, ChatInlineAnnotation ann, bool showIcon) {
    final needle = fragment.trim();
    if (needle.isEmpty) return false;
    final cleanNeedle = needle
        .replaceFirst(RegExp(r'^#{1,6}\s+'), '')
        .replaceFirst(RegExp(r'^>\s*'), '')
        .replaceFirst(RegExp(r'^[-*+]\s+'), '')
        .replaceFirst(RegExp(r'^\d+\.\s+'), '')
        .trim();
    if (cleanNeedle.isEmpty) return false;
    final escaped = RegExp.escape(cleanNeedle);
    final exactRx = RegExp(escaped);
    final flexRx = cleanNeedle.length <= 240 ? _buildFlexibleInlineRegex(cleanNeedle) : null;

    bool safeSpan(String line, int start, int end) {
      if (start < 0 || end > line.length || end <= start) return false;
      final sub = line.substring(start, end);
      if (sub.contains(_annStart) || sub.contains(_annEnd) || sub.contains(_annSep)) {
        return false;
      }
      // Avoid breaking inside an already inserted marker.
      final before = line.substring(0, start);
      if (before.lastIndexOf(_annStart) > before.lastIndexOf(_annEnd)) {
        return false;
      }
      // Avoid matching inside a markdown link destination `](url)`.
      final lastOpen = before.lastIndexOf('](');
      if (lastOpen >= 0 && before.indexOf(')', lastOpen) < 0) {
        return false;
      }
      return true;
    }

    for (final rx in [exactRx, if (flexRx != null) flexRx]) {
      for (var i = 0; i < rawLines.length; i++) {
        if (isFenceLine[i]) continue;
        final line = rawLines[i];
        if (line.trim().isEmpty) continue;
        for (final m in rx.allMatches(line)) {
          if (!safeSpan(line, m.start, m.end)) continue;
          final kindChar = ann.kind.isFavorite ? 'f' : 'n';
          final iconChar = showIcon ? '1' : '0';
          final token =
              '$_annStart${ann.id}$_annSep$kindChar$_annSep$iconChar$_annSep${m.group(0)!}$_annEnd';
          rawLines[i] = line.replaceRange(m.start, m.end, token);
          return true;
        }
      }
    }
    return false;
  }

  for (final ann in sorted) {
    final excerpt = ann.excerpt;
    if (excerpt.isEmpty) continue;
    // Try whole single-line excerpt first.
    if (!excerpt.contains('\n')) {
      if (tryWrapInLines(excerpt, ann, true)) {
        matchedIds.add(ann.id);
      }
      continue;
    }
    final pieces = excerpt
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    var anyMatched = false;
    for (var i = 0; i < pieces.length; i++) {
      final isLast = i == pieces.length - 1;
      if (tryWrapInLines(pieces[i], ann, isLast)) {
        anyMatched = true;
      }
    }
    if (anyMatched) matchedIds.add(ann.id);
  }

  return (markdown: rawLines.join('\n'), matchedIds: matchedIds);
}

class _AnnotationInlineSyntax extends md.InlineSyntax {
  _AnnotationInlineSyntax()
      : super(
          '$_annStart([^$_annSep\\n]+)$_annSep([fn])$_annSep([01])$_annSep([^$_annEnd]+)$_annEnd',
        );

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final el = md.Element.empty('vhmark');
    el.attributes['id'] = match.group(1) ?? '';
    el.attributes['kind'] = match.group(2) ?? 'n';
    el.attributes['icon'] = match.group(3) ?? '1';
    el.attributes['text'] = match.group(4) ?? '';
    parser.addNode(el);
    return true;
  }
}

/// Parses lightweight inline formatting (`**bold**`, `*italic*`, `` `code` ``)
/// inside an annotated span so original emphasis stays intact alongside underline.
List<InlineSpan> _buildUnderlinedInlineSpans(
  String raw,
  TextStyle baseStyle,
  TapGestureRecognizer? recognizer,
) {
  final rx = RegExp(r'\*\*([^*]+)\*\*|`([^`]+)`|\*([^*]+)\*');
  final spans = <InlineSpan>[];
  var cursor = 0;
  for (final m in rx.allMatches(raw)) {
    if (m.start > cursor) {
      spans.add(TextSpan(
        text: raw.substring(cursor, m.start),
        style: baseStyle,
        recognizer: recognizer,
      ));
    }
    if (m.group(1) != null) {
      spans.add(TextSpan(
        text: m.group(1)!,
        style: baseStyle.copyWith(fontWeight: FontWeight.w700),
        recognizer: recognizer,
      ));
    } else if (m.group(2) != null) {
      spans.add(TextSpan(
        text: m.group(2)!,
        style: baseStyle.copyWith(
          fontFamily: 'monospace',
          backgroundColor: const Color(0x2EFFFFFF),
        ),
        recognizer: recognizer,
      ));
    } else if (m.group(3) != null) {
      spans.add(TextSpan(
        text: m.group(3)!,
        style: baseStyle.copyWith(fontStyle: FontStyle.italic),
        recognizer: recognizer,
      ));
    }
    cursor = m.end;
  }
  if (cursor < raw.length) {
    spans.add(TextSpan(
      text: raw.substring(cursor),
      style: baseStyle,
      recognizer: recognizer,
    ));
  }
  return spans;
}

class _AnnotationElementBuilder extends MarkdownElementBuilder {
  _AnnotationElementBuilder({
    required this.byId,
    required this.onTap,
    required this.registerRecognizer,
  });

  final Map<String, ChatInlineAnnotation> byId;
  final void Function(ChatInlineAnnotation annotation)? onTap;
  final void Function(TapGestureRecognizer recognizer) registerRecognizer;

  @override
  bool isBlockElement() => false;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final id = element.attributes['id'] ?? '';
    final kind = element.attributes['kind'] == 'f' ? NoteKind.favorite : NoteKind.note;
    final showIcon = element.attributes['icon'] != '0';
    final rawText = element.attributes['text'] ?? '';
    final ann = byId[id];
    final eink = EinkScope.isEnabled(context);
    final accent = annotationAccentColor(kind, eink: eink);
    final baseStyle = (parentStyle ?? preferredStyle ?? const TextStyle()).copyWith(
      decoration: TextDecoration.underline,
      decorationColor: accent,
      decorationThickness: 1.5,
    );
    TapGestureRecognizer? recognizer;
    if (ann != null && onTap != null) {
      recognizer = TapGestureRecognizer()..onTap = () => onTap!(ann);
      registerRecognizer(recognizer);
    }
    final children = _buildUnderlinedInlineSpans(rawText, baseStyle, recognizer);
    if (showIcon) {
      children.add(WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: annotationInlineIcon(
          kind,
          eink: eink,
          onTap: (ann != null && onTap != null) ? () => onTap!(ann) : null,
        ),
      ));
    }
    return Text.rich(TextSpan(children: children));
  }
}

/// Fallback compact underlined pills for annotations that could not be matched
/// inline (e.g. complex tables or selections across block boundaries).
class AnnotationFallbackPills extends StatelessWidget {
  const AnnotationFallbackPills({
    super.key,
    required this.annotations,
    this.onTapAnnotation,
  });

  final List<ChatInlineAnnotation> annotations;
  final void Function(ChatInlineAnnotation annotation)? onTapAnnotation;

  @override
  Widget build(BuildContext context) {
    if (annotations.isEmpty) return const SizedBox.shrink();
    final eink = EinkScope.isEnabled(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final ann in annotations)
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: onTapAnnotation == null ? null : () => onTapAnnotation!(ann),
              child: Container(
                constraints: const BoxConstraints(maxWidth: 260),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: eink ? Colors.white : const Color(0xFF1F1F23),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: annotationAccentColor(ann.kind, eink: eink)
                        .withValues(alpha: eink ? 1 : 0.45),
                    width: 0.7,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        ann.excerpt.replaceAll('\n', ' '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: eink ? Colors.black : const Color(0xFFD4D4D8),
                          fontSize: 11.5,
                          decoration: TextDecoration.underline,
                          decorationColor: annotationAccentColor(ann.kind, eink: eink),
                        ),
                      ),
                    ),
                    annotationInlineIcon(ann.kind, eink: eink),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ============================================================
// RichMarkdownView — Unified Drop-In Widget
// ============================================================

class _ResourceLinkSyntax extends md.LinkSyntax {
  _ResourceLinkSyntax(this.resource);

  final ThreadResource resource;

  @override
  md.Node createNode(String destination, String? title, {
    required List<md.Node> Function() getChildren,
  }) {
    final link = super.createNode(destination, title, getChildren: getChildren) as md.Element;
    if (!resource.isSourceLink(link.attributes['href']!)) return link;
    return md.Element.empty('vhresource')
      ..attributes.addAll(link.attributes)
      ..attributes['label'] = link.textContent;
  }
}

class _ResourceLinkBuilder extends MarkdownElementBuilder {
  _ResourceLinkBuilder(this.onTap);

  final MarkdownTapLinkCallback? onTap;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context, md.Element element, TextStyle? preferredStyle, TextStyle? parentStyle,
  ) {
    final label = element.attributes['label']!;
    return ResourceSourceMarker(
      child: GestureDetector(
        onTap: onTap == null ? null : () => onTap!(label, element.attributes['href'], element.attributes['title'] ?? ''),
        child: Text(label, style: parentStyle?.copyWith(color: const Color(0xff60a5fa))),
      ),
    );
  }
}

class _ResourceImageSyntax extends md.ImageSyntax {
  _ResourceImageSyntax(this.resource);

  final ThreadResource resource;

  @override
  md.Element createNode(String destination, String? title, {
    required List<md.Node> Function() getChildren,
  }) {
    final image = super.createNode(destination, title, getChildren: getChildren);
    if (!resource.isSourceLink(image.attributes['src']!)) return image;
    return md.Element.empty('vhresourceimage')..attributes.addAll(image.attributes);
  }
}

class _ResourceImageBuilder extends MarkdownElementBuilder {
  _ResourceImageBuilder(this.buildImage);

  final Widget Function(String label, String source) buildImage;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context, md.Element element, TextStyle? preferredStyle, TextStyle? parentStyle,
  ) => ResourceSourceMarker(
    child: buildImage(element.attributes['alt'] ?? '', element.attributes['src']!),
  );
}

class RichMarkdownView extends StatefulWidget {
  final String data;
  final double fontSize;
  final bool selectable;
  final bool isStreaming;
  final void Function(String text, String? href, String title)? onTapLink;
  final VoidCallback? onOpenWeb;
  final void Function(String selectedText)? onQuoteSelection;
  final void Function(String selectedText)? onAddNoteSelection;
  final void Function(String selectedText)? onAddFavoriteSelection;
  final void Function(String selectedText)? onAddQuickCommandSelection;
  final void Function(String code)? onInsertCodeToInput;
  final void Function(String code)? onStartNewChatWithCode;
  final List<ChatInlineAnnotation> annotations;
  final void Function(ChatInlineAnnotation annotation)? onTapAnnotation;

  const RichMarkdownView({
    super.key,
    required this.data,
    this.fontSize = 15.0,
    this.selectable = true,
    this.isStreaming = false,
    this.onTapLink,
    this.onOpenWeb,
    this.onQuoteSelection,
    this.onAddNoteSelection,
    this.onAddFavoriteSelection,
    this.onAddQuickCommandSelection,
    this.onInsertCodeToInput,
    this.onStartNewChatWithCode,
    this.annotations = const [],
    this.onTapAnnotation,
  });

  @override
  State<RichMarkdownView> createState() => _RichMarkdownViewState();
}

class _RichMarkdownViewState extends State<RichMarkdownView> {
  String _selectedText = '';
  final List<TapGestureRecognizer> _annRecognizers = [];

  void _disposeAnnRecognizers() {
    for (final r in _annRecognizers) {
      r.dispose();
    }
    _annRecognizers.clear();
  }

  @override
  void dispose() {
    _disposeAnnRecognizers();
    super.dispose();
  }

  MarkdownBody _buildMarkdownBody(
    String data, {
    required Map<String, ChatInlineAnnotation> annById,
    required bool hasInlineAnnotations,
    List<ChatInlineAnnotation> codeAnnotations = const [],
  }) {
    return MarkdownBody(
      data: data,
      selectable: false,
      styleSheet: codexMarkdownStyleSheet(fontSize: widget.fontSize),
      inlineSyntaxes: [
        if (hasInlineAnnotations) _AnnotationInlineSyntax(),
        if (widget.sourceResource case final resource?) _ResourceLinkSyntax(resource),
        if (widget.sourceResource case final resource? when widget.sourceImageBuilder != null)
          _ResourceImageSyntax(resource),
      ],
      builders: {
        if (widget.sourceResource != null) 'vhresource': _ResourceLinkBuilder(widget.onTapLink),
        if (widget.sourceImageBuilder case final builder?) 'vhresourceimage': _ResourceImageBuilder(builder),
        'pre': _CopyableCodeBlockBuilder(
          fontSize: widget.fontSize,
          onInsert: widget.onInsertCodeToInput,
          onStartNewChat: widget.onStartNewChatWithCode,
          onQuote: widget.onQuoteSelection,
          onAddNote: widget.onAddNoteSelection,
          onAddFavorite: widget.onAddFavoriteSelection,
          onAddQuickCommand: widget.onAddQuickCommandSelection,
          annotations: codeAnnotations,
          onTapAnnotation: widget.onTapAnnotation,
        ),
        if (hasInlineAnnotations)
          'vhmark': _AnnotationElementBuilder(
            byId: annById,
            onTap: widget.onTapAnnotation,
            registerRecognizer: _annRecognizers.add,
          ),
      },
      onTapLink: widget.onTapLink,
    );
  }

  @override
  Widget build(BuildContext context) {
    _disposeAnnRecognizers();
    final text = widget.isStreaming ? '${widget.data}▍' : widget.data;
    final blocks = parseRichMarkdownBlocks(text);
    if (blocks.isEmpty) return const SizedBox.shrink();

    final hasAnns = widget.annotations.isNotEmpty;
    final annById = {for (final a in widget.annotations) a.id: a};
    final matchedIds = <String>{};

    Widget content;
    if (blocks.length == 1 && blocks.first.kind == RichBlockKind.markdown) {
      final rawMd = blocks.first.text;
      if (hasAnns) {
        final injected = injectInlineAnnotations(rawMd, widget.annotations);
        matchedIds.addAll(injected.matchedIds);
        final codeAnns = widget.annotations
            .where((a) => !injected.matchedIds.contains(a.id))
            .toList();
        matchedIds.addAll(matchedPlainAnnotationIds(rawMd, codeAnns));
        content = _buildMarkdownBody(
          injected.markdown,
          annById: annById,
          hasInlineAnnotations: injected.matchedIds.isNotEmpty,
          codeAnnotations: codeAnns,
        );
      } else {
        content = _buildMarkdownBody(
          rawMd,
          annById: annById,
          hasInlineAnnotations: false,
        );
      }
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < blocks.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            _buildBlock(blocks[i], annById: annById, matchedIds: matchedIds),
          ],
        ],
      );
    }

    final unmatched = hasAnns
        ? widget.annotations.where((a) => !matchedIds.contains(a.id)).toList()
        : const <ChatInlineAnnotation>[];
    if (unmatched.isNotEmpty) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          content,
          AnnotationFallbackPills(
            annotations: unmatched,
            onTapAnnotation: widget.onTapAnnotation,
          ),
        ],
      );
    }

    if (!widget.selectable) return content;

    return SelectionArea(
      onSelectionChanged: (selected) {
        _selectedText = selected?.plainText.trim() ?? '';
      },
      contextMenuBuilder: (ctx, selectableRegionState) {
        final items =
            List<ContextMenuButtonItem>.from(selectableRegionState.contextMenuButtonItems);
        if (widget.onAddQuickCommandSelection != null && _selectedText.isNotEmpty) {
          items.insert(
            0,
            ContextMenuButtonItem(
              label: '存为快捷指令',
              onPressed: () {
                final picked = _selectedText;
                ContextMenuController.removeAny();
                selectableRegionState.clearSelection();
                _selectedText = '';
                if (picked.isNotEmpty) {
                  widget.onAddQuickCommandSelection!(picked);
                }
              },
            ),
          );
        }
        if (widget.onAddFavoriteSelection != null && _selectedText.isNotEmpty) {
          items.insert(
            0,
            ContextMenuButtonItem(
              label: '加入收藏',
              onPressed: () {
                final picked = _selectedText;
                ContextMenuController.removeAny();
                selectableRegionState.clearSelection();
                _selectedText = '';
                if (picked.isNotEmpty) {
                  widget.onAddFavoriteSelection!(picked);
                }
              },
            ),
          );
        }
        if (widget.onAddNoteSelection != null && _selectedText.isNotEmpty) {
          items.insert(
            0,
            ContextMenuButtonItem(
              label: '加入笔记本',
              onPressed: () {
                final picked = _selectedText;
                ContextMenuController.removeAny();
                selectableRegionState.clearSelection();
                _selectedText = '';
                if (picked.isNotEmpty) {
                  widget.onAddNoteSelection!(picked);
                }
              },
            ),
          );
        }
        if (widget.onQuoteSelection != null && _selectedText.isNotEmpty) {
          items.insert(
            0,
            ContextMenuButtonItem(
              label: '引用',
              onPressed: () {
                final picked = _selectedText;
                ContextMenuController.removeAny();
                selectableRegionState.clearSelection();
                _selectedText = '';
                if (picked.isNotEmpty) {
                  widget.onQuoteSelection!(picked);
                }
              },
            ),
          );
        }
        return AdaptiveTextSelectionToolbar.buttonItems(
          anchors: selectableRegionState.contextMenuAnchors,
          buttonItems: items,
        );
      },
      child: content,
    );
  }

  Widget _buildBlock(
    RichBlock b, {
    required Map<String, ChatInlineAnnotation> annById,
    required Set<String> matchedIds,
  }) {
    switch (b.kind) {
      case RichBlockKind.markdown:
        if (widget.annotations.isNotEmpty) {
          final remaining = widget.annotations
              .where((a) => !matchedIds.contains(a.id))
              .toList();
          final injected = injectInlineAnnotations(b.text, remaining);
          matchedIds.addAll(injected.matchedIds);
          final codeAnns = remaining
              .where((a) => !injected.matchedIds.contains(a.id))
              .toList();
          matchedIds.addAll(matchedPlainAnnotationIds(b.text, codeAnns));
          return _buildMarkdownBody(
            injected.markdown,
            annById: annById,
            hasInlineAnnotations: injected.matchedIds.isNotEmpty,
            codeAnnotations: codeAnns,
          );
        }
        return _buildMarkdownBody(
          b.text,
          annById: annById,
          hasInlineAnnotations: false,
        );
      case RichBlockKind.svg:
        return _NativeSvgCard(svgCode: b.text);
      case RichBlockKind.chart:
        return _NativeChartCard(
          payload: b.payload!,
          onOpenWeb: widget.onOpenWeb,
        );
      case RichBlockKind.slider:
        return _NativeSliderCard(
          payload: b.payload!,
          onOpenWeb: widget.onOpenWeb,
        );
    }
  }
}

// ============================================================
// 1. Native Vector SVG Card
// ============================================================

class _NativeSvgCard extends StatefulWidget {
  final String svgCode;
  const _NativeSvgCard({required this.svgCode});

  @override
  State<_NativeSvgCard> createState() => _NativeSvgCardState();
}

class _NativeSvgCardState extends State<_NativeSvgCard> {
  bool _showCode = false;

  Size? _parseIntrinsicSize(String svg) {
    final vb = RegExp(
      r'viewBox\s*=\s*"\s*[\d.\-]+\s+[\d.\-]+\s+([\d.]+)\s+([\d.]+)\s*"',
      caseSensitive: false,
    ).firstMatch(svg);
    double? w;
    double? h;
    if (vb != null) {
      w = double.tryParse(vb.group(1)!);
      h = double.tryParse(vb.group(2)!);
    }
    final wAttr = RegExp(r'\bwidth\s*=\s*"([\d.]+)(?:px)?"').firstMatch(svg);
    final hAttr = RegExp(r'\bheight\s*=\s*"([\d.]+)(?:px)?"').firstMatch(svg);
    final explicitW = wAttr != null ? double.tryParse(wAttr.group(1)!) : null;
    final explicitH = hAttr != null ? double.tryParse(hAttr.group(1)!) : null;
    if (explicitW != null && explicitH != null) {
      return Size(explicitW, explicitH);
    }
    if (w != null && h != null && w > 0 && h > 0) {
      if (explicitW != null) {
        return Size(explicitW, explicitW * (h / w));
      }
      return Size(w, h);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final cleaned = prepareSvgForDarkTheme(widget.svgCode);
    final intrinsic = _parseIntrinsicSize(cleaned);
    final isCompact =
        intrinsic != null && intrinsic.width <= 140 && intrinsic.height <= 140;

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF141418),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF27272A)),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.auto_awesome_mosaic_outlined,
                  size: 14, color: Color(0xFF60A5FA)),
              const SizedBox(width: 6),
              const Text(
                'SVG 矢量图',
                style: TextStyle(
                  color: Color(0xFF8E8E93),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const Spacer(),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () => setState(() => _showCode = !_showCode),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(
                    _showCode ? '看图形' : '源码',
                    style: const TextStyle(
                      color: Color(0xFF93C5FD),
                      fontSize: 11,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: widget.svgCode));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('已复制 SVG 代码'),
                      duration: Duration(milliseconds: 1200),
                    ),
                  );
                },
                child: const Padding(
                  padding: EdgeInsets.all(3),
                  child: Icon(Icons.copy_rounded,
                      size: 13.5, color: Color(0xFF71717A)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (_showCode)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF0C0C0E),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                widget.svgCode,
                style: const TextStyle(
                  color: Color(0xFFD4D4D8),
                  fontFamily: 'monospace',
                  fontSize: 11,
                ),
              ),
            )
          else
            Center(
              child: isCompact
                  ? SizedBox(
                      width: intrinsic.width.clamp(72.0, 140.0),
                      height: intrinsic.height.clamp(56.0, 140.0),
                      child: SvgPicture.string(
                        cleaned,
                        fit: BoxFit.contain,
                        placeholderBuilder: (_) => const SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    )
                  : ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 280),
                      child: AspectRatio(
                        aspectRatio: (intrinsic != null && intrinsic.height > 0)
                            ? (intrinsic.width / intrinsic.height)
                                .clamp(0.7, 3.2)
                            : 1.8,
                        child: SvgPicture.string(
                          cleaned,
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
            ),
        ],
      ),
    );
  }
}

// ============================================================
// 2. Native Flutter Line / Bar Chart Card (charts_widget_v2)
// ============================================================

class _NativeChartCard extends StatefulWidget {
  final Map<String, dynamic> payload;
  final VoidCallback? onOpenWeb;

  const _NativeChartCard({required this.payload, this.onOpenWeb});

  @override
  State<_NativeChartCard> createState() => _NativeChartCardState();
}

class _NativeChartCardState extends State<_NativeChartCard> {
  bool _showTable = false;

  static const _palette = <Color>[
    Color(0xFF60A5FA), // blue
    Color(0xFFF59E0B), // amber
    Color(0xFF34D399), // emerald
    Color(0xFFF472B6), // pink
    Color(0xFFA78BFA), // violet
  ];

  @override
  Widget build(BuildContext context) {
    final chartType = (widget.payload['chartType'] ?? 'line').toString();
    final xKey = (widget.payload['xKey'] ?? 'x').toString();
    final series = (widget.payload['series'] as List)
        .whereType<Map<String, dynamic>>()
        .toList();
    final data = (widget.payload['data'] as List)
        .whereType<Map<String, dynamic>>()
        .toList();

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF141418),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF27272A)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.show_chart_rounded,
                  size: 15, color: Color(0xFF60A5FA)),
              const SizedBox(width: 6),
              Expanded(
                child: Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  children: [
                    for (int i = 0; i < series.length; i++)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: _palette[i % _palette.length],
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            (series[i]['label'] ?? series[i]['dataKey'] ?? '')
                                .toString(),
                            style: const TextStyle(
                              color: Color(0xFFD4D4D8),
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () => setState(() => _showTable = !_showTable),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(
                    _showTable ? '图表' : '数据表',
                    style: const TextStyle(
                      color: Color(0xFF93C5FD),
                      fontSize: 11.5,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (!_showTable)
            SizedBox(
              height: 180,
              child: CustomPaint(
                painter: _LineBarChartPainter(
                  chartType: chartType,
                  xKey: xKey,
                  series: series,
                  data: data,
                  palette: _palette,
                ),
              ),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingRowHeight: 32,
                dataRowMinHeight: 28,
                dataRowMaxHeight: 32,
                columnSpacing: 16,
                horizontalMargin: 8,
                columns: [
                  DataColumn(
                    label: Text(xKey,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600)),
                  ),
                  for (final s in series)
                    DataColumn(
                      label: Text(
                        (s['label'] ?? s['dataKey'] ?? '').toString(),
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600),
                      ),
                    ),
                ],
                rows: [
                  for (final row in data)
                    DataRow(cells: [
                      DataCell(Text(
                        (row[xKey] ?? '').toString(),
                        style: const TextStyle(
                            color: Color(0xFFD4D4D8), fontSize: 11.5),
                      )),
                      for (final s in series)
                        DataCell(Text(
                          row[s['dataKey']] != null
                              ? '${s['valuePrefix'] ?? ''}${row[s['dataKey']]}'
                              : '-',
                          style: const TextStyle(
                              color: Color(0xFFF4F4F5), fontSize: 11.5),
                        )),
                    ]),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _LineBarChartPainter extends CustomPainter {
  final String chartType;
  final String xKey;
  final List<Map<String, dynamic>> series;
  final List<Map<String, dynamic>> data;
  final List<Color> palette;

  _LineBarChartPainter({
    required this.chartType,
    required this.xKey,
    required this.series,
    required this.data,
    required this.palette,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const padL = 44.0;
    const padR = 12.0;
    const padT = 10.0;
    const padB = 26.0;
    final chartW = (size.width - padL - padR).clamp(20.0, 2000.0);
    final chartH = (size.height - padT - padB).clamp(20.0, 2000.0);

    double minY = double.infinity;
    double maxY = double.negativeInfinity;
    String yPrefix = '';
    for (final s in series) {
      final dk = s['dataKey']?.toString() ?? '';
      if (yPrefix.isEmpty && s['valuePrefix'] != null) {
        yPrefix = s['valuePrefix'].toString();
      }
      for (final row in data) {
        final v = (row[dk] as num?)?.toDouble();
        if (v != null) {
          if (v < minY) minY = v;
          if (v > maxY) maxY = v;
        }
      }
    }
    if (!minY.isFinite || !maxY.isFinite) return;
    if ((maxY - minY).abs() < 1e-6) {
      minY -= 1;
      maxY += 1;
    } else {
      final pad = (maxY - minY) * 0.1;
      minY -= pad;
      maxY += pad;
    }

    final gridPaint = Paint()
      ..color = const Color(0xFF27272A)
      ..strokeWidth = 0.8;

    // Horizontal grid lines + Y-axis labels
    const ticks = 4;
    for (int i = 0; i <= ticks; i++) {
      final t = i / ticks;
      final y = padT + chartH * (1 - t);
      canvas.drawLine(Offset(padL, y), Offset(padL + chartW, y), gridPaint);
      final val = minY + (maxY - minY) * t;
      final label = '$yPrefix${val.abs() >= 100 ? val.toStringAsFixed(0) : val.toStringAsFixed(1)}';
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(color: Color(0xFF71717A), fontSize: 10),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: padL - 4);
      tp.paint(canvas, Offset(padL - tp.width - 6, y - tp.height / 2));
    }

    // X-axis labels (up to 5 evenly spaced)
    final n = data.length;
    final step = math.max(1, (n / 4).ceil());
    for (int i = 0; i < n; i += step) {
      final x = n <= 1 ? padL + chartW / 2 : padL + chartW * (i / (n - 1));
      final rawX = (data[i][xKey] ?? '').toString();
      final shortX = rawX.length > 8 ? rawX.substring(0, 8) : rawX;
      final tp = TextPainter(
        text: TextSpan(
          text: shortX,
          style: const TextStyle(color: Color(0xFF71717A), fontSize: 10),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final dx = (x - tp.width / 2).clamp(padL, padL + chartW - tp.width);
      tp.paint(canvas, Offset(dx, padT + chartH + 6));
    }

    // Plot each series
    for (int si = 0; si < series.length; si++) {
      final dk = series[si]['dataKey']?.toString() ?? '';
      final color = palette[si % palette.length];
      final linePaint = Paint()
        ..color = color
        ..strokeWidth = 2.2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final dotPaint = Paint()
        ..color = color
        ..style = PaintingStyle.fill;

      if (chartType == 'bar') {
        final groupW = chartW / math.max(1, n);
        final barW = (groupW * 0.7 / math.max(1, series.length)).clamp(4.0, 22.0);
        for (int i = 0; i < n; i++) {
          final v = (data[i][dk] as num?)?.toDouble();
          if (v == null) continue;
          final norm = (v - minY) / (maxY - minY);
          final h = chartH * norm;
          final x = padL + i * groupW + (groupW - barW * series.length) / 2 + si * barW;
          final rect = RRect.fromRectAndRadius(
            Rect.fromLTWH(x, padT + chartH - h, barW - 1.5, h),
            const Radius.circular(3),
          );
          canvas.drawRRect(rect, dotPaint);
        }
      } else {
        final path = Path();
        final points = <Offset>[];
        for (int i = 0; i < n; i++) {
          final v = (data[i][dk] as num?)?.toDouble();
          if (v == null) continue;
          final x = n <= 1 ? padL + chartW / 2 : padL + chartW * (i / (n - 1));
          final y = padT + chartH * (1 - (v - minY) / (maxY - minY));
          final pt = Offset(x, y);
          if (points.isEmpty) {
            path.moveTo(pt.dx, pt.dy);
          } else {
            path.lineTo(pt.dx, pt.dy);
          }
          points.add(pt);
        }
        if (points.length >= 2) {
          canvas.drawPath(path, linePaint);
        }
        if (points.length <= 24) {
          for (final pt in points) {
            canvas.drawCircle(pt, 3.0, dotPaint);
          }
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _LineBarChartPainter oldDelegate) =>
      oldDelegate.data != data ||
      oldDelegate.series != series ||
      oldDelegate.chartType != chartType ||
      oldDelegate.xKey != xKey ||
      oldDelegate.palette != palette;
}

// ============================================================
// 3. Native Interactive-Style Slider Card (ChatGPT Widget Fallback)
// ============================================================

class _NativeSliderCard extends StatefulWidget {
  final Map<String, dynamic> payload;
  final VoidCallback? onOpenWeb;

  const _NativeSliderCard({required this.payload, this.onOpenWeb});

  @override
  State<_NativeSliderCard> createState() => _NativeSliderCardState();
}

class _NativeSliderCardState extends State<_NativeSliderCard> {
  late double _value;

  @override
  void initState() {
    super.initState();
    final min = (widget.payload['min'] as num).toDouble();
    final max = (widget.payload['max'] as num).toDouble();
    _value = (min + max) / 2;
  }

  String _fmt(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final min = (widget.payload['min'] as num).toDouble();
    final max = (widget.payload['max'] as num).toDouble();
    final step = (widget.payload['step'] as num).toDouble();
    final labels = ((widget.payload['labels'] as List?) ?? const [])
        .map((e) => e.toString())
        .toList();
    final divisions =
        step > 0 && ((max - min) / step).round() <= 200
            ? ((max - min) / step).round()
            : null;

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF141418),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF27272A)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.tune_rounded,
                  size: 15, color: Color(0xFF34D399)),
              const SizedBox(width: 6),
              Text(
                '滑块预览：${_fmt(_value)}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                '范围 ${_fmt(min)} ~ ${_fmt(max)}',
                style: const TextStyle(
                  color: Color(0xFF71717A),
                  fontSize: 11,
                ),
              ),
              if (widget.onOpenWeb != null) ...[
                const SizedBox(width: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: widget.onOpenWeb,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981).withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text(
                      '网页交互',
                      style: TextStyle(
                        color: Color(0xFF34D399),
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: const Color(0xFF34D399),
              inactiveTrackColor: const Color(0xFF27272A),
              thumbColor: const Color(0xFF6EE7B7),
              overlayColor: const Color(0xFF34D399).withValues(alpha: 0.16),
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            ),
            child: Slider(
              value: _value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              onChanged: (v) => setState(() => _value = v),
            ),
          ),
          if (labels.isNotEmpty)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: labels
                  .map((l) => Text(
                        l,
                        style: const TextStyle(
                          color: Color(0xFF71717A),
                          fontSize: 10.5,
                        ),
                      ))
                  .toList(),
            ),
        ],
      ),
    );
  }
}

class _CopyableCodeBlockBuilder extends MarkdownElementBuilder {
  final double fontSize;
  final void Function(String code)? onInsert;
  final void Function(String code)? onStartNewChat;
  final void Function(String code)? onQuote;
  final void Function(String code)? onAddNote;
  final void Function(String code)? onAddFavorite;
  final void Function(String code)? onAddQuickCommand;
  final List<ChatInlineAnnotation> annotations;
  final void Function(ChatInlineAnnotation annotation)? onTapAnnotation;
  final ThreadResource? sourceResource;
  final Widget Function(String label, String source)? sourceImageBuilder;

  _CopyableCodeBlockBuilder({
    required this.fontSize,
    this.onInsert,
    this.onStartNewChat,
    this.onQuote,
    this.onAddNote,
    this.onAddFavorite,
    this.onAddQuickCommand,
    this.annotations = const [],
    this.onTapAnnotation,
    this.sourceResource,
    this.sourceImageBuilder,
  });

  @override
  Widget? visitText(md.Text text, TextStyle? preferredStyle) {
    // Work around flutter_markdown 0.7.7+1 bug: returning null leaves an empty
    // _InlineElement('pre') in _inlines and trips assert(_inlines.isEmpty) at
    // package:flutter_markdown/src/builder.dart:267.
    return const SizedBox.shrink();
  }

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final raw = element.textContent;
    final code = raw.endsWith('\n') ? raw.substring(0, raw.length - 1) : raw;
    String language = '';
    final children = element.children;
    if (children != null && children.isNotEmpty) {
      final first = children.first;
      if (first is md.Element && first.tag == 'code') {
        final cls = first.attributes['class'] ?? '';
        if (cls.startsWith('language-')) {
          language = cls.substring('language-'.length).trim();
        }
      }
    }
    return _CopyableCodeBlock(
      code: code,
      language: language,
      fontSize: fontSize - 1.5,
      onInsert: onInsert,
      onStartNewChat: onStartNewChat,
      onQuote: onQuote,
      onAddNote: onAddNote,
      onAddFavorite: onAddFavorite,
      onAddQuickCommand: onAddQuickCommand,
      annotations: annotations,
      onTapAnnotation: onTapAnnotation,
    );
  }
}

class _CopyableCodeBlock extends StatefulWidget {
  final String code;
  final String language;
  final double fontSize;
  final void Function(String code)? onInsert;
  final void Function(String code)? onStartNewChat;
  final void Function(String code)? onQuote;
  final void Function(String code)? onAddNote;
  final void Function(String code)? onAddFavorite;
  final void Function(String code)? onAddQuickCommand;
  final List<ChatInlineAnnotation> annotations;
  final void Function(ChatInlineAnnotation annotation)? onTapAnnotation;

  const _CopyableCodeBlock({
    required this.code,
    required this.language,
    required this.fontSize,
    this.onInsert,
    this.onStartNewChat,
    this.onQuote,
    this.onAddNote,
    this.onAddFavorite,
    this.onAddQuickCommand,
    this.annotations = const [],
    this.onTapAnnotation,
  });

  @override
  State<_CopyableCodeBlock> createState() => _CopyableCodeBlockState();
}

class _CopyableCodeBlockState extends State<_CopyableCodeBlock> {
  bool _copied = false;

  void _copy() {
    HapticFeedback.selectionClick();
    Clipboard.setData(ClipboardData(text: widget.code));
    setState(() => _copied = true);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('已复制内容'),
          duration: Duration(milliseconds: 1100),
        ),
      );
    Future.delayed(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Widget _copyButton() => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _copy,
        child: Tooltip(
          message: '复制',
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
            child: Icon(
              _copied ? Icons.check_rounded : Icons.copy_rounded,
              size: 13.5,
              color: _copied ? const Color(0xFF34D399) : const Color(0xFF71717A),
            ),
          ),
        ),
      );

  Widget _moreMenuButton() => PopupMenuButton<String>(
        tooltip: '更多操作',
        padding: EdgeInsets.zero,
        color: const Color(0xFF1E1E24),
        onSelected: (action) {
          HapticFeedback.selectionClick();
          switch (action) {
            case 'copy':
              _copy();
            case 'new_chat':
              widget.onStartNewChat?.call(widget.code);
            case 'insert':
              widget.onInsert?.call(widget.code);
            case 'quote':
              widget.onQuote?.call(widget.code);
            case 'note':
              widget.onAddNote?.call(widget.code);
            case 'favorite':
              widget.onAddFavorite?.call(widget.code);
            case 'quick_cmd':
              widget.onAddQuickCommand?.call(widget.code);
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(
            value: 'copy',
            child: Row(
              children: [
                Icon(Icons.copy_rounded, size: 16, color: Color(0xFFD4D4D8)),
                SizedBox(width: 8),
                Text('复制', style: TextStyle(color: Colors.white, fontSize: 13)),
              ],
            ),
          ),
          if (widget.onStartNewChat != null)
            const PopupMenuItem(
              value: 'new_chat',
              child: Row(
                children: [
                  Icon(Icons.add_comment_outlined,
                      size: 16, color: Color(0xFF38BDF8)),
                  SizedBox(width: 8),
                  Text('用此内容开新对话（原项目）',
                      style: TextStyle(color: Colors.white, fontSize: 13)),
                ],
              ),
            ),
          if (widget.onInsert != null)
            const PopupMenuItem(
              value: 'insert',
              child: Row(
                children: [
                  Icon(Icons.input_rounded, size: 16, color: Color(0xFF6EE7B7)),
                  SizedBox(width: 8),
                  Text('填入输入框',
                      style: TextStyle(color: Colors.white, fontSize: 13)),
                ],
              ),
            ),
          if (widget.onQuote != null)
            const PopupMenuItem(
              value: 'quote',
              child: Row(
                children: [
                  Icon(Icons.format_quote_rounded,
                      size: 16, color: Color(0xFFA5B4FC)),
                  SizedBox(width: 8),
                  Text('引用回复',
                      style: TextStyle(color: Colors.white, fontSize: 13)),
                ],
              ),
            ),
          if (widget.onAddNote != null)
            const PopupMenuItem(
              value: 'note',
              child: Row(
                children: [
                  Icon(Icons.bookmark_add_outlined,
                      size: 16, color: Color(0xFF60A5FA)),
                  SizedBox(width: 8),
                  Text('加入笔记本',
                      style: TextStyle(color: Colors.white, fontSize: 13)),
                ],
              ),
            ),
          if (widget.onAddFavorite != null)
            const PopupMenuItem(
              value: 'favorite',
              child: Row(
                children: [
                  Icon(Icons.star_outline_rounded,
                      size: 16, color: Color(0xFFFBBF24)),
                  SizedBox(width: 8),
                  Text('加入收藏',
                      style: TextStyle(color: Colors.white, fontSize: 13)),
                ],
              ),
            ),
          if (widget.onAddQuickCommand != null)
            const PopupMenuItem(
              value: 'quick_cmd',
              child: Row(
                children: [
                  Icon(Icons.bolt_rounded, size: 16, color: Color(0xFFFBBF24)),
                  SizedBox(width: 8),
                  Text('存为快捷指令',
                      style: TextStyle(color: Colors.white, fontSize: 13)),
                ],
              ),
            ),
        ],
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          child: Icon(
            Icons.more_horiz_rounded,
            size: 14.5,
            color: Color(0xFF71717A),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final isSingleLine = !widget.code.contains('\n');
    final showHeader = !isSingleLine || widget.language.isNotEmpty;
    final codeStyle = TextStyle(
      color: const Color(0xFFE4E4E7),
      fontFamily: 'monospace',
      fontSize: widget.fontSize,
      height: 1.45,
    );

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFF141417),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF27272A)),
      ),
      child: showHeader
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 4, 6, 2),
                  child: Row(
                    children: [
                      Text(
                        widget.language.isEmpty ? 'text' : widget.language,
                        style: const TextStyle(
                          color: Color(0xFF71717A),
                          fontSize: 10.5,
                          fontFamily: 'monospace',
                        ),
                      ),
                      const Spacer(),
                      _copyButton(),
                      _moreMenuButton(),
                    ],
                  ),
                ),
                const Divider(color: Color(0xFF222226), height: 1),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
                  child: AnnotatedPlainText(
                    text: widget.code,
                    style: codeStyle,
                    annotations: widget.annotations,
                    onTapAnnotation: widget.onTapAnnotation,
                  ),
                ),
              ],
            )
          : Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
                    child: AnnotatedPlainText(
                      text: widget.code,
                      style: codeStyle,
                      annotations: widget.annotations,
                      onTapAnnotation: widget.onTapAnnotation,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _copyButton(),
                      _moreMenuButton(),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}
