import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/library_store.dart';
import '../../core/models.dart';
import '../../core/play_mode.dart';
import '../../core/player_controller.dart';
import '../screens/equalizer_screen.dart';
import '../screens/now_playing_screen.dart';
import 'artwork.dart';
import 'play_queue_sheet.dart';
import 'playlist_name_dialog.dart';

/// Mobile player bar.
///
/// Carries the same feature set as the desktop bar, arranged for a thumb:
/// transport and like on the title row, mode and queue beside the progress
/// line. Anything that does not fit (equaliser, playlist picker, full screen)
/// lives one tap away in the overflow menu rather than being dropped.
class MobilePlayerBar extends StatefulWidget {
  const MobilePlayerBar({super.key, this.compact = false});

  /// Landscape mode: less height, no room for generous padding.
  final bool compact;

  @override
  State<MobilePlayerBar> createState() => _MobilePlayerBarState();
}

class _MobilePlayerBarState extends State<MobilePlayerBar> {
  /// Non-null while dragging; holds the fraction under the finger.
  double? _dragFraction;

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds.remainder(60);
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  void _openPlayer() => Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const NowPlayingScreen()));

  @override
  Widget build(BuildContext context) {
    final p = context.watch<PlayerController>();
    final song = p.currentSong;
    if (song == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final compact = widget.compact;

    return Padding(
      padding: EdgeInsets.fromLTRB(8, 0, 8, compact ? 4 : 6),
      child: Material(
        color: scheme.surface.withValues(alpha: 0.80),
        borderRadius: BorderRadius.circular(18),
        elevation: 10,
        shadowColor: Colors.black.withValues(alpha: 0.45),
        child: GestureDetector(
          // Swipe up expands, the way every phone music app behaves.
          onVerticalDragEnd: (d) {
            if ((d.primaryVelocity ?? 0) < -260) _openPlayer();
          },
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: _openPlayer,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: BackdropFilter(
                // Soft blur behind the bar so scrolling content reads through it.
                filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _titleRow(p, song, scheme, compact),
                    _progressRow(p, song, scheme, compact),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Artwork, title, like and the transport buttons.
  Widget _titleRow(PlayerController p, Song song, ColorScheme scheme,
      bool compact) {
    return Padding(
      padding: EdgeInsets.fromLTRB(10, compact ? 6 : 9, 4, 2),
      child: Row(
        children: [
          Artwork(
            url: song.cover,
            size: compact ? 34 : 42,
            radius: 9,
            seed: song.name,
            artist: song.artist,
            source: song.sources.isNotEmpty ? song.sources.first : '',
            playing: p.playing,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(song.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                        decoration: TextDecoration.none)),
                const SizedBox(height: 2),
                Text(song.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurface.withValues(alpha: 0.5),
                        decoration: TextDecoration.none)),
              ],
            ),
          ),
          _icon(Icons.skip_previous_rounded, p.previous, scheme,
              size: compact ? 20 : 22, box: compact ? 40 : 44),
          _playButton(p, scheme, compact),
          _icon(Icons.skip_next_rounded, p.next, scheme,
              size: compact ? 20 : 22, box: compact ? 40 : 44),
        ],
      ),
    );
  }

  Widget _likeButton(Song song, ColorScheme scheme) {
    final store = context.watch<LibraryStore>();
    final liked = store.liked.any((e) => e.key == song.key);
    return _icon(
      liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
      () => store.toggleLike(song),
      scheme,
      size: 20,
      color: liked ? scheme.error : null,
      dim: liked ? 1.0 : 0.55,
    );
  }

  Widget _playButton(PlayerController p, ColorScheme scheme, bool compact) {
    return SizedBox(
      width: compact ? 44 : 48,
      height: compact ? 44 : 48,
      child: InkResponse(
        onTap: p.toggle,
        radius: 26,
        child: Center(
          child: p.loading && !p.audioRunning
              ? SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: scheme.primary),
                )
              // A solid disc rather than a tinted glyph: on a dark bar the
              // primary action has to be the thing the eye lands on first.
              : Container(
                  width: compact ? 36 : 40,
                  height: compact ? 36 : 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: scheme.primary,
                    boxShadow: [
                      BoxShadow(
                        color: scheme.primary.withValues(alpha: 0.35),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Icon(
                    p.audioRunning
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: compact ? 22 : 26,
                    color: scheme.onPrimary,
                  ),
                ),
        ),
      ),
    );
  }

  /// Square hit target: the glyph stays small, the tappable area does not.
  Widget _icon(IconData icon, VoidCallback onTap, ColorScheme scheme,
      {double size = 20, Color? color, double dim = 0.62, double box = 44}) {
    return SizedBox(
      width: box,
      height: box,
      child: InkResponse(
        onTap: onTap,
        radius: box / 2,
        child: Icon(icon,
            size: size,
            color: color ?? scheme.onSurface.withValues(alpha: dim)),
      ),
    );
  }

  /// Mode on the left, times and a draggable line in the middle, queue right.
  Widget _progressRow(
      PlayerController p, Song song, ColorScheme scheme, bool compact) {
    return StreamBuilder<Duration>(
      stream: p.player.positionStream,
      builder: (context, snap) {
        final totalMs = p.player.duration?.inMilliseconds ?? 0;
        final streamPos = (snap.data ?? Duration.zero).inMilliseconds;
        final shownMs = _dragFraction == null
            ? streamPos
            : (totalMs * _dragFraction!).round();
        final v = totalMs > 0 ? (shownMs / totalMs).clamp(0.0, 1.0) : 0.0;
        final total = Duration(milliseconds: totalMs);
        final elapsed = Duration(milliseconds: shownMs);
        final remaining = total - elapsed;

        return Padding(
          padding: EdgeInsets.fromLTRB(6, 0, 4, compact ? 3 : 6),
          child: Row(
            children: [
              _likeButton(song, scheme),
              _modeButton(p, scheme),
              Text(_fmt(elapsed),
                  style: TextStyle(
                      fontSize: 9.5,
                      color: scheme.onSurface.withValues(alpha: 0.45),
                      decoration: TextDecoration.none)),
              const SizedBox(width: 6),
              Expanded(child: _seekBar(p, scheme, totalMs, v, compact)),
              const SizedBox(width: 6),
              Text('-${_fmt(remaining)}',
                  style: TextStyle(
                      fontSize: 9.5,
                      color: scheme.onSurface.withValues(alpha: 0.45),
                      decoration: TextDecoration.none)),
              const SizedBox(width: 2),
              _icon(Icons.queue_music_rounded, () => showPlayQueue(context),
                  scheme,
                  size: compact ? 18 : 20, dim: 0.55,
                  box: compact ? 30 : 32),
              _icon(Icons.more_horiz_rounded,
                  () => _showMore(p, song), scheme,
                  size: compact ? 18 : 20, dim: 0.50,
                  box: compact ? 30 : 32),
            ],
          ),
        );
      },
    );
  }

  Widget _modeButton(PlayerController p, ColorScheme scheme) {
    final icon = switch (p.mode) {
      PlayMode.sequential => Icons.format_list_numbered_rounded,
      PlayMode.listLoop => Icons.repeat_rounded,
      PlayMode.singleLoop => Icons.repeat_one_rounded,
      PlayMode.shuffle => Icons.shuffle_rounded,
    };
    final active = p.mode != PlayMode.sequential;
    return _icon(icon, p.cycleMode, scheme,
        size: 18,
        color: active ? scheme.primary : null,
        dim: active ? 1.0 : 0.5,
        box: 32);
  }

  Widget _seekBar(
      PlayerController p, ColorScheme scheme, int totalMs, double v, bool compact) {
    return LayoutBuilder(
      builder: (context, c) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) {
          if (totalMs <= 0) return;
          final f = (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0);
          p.seek(Duration(milliseconds: (totalMs * f).round()));
        },
        onHorizontalDragStart: (d) {
          if (totalMs <= 0) return;
          setState(() =>
              _dragFraction = (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0));
        },
        onHorizontalDragUpdate: (d) {
          if (totalMs <= 0) return;
          setState(() =>
              _dragFraction = (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0));
        },
        onHorizontalDragEnd: (_) {
          final f = _dragFraction;
          if (f != null && totalMs > 0) {
            p.seek(Duration(milliseconds: (totalMs * f).round()));
          }
          setState(() => _dragFraction = null);
        },
        onHorizontalDragCancel: () => setState(() => _dragFraction = null),
        child: SizedBox(
          // A finger needs a taller target than a mouse pointer.
          height: compact ? 16 : 20,
          child: Center(
            child: SizedBox(
              height: _dragFraction != null ? 6 : 4,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: scheme.onSurface.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: v,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                  ),
                  if (_dragFraction != null)
                    Positioned(
                      left: c.maxWidth * v - 6,
                      top: -3,
                      child: Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.35),
                              blurRadius: 4,
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Overflow: everything that has no room in the bar itself.
  void _showMore(PlayerController p, Song song) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) {
        final scheme = Theme.of(sheet).colorScheme;
        Widget row(IconData icon, String label, VoidCallback onTap) => ListTile(
              leading: Icon(icon, size: 20),
              title: Text(label, style: const TextStyle(fontSize: 14.5)),
              onTap: () {
                Navigator.of(sheet).pop();
                onTap();
              },
            );
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: CircleAvatar(
                  radius: 18,
                  backgroundColor: scheme.primary.withValues(alpha: 0.16),
                  child: Icon(Icons.music_note_rounded,
                      size: 18, color: scheme.primary),
                ),
                title: Text(song.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600)),
                subtitle: Text(song.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12)),
              ),
              const Divider(height: 1),
              row(Icons.playlist_add_rounded, '添加到歌单',
                  () => _addToPlaylist(song)),
              row(Icons.equalizer_rounded, '均衡器',
                  () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => const EqualizerScreen()))),
              row(Icons.fullscreen_rounded, '全屏播放页', _openPlayer),
            ],
          ),
        );
      },
    );
  }

  Future<void> _addToPlaylist(Song song) async {
    final store = context.read<LibraryStore>();
    await store.refresh();
    if (!mounted) return;
    if (store.playlists.isEmpty) {
      final name = await promptPlaylistName(context);
      if (name == null || name.trim().isEmpty) return;
      final created = await store.create(name.trim());
      await store.addSong(created.id, song);
      return;
    }
    if (!mounted) return;
    final picked = await showModalBottomSheet<UserPlaylist>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final pl in store.playlists)
              ListTile(
                leading: const Icon(Icons.queue_music_rounded, size: 20),
                title: Text(pl.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14)),
                subtitle: Text('${pl.count} 首',
                    style: const TextStyle(fontSize: 11.5)),
                onTap: () => Navigator.of(sheet).pop(pl),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await store.addSong(picked.id, song);
  }
}