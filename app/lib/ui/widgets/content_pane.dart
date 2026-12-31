import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/desktop_nav.dart';
import '../../core/library_store.dart';
import '../../core/models.dart';
import '../nav_actions.dart';
import '../screens/artist_detail_screen.dart';
import '../screens/cloud_sync_detail_screen.dart';
import '../screens/discover_screen.dart';
import '../screens/equalizer_screen.dart';
import '../screens/local_music_screen.dart';
import '../screens/now_playing_screen.dart';
import '../screens/playlist_detail_screen.dart';
import '../screens/search_screen.dart';
import '../screens/settings_screen.dart';
import '../screens/theme_screen.dart';
import 'cover_tile.dart';
import 'embedded_page.dart';

/// Renders the top of the desktop pane stack inside the shell, so the sidebar
/// and transport bar stay put while the content changes.
class ContentPane extends StatelessWidget {
  const ContentPane({super.key});

  static const _rootLabels = ['首页', '搜索', '排行榜', '我的音乐'];

  @override
  Widget build(BuildContext context) {
    final nav = context.watch<DesktopNav>();
    final entry = nav.current;
    if (entry == null) return const SizedBox.shrink();

    final stack = nav.stack;
    final rootLabel = nav.section >= 0 && nav.section < _rootLabels.length
        ? _rootLabels[nav.section]
        : '首页';
    final crumbs = <BreadcrumbItem>[
      BreadcrumbItem(rootLabel, onTap: () => nav.popTo(-1)),
      for (var i = 0; i < stack.length; i++)
        BreadcrumbItem(
          stack[i].title,
          onTap: i == stack.length - 1 ? null : () => nav.popTo(i),
        ),
    ];

    return EmbeddedPage(
      title: entry.title,
      onBack: nav.canGoBack ? nav.back : null,
      onForward: nav.canGoForward ? nav.forward : null,
      breadcrumbs: crumbs,
      child: switch (entry.kind) {
        PaneKind.search => SearchScreen(
            key: ValueKey('search-${entry.query}-${entry.searchMode}'),
            showTitle: false,
            embedded: true,
            hideField: true,
            initialQuery: entry.query,
            initialMode: entry.searchMode,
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
        PaneKind.playingQueue => PlaylistDetailScreen(
            key: const ValueKey('playing-queue-pane'),
            name: entry.title,
            localTracks: entry.localTracks?.whereType<Song>().toList() ??
                const <Song>[],
            localKind: null,
            scrollToCurrentOnStart: true,
            embedded: true,
          ),
        PaneKind.localMusic => const LocalMusicScreen(embedded: true),
        PaneKind.settings => SettingsScreen(
            key: ValueKey('settings-${entry.initialSection ?? ''}'),
            embedded: true,
            initialSection: entry.initialSection,
          ),
        PaneKind.theme => const ThemeScreen(embedded: true),
        PaneKind.equalizer => const EqualizerScreen(embedded: true),
        PaneKind.downloadJobs => const DownloadJobsScreen(embedded: true),
        PaneKind.myPlaylists => const _MyPlaylistsPane(),
        PaneKind.playlistGrid => PlaylistGridScreen(
            playlists: (entry.playlists ?? const []).cast<Playlist>(),
            title: entry.title,
            embedded: true,
          ),
        PaneKind.nowPlaying => const NowPlayingScreen(embedded: true),
        PaneKind.artist => ArtistDetailScreen(
            key: ValueKey('artist-${entry.source}-${entry.id}-${entry.title}'),
            source: entry.source,
            id: entry.id,
            name: entry.title,
            cover: entry.cover,
            refs: entry.artistRefs?.whereType<ArtistRef>().toList(),
            embedded: true,
          ),
        PaneKind.cloudSync => const CloudSyncDetailScreen(embedded: true),
      },
    );
  }
}

/// Wraps the playlist index for the desktop pane.
class _MyPlaylistsPane extends StatelessWidget {
  const _MyPlaylistsPane();

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LibraryStore>();
    final scheme = Theme.of(context).colorScheme;
    if (store.playlists.isEmpty) {
      return Center(
        child: Text('还没有歌单',
            style: TextStyle(
                color: scheme.onSurface.withValues(alpha: 0.5))),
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
