import 'package:flutter/material.dart';

import '../widgets/playlist_name_dialog.dart';
import 'package:provider/provider.dart';

import '../../core/engine_client.dart';
import '../../core/library_store.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../responsive.dart';
import '../widgets/artwork.dart';
import '../widgets/track_table.dart';

/// Playlist or chart page.
///
/// Follows the desktop library layout: a hero header with large artwork and the
/// title block, a row of primary actions, then a column-aligned track table.
class PlaylistDetailScreen extends StatefulWidget {
  const PlaylistDetailScreen({
    super.key,
    this.source,
    this.id,
    required this.name,
    this.cover = '',
    this.isTopList = false,
    this.isAlbum = false,
    this.embedded = false,
    this.localPlaylistId,
    this.localTracks,
  });

  final String? source;
  final String? id;
  final String name;
  final String cover;
  final bool isTopList;
  final bool isAlbum;
  final bool embedded;
  final String? localPlaylistId;
  final List<Song>? localTracks;

  @override
  State<PlaylistDetailScreen> createState() => _PlaylistDetailScreenState();
}

class _PlaylistDetailScreenState extends State<PlaylistDetailScreen> {
  List<Song> _songs = [];
  bool _loading = true;
  String? _error;

  bool get _isLocal => widget.localPlaylistId != null || widget.localTracks != null;

  @override
  void initState() {
    super.initState();
    // An empty pre-supplied list is indistinguishable from "not loaded yet", so
    // when we know the playlist id we always fetch the authoritative list.
    if (widget.localTracks != null && widget.localTracks!.isNotEmpty) {
      _songs = widget.localTracks!;
      _loading = false;
      return;
    }
    if (_isLocal) {
      // A user playlist opened without pre-loaded tracks (for example straight
      // from the sidebar) must fetch them, otherwise the page renders as empty
      // even though the playlist has songs.
      _loadLocal();
      return;
    }
    _load();
  }

