import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'package:markdown/markdown.dart' as md;

import '../models/codex_models.dart';
import '../models/thread_resources.dart';

final _spacing = RegExp(r'[\s\u200b\ufffc]+');

String _compact(String value) => value.replaceAll(_spacing, '');

String _visibleMarkdown(String value) {
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  );
  return document
      .parseLines(value.split('\n'))
      .map((node) => node.textContent)
      .join();
}

class QuoteMatch {
  QuoteMatch(this.text);

  final String text;
  late final String _plain = _compact(text);
  late final String _rendered = _compact(_visibleMarkdown(text));
  final _matches = <ChatItem, bool>{};

  bool matches(ChatItem item) => _matches.putIfAbsent(item, () {
    if (_plain.isEmpty || item.text.isEmpty) return false;
    if (item.kind == 'user') return _compact(item.text).contains(_plain);
    if (item.kind != 'assistant' && item.kind != 'plan') return false;
    if (item.text.contains(text)) return true;
    return _compact(_visibleMarkdown(item.text)).contains(_plain);
  });

  List<String> get needles => [
    _plain,
    if (_rendered.isNotEmpty && _plain != _rendered) _rendered,
  ];
}

List<Rect> _selectionRects(RenderBox box, int start, int end) {
  final selection = TextSelection(baseOffset: start, extentOffset: end);
  final boxes = box is RenderParagraph
      ? box.getBoxesForSelection(selection)
      : (box as RenderEditable).getBoxesForSelection(selection);
  return boxes.map((b) => b.toRect()).toList();
}

class ResourceSourceMarker extends SingleChildRenderObjectWidget {
  const ResourceSourceMarker({super.key, required super.child});

  @override
  RenderProxyBox createRenderObject(BuildContext context) => _SourceMarkerBox();
}

class _SourceMarkerBox extends RenderProxyBox {}

class ResourceSourceFlash extends StatefulWidget {
  const ResourceSourceFlash({
    super.key,
    this.resource,
    this.excerpt,
    required this.child,
  });

  final ThreadResource? resource;
  final String? excerpt;
  final Widget child;

  @override
  State<ResourceSourceFlash> createState() => _ResourceSourceFlashState();
}

