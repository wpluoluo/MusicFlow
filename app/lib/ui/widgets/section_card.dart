import 'package:flutter/material.dart';

/// Unified grouped card for settings and management pages: 16px radius, hairline
/// border, 32x32 tinted icon badge per row, indented separators and consistent
/// row density that read cleanly on both Catppuccin Latte and dark palettes.
class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.children,
    this.padding,
    this.separatorIndent = 60,
  });

  final List<Widget> children;
  final EdgeInsetsGeometry? padding;
  final double separatorIndent;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        items.add(Divider(
          height: 1,
          indent: separatorIndent,
          endIndent: 14,
          color: scheme.onSurface.withValues(alpha: 0.07),
        ));
      }
      items.add(children[i]);
    }
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.42),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.onSurface.withValues(alpha: 0.08)),
      ),
      child: Padding(
        padding: padding ?? const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: items,
        ),
      ),
    );
  }
}

/// Section heading above a [SectionCard].
class SectionGroupTitle extends StatelessWidget {
  const SectionGroupTitle(this.title, {super.key, this.subtitle, this.trailing});

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Row(
        children: [
          Text(title,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: scheme.primary,
                letterSpacing: 0.4,
              )),
          if (subtitle != null) ...[
            const SizedBox(width: 10),
            Expanded(
              child: Text(subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurface.withValues(alpha: 0.52),
                  )),
            )
          ] else
            const Spacer(),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

Widget sectionIconBadge(IconData icon, Color color) {
  return Container(
    width: 32,
    height: 32,
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.13),
      borderRadius: BorderRadius.circular(9),
    ),
    child: Icon(icon, size: 18, color: color),
  );
}

/// Standard row for a [SectionCard].
ListTile sectionCardTile({
  required BuildContext context,
  required IconData icon,
  required String title,
  String? subtitle,
  Color? color,
  Widget? trailing,
  VoidCallback? onTap,
  Key? tileKey,
}) {
  final scheme = Theme.of(context).colorScheme;
  final tint = color ?? scheme.primary;
  return ListTile(
    key: tileKey,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
    minLeadingWidth: 32,
    leading: sectionIconBadge(icon, tint),
    title: Text(title,
        style: TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w500,
            color: scheme.onSurface)),
    subtitle: subtitle == null
        ? null
        : Text(subtitle,
            style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: scheme.onSurface.withValues(alpha: 0.62))),
    trailing: trailing ??
        (onTap != null
            ? Icon(Icons.chevron_right_rounded,
                size: 20, color: scheme.onSurface.withValues(alpha: 0.4))
            : null),
    onTap: onTap,
  );
}
