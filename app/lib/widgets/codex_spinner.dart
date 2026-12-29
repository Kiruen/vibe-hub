import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Matches the lavender/periwinkle rotating arc spinner in ChatGPT Codex mobile.
class CodexArcSpinner extends StatefulWidget {
  final double size;
  final double strokeWidth;
  final Color color;

  const CodexArcSpinner({
    super.key,
    this.size = 20,
    this.strokeWidth = 2.0,
    this.color = const Color(0xFFA5B4FC),
  });

  @override
  State<CodexArcSpinner> createState() => _CodexArcSpinnerState();
}

class _CodexArcSpinnerState extends State<CodexArcSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    )..repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disable = MediaQuery.disableAnimationsOf(context);
    if (disable && _controller.isAnimating) {
      _controller.stop();
    } else if (!disable && !_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final disable = MediaQuery.disableAnimationsOf(context);
    final paint = CustomPaint(
      painter: _ArcPainter(
        color: widget.color,
        strokeWidth: widget.strokeWidth,
      ),
    );
    return Semantics(
      label: '加载中',
      child: RepaintBoundary(
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: disable
              ? paint
              : AnimatedBuilder(
                  animation: _controller,
                  builder: (_, child) {
                    return Transform.rotate(
                      angle: _controller.value * 2 * math.pi,
                      child: child,
                    );
                  },
                  child: paint,
                ),
        ),
      ),
    );
  }
}

class _ArcPainter extends CustomPainter {
  final Color color;
  final double strokeWidth;

  _ArcPainter({required this.color, required this.strokeWidth});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    final inset = strokeWidth / 2;
    canvas.drawArc(
      rect.deflate(inset),
      -math.pi / 2,
      math.pi * 1.15,
      false,
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _ArcPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.strokeWidth != strokeWidth;
  }
}
