import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme_store.dart';
import '../themes.dart';

class ThemeScreen extends StatelessWidget {
  const ThemeScreen({super.key, this.embedded = false});
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ThemeStore>();
    final p = store.palette;

    final body = ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          SwitchListTile(
            value: store.dynamicAccent,
            onChanged: store.setDynamicAccent,
            title: const Text('跟随封面变色', style: TextStyle(fontSize: 14.5)),
            subtitle: Text('播放时用专辑封面主色作为强调色',
                style: TextStyle(fontSize: 12, color: p.muted.withValues(alpha: 0.8))),
            secondary: const Icon(Icons.auto_awesome_rounded, size: 22),
          ),
          const Divider(height: 28),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: Text('配色方案',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: p.primary,
                    letterSpacing: 0.5)),
          ),
          for (final pal in appPalettes)
            _PaletteRow(
              palette: pal,
              selected: pal.id == store.paletteId,
              onTap: () => store.setPalette(pal.id),
            ),
        ],
      );

    if (embedded) return body;
    return Scaffold(appBar: AppBar(title: const Text('主题')), body: body);
  }
}

class _PaletteRow extends StatelessWidget {
  const _PaletteRow({
    required this.palette,
    required this.selected,
    required this.onTap,
  });

  final AppPalette palette;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
        child: Row(
          children: [
            // Live preview: the swatch uses the palette's own colours.
            Container(
              width: 62,
              height: 44,
              decoration: BoxDecoration(
                color: palette.background,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: selected
                      ? palette.primary
                      : palette.foreground.withValues(alpha: 0.12),
                  width: selected ? 2 : 1,
                ),
              ),
              child: Center(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _dot(palette.primary),
                    const SizedBox(width: 4),
                    _dot(palette.success),
                    const SizedBox(width: 4),
                    _dot(palette.warning),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(palette.name,
                      style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
                  const SizedBox(height: 2),
                  Text(palette.dark ? '深色' : '浅色',
                      style: TextStyle(
                          fontSize: 11.5,
                          color: Theme.of(context)
                              .colorScheme
                              .onSurface
                              .withValues(alpha: 0.4))),
                ],
              ),
            ),
            if (selected)
              Icon(Icons.check_circle_rounded,
                  size: 20, color: Theme.of(context).colorScheme.primary),
          ],
        ),
      ),
    );
  }

  Widget _dot(Color c) => Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(color: c, shape: BoxShape.circle),
      );
}
