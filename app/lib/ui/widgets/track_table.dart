import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/library_store.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../nav_actions.dart';
import '../responsive.dart';
import 'anchored_button.dart';
import 'artwork.dart';
import 'song_actions.dart';

/// Column-aligned track table, the layout desktop music libraries use.
///
/// Renders a fixed column header above a lazy `ListView.builder`, so thousands
/// of songs never build their rows all at once. Rows recognise the currently
/// playing track via `sameTrack` (so cross-source duplicates light up too), and
/// tapping the current row toggles pause/resume instead of restarting it.
class TrackTable extends StatefulWidget {
  const TrackTable({
    super.key,
    required this.songs,
    this.showAlbum = true,
    this.onRemove,
    this.scrollController,
  });

  final List<Song> songs;
  final bool showAlbum;
  final ValueChanged<Song>? onRemove;
  final ScrollController? scrollController;

  @override
  State<TrackTable> createState() => TrackTableState();
}

class TrackTableState extends State<TrackTable> {
  static const double rowExtent = 54;
  ScrollController? _internal;
  ScrollController get _scroll =>
      widget.scrollController ?? (_internal ??= ScrollController());

  @override
  void dispose() {
    _internal?.dispose();
    super.dispose();
  }

  /// Scrolls the row for [song] into view. Returns whether the song is present.
  bool scrollToSong(Song song, {bool animate = true}) {
    final idx = widget.songs.indexWhere((s) => s.sameTrack(song));
    if (idx < 0) return false;
    _scrollToIndex(idx, animate: animate);
    return true;
  }

  bool scrollToCurrentTrack(PlayerController player, {bool animate = true}) {
    final cur = player.currentSong;
    if (cur == null) return false;
    return scrollToSong(cur, animate: animate);
  }

