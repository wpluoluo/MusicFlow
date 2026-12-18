import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/desktop_nav.dart';
import '../../core/models.dart';
import '../screens/discover_screen.dart';
import '../screens/equalizer_screen.dart';
import '../screens/local_music_screen.dart';
import '../nav_actions.dart';
import 'cover_tile.dart';
import '../screens/playlist_detail_screen.dart';
import '../screens/search_screen.dart';
import '../screens/settings_screen.dart';
import '../screens/theme_screen.dart';
import '../widgets/embedded_page.dart';
import '../widgets/track_table.dart';
import '../../core/library_store.dart';
import '../../core/player_controller.dart';

/// Renders the top of the desktop pane stack inside the shell, so the sidebar
/// and transport bar stay put while the content changes.
class ContentPane extends StatelessWidget {
  const ContentPane({super.key});

  @override
  Widget build(BuildContext context) {
    final nav = context.watch<DesktopNav>();
    final entry = nav.current;
    if (entry == null) return const SizedBox.shrink();

    return EmbeddedPage(
      title: entry.title,
      onBack: nav.canGoBack ? nav.back : null,
      child: switch (entry.kind) {
        // Search opens as a pane so the sidebar and player stay put and the
        // previous page is still there when you press back.
        // The shell's top bar is the single input, so the pane shows results
        // only.
        PaneKind.search => SearchScreen(
            showTitle: false,
            embedded: true,
            hideField: true,
            initialQuery: entry.query,
          ),
        PaneKind.liked => const _LibraryListPane(kind: _LibraryListKind.liked),
        PaneKind.recent => const _LibraryListPane(kind: _LibraryListKind.recent),
        PaneKind.playlist => PlaylistDetailScreen(
            source: entry.source,
            id: entry.id,
            name: entry.title,
            cover: entry.cover,
            embedded: true,
          ),
        PaneKind.chart => PlaylistDetailScreen(
            source: entry.source,
            id: entry.id,
            name: entry.title,
            cover: entry.cover,
            isTopList: true,
            embedded: true,
          ),
        PaneKind.album => PlaylistDetailScreen(
            source: entry.source,
            id: entry.id,
            name: entry.title,
            cover: entry.cover,
            isAlbum: true,
            embedded: true,
          ),
        PaneKind.localList => PlaylistDetailScreen(
            name: entry.title,
            cover: entry.cover,
            localPlaylistId: entry.localPlaylistId,
            localTracks: (entry.localTracks ?? const []).cast<Song>(),
            embedded: true,
          ),
        PaneKind.localMusic => const LocalMusicScreen(embedded: true),
        PaneKind.settings => const SettingsScreen(embedded: true),
        PaneKind.theme => const ThemeScreen(embedded: true),
        PaneKind.equalizer => const EqualizerScreen(embedded: true),
        PaneKind.downloadJobs => const DownloadJobsScreen(embedded: true),
        PaneKind.myPlaylists => const _MyPlaylistsPane(),
        PaneKind.playlistGrid => PlaylistGridScreen(
            playlists: (entry.playlists ?? const []).cast<Playlist>(),
            title: entry.title,
            embedded: true,
          ),
      },
    );
  }
}

enum _LibraryListKind { liked, recent }

/// Liked tracks or the recent-play window, rendered as the same table used by
/// playlists so the two read consistently.
/// Wraps the playlist index for the desktop pane.
///
/// MyPlaylistsScreen owns its own Scaffold and AppBar for the phone route; the
/// shell already supplies that chrome, so only its body is reused here.
class _MyPlaylistsPane extends StatelessWidget {
  const _MyPlaylistsPane();

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LibraryStore>();
    if (store.playlists.isEmpty) {
      return const Center(
          child: Text('还没有歌单', style: TextStyle(color: Colors.white38)));
    }
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(
          20, 16, 20, 20 + MediaQuery.paddingOf(context).bottom),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 168,
        mainAxisSpacing: 18,
        crossAxisSpacing: 16,
        childAspectRatio: 0.74,
      ),
      itemCount: store.playlists.length,
      itemBuilder: (context, i) {
        final p = store.playlists[i];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: CoverTile(
                url: p.cover,
                seed: p.name,
                onTap: () => openLocalList(context,
                    name: p.name, cover: p.cover, playlistId: p.id),
              ),
            ),
            const SizedBox(height: 7),
            Text(p.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, height: 1.3)),
          ],
        );
      },
    );
  }
}

class _LibraryListPane extends StatelessWidget {
  const _LibraryListPane({required this.kind});
  final _LibraryListKind kind;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LibraryStore>();
    final songs = kind == _LibraryListKind.liked ? store.liked : store.recent;
    final scheme = Theme.of(context).colorScheme;
    final player = context.read<PlayerController>();

    if (songs.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              kind == _LibraryListKind.liked
                  ? Icons.favorite_border_rounded
                  : Icons.history_rounded,
              size: 42,
              color: scheme.onSurface.withValues(alpha: 0.16),
            ),
            const SizedBox(height: 12),
            Text(
              kind == _LibraryListKind.liked ? '还没有喜欢的歌曲' : '还没有播放记录',
              style: TextStyle(
                fontSize: 13,
                color: scheme.onSurface.withValues(alpha: 0.4),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
          child: Row(
            children: [
              Text(
                '${songs.length} 首',
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurface.withValues(alpha: 0.45),
                  decoration: TextDecoration.none,
                ),
              ),
              const Spacer(),
              FilledButton.icon(
                onPressed: () => player.playQueue(songs, 0),
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: const Text('播放全部'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(17),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            // Leaves room for the floating transport bar.
            padding: EdgeInsets.only(
                bottom: 16 + MediaQuery.paddingOf(context).bottom),
            child: TrackTable(songs: songs),
          ),
        ),
      ],
    );
  }
}
