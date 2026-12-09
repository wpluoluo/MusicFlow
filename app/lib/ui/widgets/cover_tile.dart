import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// Rounded square artwork with a graceful fallback, used by every grid.
///
/// When [onTap] is set the tile becomes interactive: it lifts on hover and
/// scales down slightly while pressed, so clicking a card has physical
/// feedback instead of feeling like a dead image.
class CoverTile extends StatefulWidget {
  const CoverTile({
    super.key,
    required this.url,
    this.size,
    this.radius = 12,
    this.badge,
    this.overlay,
    this.onTap,
    this.seed = '',
  });

  final String url;
  final double? size;
  final double radius;
  final Widget? badge;
  final Widget? overlay;
  final VoidCallback? onTap;

  /// Used to colour the vinyl label so the same item always looks the same.
  final String seed;

  @override
  State<CoverTile> createState() => _CoverTileState();
}

class _CoverTileState extends State<CoverTile> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final primary = scheme.primary;
    final interactive = widget.onTap != null;

    final image = ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (widget.url.isEmpty)
              _VinylPlaceholder(seed: widget.seed, size: widget.size)
            else
              CachedNetworkImage(
                imageUrl: widget.url,
                fit: BoxFit.cover,
                placeholder: (_, __) => Container(
                    color: scheme.onSurface.withValues(alpha: 0.05)),
                // A missing cover shows a vinyl record, not a broken-image box.
                errorWidget: (_, __, ___) =>
                    _VinylPlaceholder(seed: widget.seed, size: widget.size),
              ),
            if (widget.overlay != null) widget.overlay!,
            // Play affordance fades in on hover.
            if (interactive)
              AnimatedOpacity(
                opacity: _hover ? 1 : 0,
                duration: const Duration(milliseconds: 160),
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.05),
                        Colors.black.withValues(alpha: 0.45),
                      ],
                    ),
                  ),
                  child: Center(
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: primary.withValues(alpha: 0.92),
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: primary.withValues(alpha: 0.6),
                            blurRadius: 18,
                          ),
                        ],
                      ),
                      child: Icon(Icons.play_arrow_rounded,
                          size: 24, color: scheme.onPrimary),
                    ),
                  ),
                ),
              ),
            if (widget.badge != null)
              Positioned(top: 6, right: 6, child: widget.badge!),
          ],
        ),
      ),
    );

    if (!interactive) return image;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _down = false;
      }),
      child: GestureDetector(
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _down ? 0.94 : (_hover ? 1.03 : 1.0),
          duration: const Duration(milliseconds: 130),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(widget.radius),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: _hover ? 0.42 : 0.2),
                  blurRadius: _hover ? 26 : 12,
                  spreadRadius: _hover ? 0 : -2,
                  offset: Offset(0, _hover ? 12 : 6),
                ),
                if (_hover)
                  BoxShadow(
                    color: primary.withValues(alpha: 0.3),
                    blurRadius: 20,
                    spreadRadius: -4,
                  ),
              ],
            ),
            child: image,
          ),
        ),
      ),
    );
  }
}
/// Vinyl record shown in place of missing artwork.
///
/// A record reads as deliberate design; a grey box with a note icon reads as a
/// failed image load, which is what users were seeing for covers that the
/// source could not provide.
/// Vinyl record shown in place of missing artwork.
///
/// Drawn as a real disc (a circle, not a rounded square), with dense grooves, a
/// glossy sweep and a slowly rotating label so it reads as a record rather than
/// a broken image.
class _VinylPlaceholder extends StatefulWidget {
  const _VinylPlaceholder({required this.seed, this.size});

  final String seed;
  final double? size;

  @override
  State<_VinylPlaceholder> createState() => _VinylPlaceholderState();
}

