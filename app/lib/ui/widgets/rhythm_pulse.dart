import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// Visual styles for the now-playing rhythm indicator.
enum RhythmStyle { spectrum, wave, rings, particles, mirror }

extension RhythmStyleInfo on RhythmStyle {
  String get label => switch (this) {
        RhythmStyle.spectrum => '频谱',
        RhythmStyle.wave => '波形',
        RhythmStyle.rings => '光环',
        RhythmStyle.particles => '粒子',
        RhythmStyle.mirror => '镜像',
      };

  RhythmStyle get next =>
      RhythmStyle.values[(index + 1) % RhythmStyle.values.length];
}

/// A single animated band with real inertia.
///
/// Audio visualisers look organic because they never jump straight to a new
/// value: each band eases toward a moving target with a fast attack and a slow
/// release, and a separate peak marker falls under gravity. Computing raw sine
/// waves every frame (what this widget used to do) is what made it look rigid.
class _Band {
  _Band(this.seed);

  final double seed;
  double value = 0;
  double peak = 0;
  double peakVel = 0;
  double velocity = 0;

  /// Advance one tick toward [target].
  void tick(double target, double dt) {
    // Critically-damped spring: accelerates toward the target, then settles.
    const stiffness = 190.0;
    const damping = 21.0;
    final force = (target - value) * stiffness - velocity * damping;
    velocity += force * dt;
    value += velocity * dt;
    if (value < 0) {
      value = 0;
      velocity = 0;
    }

    // Peak marker: instant rise, gravity fall.
    if (value > peak) {
      peak = value;
      peakVel = 0;
    } else {
      peakVel -= 2.6 * dt;
      peak += peakVel * dt;
      if (peak < value) {
        peak = value;
        peakVel = 0;
      }
    }
  }
}

/// Animated rhythm visualiser driven by a ticker and spring physics.
class RhythmPulse extends StatefulWidget {
  const RhythmPulse({
    super.key,
    required this.color,
    required this.style,
    this.active = true,
    this.height = 22,
    this.width = 120,
    this.baseline,
    this.position,
    this.energy,
  });

  final Color color;
  final RhythmStyle style;
  final bool active;
  final double height;
  final double width;

  /// Current playback position. When supplied, the motion is anchored to the
  /// song's timeline so the pattern changes as the track progresses instead of
  /// looping on a fixed clock.
  final Stream<Duration>? position;

  /// Real audio energy in 0..1, sampled from the player. When present the bars
  /// follow the music instead of a synthetic waveform.
  final ValueListenable<double>? energy;

  /// Height of the resting area. Bars may grow above this, which is what lets
  /// the peaks rise past the player capsule.
  final double? baseline;

  @override
  State<RhythmPulse> createState() => _RhythmPulseState();
}

