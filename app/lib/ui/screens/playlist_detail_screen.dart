import 'dart:async';

import 'package:flutter/material.dart';

import '../widgets/playlist_name_dialog.dart';
import 'package:provider/provider.dart';

import '../../core/desktop_nav.dart';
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
    this.localKind,
    this.scrollToCurrentOnStart = false,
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

  /// When set to `'liked'` or `'recent'`, the page renders live data from
  /// [LibraryStore] rather than a one-off snapshot, so likes and play history
  /// stay identical across every entry point.
  final String? localKind;
  final bool scrollToCurrentOnStart;

  @override
  State<PlaylistDetailScreen> createState() => _PlaylistDetailScreenState();
}

class _PlaylistDetailScreenState extends State<PlaylistDetailScreen> {
  List<Song> _songs = [];
  bool _loading = true;
  String? _error;

  LibraryStore? _store;
  Timer? _storeDebounce;
  bool _closeScheduled = false;
  bool _closed = false;

  String _viewName = '';
  List<Song> _viewSongs = const [];
  final TextEditingController _filterCtrl = TextEditingController();
  final GlobalKey<TrackTableState> _tableKey = GlobalKey<TrackTableState>();
  final ScrollController _tableScroll = ScrollController();
  String _filter = '';
  bool _didInitialLocate = false;

  bool get _isLiveLocalKind =>
      widget.localKind == 'liked' || widget.localKind == 'recent';
  bool get _isLocal =>
      widget.localPlaylistId != null ||
      _isLiveLocalKind ||
      widget.localTracks != null;

  @override
  void initState() {
    super.initState();
    _viewName = widget.name;
    try {
      _store = context.read<LibraryStore>()..addListener(_onStoreChanged);
    } catch (_) {}
    if (_isLiveLocalKind) {
      _loading = false;
      return;
    }
    if (widget.localPlaylistId == null && widget.localTracks != null) {
      _songs = List<Song>.of(widget.localTracks!);
      _loading = false;
      return;
    }
    if (widget.localPlaylistId != null) {
      // An empty pre-supplied list is indistinguishable from "not loaded yet",
      // so always fetch the authoritative list. A non-empty pre-supplied list
      // is only used as an instant placeholder and refreshed immediately.
      if (widget.localTracks != null && widget.localTracks!.isNotEmpty) {
        _songs = List<Song>.of(widget.localTracks!);
        _loading = false;
        _loadLocal(showSpinner: false);
      } else {
        _loadLocal();
      }
      return;
    }
    _load();
  }

