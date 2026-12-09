import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/library_store.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../responsive.dart';
import 'anchored_button.dart';
import 'artwork.dart';
import 'song_actions.dart';

/// Column-aligned track table, the layout desktop music libraries use.
///
/// A plain list of rows wastes horizontal space on a wide window; a table puts
/// album, length, size and format in stable columns so the eye can scan one
/// field at a time.
class TrackTable extends StatelessWidget {
  const TrackTable({
    super.key,
    required this.songs,
    this.showAlbum = true,
    this.onRemove,
  });

  final List<Song> songs;
  final bool showAlbum;
  final ValueChanged<Song>? onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final player = context.watch<PlayerController>();
    final store = context.watch<LibraryStore>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _header(context, scheme),
        for (var i = 0; i < songs.length; i++)
          _row(context, songs[i], i, player, store, scheme),
      ],
    );
  }

  Widget _header(BuildContext context, ColorScheme scheme) {
    final compact = !isDesktopLayout(context);
    final style = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w600,
      color: scheme.onSurface.withValues(alpha: 0.38),
      decoration: TextDecoration.none,
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: scheme.onSurface.withValues(alpha: 0.06)),
        ),
      ),
      child: Row(
        children: [
          SizedBox(width: compact ? 24 : 34, child: Text('#', style: style)),
          SizedBox(width: compact ? 6 : 52),
          Expanded(flex: 4, child: Text('歌曲', style: style)),
          if (showAlbum && !compact)
            Expanded(flex: 3, child: Text('专辑', style: style)),
          if (!compact)
            SizedBox(width: 46, child: Center(child: Text('收藏', style: style))),
          SizedBox(width: compact ? 44 : 62, child: Text('时长', style: style)),
          if (!compact) ...[
            SizedBox(width: 70, child: Text('大小', style: style)),
            SizedBox(width: 54, child: Text('格式', style: style)),
          ],
          SizedBox(width: compact ? 24 : 28),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, Song song, int i, PlayerController player,
      LibraryStore store, ColorScheme scheme) {
    final compact = !isDesktopLayout(context);
    final isCurrent = player.currentSong?.key == song.key;
    final liked = store.isLiked(song);

    return _HoverRow(
      highlighted: isCurrent,
      scheme: scheme,
      child: Row(
        children: [
          SizedBox(
            width: compact ? 24 : 34,
            child: isCurrent
                ? Icon(Icons.graphic_eq_rounded, size: 15, color: scheme.primary)
                : Text(
                    (i + 1).toString().padLeft(2, '0'),
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurface.withValues(alpha: 0.32),
                      decoration: TextDecoration.none,
                    ),
                  ),
          ),
          SizedBox(width: compact ? 4 : 6),
          Artwork(
            url: song.cover,
            size: 38,
            radius: 6,
            seed: song.name,
            artist: song.artist,
            source: song.sources.first,
            playing: isCurrent && player.playing,
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(song.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: isCurrent ? scheme.primary : scheme.onSurface,
                      decoration: TextDecoration.none,
                    )),
                const SizedBox(height: 2),
                Text(song.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: scheme.onSurface.withValues(alpha: 0.48),
                      decoration: TextDecoration.none,
                    )),
              ],
            ),
          ),
          if (showAlbum && !compact)
            Expanded(
              flex: 3,
              child: Text(
                song.album.isEmpty ? '—' : song.album,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurface.withValues(alpha: 0.45),
                  decoration: TextDecoration.none,
                ),
              ),
            ),
          if (!compact)
            SizedBox(
            width: 46,
            child: Center(
              child: InkResponse(
                onTap: () => store.toggleLike(song),
                radius: 15,
                child: Icon(
                  liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                  size: 15,
                  color: liked
                      ? const Color(0xFFE5484D)
                      : scheme.onSurface.withValues(alpha: 0.32),
                ),
              ),
            ),
          ),
          SizedBox(
            width: compact ? 44 : 62,
            child: Text(song.durationText,
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurface.withValues(alpha: 0.45),
                  decoration: TextDecoration.none,
                )),
          ),
          if (!compact) ...[
            const SizedBox(width: 70),
            SizedBox(
              width: 54,
              child: Text(song.sources.first,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: scheme.onSurface.withValues(alpha: 0.38),
                    decoration: TextDecoration.none,
                  )),
            ),
          ],
          SizedBox(
            width: 28,
            child: AnchoredButton(
              onPressed: (rect) => showSongActions(
                context,
                song,
                anchorRect: rect,
                onRemovedFromPlaylist:
                    onRemove == null ? null : () => onRemove!(song),
              ),
              child: Icon(Icons.more_horiz_rounded,
                  size: 16, color: scheme.onSurface.withValues(alpha: 0.3)),
            ),
          ),
        ],
      ),
      onTap: () => player.playSong(song, context: songs),
    );
  }
}

class _HoverRow extends StatefulWidget {
  const _HoverRow({
    required this.child,
    required this.onTap,
    required this.scheme,
    this.highlighted = false,
  });
  final Widget child;
  final VoidCallback onTap;
  final ColorScheme scheme;
  final bool highlighted;

  @override
  State<_HoverRow> createState() => _HoverRowState();
}

class _HoverRowState extends State<_HoverRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: widget.highlighted
                ? scheme.primary.withValues(alpha: 0.09)
                : _hover
                    ? scheme.onSurface.withValues(alpha: 0.045)
                    : Colors.transparent,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}