class _RhythmPulseState extends State<RhythmPulse>
    with SingleTickerProviderStateMixin {
  static const _bands = 32;
  final List<_Band> _state =
      List.generate(_bands, (i) => _Band(_hash(i)));
  late final Ticker _ticker;
  double _t = 0;
  Duration _last = Duration.zero;

  /// Ticks every frame; the painter listens to this instead of the widget
  /// calling setState, so the widget tree is not rebuilt 60 times a second.
  final ValueNotifier<int> _frame = ValueNotifier<int>(0);

  /// Seconds of playback elapsed, used as an extra modulation input.
  double _songTime = 0;
  StreamSubscription<Duration>? _posSub;
  double _energy = 0;

  static double _hash(int i) {
    final x = math.sin(i * 12.9898 + 78.233) * 43758.5453;
    return x - x.floorToDouble();
  }

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    if (widget.active) _ticker.start();
    _bindPosition();
    widget.energy?.addListener(_onEnergy);
  }

  void _onEnergy() {
    _energy = widget.energy?.value ?? 0;
  }

  /// Follows the real playback position so the motion tracks the song.
  void _bindPosition() {
    _posSub?.cancel();
    _posSub = widget.position?.listen((d) {
      _songTime = d.inMilliseconds / 1000.0;
    });
  }

  @override
  void didUpdateWidget(covariant RhythmPulse old) {
    super.didUpdateWidget(old);
    if (widget.position != old.position) _bindPosition();
    if (widget.energy != old.energy) {
      old.energy?.removeListener(_onEnergy);
      widget.energy?.addListener(_onEnergy);
    }
    if (widget.active && !_ticker.isActive) {
      _ticker.start();
    } else if (!widget.active && _ticker.isActive) {
      _ticker.stop();
    }
  }

  @override
  void dispose() {
    widget.energy?.removeListener(_onEnergy);
    _posSub?.cancel();
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  /// Per-frame update: build targets, then let each band spring toward them.
  void _onTick(Duration elapsed) {
    final dt = _last == Duration.zero
        ? 1 / 60
        : (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    // Clamp so a stalled frame cannot make the springs explode.
    final step = dt.clamp(0.001, 0.05);
    _t += step;

    for (var i = 0; i < _bands; i++) {
      final n = _state[i].seed;
      // Layered sines with per-band frequency and phase: the target itself
      // keeps moving, and the spring makes the motion feel weighted.
      final f1 = 0.55 + n * 1.5;
      final f2 = 1.9 + n * 2.4;
      final a = (math.sin(_t * f1 * 6.283 + n * 6.283) + 1) / 2;
      final b = (math.sin(_t * f2 * 6.283 + n * 12.566) + 1) / 2;
      final c = (math.sin(_t * 0.31 * 6.283 + i * 0.22) + 1) / 2;
      // Song-position term: identical code produces a different pattern at
      // different points in the track, so it never looks like a short loop.
      final songPhase = math.sin(_songTime * 1.7 + i * 0.31);
      final songTerm = (songPhase + 1) / 2;
      var target = a * 0.34 + b * 0.22 + c * 0.22 + songTerm * 0.22;
      // When real audio energy is available, it scales the whole pattern: quiet
      // passages flatten, loud ones swell. This is what makes the bars track
      // the music rather than merely move.
      if (widget.energy != null) {
        target = target * (0.35 + _energy * 1.35);
      }
      // Occasional accents so the pattern never becomes predictable.
      if (math.sin(_t * 2.1 + n * 9) > 0.93) target = (target * 1.5).clamp(0, 1);
      _state[i].tick(target, step);
    }
    // Only the canvas repaints.
    _frame.value++;
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _RhythmPainter(
            repaint: _frame,
            t: () => _t,
            style: widget.style,
            color: widget.color,
            levels: () => [for (final b in _state) b.value],
            peaks: () => [for (final b in _state) b.peak],
            baseline: widget.baseline ?? widget.height,
          ),
        ),
      ),
    );
  }
}

class _RhythmPainter extends CustomPainter {
  _RhythmPainter({
    required Listenable repaint,
    required this.t,
    required this.style,
    required this.color,
    required this.levels,
    required this.peaks,
    required this.baseline,
  }) : super(repaint: repaint);

  /// Read lazily each paint so the painter always sees current values.
  final double Function() t;
  final RhythmStyle style;
  final Color color;
  final List<double> Function() levels;
  final List<double> Function() peaks;

