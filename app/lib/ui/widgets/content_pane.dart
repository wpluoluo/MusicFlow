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
import '../../core/library_store.dart';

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
        PaneKind.liked => PlaylistDetailScreen(
          key: const ValueKey('builtin-liked'),
          name: entry.title,
          localKind: 'liked',
          embedded: true,
        ),
        PaneKind.recent => PlaylistDetailScreen(
          key: const ValueKey('builtin-recent'),
          name: entry.title,
          localKind: 'recent',
          embedded: true,
        ),
        PaneKind.playlist => PlaylistDetailScreen(
          key: ValueKey('online-playlist-${entry.source}-${entry.id}'),
          source: entry.source,
          id: entry.id,
          name: entry.title,
          cover: entry.cover,
          embedded: true,
        ),
        PaneKind.chart => PlaylistDetailScreen(
          key: ValueKey('online-chart-${entry.source}-${entry.id}'),
          source: entry.source,
          id: entry.id,
          name: entry.title,
          cover: entry.cover,
          isTopList: true,
          embedded: true,
        ),
        PaneKind.album => PlaylistDetailScreen(
          key: ValueKey('online-album-${entry.source}-${entry.id}'),
          source: entry.source,
          id: entry.id,
          name: entry.title,
          cover: entry.cover,
          isAlbum: true,
          embedded: true,
        ),
        PaneKind.localList => PlaylistDetailScreen(
          key: ValueKey(
            'local-${entry.localKind ?? entry.localPlaylistId ?? entry.title}',
          ),
          name: entry.title,
          cover: entry.cover,
          localPlaylistId: entry.localPlaylistId,
          localKind: entry.localKind,
          localTracks: entry.localTracks?.cast<Song>(),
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
        child: Text('还没有歌单', style: TextStyle(color: Colors.white38)),
      );
    }
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        20 + MediaQuery.paddingOf(context).bottom,
      ),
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
                onTap: () => openLocalList(
                  context,
                  name: p.name,
                  cover: p.cover,
                  playlistId: p.id,
                ),
              ),
            ),
            const SizedBox(height: 7),
            Text(
              p.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5, height: 1.3),
            ),
          ],
        );
      },
    );
  }
}