class _ResourceSourceFlashState extends State<ResourceSourceFlash>
    with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2800),
  );
  final _content = GlobalKey();
  List<Rect> _rects = const [];
  Timer? _reduceMotionTimer;

  @override
  void initState() {
    super.initState();
    _animation.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        setState(() => _rects = const []);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  void _reveal() {
    if (!mounted) return;
    final root = _content.currentContext?.findRenderObject();
    if (root is! RenderBox || !root.hasSize) return;

    final resource = widget.resource;
    final needles = resource == null
        ? const <String>[]
        : [resource.sourceTarget, resource.target, resource.sourceLabel];
    final paragraphs = <({RenderBox box, String text})>[];
    ({RenderBox box, List<Rect> rects, int rank})? hit;
    void visit(RenderObject node) {
      if (hit?.rank == -1) return;
      if (node is RenderBox && node.hasSize) {
        if (node is _SourceMarkerBox) {
          hit = (box: node, rects: [Offset.zero & node.size], rank: -1);
          return;
        }
        final span = switch (node) {
          RenderParagraph() => node.text,
          RenderEditable() => node.text,
          _ => null,
        };
        if (span != null) {
          final text = span.toPlainText(includeSemanticsLabels: false);
          if (resource == null) paragraphs.add((box: node, text: text));
          for (var rank = 0; rank < needles.length; rank++) {
            if (hit != null && hit!.rank <= rank) break;
            final needle = needles[rank];
            if (needle.isEmpty) continue;
            final offset = text.indexOf(needle);
            if (offset < 0) continue;
            final boxes = _selectionRects(node, offset, offset + needle.length);
            if (boxes.isNotEmpty) {
              hit = (box: node, rects: boxes, rank: rank);
              break;
            }
          }
        }
      }
      node.visitChildren(visit);
    }

    visit(root);
    final excerpt = widget.excerpt;
    if (resource == null && excerpt != null) {
      // Map compacted text back to UTF-16 selection offsets in every paragraph.
      final joined = StringBuffer();
      final ranges = <({RenderBox box, int start, List<int> offsets})>[];
      for (final paragraph in paragraphs) {
        final offsets = <int>[];
        final start = joined.length;
        for (var i = 0; i < paragraph.text.length; i++) {
          if (_spacing.hasMatch(paragraph.text[i])) continue;
          offsets.add(i);
          joined.writeCharCode(paragraph.text.codeUnitAt(i));
        }
        ranges.add((box: paragraph.box, start: start, offsets: offsets));
      }
      final visible = joined.toString();
      for (final needle in QuoteMatch(excerpt).needles) {
        if (needle.isEmpty) continue;
        final start = visible.indexOf(needle);
        if (start < 0) continue;
        final end = start + needle.length;
        final rects = <Rect>[];
        for (final range in ranges) {
          final offsets = range.offsets;
          final first = (start - range.start).clamp(0, offsets.length);
          final last = (end - range.start).clamp(0, offsets.length);
          if (first >= last) continue;
          final transform = range.box.getTransformTo(root);
          for (final rect in _selectionRects(
            range.box,
            offsets[first],
            offsets[last - 1] + 1,
          )) {
            rects.add(MatrixUtils.transformRect(transform, rect));
          }
        }
        if (rects.isNotEmpty) {
          hit = (box: root, rects: rects, rank: 0);
          break;
        }
      }
    }
    final match = hit;
    if (match == null) return;
    final targetRect = match.rects.first;
    final scroll = Scrollable.maybeOf(context, axis: Axis.vertical);
    RenderObject? ancestor = root.parent;
    while (scroll != null && ancestor != null) {
      if (ancestor is RenderViewportBase && ancestor.axis == Axis.vertical) {
        final pos = scroll.position;
        final offset = ancestor
            .getOffsetToReveal(match.box, .5, rect: targetRect)
            .offset;
        pos.jumpTo(offset.clamp(pos.minScrollExtent, pos.maxScrollExtent));
        break;
      }
      ancestor = ancestor.parent;
    }
    final transform = match.box.getTransformTo(root);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    setState(() {
      _rects = match.rects
          .map((r) => MatrixUtils.transformRect(transform, r))
          .toList();
    });
    if (reduceMotion) {
      // Hold static highlight without spinning a 60fps AnimationController.
      _reduceMotionTimer?.cancel();
      _reduceMotionTimer = Timer(const Duration(milliseconds: 2800), () {
        if (mounted) setState(() => _rects = const []);
      });
    } else {
      _animation.forward();
    }
  }

  @override
  void dispose() {
    _reduceMotionTimer?.cancel();
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        KeyedSubtree(key: _content, child: widget.child),
        if (_rects.isNotEmpty)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _FlashPainter(
                  _rects,
                  _animation,
                  MediaQuery.disableAnimationsOf(context),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _FlashPainter extends CustomPainter {
  _FlashPainter(this.rects, this.animation, this.reduceMotion)
    : super(repaint: animation);

  final List<Rect> rects;
  final Animation<double> animation;
  final bool reduceMotion;

  @override
  void paint(Canvas canvas, Size size) {
    if (!reduceMotion && animation.isCompleted) return;
    final phase = (animation.value * 3) % 1;
    final opacity = reduceMotion ? 1.0 : (1 - phase * 2).abs();
    final fill = Paint()
      ..color = const Color(0xffffce63).withValues(alpha: .28 * opacity);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..color = const Color(0xffffce63).withValues(alpha: .85 * opacity);
    for (final rect in rects) {
      final highlight = RRect.fromRectAndRadius(
        rect.inflate(2),
        const Radius.circular(3),
      );
      canvas.drawRRect(highlight, fill);
      canvas.drawRRect(highlight, stroke);
    }
  }

  @override
  bool shouldRepaint(_FlashPainter oldDelegate) =>
      oldDelegate.rects != rects || oldDelegate.reduceMotion != reduceMotion;
}
