import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../models/thread_resources.dart';

class ResourceSourceMarker extends SingleChildRenderObjectWidget {
  const ResourceSourceMarker({super.key, required super.child});

  @override
  RenderProxyBox createRenderObject(BuildContext context) => _SourceMarkerBox();
}

class _SourceMarkerBox extends RenderProxyBox {}

class ResourceSourceFlash extends StatefulWidget {
  const ResourceSourceFlash({
    super.key,
    required this.resource,
    required this.child,
  });

  final ThreadResource resource;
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

    final needles = [
      widget.resource.sourceTarget,
      widget.resource.target,
      widget.resource.sourceLabel,
    ];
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
          for (var rank = 0; rank < needles.length; rank++) {
            if (hit != null && hit!.rank <= rank) break;
            final needle = needles[rank];
            if (needle.isEmpty) continue;
            final offset = text.indexOf(needle);
            if (offset < 0) continue;
            final selection = TextSelection(
              baseOffset: offset,
              extentOffset: offset + needle.length,
            );
            final boxes = node is RenderParagraph
                ? node.getBoxesForSelection(selection)
                : (node as RenderEditable).getBoxesForSelection(selection);
            if (boxes.isNotEmpty) {
              hit = (
                box: node,
                rects: boxes.map((b) => b.toRect()).toList(),
                rank: rank,
              );
              break;
            }
          }
        }
      }
      node.visitChildren(visit);
    }

    visit(root);
    final match = hit;
    if (match == null) return;
    final targetRect = match.rects.reduce((a, b) => a.expandToInclude(b));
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
    setState(() {
      _rects = match.rects
          .map((r) => MatrixUtils.transformRect(transform, r))
          .toList();
    });
    _animation.forward();
  }

  @override
  void dispose() {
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
    if (animation.isCompleted) return;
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
