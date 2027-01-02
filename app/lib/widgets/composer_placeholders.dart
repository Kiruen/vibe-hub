import 'package:flutter/material.dart';

import '../services/eink_mode.dart';

/// Shared blue color for inline composer placeholders (quotes, images, files, mentions).
const Color kComposerPlaceholderBlue = Color(0xFF60A5FA);
const Color kComposerPlaceholderBg = Color(0x2460A5FA);
const Color kSentPlaceholderBlue = Color(0xFF8BC5FF);

final RegExp kQuoteTokenRx = RegExp(r'\[引用\s+(\d+)\]');
final RegExp kImageTokenRx = RegExp(r'\[图片\s+(\d+)\]');
final RegExp kFileTokenRx = RegExp(r'\[附件\s+(\d+)(:[^\]\n]*)?\]');
final RegExp kAnyBracketTokenRx =
    RegExp(r'\[(?:引用|图片)\s+\d+\]|\[附件\s+\d+(?::[^\]\n]*)?\]');

String _clampFileName(String raw, {int maxChars = 18}) {
  final cleaned = raw.replaceAll(RegExp(r'[\[\]\r\n]+'), ' ').trim();
  if (cleaned.isEmpty) return '';
  if (cleaned.length <= maxChars) return cleaned;
  final dot = cleaned.lastIndexOf('.');
  if (dot > 0 && cleaned.length - dot <= 6) {
    final ext = cleaned.substring(dot);
    final keep = (maxChars - ext.length - 1).clamp(3, cleaned.length);
    return '${cleaned.substring(0, keep)}…$ext';
  }
  return '${cleaned.substring(0, maxChars - 1)}…';
}

String formatQuotePlaceholder(int number) => '[引用 $number]';

String formatImagePlaceholder(int number) => '[图片 $number]';

String formatFilePlaceholder(int number, String name) {
  final shortName = _clampFileName(name);
  return shortName.isEmpty ? '[附件 $number]' : '[附件 $number: $shortName]';
}

/// Inserts [tokens] at the current cursor/selection with single-space separation.
TextEditingValue insertPlaceholderTokens(
  TextEditingValue current,
  List<String> tokens,
) {
  final valid = tokens.map((t) => t.trim()).where((t) => t.isNotEmpty).toList();
  if (valid.isEmpty) return current;
  final text = current.text;
  final sel = current.selection;
  final start = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
  final end = sel.isValid ? sel.end.clamp(0, text.length) : text.length;
  final before = text.substring(0, start);
  final after = text.substring(end);
  final lead = before.isNotEmpty && !RegExp(r'\s$').hasMatch(before) ? ' ' : '';
  final trail = after.isNotEmpty && !RegExp(r'^\s').hasMatch(after)
      ? ' '
      : (after.isEmpty ? ' ' : '');
  final insert = '$lead${valid.join(' ')}$trail';
  return TextEditingValue(
    text: '$before$insert$after',
    selection: TextSelection.collapsed(offset: start + insert.length),
  );
}

TextEditingValue _cleanupAroundRemoval(String text, int preferredOffset) {
  // Collapse horizontal double-spaces left by removed tokens while keeping newlines.
  var out = text.replaceAll(RegExp(r'[ \t]{2,}'), ' ');
  out = out.replaceAll(RegExp(r'^[ \t]+|[ \t]+$', multiLine: true), '');
  if (out.trim().isEmpty) out = '';
  final offset = preferredOffset.clamp(0, out.length);
  return TextEditingValue(
    text: out,
    selection: TextSelection.collapsed(offset: offset),
  );
}

/// Removes `[引用 removedNumber]` and decrements higher quote indices.
TextEditingValue removeAndRenumberQuoteToken(
  TextEditingValue current,
  int removedNumber,
) {
  var offset = current.selection.isValid ? current.selection.baseOffset : current.text.length;
  var delta = 0;
  final updated = current.text.replaceAllMapped(kQuoteTokenRx, (m) {
    final n = int.tryParse(m.group(1) ?? '') ?? 0;
    if (n == removedNumber) {
      if (m.end <= offset) delta -= m.group(0)!.length;
      return '';
    }
    if (n > removedNumber) {
      final replacement = formatQuotePlaceholder(n - 1);
      if (m.end <= offset) delta += replacement.length - m.group(0)!.length;
      return replacement;
    }
    return m.group(0)!;
  });
  return _cleanupAroundRemoval(updated, offset + delta);
}

