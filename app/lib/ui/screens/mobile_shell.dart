import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/player_controller.dart';
import '../widgets/mobile_player_bar.dart';
import '../widgets/update_banner.dart';
import 'discover_screen.dart';
import 'library_screen.dart';
import 'rank_screen.dart';

/// Mobile shell.
///
/// Portrait uses a bottom navigation bar (发现 / 排行 / 我的) with the mini
/// player bar floating right above it. Landscape keeps the left thumb-card rail
/// (发现 / 排行 / 我的音乐) so the bottom stays free on short screens.
class MobileShell extends StatefulWidget {
  const MobileShell({super.key});

  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell> {
  static const double _portraitNavHeight = 62;

  int _section = 0;

  static const _entries = <({IconData icon, IconData selectedIcon, String label})>[
    (icon: Icons.explore_outlined, selectedIcon: Icons.explore_rounded, label: '发现'),
    (icon: Icons.leaderboard_outlined, selectedIcon: Icons.leaderboard_rounded, label: '排行'),
    (icon: Icons.library_music_outlined, selectedIcon: Icons.library_music_rounded, label: '我的'),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final player = context.watch<PlayerController>();
    final hasTrack = player.currentSong != null;
    final media = MediaQuery.of(context);
    final landscape = media.size.width > media.size.height;
    final navExtent =
        landscape ? 0.0 : (_portraitNavHeight + media.padding.bottom);
    final playerBarExtent = hasTrack ? (landscape ? 74.0 : 98.0) : 0.0;
    final contentBottomInset = navExtent + playerBarExtent;

    final content = switch (_section) {
      1 => const RankScreen(),
      2 => const LibraryScreen(),
      _ => const DiscoverScreen(),
    };

    return Scaffold(
      body: Stack(
        children: [
          Positioned(
            top: -130,
            left: -70,
            right: -70,
            child: IgnorePointer(
              child: Container(
                height: 280,
                decoration: BoxDecoration(
                  gradient: RadialGradient(colors: [
                    scheme.primary.withValues(alpha: 0.14),
                    scheme.primary.withValues(alpha: 0),
                  ]),
                ),
              ),
            ),
          ),
          SafeArea(
            bottom: false,
            child: Padding(
              padding: EdgeInsets.only(bottom: contentBottomInset),
              child: landscape
                  ? Row(
                      children: [
                        _landscapeRail(scheme),
                        const SizedBox(width: 4),
                        Expanded(child: content),
                      ],
                    )
                  : content,
            ),
          ),
          if (!landscape)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _PortraitBottomBar(
                entries: _entries,
                selected: _section,
                bottomPadding: media.padding.bottom,
                height: _portraitNavHeight,
                onSelect: (i) => setState(() => _section = i),
              ),
            ),
          Positioned(
            left: 10,
            right: 10,
            bottom: contentBottomInset + media.padding.bottom * (landscape ? 1 : 0) + (hasTrack || !landscape ? 8 : 12),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: landscape ? 560 : double.infinity,
                ),
                child: const MobileUpdateBanner(),
              ),
            ),
          ),
          if (hasTrack)
            Positioned(
              left: 0,
              right: 0,
              bottom: landscape ? 0 : navExtent,
              child: SafeArea(
                top: false,
                bottom: landscape,
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: landscape ? 560 : double.infinity,
                    ),
                    child: MobilePlayerBar(compact: landscape),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _landscapeRail(ColorScheme scheme) {
    return Container(
      width: 152,
      padding: const EdgeInsets.fromLTRB(10, 10, 6, 10),
      child: Column(
        children: [
          for (var i = 0; i < _entries.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _RailCard(
              icon: _entries[i].selectedIcon,
              label: i == 2 ? '我的音乐' : _entries[i].label,
              selected: _section == i,
              onTap: () => setState(() => _section = i),
            ),
          ],
        ],
      ),
    );
  }
}

class _PortraitBottomBar extends StatelessWidget {
  const _PortraitBottomBar({
    required this.entries,
    required this.selected,
    required this.bottomPadding,
    required this.height,
    required this.onSelect,
  });

  final List<({IconData icon, IconData selectedIcon, String label})> entries;
  final int selected;
  final double bottomPadding;
  final double height;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      key: const Key('mobile_bottom_nav_bar'),
      color: scheme.surface.withValues(alpha: 0.97),
      child: Container(
        height: height + bottomPadding,
        padding: EdgeInsets.only(bottom: bottomPadding),
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: scheme.onSurface.withValues(alpha: 0.08)),
          ),
        ),
        child: Row(
          children: [
            for (var i = 0; i < entries.length; i++)
              Expanded(
                child: InkWell(
                  key: Key('mobile_nav_${entries[i].label}'),
                  onTap: () => onSelect(i),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        selected == i
                            ? entries[i].selectedIcon
                            : entries[i].icon,
                        size: 22,
                        color: selected == i
                            ? scheme.primary
                            : scheme.onSurface.withValues(alpha: 0.56),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        entries[i].label,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.1,
                          fontWeight: selected == i
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: selected == i
                              ? scheme.primary
                              : scheme.onSurface.withValues(alpha: 0.62),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One navigation card in the landscape rail.
class _RailCard extends StatefulWidget {
  const _RailCard({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_RailCard> createState() => _RailCardState();
}

class _RailCardState extends State<_RailCard> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final on = widget.selected;
    final onPrimary = scheme.onPrimary;

    return GestureDetector(
      onTapDown: (_) => setState(() => _down = true),
      onTapUp: (_) => setState(() => _down = false),
      onTapCancel: () => setState(() => _down = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _down ? 0.96 : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: on
                ? LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      scheme.primary,
                      Color.lerp(scheme.primary, onPrimary, 0.18)!,
                    ],
                  )
                : null,
            color: on ? null : scheme.onSurface.withValues(alpha: 0.055),
            border: Border.all(
              color: on
                  ? scheme.primary.withValues(alpha: 0.4)
                  : scheme.onSurface.withValues(alpha: 0.07),
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: on
                      ? onPrimary.withValues(alpha: 0.22)
                      : scheme.onSurface.withValues(alpha: 0.08),
                ),
                child: Icon(
                  widget.icon,
                  size: 21,
                  color: on
                      ? onPrimary
                      : scheme.onSurface.withValues(alpha: 0.72),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.1,
                  fontWeight: FontWeight.w600,
                  color: on
                      ? onPrimary
                      : scheme.onSurface.withValues(alpha: 0.68),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
