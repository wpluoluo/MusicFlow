import 'artwork.dart';
import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../nav_actions.dart';
import 'song_actions.dart';

class SongTile extends StatefulWidget {
  const SongTile({
    super.key,
    required this.song,
    this.onTap,
    this.onAdd,
    this.onShowActions,
    this.onLongPress,
    this.highlighted = false,
    this.index,
    this.trailing,
    this.showCover = true,
  });

  final Song song;
  final VoidCallback? onTap;
  final VoidCallback? onAdd;

  /// Invoked with the button's global rect so the caller can anchor a menu
  /// next to it. Preferred over [onAdd], which cannot know where it was tapped.
  final void Function(Rect anchorRect)? onShowActions;
  final VoidCallback? onLongPress;
  final bool highlighted;
  final int? index;
  final Widget? trailing;
  final bool showCover;

  @override
  State<SongTile> createState() => _SongTileState();
}

class _SongTileState extends State<SongTile> {
  bool _down = false;

  void _setDown(bool v) {
    if (_down != v && mounted) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final song = widget.song;
    final scheme = Theme.of(context).colorScheme;
    final primary = scheme.primary;
    final onTap = widget.onTap;
    final onLongPress = widget.onLongPress;
    final onShowActions = widget.onShowActions;
    final onAdd = widget.onAdd;
    final trailing = widget.trailing;
    final showCover = widget.showCover;
    final highlighted = widget.highlighted;
    final index = widget.index;

    void defaultActions(Offset? pos) {
      if (widget.onShowActions != null) {
        if (pos != null) {
          showSongActions(context, song,
              fromPointer: true,
              anchorRect: Rect.fromLTWH(pos.dx, pos.dy, 1, 1));
          return;
        }
        final box = context.findRenderObject() as RenderBox?;
        final rect = box != null && box.hasSize
            ? box.localToGlobal(Offset.zero) & box.size
            : Rect.zero;
        widget.onShowActions!(
            Rect.fromLTWH(rect.right - 48, rect.top + rect.height / 2, 24, 24));
      } else {
        showSongActions(context, song,
            fromPointer: true,
            anchorRect: Rect.fromLTWH(pos?.dx ?? 120, pos?.dy ?? 120, 1, 1));
      }
    }

    return Material(
      color: Colors.transparent,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapDown: (d) => defaultActions(d.globalPosition),
        child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress ??
            (widget.onShowActions != null || onTap != null
                ? () => defaultActions(null)
                : null),
        borderRadius: BorderRadius.circular(12),
        onTapDown: (_) => _setDown(true),
        onTapCancel: () => _setDown(false),
        onTapUp: (_) => _setDown(false),
        child: AnimatedScale(
          scale: _down ? 0.985 : 1.0,
          duration: const Duration(milliseconds: 110),
          curve: Curves.easeOut,
          child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Row(
            children: [
              if (index != null) ...[
                SizedBox(
                  width: 26,
                  child: Text(
                    '$index',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: highlighted
                          ? primary
                          : scheme.onSurface.withValues(alpha: 0.35),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              if (showCover) ...[
                _cover(primary, scheme),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      song.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: highlighted ? primary : null,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Flexible(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: song.isLocal || song.artist.isEmpty
                                ? null
                                : () => openArtistByName(context, song.artist),
                            child: MouseRegion(
                              cursor: song.isLocal
                                  ? MouseCursor.defer
                                  : SystemMouseCursors.click,
                              child: Text(
                                song.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: scheme.onSurface.withValues(alpha: 0.65),
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (song.isVip) ...[
                          const SizedBox(width: 6),
                          _badge('VIP', const Color(0xFFE5A00D)),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              if (trailing != null)
                trailing
              else if (onShowActions != null)
                _AnchoredActionButton(
                  onPressed: onShowActions,
                  color: scheme.onSurface.withValues(alpha: 0.45),
                )
              else if (onAdd != null)
                IconButton(
                  onPressed: onAdd,
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.more_horiz_rounded,
                      size: 20, color: scheme.onSurface.withValues(alpha: 0.45)),
                )
              else
                Text(
                  song.durationText,
                  style: TextStyle(
                      fontSize: 12, color: scheme.onSurface.withValues(alpha: 0.35)),
                ),
            ],
          ),
          ),
        ),
        ),
      ),
    );
  }

  Widget _cover(Color primary, ColorScheme scheme) {
    return Artwork(
      url: widget.song.cover,
      size: 48,
      radius: 10,
      seed: widget.song.name,
      artist: widget.song.artist,
      source: widget.song.primarySource,
    );
  }

  Widget _badge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(text,
          style: TextStyle(fontSize: 9.5, color: color, fontWeight: FontWeight.w700)),
    );
  }
}

/// Action button that reports its own global rect on tap.
///
/// Using a GlobalKey is the only reliable way to know where the button sits:
/// a Builder's context resolves to the enclosing render object, which for a
/// row child is the whole row, and that put menus in odd places.
class _AnchoredActionButton extends StatelessWidget {
  const _AnchoredActionButton({required this.onPressed, required this.color});

  final void Function(Rect anchorRect) onPressed;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Builder(
      builder: (ctx) => IconButton(
        visualDensity: VisualDensity.compact,
        icon: Icon(Icons.more_horiz_rounded, size: 20, color: color),
        onPressed: () {
          final box = ctx.findRenderObject() as RenderBox?;
          Rect rect;
          if (box != null && box.hasSize) {
            rect = box.localToGlobal(Offset.zero) & box.size;
          } else {
            final size = MediaQuery.sizeOf(context);
            rect = Rect.fromLTWH(size.width - 60, 120, 24, 24);
          }
          onPressed(rect);
        },
      ),
    );
  }
}
