import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

// Drawn to the official geometry rather than copying its drawables.

/// Official `fa3/a`: 2.5dp track (#33 white) and clockwise progress (#E5)
/// from 12 o'clock. Ours tints with the capsule's ink so e-ink stays black.
class RingPainter extends CustomPainter {
  const RingPainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  static const _stroke = 2.5;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(
      0,
      0,
      size.width,
      size.height,
    ).deflate(_stroke / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke;
    canvas.drawOval(rect, paint..color = color.withValues(alpha: 0.2));
    if (progress <= 0) return;
    canvas.drawArc(
      rect,
      -math.pi / 2,
      math.pi * 2 * progress,
      false,
      paint..color = color.withValues(alpha: 0.9),
    );
  }

  @override
  bool shouldRepaint(RingPainter old) =>
      old.progress != progress || old.color != color;
}

/// Official loading ring: a transparent-to-opaque sweep turning 4°/frame.
class LoadingRing extends StatefulWidget {
  const LoadingRing({super.key, required this.color, required this.animate});

  final Color color;
  final bool animate;

  @override
  State<LoadingRing> createState() => _LoadingRingState();
}

class _LoadingRingState extends State<LoadingRing>
    with SingleTickerProviderStateMixin {
  // 4° per 60Hz frame is one turn in 1.5s.
  late final _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(LoadingRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    if (widget.animate) {
      if (!_spin.isAnimating) _spin.repeat();
    } else {
      _spin.stop();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _spin,
    child: CustomPaint(
      size: const Size.square(32),
      painter: SweepPainter(widget.color),
    ),
  );
}

class SweepPainter extends CustomPainter {
  const SweepPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(0, 0, size.width, size.height).deflate(1.25);
    canvas.drawOval(
      rect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..shader = SweepGradient(
          colors: [color.withValues(alpha: 0), color],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(SweepPainter old) => old.color != color;
}
