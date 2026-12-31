import 'package:flutter/material.dart';

/// One clickable breadcrumb segment above an embedded desktop page.
class BreadcrumbItem {
  const BreadcrumbItem(this.label, {this.onTap});
  final String label;
  final VoidCallback? onTap;
}

/// Chrome for a page shown inside the desktop content pane.
///
/// Unlike a pushed route it has no Scaffold of its own: the shell already owns
/// the window, the sidebar and the transport bar. It draws back/forward buttons
/// and an optional clickable breadcrumb trail so any ancestor can be reached.
class EmbeddedPage extends StatelessWidget {
  const EmbeddedPage({
    super.key,
    required this.title,
    required this.child,
    this.onBack,
    this.onForward,
    this.breadcrumbs,
    this.actions,
  });

  final String title;
  final Widget child;
  final VoidCallback? onBack;
  final VoidCallback? onForward;
  final List<BreadcrumbItem>? breadcrumbs;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final crumbs = breadcrumbs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 16, 6),
          child: Row(
            children: [
              if (crumbs != null) ...[
                IconButton(
                  onPressed: onBack,
                  icon: const Icon(Icons.arrow_back_rounded, size: 19),
                  tooltip: '后退',
                ),
                IconButton(
                  onPressed: onForward,
                  icon: const Icon(Icons.arrow_forward_rounded, size: 19),
                  tooltip: '前进',
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < crumbs.length; i++) ...[
                          if (i > 0)
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 4),
                              child: Icon(Icons.chevron_right_rounded,
                                  size: 16,
                                  color: scheme.onSurface
                                      .withValues(alpha: 0.3)),
                            ),
                          if (crumbs[i].onTap != null)
                            InkWell(
                              onTap: crumbs[i].onTap,
                              borderRadius: BorderRadius.circular(6),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 4),
                                child: Text(
                                  crumbs[i].label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w500,
                                    color: scheme.onSurface
                                        .withValues(alpha: 0.6),
                                  ),
                                ),
                              ),
                            )
                          else
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 4),
                              child: Text(
                                crumbs[i].label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface,
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ] else ...[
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
              if (actions != null) ...actions!,
            ],
          ),
        ),
        Expanded(child: child),
      ],
    );
  }
}