class _VinylPlaceholderState extends State<_VinylPlaceholder>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 14),
  );

  @override
  void initState() {
    super.initState();
    _spin.repeat();
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Stable label colour derived from the seed.
    var h = 0;
    for (final code in widget.seed.codeUnits) {
      h = (h * 31 + code) & 0x7fffffff;
    }
    final hue = (h % 360).toDouble();
    final label = HSLColor.fromAHSL(1, hue, 0.42, 0.52).toColor();

    return SizedBox.expand(
      child: LayoutBuilder(
        builder: (context, box) {
          // The disc must be round and centred, sized from the shorter side so
          // it never gets clipped into a rectangle by the tile's rounded clip.
          final side = math.min(box.maxWidth, box.maxHeight);
          final disc = side * 0.94;
          return Center(
            child: SizedBox(
              width: disc,
              height: disc,
              child: ClipOval(
                child: AnimatedBuilder(
                  animation: _spin,
                  builder: (context, _) => CustomPaint(
                    painter: _VinylPainter(
                      label: label,
                      turns: _spin.value,
                      seed: widget.seed,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _VinylPainter extends CustomPainter {
  _VinylPainter({
    required this.label,
    required this.turns,
    required this.seed,
  });

  final Color label;

  /// 0..1 rotation of the disc.
  final double turns;
  final String seed;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = Offset(size.width / 2, size.height / 2);
    final r = math.min(size.width, size.height) / 2;

    // Body: near-black with a faint warm cast so it does not look like a hole.
    canvas.drawCircle(centre, r, Paint()..color = const Color(0xFF0C0C0E));

    // Dense grooves. Two alternating tones at slightly different widths read as
    // the fine spiral of a real record rather than a few drawn rings.
    final fine = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;
    final coarse = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1;

    final outer = r * 0.97;
    final inner = r * 0.36;
    const grooveCount = 42;
    for (var i = 0; i < grooveCount; i++) {
      final t = i / (grooveCount - 1);
      final rr = inner + (outer - inner) * t;
      // Alternate light/dark bands; the outermost ones catch more light.
      final brightness = 0.028 + t * 0.05;
      if (i.isEven) {
        coarse.color = Colors.white.withValues(alpha: brightness);
        canvas.drawCircle(centre, rr, coarse);
      } else {
        fine.color = Colors.white.withValues(alpha: brightness * 0.55);
        canvas.drawCircle(centre, rr, fine);
      }
    }

    // Glossy sweep: a rotating highlight makes the spin visible even on a dark
    // disc, the way a light source reflects off a turning record.
    canvas.save();
    canvas.translate(centre.dx, centre.dy);
    canvas.rotate(turns * 2 * math.pi);
    final sweep = Paint()
      ..shader = SweepGradient(
        colors: [
          Colors.white.withValues(alpha: 0.0),
          Colors.white.withValues(alpha: 0.14),
          Colors.white.withValues(alpha: 0.0),
          Colors.white.withValues(alpha: 0.07),
          Colors.white.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.12, 0.35, 0.62, 0.85],
      ).createShader(Rect.fromCircle(center: Offset.zero, radius: r));
    canvas.drawCircle(Offset.zero, r, sweep);
    canvas.restore();

    // Fixed specular band across the upper left, independent of rotation so the
    // record keeps a consistent light direction.
    canvas.drawCircle(
      centre,
      r,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: 0.09),
            Colors.transparent,
            Colors.transparent,
            Colors.white.withValues(alpha: 0.035),
          ],
          stops: const [0.0, 0.35, 0.7, 1.0],
        ).createShader(Rect.fromCircle(center: centre, radius: r)),
    );

    // Centre label with a printed ring.
    canvas.drawCircle(centre, r * 0.33, Paint()..color = label);
    canvas.drawCircle(
      centre,
      r * 0.33,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.black.withValues(alpha: 0.28),
    );
    canvas.drawCircle(
      centre,
      r * 0.28,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7
        ..color = Colors.black.withValues(alpha: 0.18),
    );

    // Spindle hole.
    canvas.drawCircle(centre, r * 0.045, Paint()..color = const Color(0xFF08080A));
    canvas.drawCircle(
      centre,
      r * 0.045,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9
        ..color = Colors.white.withValues(alpha: 0.16),
    );
  }

  @override
  bool shouldRepaint(covariant _VinylPainter old) =>
      old.label != label || old.turns != turns || old.seed != seed;
}
