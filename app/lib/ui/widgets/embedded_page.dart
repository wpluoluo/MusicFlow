import 'package:flutter/material.dart';

/// Chrome for a page shown inside the desktop content pane.
///
/// Unlike a pushed route it has no Scaffold of its own: the shell already owns
/// the window, the sidebar and the transport bar. It only draws a breadcrumb row
/// with a back affordance so drilling down is reversible.
class EmbeddedPage extends StatelessWidget {
  const EmbeddedPage({
    super.key,
    required this.title,
    required this.child,
    this.onBack,
  });

  final String title;
  final Widget child;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 14, 20, 6),
          child: Row(
            children: [
              if (onBack != null)
                IconButton(
                  onPressed: onBack,
                  icon: const Icon(Icons.arrow_back_rounded, size: 19),
                  tooltip: '返回',
                  color: scheme.onSurface.withValues(alpha: 0.7),
                )
              else
                const SizedBox(width: 10),
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(child: child),
      ],
    );
  }
}
