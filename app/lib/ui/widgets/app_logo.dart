import 'package:flutter/material.dart';

/// Application logo.
///
/// The artwork lives in assets/logo.png; if the asset is unavailable (for
/// example in a stripped-down test build) it degrades to a drawn mark so the
/// header never shows an empty gap.
class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 26, this.radius = 7});

  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.asset(
        'assets/logo.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (context, _, __) => Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [scheme.primary, scheme.primary.withValues(alpha: 0.55)],
            ),
            borderRadius: BorderRadius.circular(radius),
          ),
          child: Icon(Icons.graphic_eq_rounded,
              size: size * 0.6, color: scheme.onPrimary),
        ),
      ),
    );
  }
}