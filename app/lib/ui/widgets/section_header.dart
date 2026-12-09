import 'package:flutter/material.dart';

class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.onMore,
    this.moreLabel = '更多',
    this.onRefresh,
    this.refreshLabel = '换一批',
  });

  final String title;
  final String? subtitle;
  final VoidCallback? onMore;
  final String moreLabel;

  /// Optional "refresh this section" action, shown before the more link.
  final VoidCallback? onRefresh;
  final String refreshLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 22, 12, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: -0.3)),
          if (subtitle != null) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: scheme.onSurface.withValues(alpha: 0.35))),
            ),
          ],
          const Spacer(),
          if (onRefresh != null)
            TextButton.icon(
              onPressed: onRefresh,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                foregroundColor: scheme.onSurface.withValues(alpha: 0.55),
              ),
              icon: const Icon(Icons.refresh_rounded, size: 15),
              label: Text(refreshLabel,
                  style: const TextStyle(fontSize: 12.5)),
            ),
          if (onMore != null)
            TextButton(
              onPressed: onMore,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                foregroundColor: scheme.onSurface.withValues(alpha: 0.55),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(moreLabel, style: const TextStyle(fontSize: 12.5)),
                  const Icon(Icons.chevron_right_rounded, size: 16),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