  /// Where the bars rest; heights are measured up from the bottom edge.
  final double baseline;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;
    switch (style) {
      case RhythmStyle.spectrum:
        _spectrum(canvas, size);
      case RhythmStyle.wave:
        _wave(canvas, size);
      case RhythmStyle.rings:
        _rings(canvas, size);
      case RhythmStyle.particles:
        _particles(canvas, size);
      case RhythmStyle.mirror:
        _mirror(canvas, size);
    }
  }

  /// Interpolated level at normalised position [x] in 0..1.
  double _sample(List<double> src, double x) {
    if (src.isEmpty) return 0;
    final f = (x.clamp(0.0, 1.0)) * (src.length - 1);
    final i = f.floor();
    final frac = f - i;
    if (i >= src.length - 1) return src.last;
    return src[i] * (1 - frac) + src[i + 1] * frac;
  }

  void _spectrum(Canvas canvas, Size size) {
    const barW = 3.0;
    const gap = 3.4;
    final slot = barW + gap;
    final count = (size.width / slot).floor();
    if (count < 1) return;

    final levelsList = levels();
    final peaksList = peaks();
    if (levelsList.isEmpty) return;

    final rest = baseline.clamp(1.0, size.height);
    final rise = size.height;

    // Frosted glass: the bars are semi-transparent with a vertical gradient,
    // brightest at the tip, so they read as tinted glass over the capsule
    // instead of solid paint.
    final fill = Paint()
      ..shader = ui.Gradient.linear(
        Offset(0, size.height),
        Offset(0, size.height - rest * 1.6),
        [
          color.withValues(alpha: 0.18),
          color.withValues(alpha: 0.55),
          Color.lerp(color, Colors.white, 0.55)!.withValues(alpha: 0.85),
        ],
        [0.0, 0.62, 1.0],
      );

    // A blurred copy behind the bars fakes the light diffusion of frosted glass.
    final haze = Paint()
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5)
      ..shader = ui.Gradient.linear(
        Offset(0, size.height),
        Offset(0, size.height - rest * 1.6),
        [
          color.withValues(alpha: 0.05),
          color.withValues(alpha: 0.22),
          Colors.white.withValues(alpha: 0.32),
        ],
        [0.0, 0.6, 1.0],
      );

    final cap = Paint()
      ..strokeWidth = 1.3
      ..strokeCap = StrokeCap.round;

    final totalW = count * slot - gap;
    final offsetX = (size.width - totalW) / 2;

    for (var i = 0; i < count; i++) {
      final src = (i / (count - 1).clamp(1, count)) * (levelsList.length - 1);
      final lo = src.floor().clamp(0, levelsList.length - 1);
      final hi = (lo + 1).clamp(0, levelsList.length - 1);
      final frac = src - lo;
      final rawV = levelsList[lo] * (1 - frac) + levelsList[hi] * frac;
      final rawP = peaksList[lo] * (1 - frac) + peaksList[hi] * frac;

      final centred = (i - (count - 1) / 2).abs() / ((count - 1) / 2);
      final env = 1 - centred * centred * 0.62;
      final v = (rawV * env).clamp(0.0, 1.0);
      final pk = (rawP * env).clamp(0.0, 1.0);

      final h = (rest * 0.16 + v * (rise - rest * 0.16)).clamp(1.2, rise);
      final x = offsetX + i * slot;
      final rad = Radius.circular(barW / 2);
      final rect = Rect.fromLTWH(x, size.height - h, barW, h);

      // Haze first, then the glass, then a bright top edge.
      canvas.drawRRect(RRect.fromRectAndRadius(rect, rad), haze);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, rad), fill);
      canvas.drawLine(
        Offset(x + barW / 2, size.height - h + 0.8),
        Offset(x + barW / 2, size.height - h + 0.8),
        Paint()
          ..strokeWidth = 1.2
          ..strokeCap = StrokeCap.round
          ..color = Colors.white.withValues(alpha: 0.24 + v * 0.3),
      );

      final pkH = (rest * 0.16 + pk * (rise - rest * 0.16)).clamp(1.2, rise);
      final py = size.height - pkH - 1.0;
      if (py > 0.5) {
        cap.color = Colors.white.withValues(alpha: 0.2 + pk * 0.38);
        canvas.drawLine(
            Offset(x + barW / 2, py), Offset(x + barW / 2, py), cap);
      }
    }
  }

  void _wave(Canvas canvas, Size size) {
    // Anchor the wave just above the resting baseline so it hugs the progress
    // bar; centring it in the taller overflow canvas left a visible gap.
    final mid = size.height - baseline * 0.5;
    const steps = 110;
    final upper = Path();
    final lower = Path();
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      final x = size.width * t;
      final taper = math.sin(t * math.pi).clamp(0.0, 1.0);
      final taperCurve = math.pow(taper, 0.6).toDouble();
      final v = _sample(levels(), t) * taperCurve;
      final y = mid - v * (baseline * 0.62);
      final y2 = mid + v * (baseline * 0.30);
      if (i == 0) {
        upper.moveTo(x, y);
        lower.moveTo(x, y2);
      } else {
        upper.lineTo(x, y);
        lower.lineTo(x, y2);
      }
    }

    final body = Path.from(upper)
      ..lineTo(size.width, mid)
      ..lineTo(0, mid)
      ..close();
    canvas.drawPath(
      body,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, mid - baseline * 0.7),
          Offset(0, mid + baseline * 0.4),
          [color.withValues(alpha: 0.55), color.withValues(alpha: 0.06)],
        ),
    );

    canvas.drawPath(
      upper,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..color = Color.lerp(color, Colors.white, 0.4)!.withValues(alpha: 0.9),
    );
    canvas.drawPath(
      lower,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = color.withValues(alpha: 0.28),
    );
  }

  void _rings(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final maxR = math.min(size.width / 2, size.height) * 1.1;
    final lv = levels();
    final energy =
        lv.isEmpty ? 0.0 : lv.reduce((a, b) => a + b) / lv.length;

    for (var k = 0; k < 3; k++) {
      final phase = ((t() * 0.55) + k / 3) % 1.0;
      final r = maxR * (0.2 + phase * 0.8);
      final fade = (1 - phase);
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8 - phase
          ..color = color.withValues(alpha: fade * fade * 0.7),
      );
    }

    canvas.drawCircle(c, 6 + energy * 7,
        Paint()..color = color.withValues(alpha: 0.10 + energy * 0.16));
    canvas.drawCircle(c, 2.5 + energy * 3,
        Paint()..color = Color.lerp(color, Colors.white, 0.25)!);
  }

  void _particles(Canvas canvas, Size size) {
    final n = levels().length;
    for (var i = 0; i < n; i++) {
      final x = size.width * (i + 0.5) / n;
      final v = levels()[i].clamp(0.0, 1.0);
      final y = size.height / 2 +
          (0.5 - levels()[(i * 7 + 3) % n]) * size.height * 0.62;
      final r = 0.7 + v * 2.6;
      canvas.drawCircle(
        Offset(x, y),
        r * 3.0,
        Paint()..color = color.withValues(alpha: 0.05 + v * 0.13),
      );
      canvas.drawCircle(
        Offset(x, y),
        r,
        Paint()
          ..color = Color.lerp(color, Colors.white, 0.4)!
              .withValues(alpha: 0.5 + v * 0.5),
      );
    }
  }

  void _mirror(Canvas canvas, Size size) {
    // Same fixed-width rule as the spectrum so the bars stay slim.
    const barW = 3.0;
    const gap = 3.4;
    final slot = barW + gap;
    final count = (size.width / slot).floor();
    final levelsList = levels();
    if (count < 1 || levelsList.isEmpty) return;

    final mid = size.height / 2;
    final totalW = count * slot - gap;
    final offsetX = (size.width - totalW) / 2;
    final paint = Paint();

    for (var i = 0; i < count; i++) {
      final src = (i / (count - 1).clamp(1, count)) * (levelsList.length - 1);
      final lo = src.floor().clamp(0, levelsList.length - 1);
      final hi = (lo + 1).clamp(0, levelsList.length - 1);
      final frac = src - lo;
      final rawV = levelsList[lo] * (1 - frac) + levelsList[hi] * frac;

      final centred = (i - (count - 1) / 2).abs() / ((count - 1) / 2);
      final env = 1 - centred * 0.45;
      final v = (rawV * env).clamp(0.0, 1.0);
      final h = (mid - 1) * (0.1 + v * 0.9);
      final x = offsetX + i * slot;
      final r = Radius.circular(barW / 2);

      paint.color = color.withValues(alpha: 0.6 + v * 0.4);
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(x, mid - h, barW, h), r),
          paint);
      paint.color = color.withValues(alpha: 0.12 + v * 0.3);
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTWH(x, mid, barW, h * 0.7), r),
          paint);
    }
    canvas.drawLine(
      Offset(0, mid),
      Offset(size.width, mid),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.08)
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant _RhythmPainter old) =>
      old.style != style || old.color != color;
}