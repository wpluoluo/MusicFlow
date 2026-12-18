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
          // Update prompt floats just above the player bar (or the bottom edge
          // when nothing is playing) on every section.
          Positioned(
            left: 10,
            right: 10,
            bottom: hasTrack
                ? barInset + media.padding.bottom + 8
                : media.padding.bottom + 12,
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: landscape ? 560 : double.infinity,
                ),
                child: const MobileUpdateBanner(),
              ),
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
      width: 152,
      padding: const EdgeInsets.fromLTRB(10, 10, 6, 10),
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

    // Selected uses the accent as a full gradient with white content; unselected
    // stays a quiet translucent surface. The difference has to be obvious at a
    // glance because it is also the only indicator of the current section.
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
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: on
                ? LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      scheme.primary,
                      Color.lerp(scheme.primary, Colors.white, 0.30)!,
                    ],
                  )
                : null,
            color: on ? null : scheme.onSurface.withValues(alpha: 0.055),
            border: Border.all(
              color: on
                  ? Colors.white.withValues(alpha: 0.22)
                  : scheme.onSurface.withValues(alpha: 0.07),
            ),
            boxShadow: on
                ? [
                    BoxShadow(
                      color: scheme.primary.withValues(alpha: 0.35),
                      blurRadius: 16,
                      offset: const Offset(0, 5),
                    ),
                  ]
                : null,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // Badge keeps the glyph optically centred regardless of icon shape.
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: on
                      ? Colors.white.withValues(alpha: 0.22)
                      : scheme.onSurface.withValues(alpha: 0.08),
                ),
                child: Icon(
                  widget.icon,
                  size: 21,
                  color: on
                      ? Colors.white
                      : scheme.onSurface.withValues(alpha: 0.70),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.1,
                  fontWeight: FontWeight.w600,
                  color: on
                      ? Colors.white
                      : scheme.onSurface.withValues(alpha: 0.66),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
