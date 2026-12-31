import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme_store.dart';
import '../widgets/section_card.dart';
import '../themes.dart';

class ThemeScreen extends StatelessWidget {
  const ThemeScreen({super.key, this.embedded = false});
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ThemeStore>();
    final scheme = Theme.of(context).colorScheme;

    final body = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            SectionGroupTitle('外观偏好',
                subtitle: '配色会立即应用到所有页面'),
            SectionCard(
              children: [
                sectionCardTile(
                  context: context,
                  icon: Icons.auto_awesome_rounded,
                  title: '跟随封面变色',
                  subtitle: '播放时用专辑封面主色作为强调色',
                  color: scheme.primary,
                  onTap: () => store.setDynamicAccent(!store.dynamicAccent),
                  trailing: Switch(
                    value: store.dynamicAccent,
                    onChanged: store.setDynamicAccent,
                  ),
                ),
              ],
            ),
            SectionGroupTitle('配色方案',
                subtitle: '共 ${appPalettes.length} 套深浅主题'),
            SectionCard(
              padding: const EdgeInsets.symmetric(vertical: 6),
              children: [
                for (var i = 0; i < appPalettes.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      indent: 98,
                      endIndent: 16,
                      color: scheme.onSurface.withValues(alpha: 0.06),
                    ),
                  _PaletteRow(
                    palette: appPalettes[i],
                    selected: appPalettes[i].id == store.paletteId,
                    onTap: () => store.setPalette(appPalettes[i].id),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );

    if (embedded) return body;
    return Scaffold(appBar: AppBar(title: const Text('主题配色')), body: body);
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
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 66,
              height: 44,
              decoration: BoxDecoration(
                color: palette.background,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: selected
                      ? palette.primary
                      : scheme.onSurface.withValues(alpha: 0.14),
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
                          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                          color: scheme.onSurface)),
                  const SizedBox(height: 3),
                  Text(palette.dark ? '深色模式 · 适合夜间' : '浅色模式 · 明亮清爽',
                      style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurface.withValues(alpha: 0.62))),
                ],
              ),
            ),
            if (selected)
              Icon(Icons.check_circle_rounded, size: 21, color: scheme.primary),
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