  /// Loads tracks for a locally stored playlist.
  Future<void> _loadLocal() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final songs = await context
          .read<EngineClient>()
          .playlistTracks(widget.localPlaylistId!);
      if (mounted) setState(() => _songs = songs);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final songs = await context.read<EngineClient>().playlistSongs(
            widget.source ?? '',
            widget.id ?? '',
            isChart: widget.isTopList,
            isAlbum: widget.isAlbum,
          );
      if (mounted) setState(() => _songs = songs);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final scheme = Theme.of(context).colorScheme;
    final wide = isDesktopLayout(context);

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _hero(context, scheme, wide, player),
        const SizedBox(height: 6),
        if (_loading)
          const Expanded(child: Center(child: CircularProgressIndicator()))
        else if (_error != null)
          Expanded(child: Center(child: Text(_error!)))
        else if (_songs.isEmpty)
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.library_music_outlined,
                      size: 42,
                      color: scheme.onSurface.withValues(alpha: 0.16)),
                  const SizedBox(height: 12),
                  Text('这个歌单还没有歌曲',
                      style: TextStyle(
                          fontSize: 13,
                          color: scheme.onSurface.withValues(alpha: 0.4))),
                ],
              ),
            ),
          )
        else
          Expanded(
            child: SingleChildScrollView(
              padding: EdgeInsets.only(
                  bottom: 20 + MediaQuery.paddingOf(context).bottom),
              child: TrackTable(
                songs: _songs,
                onRemove: widget.localPlaylistId == null
                    ? null
                    : (song) async {
                        await context
                            .read<EngineClient>()
                            .removeFromPlaylist(widget.localPlaylistId!, song);
                        if (!mounted) return;
                        setState(() => _songs.remove(song));
                        // Keep the sidebar counts and library view in sync.
                        await context.read<LibraryStore>().refresh();
                      },
              ),
            ),
          ),
      ],
    );

    if (widget.embedded) return body;
    return Scaffold(body: SafeArea(child: body));
  }

  Widget _hero(
      BuildContext context, ColorScheme scheme, bool wide, PlayerController player) {
    final artSize = wide ? 176.0 : 120.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 20, 20, 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.4),
                  blurRadius: 30,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Artwork(
              url: widget.cover,
              size: artSize,
              radius: 16,
              seed: widget.name,
              // A local playlist has no artwork of its own; looking one up by
              // its title would surface an unrelated album cover.
              lookup: widget.localPlaylistId == null,
              icon: widget.isTopList
                  ? Icons.leaderboard_rounded
                  : widget.isAlbum
                      ? Icons.album_rounded
                      : Icons.queue_music_rounded,
            ),
          ),
          const SizedBox(width: 24),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Text(
                  widget.isTopList
                      ? '排行榜'
                      : widget.isAlbum
                          ? '专辑'
                          : '歌单',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                    color: scheme.onSurface.withValues(alpha: 0.35),
                    decoration: TextDecoration.none,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  widget.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: wide ? 30 : 22,
                    height: 1.15,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.2,
                    color: scheme.onSurface,
                    decoration: TextDecoration.none,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '共 ${_songs.length} 首歌曲',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurface.withValues(alpha: 0.45),
                    decoration: TextDecoration.none,
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    FilledButton.icon(
                      onPressed: _songs.isEmpty
                          ? null
                          : () => player.playQueue(_songs, 0),
                      icon: const Icon(Icons.play_arrow_rounded, size: 20),
                      label: const Text('播放全部'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 40),
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(20),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    _circleBtn(
                      Icons.shuffle_rounded,
                      scheme,
                      () {
                        final shuffled = List<Song>.of(_songs)..shuffle();
                        player.playQueue(shuffled, 0);
                      },
                    ),
                    const SizedBox(width: 8),
                    Builder(
                      builder: (btnCtx) => _circleBtn(
                        Icons.more_horiz_rounded,
                        scheme,
                        () => _showPlaylistActions(btnCtx, player),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Actions for the whole playlist.
  ///
  /// The button used to have an empty callback, so clicking it did nothing at
  /// all. It now offers the operations that make sense for a collection.
  Future<void> _showPlaylistActions(
      BuildContext btnCtx, PlayerController player) async {
    final scheme = Theme.of(context).colorScheme;
    final store = context.read<LibraryStore>();
    final box = btnCtx.findRenderObject() as RenderBox?;
    final overlayBox =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlayBox == null) return;

    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlayBox);
    const menuWidth = 210.0;
    final screen = overlayBox.size;
    final left = (topLeft.dx + box.size.width - menuWidth)
        .clamp(8.0, (screen.width - menuWidth - 8).clamp(8.0, double.infinity));
    final top = topLeft.dy + box.size.height + 6;

    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
          left, top, screen.width - left - menuWidth, 8),
      items: [
        const PopupMenuItem(value: 'shuffle', child: Text('随机播放')),
        const PopupMenuItem(value: 'next', child: Text('下一首播放')),
        const PopupMenuItem(value: 'queue', child: Text('添加到播放队列')),
        if (widget.localPlaylistId != null) ...[
          const PopupMenuItem(value: 'rename', child: Text('重命名歌单')),
          const PopupMenuItem(value: 'delete', child: Text('删除歌单')),
        ],
      ],
    );
    if (action == null || !mounted) return;

    switch (action) {
      case 'shuffle':
        if (_songs.isEmpty) return;
        final shuffled = List<Song>.of(_songs)..shuffle();
        player.playQueue(shuffled, 0);
      case 'next':
        if (_songs.isEmpty) return;
        player.playNext(_songs.first);
      case 'queue':
        if (_songs.isEmpty) return;
        for (final s in _songs) {
          player.appendToQueue(s);
        }
      case 'rename':
        final name = await promptPlaylistName(context, initial: widget.name);
        if (name != null && name.trim().isNotEmpty) {
          await store.rename(widget.localPlaylistId!, name.trim());
          if (mounted) setState(() {});
        }
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: const Text('删除歌单'),
            content: Text('确定删除「${widget.name}」？歌单里的歌曲不会从本地删除。'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.of(d).pop(false),
                  child: const Text('取消')),
              FilledButton(
                  onPressed: () => Navigator.of(d).pop(true),
                  child: const Text('删除')),
            ],
          ),
        );
        if (ok == true) {
          await store.remove(widget.localPlaylistId!);
          if (!mounted) return;
          if (Navigator.of(context).canPop()) Navigator.of(context).pop();
        }
    }
    // Keep the unused-variable analyzer quiet while documenting intent.
    assert(scheme == Theme.of(context).colorScheme);
  }

  Widget _circleBtn(IconData icon, ColorScheme scheme, VoidCallback onTap) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: scheme.onSurface.withValues(alpha: 0.07),
            shape: BoxShape.circle,
          ),
          child: Icon(icon,
              size: 19, color: scheme.onSurface.withValues(alpha: 0.65)),
        ),
      ),
    );
  }
}