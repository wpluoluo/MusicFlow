import 'package:flutter/material.dart';

import '../responsive.dart';

/// Responsive collection of cards.
///
/// On desktop everything is laid out at once in a wrapping grid: a horizontal
/// rail cannot be scrolled with a mouse wheel and dragging with a mouse is
/// awkward, so hiding items behind a sideways scroll is a dead end there.
/// On touch devices the same items stay in a swipeable horizontal rail.
class AdaptiveCardRow extends StatelessWidget {
  const AdaptiveCardRow({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    required this.cardWidth,
    required this.cardHeight,
    this.spacing = 12,
    this.runSpacing = 16,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
    this.maxItems,
  });

  final int itemCount;
  final Widget Function(BuildContext context, int index) itemBuilder;
  final double cardWidth;
  final double cardHeight;
  final double spacing;
  final double runSpacing;
  final EdgeInsets padding;

  /// Optional cap on how many items to show.
  final int? maxItems;

  @override
  Widget build(BuildContext context) {
    final count =
        maxItems == null ? itemCount : itemCount.clamp(0, maxItems!);

    if (!isDesktopLayout(context)) {
      // Touch devices keep the horizontal rail.
      return SizedBox(
        height: cardHeight,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: padding,
          itemCount: count,
          separatorBuilder: (_, __) => SizedBox(width: spacing),
          itemBuilder: (context, i) => SizedBox(
            width: cardWidth,
            child: itemBuilder(context, i),
          ),
        ),
      );
    }

    // Desktop: wrap so every item is reachable without a sideways gesture.
    return Padding(
      padding: padding,
      child: Wrap(
        spacing: spacing,
        runSpacing: runSpacing,
        children: [
          for (var i = 0; i < count; i++)
            SizedBox(
              width: cardWidth,
              height: cardHeight,
              child: itemBuilder(context, i),
            ),
        ],
      ),
    );
  }
}