/// Removes `[图片 removedNumber]` or `[附件 removedNumber...]` and decrements
/// higher indices of the same kind (preserving `: filename` suffixes for files).
TextEditingValue removeAndRenumberAttachmentToken(
  TextEditingValue current, {
  required bool isImage,
  required int removedNumber,
}) {
  final rx = isImage ? kImageTokenRx : kFileTokenRx;
  var offset = current.selection.isValid ? current.selection.baseOffset : current.text.length;
  var delta = 0;
  final updated = current.text.replaceAllMapped(rx, (m) {
    final n = int.tryParse(m.group(1) ?? '') ?? 0;
    if (n == removedNumber) {
      if (m.end <= offset) delta -= m.group(0)!.length;
      return '';
    }
    if (n > removedNumber) {
      final suffix = isImage ? '' : (m.group(2) ?? '');
      final replacement = isImage
          ? formatImagePlaceholder(n - 1)
          : '[附件 ${n - 1}$suffix]';
      if (m.end <= offset) delta += replacement.length - m.group(0)!.length;
      return replacement;
    }
    return m.group(0)!;
  });
  return _cleanupAroundRemoval(updated, offset + delta);
}

/// Removes an exact resource/mention token (e.g. `@foo` or `$skill`) from the draft.
TextEditingValue removeMentionTokenFromDraft(
  TextEditingValue current,
  String token,
) {
  final trimmed = token.trim();
  if (trimmed.isEmpty) return current;
  final rx = RegExp(RegExp.escape(trimmed));
  final updated = current.text.replaceAll(rx, '');
  final offset = current.selection.isValid ? current.selection.baseOffset : updated.length;
  return _cleanupAroundRemoval(updated, offset);
}

/// Returns empty string if [rawText] contains only draft placeholder tokens
/// (and whitespace), otherwise returns [rawText] trimmed.
String stripPlaceholdersIfStandalone(String rawText) {
  final without = rawText.replaceAll(kAnyBracketTokenRx, '').trim();
  return without.isEmpty ? '' : rawText.trim();
}

/// Builds a compiled regex highlighting quote/image/file placeholders plus
/// active mention/skill tokens inside text fields or sent message bubbles.
RegExp buildPlaceholderHighlightRegex(Iterable<String> extraTokens) {
  final parts = <String>[
    kAnyBracketTokenRx.pattern,
    r'\$[A-Za-z0-9_.\-]+',
  ];
  final sortedExtras = extraTokens
      .map((t) => t.trim())
      .where((t) => t.isNotEmpty)
      .toSet()
      .toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  for (final tok in sortedExtras) {
    parts.add(RegExp.escape(tok));
  }
  return RegExp(parts.join('|'));
}

TextStyle composerPlaceholderStyle(TextStyle? base, {required bool eink}) {
  final resolved = base ?? const TextStyle();
  if (eink) {
    return resolved.copyWith(
      color: Colors.black,
      fontWeight: FontWeight.w700,
      decoration: TextDecoration.underline,
      decorationColor: Colors.black,
    );
  }
  return resolved.copyWith(
    color: kComposerPlaceholderBlue,
    backgroundColor: kComposerPlaceholderBg,
    fontWeight: FontWeight.w600,
  );
}

/// Custom [TextEditingController] that renders quote (`[引用 N]`), image
/// (`[图片 N]`), file (`[附件 N: name]`), and mention (`@name` / `$skill`)
/// placeholder tokens in blue directly inside the composer [TextField],
/// while keeping Android IME composing underlines completely intact.
class ComposerPlaceholderController extends TextEditingController {
  ComposerPlaceholderController({super.text});

  Iterable<String> mentionTokens = const [];

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final valueText = value.text;
    if (valueText.isEmpty) {
      return TextSpan(style: style, text: valueText);
    }
    final eink = EinkScope.isEnabled(context);
    final tokenStyle = composerPlaceholderStyle(style, eink: eink);
    final rx = buildPlaceholderHighlightRegex(mentionTokens);
    final composing = withComposing &&
            value.isComposingRangeValid &&
            !value.composing.isCollapsed
        ? value.composing
        : null;

    List<InlineSpan> emitSegment(String seg, TextStyle? segStyle) {
      if (seg.isEmpty) return const [];
      final out = <InlineSpan>[];
      var cursor = 0;
      for (final m in rx.allMatches(seg)) {
        if (m.start > cursor) {
          out.add(TextSpan(text: seg.substring(cursor, m.start), style: segStyle));
        }
        final tokStyle = segStyle?.decoration == TextDecoration.underline && !eink
            ? tokenStyle.copyWith(decoration: TextDecoration.underline)
            : tokenStyle;
        out.add(TextSpan(text: m.group(0), style: tokStyle));
        cursor = m.end;
      }
      if (cursor < seg.length) {
        out.add(TextSpan(text: seg.substring(cursor), style: segStyle));
      }
      return out;
    }

    if (composing == null) {
      return TextSpan(style: style, children: emitSegment(valueText, style));
    }

    final before = valueText.substring(0, composing.start);
    final middle = valueText.substring(composing.start, composing.end);
    final after = valueText.substring(composing.end);
    final composingStyle = (style ?? const TextStyle())
        .merge(const TextStyle(decoration: TextDecoration.underline));
    return TextSpan(
      style: style,
      children: [
        ...emitSegment(before, style),
        ...emitSegment(middle, composingStyle),
        ...emitSegment(after, style),
      ],
    );
  }
}