  @override
  void didUpdateWidget(covariant PlaylistDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.localPlaylistId != oldWidget.localPlaylistId) {
      _storeDebounce?.cancel();
      _closeScheduled = false;
      _closed = false;
      _songs = const [];
      _error = null;
      _loading = widget.localPlaylistId != null;
      if (widget.localPlaylistId != null) _loadLocal();
    } else if (widget.localKind != oldWidget.localKind) {
      _loading = false;
    } else if (widget.localPlaylistId == null &&
        widget.localKind == null &&
        widget.localTracks != oldWidget.localTracks &&
        widget.localTracks != null) {
      _songs = List<Song>.of(widget.localTracks!);
      _loading = false;
    } else if (widget.source != oldWidget.source ||
        widget.id != oldWidget.id ||
        widget.isTopList != oldWidget.isTopList ||
        widget.isAlbum != oldWidget.isAlbum) {
      if (widget.localPlaylistId == null && !_isLiveLocalKind) _load();
    }
  }

  @override
  void dispose() {
    _storeDebounce?.cancel();
    _filterCtrl.dispose();
    _tableScroll.dispose();
    _store?.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _locateCurrent({bool quiet = false}) {
    final player = context.read<PlayerController>();
    final cur = player.currentSong;
    if (cur == null) return;
    final inList = songsAll.any((s) => s.sameTrack(cur));
    if (!inList) {
      if (!quiet) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('当前播放的歌曲不在这个列表里'),
          behavior: SnackBarBehavior.floating,
        ));
      }
      return;
    }
    if (_filter.isNotEmpty) {
      setState(() {
        _filter = '';
        _filterCtrl.clear();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _tableKey.currentState?.scrollToCurrentTrack(player, animate: false);
        }
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _tableKey.currentState?.scrollToCurrentTrack(player);
        }
      });
    }
  }

  List<Song> get songsAll => switch (widget.localKind) {
        'liked' => context.read<LibraryStore>().liked,
        'recent' => context.read<LibraryStore>().recent,
        _ => _songs,
      };

  void _onStoreChanged() {
    if (!mounted || widget.localPlaylistId == null) return;
    // Debounce bursts (LibraryStore notifies once when a load starts and once
    // when fresh data arrives). The callback is cancelled in dispose.
    _storeDebounce?.cancel();
    _storeDebounce = Timer(const Duration(milliseconds: 100), () {
      if (mounted && widget.localPlaylistId != null) {
        _loadLocal(showSpinner: false);
      }
    });
  }

  bool _sameSongs(List<Song> a, List<Song> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!a[i].sameTrack(b[i]) ||
          a[i].name != b[i].name ||
          a[i].artist != b[i].artist ||
          a[i].cover != b[i].cover ||
          a[i].duration != b[i].duration ||
          a[i].source != b[i].source) {
        return false;
      }
    }
    return true;
  }

  /// Loads tracks for a locally stored user playlist.
  Future<void> _loadLocal({bool showSpinner = true}) async {
    final plId = widget.localPlaylistId;
    if (plId == null) return;
    if (showSpinner && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final songs = await context.read<EngineClient>().playlistTracks(plId);
      if (!mounted || widget.localPlaylistId != plId) return;
      if (!showSpinner &&
          _error == null &&
          !_loading &&
          _sameSongs(_songs, songs)) {
        return;
      }
      setState(() {
        _songs = songs;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || widget.localPlaylistId != plId) return;
      // A transient background reload failure must not replace already shown
      // tracks with an error page.
      if (!showSpinner && _songs.isNotEmpty) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final src = widget.source;
    final id = widget.id;
    try {
      final songs = await context.read<EngineClient>().playlistSongs(
        src ?? '',
        id ?? '',
        isChart: widget.isTopList,
        isAlbum: widget.isAlbum,
      );
      if (!mounted || widget.source != src || widget.id != id) return;
      setState(() => _songs = songs);
    } catch (e) {
      if (!mounted || widget.source != src || widget.id != id) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted && widget.source == src && widget.id == id) {
        setState(() => _loading = false);
      }
    }
  }

  void _closeSelf() {
    if (_closed || !mounted) return;
    _closed = true;
    if (widget.embedded) {
      try {
        final nav = context.read<DesktopNav>();
        if (nav.canGoBack) {
          nav.back();
          return;
        }
      } catch (_) {}
    }
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LibraryStore>();
    final player = context.watch<PlayerController>();
    final scheme = Theme.of(context).colorScheme;
    final wide = isDesktopLayout(context);

    var missingPlaylist = false;
    UserPlaylist? meta;
    if (widget.localPlaylistId != null) {
      for (final p in store.playlists) {
        if (p.id == widget.localPlaylistId) {
          meta = p;
          break;
        }
      }
      missingPlaylist = store.loaded && meta == null;
    }

    final songs = switch (widget.localKind) {
      'liked' => store.liked,
      'recent' => store.recent,
      _ => _songs,
    };
    final title = meta?.name ?? widget.name;
    _viewName = title;
    _viewSongs = songs;

    if (missingPlaylist && !_closeScheduled) {
      _closeScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _closeSelf());
    }

    final emptyText = switch (widget.localKind) {
      'liked' => '还没有喜欢的歌曲',
      'recent' => '还没有播放记录',
      _ => '这个歌单还没有歌曲',
    };

    final q = _filter.trim().toLowerCase();
    final visibleSongs = q.isEmpty
        ? songs
        : songs.where((s) {
            return s.name.toLowerCase().contains(q) ||
                s.artist.toLowerCase().contains(q);
          }).toList();

    if (widget.scrollToCurrentOnStart && !_didInitialLocate && songs.isNotEmpty) {
      _didInitialLocate = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _locateCurrent(quiet: true);
      });
    }

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _hero(context, scheme, wide, player, songs, title),
        if (!_loading && songs.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 0, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 38,
                    child: TextField(
                      controller: _filterCtrl,
                      onChanged: (v) => setState(() => _filter = v),
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '页内筛选：歌名或歌手',
                        prefixIcon: const Icon(Icons.search_rounded, size: 18),
                        suffixIcon: _filter.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close_rounded, size: 16),
                                onPressed: () => setState(() {
                                  _filter = '';
                                  _filterCtrl.clear();
                                }),
                              ),
                        filled: true,
                        fillColor: scheme.onSurface.withValues(alpha: 0.05),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(19),
                          borderSide: BorderSide(
                            color: scheme.onSurface.withValues(alpha: 0.08),
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(19),
                          borderSide: BorderSide(
                            color: scheme.onSurface.withValues(alpha: 0.08),
                          ),
                        ),
                        contentPadding: const EdgeInsets.symmetric(vertical: 8),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '定位正在播放',
                  onPressed: () => _locateCurrent(),
                  icon: const Icon(Icons.my_location_rounded, size: 20),
                ),
              ],
            ),
          ),
        if (!_loading && q.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 0, 20, 4),
            child: Text('匹配 ${visibleSongs.length} / ${songs.length} 首',
                style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurface.withValues(alpha: 0.5))),
          ),
        if (_loading)
          const Expanded(child: Center(child: CircularProgressIndicator()))
        else if (_error != null)
          Expanded(child: Center(child: Text(_error!)))
        else if (songs.isEmpty || missingPlaylist)
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.library_music_outlined,
                    size: 42,
                    color: scheme.onSurface.withValues(alpha: 0.16),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    emptyText,
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurface.withValues(alpha: 0.4),
                    ),
                  ),
                ],
              ),
            ),
          )
        else if (visibleSongs.isEmpty)
          const Expanded(child: Center(child: Text('没有匹配筛选条件的歌曲')))
        else
          Expanded(
            child: TrackTable(
                key: _tableKey,
                scrollController: _tableScroll,
                songs: visibleSongs,
                onRemove: widget.localPlaylistId == null
                    ? null
                    : (song) async {
                        final plId = widget.localPlaylistId!;
                        await context.read<LibraryStore>().removeSong(
                          plId,
                          song,
                        );
                        if (!mounted) return;
                        await _loadLocal(showSpinner: false);
                      },
            ),
          ),
      ],
    );

    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: '定位正在播放',
            icon: const Icon(Icons.my_location_rounded, size: 20),
            onPressed: () => _locateCurrent(),
          ),
        ],
      ),
      body: SafeArea(top: false, child: body),
    );
  }

  Widget _hero(
    BuildContext context,
    ColorScheme scheme,
    bool wide,
    PlayerController player,
    List<Song> songs,
    String title,
  ) {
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
              seed: title,
              // A local playlist has no artwork of its own; looking one up by
              // its title would surface an unrelated album cover.
              lookup: !_isLocal,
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
                  title,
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
                  '共 ${songs.length} 首歌曲',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurface.withValues(alpha: 0.45),
                    decoration: TextDecoration.none,
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: songs.isEmpty
                          ? null
                          : () => player.playQueue(songs, 0),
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
                    _circleBtn(Icons.shuffle_rounded, scheme, () {
                      final shuffled = List<Song>.of(songs)..shuffle();
                      player.playQueue(shuffled, 0);
                    }),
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
  Future<void> _showPlaylistActions(
    BuildContext btnCtx,
    PlayerController player,
  ) async {
    final store = context.read<LibraryStore>();
    final songs = _viewSongs;
    final box = btnCtx.findRenderObject() as RenderBox?;
    final overlayBox =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlayBox == null) return;

    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlayBox);
    const menuWidth = 210.0;
    final screen = overlayBox.size;
    final left = (topLeft.dx + box.size.width - menuWidth).clamp(
      8.0,
      (screen.width - menuWidth - 8).clamp(8.0, double.infinity),
    );
    final top = topLeft.dy + box.size.height + 6;

    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        left,
        top,
        screen.width - left - menuWidth,
        8,
      ),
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
        if (songs.isEmpty) return;
        final shuffled = List<Song>.of(songs)..shuffle();
        player.playQueue(shuffled, 0);
      case 'next':
        if (songs.isEmpty) return;
        player.playNextList(songs);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('已加入优先插播（共 ${songs.length} 首）'),
          behavior: SnackBarBehavior.floating,
        ));
      case 'queue':
        if (songs.isEmpty) return;
        for (final s in songs) {
          player.appendToQueue(s);
        }
      case 'rename':
        final name = await promptPlaylistName(context, initial: _viewName);
        if (name != null && name.trim().isNotEmpty) {
          await store.rename(widget.localPlaylistId!, name.trim());
        }
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: const Text('删除歌单'),
            content: Text('确定删除「$_viewName」？歌单里的歌曲不会从本地删除。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(d).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(d).pop(true),
                child: const Text('删除'),
              ),
            ],
          ),
        );
        if (ok == true && mounted) {
          await store.remove(widget.localPlaylistId!);
          _closeSelf();
        }
    }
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
          child: Icon(
            icon,
            size: 19,
            color: scheme.onSurface.withValues(alpha: 0.65),
          ),
        ),
      ),
    );
  }
}
