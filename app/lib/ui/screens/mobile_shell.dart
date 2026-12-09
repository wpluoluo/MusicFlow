import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/player_controller.dart';
import '../widgets/mobile_player_bar.dart';
import 'discover_screen.dart';
import 'library_screen.dart';
import 'rank_screen.dart';

/// Mobile shell.
///
/// Portrait has no tab bar: the bottom belongs to the player, and navigation
/// lives in the home page header and its entry cards. Tabs cost 52px of
/// permanent height to reach things that were already one tap away.
///
/// Landscape gets a different shape again. There the screen is wide and short,
/// so a bottom bar would eat a fifth of the height, and simply showing the
/// desktop sidebar would hand a touch user mouse-sized rows. Instead the left
/// edge becomes a column of large cards — thumb-sized, one clear tap each —
/// and the content sits to their right.
class MobileShell extends StatefulWidget {
  const MobileShell({super.key});

  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell> {
  int _section = 0;

  static const _entries = <({IconData icon, String label})>[
    (icon: Icons.explore_rounded, label: '发现'),
    (icon: Icons.leaderboard_rounded, label: '排行'),
    (icon: Icons.library_music_rounded, label: '我的'),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final player = context.watch<PlayerController>();
    final hasTrack = player.currentSong != null;
    final media = MediaQuery.of(context);
    final landscape = media.size.width > media.size.height;
    final barInset = hasTrack ? (landscape ? 74.0 : 96.0) : 0.0;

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
                    scheme.primary.withValues(alpha: 0.16),
                    scheme.primary.withValues(alpha: 0),
                  ]),
                ),
              ),
            ),
          ),
          SafeArea(
            bottom: false,
            child: Padding(
              padding: EdgeInsets.only(bottom: barInset),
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
          // Floating, not docked: the page stays visible behind and around it.
          if (hasTrack)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                // Capped and centred in landscape: a bar spanning 800px reads as
                // a band across the screen, not as something floating over it.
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

  /// The landscape navigation: a column of touch cards on the left edge.
  ///
  /// Deliberately not the desktop sidebar. That one is a list of text rows sized
  /// for a mouse; here each entry is a card with a glyph, large enough to hit
  /// with a thumb, and the selected one is filled so the current location is
  /// obvious at a glance.
  Widget _landscapeRail(ColorScheme scheme) {
    return Container(
      width: 118,
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      child: Column(
        children: [
          for (var i = 0; i < _entries.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _RailCard(
              icon: _entries[i].icon,
              label: _entries[i].label,
              selected: _section == i,
              onTap: () => setState(() => _section = i),
            ),
          ],
        ],
      ),
    );
  }
}

/// One navigation card in the landscape rail.
class _RailCard extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        height: 78,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          gradient: selected
              ? LinearGradient(colors: [
                  scheme.primary.withValues(alpha: 0.95),
                  Color.lerp(scheme.primary, Colors.white, 0.25)!,
                ])
              : null,
          color: selected ? null : scheme.onSurface.withValues(alpha: 0.05),
          border: Border.all(
            color: selected
                ? Colors.white.withValues(alpha: 0.18)
                : scheme.onSurface.withValues(alpha: 0.07),
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon,
                size: 26,
                color: selected
                    ? Colors.white
                    : scheme.onSurface.withValues(alpha: 0.62)),
            const SizedBox(height: 6),
            Text(label,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: selected
                        ? Colors.white
                        : scheme.onSurface.withValues(alpha: 0.55))),
          ],
        ),
      ),
    );
  }
}