  void _scrollToIndex(int idx, {required bool animate}) {
    void jump() {
      if (!mounted || !_scroll.hasClients) return;
      final max = _scroll.position.maxScrollExtent;
      final target = (idx * rowExtent - rowExtent * 2).clamp(0.0, max);
      if (animate) {
        _scroll.animateTo(target,
            duration: const Duration(milliseconds: 320), curve: Curves.easeOutCubic);
      } else {
        _scroll.jumpTo(target);
      }
    }

    if (_scroll.hasClients) {
      jump();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => jump());
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final player = context.watch<PlayerController>();
    final store = context.watch<LibraryStore>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _header(context, scheme),
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            itemExtent: rowExtent,
            padding: EdgeInsets.only(
                bottom: 16 + MediaQuery.paddingOf(context).bottom),
            itemCount: widget.songs.length,
            itemBuilder: (context, i) => _row(
                context, widget.songs[i], i, player, store, scheme),
          ),
        ),
      ],
    );
  }

  Widget _header(BuildContext context, ColorScheme scheme) {
    final compact = !isDesktopLayout(context);
    final style = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w600,
      color: scheme.onSurface.withValues(alpha: 0.48),
      decoration: TextDecoration.none,
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: scheme.onSurface.withValues(alpha: 0.08)),
        ),
      ),
      child: Row(
        children: [
          SizedBox(width: compact ? 24 : 34, child: Text('#', style: style)),
          const SizedBox(width: 6),
          Expanded(flex: 4, child: Text('歌曲', style: style)),
          if (widget.showAlbum && !compact)
            Expanded(flex: 3, child: Text('专辑', style: style)),
          if (!compact)
            SizedBox(width: 46, child: Center(child: Text('收藏', style: style))),
          SizedBox(width: compact ? 44 : 62, child: Text('时长', style: style)),
          if (!compact) const SizedBox(width: 70),
          const SizedBox(width: 28),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, Song song, int i, PlayerController player,
      LibraryStore store, ColorScheme scheme) {
    final compact = !isDesktopLayout(context);
    final isCurrent = player.currentSong?.sameTrack(song) ?? false;
    final liked = store.isLiked(song);
    final onRemove = widget.onRemove;

    void openMenuAt(Offset pos) {
      showSongActions(
        context,
        song,
        fromPointer: true,
        anchorRect: Rect.fromLTWH(pos.dx, pos.dy, 1, 1),
        onRemovedFromPlaylist:
            onRemove == null ? null : () => onRemove(song),
      );
    }

    return _HoverRow(
      highlighted: isCurrent,
      scheme: scheme,
      onSecondaryTapDown: (d) => openMenuAt(d.globalPosition),
      onLongPress: () {
        final box = context.findRenderObject() as RenderBox?;
        final rect = box != null && box.hasSize
            ? box.localToGlobal(Offset.zero) & box.size
            : Rect.zero;
        openMenuAt(Offset(rect.right - 32, rect.top + rect.height / 2));
      },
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
                      color: scheme.onSurface.withValues(alpha: 0.38),
                      decoration: TextDecoration.none,
                    ),
                  ),
          ),
          Artwork(
            url: song.cover,
            size: 38,
            radius: 6,
            seed: song.name,
            artist: song.artist,
            source: song.primarySource,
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
                if (song.artist.isNotEmpty)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: song.isLocal
                        ? null
                        : () => openArtistByName(context, song.artist),
                    child: MouseRegion(
                      cursor: song.isLocal
                          ? MouseCursor.defer
                          : SystemMouseCursors.click,
                      child: Text(song.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurface.withValues(alpha: 0.65),
                            decoration: TextDecoration.none,
                          )),
                    ),
                  )
                else
                  const SizedBox.shrink(),
              ],
            ),
          ),
          if (widget.showAlbum && !compact)
            Expanded(
              flex: 3,
              child: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: song.album.isEmpty || song.album == '—'
                    ? Text('—',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurface.withValues(alpha: 0.5),
                        ))
                    : GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: song.isLocal
                            ? null
                            : () => openAlbumByName(context,
                                albumName: song.album, artist: song.artist),
                        child: MouseRegion(
                          cursor: song.isLocal
                              ? MouseCursor.defer
                              : SystemMouseCursors.click,
                          child: Text(
                            song.album,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurface.withValues(alpha: 0.62),
                              decoration: TextDecoration.none,
                            ),
                          ),
                        ),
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
                    liked
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    size: 15,
                    color: liked
                        ? const Color(0xFFE5484D)
                        : scheme.onSurface.withValues(alpha: 0.38),
                  ),
                ),
              ),
            ),
          SizedBox(
            width: compact ? 44 : 62,
            child: Text(song.durationText,
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurface.withValues(alpha: 0.52),
                  decoration: TextDecoration.none,
                )),
          ),
          if (!compact) const SizedBox(width: 70),
          SizedBox(
            width: 28,
            child: AnchoredButton(
              onPressed: (rect) => showSongActions(
                context,
                song,
                anchorRect: rect,
                onRemovedFromPlaylist:
                    onRemove == null ? null : () => onRemove(song),
              ),
              child: Icon(Icons.more_horiz_rounded,
                  size: 16, color: scheme.onSurface.withValues(alpha: 0.45)),
            ),
          ),
        ],
      ),
      onTap: () {
        if (isCurrent) {
          player.toggle();
        } else {
          player.playSong(song, context: widget.songs);
        }
      },
    );
  }
}

class _HoverRow extends StatefulWidget {
  const _HoverRow({
    required this.child,
    required this.onTap,
    required this.scheme,
    this.highlighted = false,
    this.onSecondaryTapDown,
    this.onLongPress,
  });
  final Widget child;
  final VoidCallback onTap;
  final ColorScheme scheme;
  final bool highlighted;
  final ValueChanged<TapDownDetails>? onSecondaryTapDown;
  final VoidCallback? onLongPress;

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
        onSecondaryTapDown: widget.onSecondaryTapDown,
        onLongPress: widget.onLongPress,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          height: 54,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: widget.highlighted
                ? scheme.primary.withValues(alpha: 0.10)
                : _hover
                    ? scheme.onSurface.withValues(alpha: 0.05)
                    : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}
