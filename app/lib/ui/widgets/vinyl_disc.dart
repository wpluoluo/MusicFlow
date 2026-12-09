import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Animated vinyl disc used when a track has no artwork.
///
/// A black record with grooves and a coloured centre label reads as
/// intentional artwork rather than a broken image, and the slow rotation gives
/// the row life while music is playing. The label colour is derived from the
/// track name so the same song always looks the same.
class VinylDisc extends StatefulWidget {
  const VinylDisc({
    super.key,
    required this.size,
    this.seed = '',
    this.playing = false,
  });

  final double size;
  final String seed;
  final bool playing;

  @override
  State<VinylDisc> createState() => _VinylDiscState();
}

class _VinylDiscState extends State<VinylDisc> with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 20),
  );

  @override
  void initState() {
    super.initState();
    if (widget.playing) _spin.repeat();
  }

  @override
  void didUpdateWidget(covariant VinylDisc old) {
    super.didUpdateWidget(old);
    if (widget.playing && !_spin.isAnimating) {
      _spin.repeat();
    } else if (!widget.playing && _spin.isAnimating) {
      _spin.stop();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  /// Stable hue from the track name, so a given song always gets the same
  /// label colour instead of flickering between builds.
  double get _hue {
    if (widget.seed.isEmpty) return 262;
    final sum = widget.seed.codeUnits.fold<int>(0, (a, b) => a + b);
    return (sum * 37 % 360).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final label = HSLColor.fromAHSL(1, _hue, 0.62, 0.56).toColor();
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: ClipOval(
        child: AnimatedBuilder(
          animation: _spin,
          builder: (context, _) => CustomPaint(
            painter: _VinylPainter(
              label: label,
              turns: _spin.value,
              // Groove detail is pointless below ~48px and costs draw calls.
              detail: widget.size >= 48,
            ),
          ),
        ),
      ),
    );
  }
}

class _VinylPainter extends CustomPainter {
  _VinylPainter({
    required this.label,
    required this.turns,
    required this.detail,
  });

  final Color label;
  final double turns;
  final bool detail;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = math.min(size.width, size.height) / 2;

    // Record body.
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0xFF26242E), Color(0xFF141319), Color(0xFF0A0A0D)],
          stops: [0, 0.65, 1],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );

    // Dense grooves: alternating wide/narrow rings, brighter toward the edge.
    final wide = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = detail ? 1.0 : 1.4;
    final thin = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = detail ? 0.5 : 0.8;
    final inner = r * 0.38;
    final outer = r * 0.98;
    final count = detail ? 44 : 14;
    for (var i = 0; i < count; i++) {
      final t = i / (count - 1);
      final rr = inner + (outer - inner) * t;
      final a = 0.025 + t * 0.05;
      if (i.isEven) {
        wide.color = Colors.white.withValues(alpha: a);
        canvas.drawCircle(c, rr, wide);
      } else {
        thin.color = Colors.white.withValues(alpha: a * 0.5);
        canvas.drawCircle(c, rr, thin);
      }
    }

    // Rotating gloss sweep: this is what makes the spin visible on a dark disc.
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(turns * 2 * math.pi);
    canvas.drawCircle(
      Offset.zero,
      r,
      Paint()
        ..shader = SweepGradient(
          colors: [
            Colors.white.withValues(alpha: 0.0),
            Colors.white.withValues(alpha: 0.16),
            Colors.white.withValues(alpha: 0.0),
            Colors.white.withValues(alpha: 0.08),
            Colors.white.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 0.10, 0.32, 0.58, 0.82],
        ).createShader(Rect.fromCircle(center: Offset.zero, radius: r)),
    );
    canvas.restore();

    // Fixed key light from the upper left so the light direction is stable.
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: 0.10),
            Colors.transparent,
            Colors.transparent,
            Colors.white.withValues(alpha: 0.04),
          ],
          stops: const [0.0, 0.32, 0.68, 1.0],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );

    // Centre label with a printed ring.
    canvas.drawCircle(c, r * 0.33, Paint()..color = label);
    canvas.drawCircle(
      c,
      r * 0.33,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.black.withValues(alpha: 0.3),
    );
    canvas.drawCircle(
      c,
      r * 0.27,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7
        ..color = Colors.black.withValues(alpha: 0.18),
    );

    // Spindle hole.
    canvas.drawCircle(c, r * 0.045, Paint()..color = const Color(0xFF07070A));
    canvas.drawCircle(
      c,
      r * 0.045,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9
        ..color = Colors.white.withValues(alpha: 0.18),
    );
  }

  @override
  bool shouldRepaint(covariant _VinylPainter old) =>
      old.label != label || old.turns != turns;
}
