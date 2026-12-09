import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Animated audio-level bars used as a playing indicator.
///
/// The heights follow a few out-of-phase sine waves so the motion reads as
/// music rather than a mechanical loop. When [active] is false the bars settle
/// to a flat resting state.
class AudioPulse extends StatefulWidget {
  const AudioPulse({
    super.key,
    required this.color,
    this.active = true,
    this.barCount = 4,
    this.height = 16,
    this.barWidth = 2.5,
  });

  final Color color;
  final bool active;
  final int barCount;
  final double height;
  final double barWidth;

  @override
  State<AudioPulse> createState() => _AudioPulseState();
}

class _AudioPulseState extends State<AudioPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void initState() {
    super.initState();
    if (widget.active) _c.repeat();
  }

  @override
  void didUpdateWidget(covariant AudioPulse old) {
    super.didUpdateWidget(old);
    if (widget.active && !_c.isAnimating) {
      _c.repeat();
    } else if (!widget.active && _c.isAnimating) {
      _c.stop();
      _c.value = 0;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var i = 0; i < widget.barCount; i++)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: widget.barWidth * 0.4),
                child: Container(
                  width: widget.barWidth,
                  height: _barHeight(i),
                  decoration: BoxDecoration(
                    color: widget.color,
                    borderRadius: BorderRadius.circular(widget.barWidth / 2),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  /// Each bar uses a different phase so they never move in lockstep.
  double _barHeight(int i) {
    if (!widget.active) return widget.height * 0.35;
    final phase = i * 1.7;
    final t = _c.value * 2 * math.pi;
    final wave = (math.sin(t + phase) + 1) / 2; // 0..1
    final second = (math.sin(t * 1.7 + phase * 2) + 1) / 2;
    final mix = (wave * 0.65 + second * 0.35);
    return widget.height * (0.25 + mix * 0.75);
  }
}