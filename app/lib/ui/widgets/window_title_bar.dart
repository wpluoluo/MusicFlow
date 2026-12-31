import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import 'package:provider/provider.dart';

import '../../core/player_controller.dart';
import 'app_logo.dart';
import 'update_banner.dart';

/// Custom title bar for the frameless desktop window.
///
/// Replaces the stock grey Windows chrome: it is draggable, blends into the
/// app's own surface, and hosts the window controls in the app's accent colour
/// instead of the system blue.
class WindowTitleBar extends StatelessWidget {
  const WindowTitleBar({super.key, this.title = 'MusicFlow'});

  final String title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    String effectiveTitle = title;
    if (title == 'MusicFlow') {
      try {
        final song = context.watch<PlayerController>().currentSong;
        if (song != null && song.name.isNotEmpty) {
          effectiveTitle = song.artist.isNotEmpty
              ? '${song.name} - ${song.artist}'
              : song.name;
        }
      } catch (_) {}
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) => windowManager.startDragging(),
      onDoubleTap: () async {
        if (await windowManager.isMaximized()) {
          await windowManager.unmaximize();
        } else {
          await windowManager.maximize();
        }
      },
      child: SizedBox(
        height: 38,
        child: Row(
          children: [
            const SizedBox(width: 14),
            const AppLogo(size: 16, radius: 4),
            const SizedBox(width: 8),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Text(
                  effectiveTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    letterSpacing: 0.3,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface.withValues(alpha: 0.32),
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
            ),
            // Downloaded updates are offered here, in chrome that stays
            // visible on every page, instead of a modal at startup.
            const DesktopUpdatePill(),
            _Btn(
              icon: Icons.remove_rounded,
              scheme: scheme,
              onTap: () => windowManager.minimize(),
            ),
            _Btn(
              icon: Icons.crop_square_rounded,
              scheme: scheme,
              size: 15,
              onTap: () async {
                if (await windowManager.isMaximized()) {
                  await windowManager.unmaximize();
                } else {
                  await windowManager.maximize();
                }
              },
            ),
            _Btn(
              icon: Icons.close_rounded,
              scheme: scheme,
              danger: true,
              onTap: () => windowManager.close(),
            ),
            const SizedBox(width: 6),
          ],
        ),
      ),
    );
  }
}

class _Btn extends StatefulWidget {
  const _Btn({
    required this.icon,
    required this.scheme,
    required this.onTap,
    this.size = 16,
    this.danger = false,
  });

  final IconData icon;
  final ColorScheme scheme;
  final VoidCallback onTap;
  final double size;
  final bool danger;

  @override
  State<_Btn> createState() => _BtnState();
}

class _BtnState extends State<_Btn> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    final bg = _hover
        ? (widget.danger
            ? const Color(0xFFE5484D).withValues(alpha: 0.9)
            : scheme.onSurface.withValues(alpha: 0.1))
        : Colors.transparent;

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          width: 44,
          height: 32,
          alignment: Alignment.center,
          color: bg,
          child: Icon(
            widget.icon,
            size: widget.size,
            color: _hover && widget.danger
                ? Colors.white
                : scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
      ),
    );
  }
}
