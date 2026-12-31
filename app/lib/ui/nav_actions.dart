import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/desktop_nav.dart';
import '../core/engine_client.dart';
import '../core/models.dart';
import '../core/player_controller.dart';
import 'responsive.dart';
import 'screens/artist_detail_screen.dart';
import 'screens/car_mode_screen.dart';
import 'screens/cloud_sync_detail_screen.dart';
import 'screens/local_music_screen.dart';
import 'screens/now_playing_screen.dart';
import 'screens/playlist_detail_screen.dart';
import 'screens/search_screen.dart';
import 'screens/settings_screen.dart';

DesktopNav? _navOrNull(BuildContext context) {
  try {
    return context.read<DesktopNav>();
  } catch (_) {
    return null;
  }
}

/// Opens a playlist or chart.
void openPlaylist(
  BuildContext context, {
  String? source,
  String? id,
  required String name,
  String cover = '',
  bool isChart = false,
}) {
  final nav = _navOrNull(context);
  if (isDesktopLayout(context) && nav != null) {
    nav.open(PaneEntry(
          kind: isChart ? PaneKind.chart : PaneKind.playlist,
          title: name,
          source: source,
          id: id,
          cover: cover,
        ));
    return;
  }
  Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => PlaylistDetailScreen(
      source: source,
      id: id,
      name: name,
      cover: cover,
      isTopList: isChart,
    ),
  ));
}

/// Opens an album detail page (uses album track endpoint).
void openAlbum(
  BuildContext context, {
  String? source,
  String? id,
  required String name,
  String cover = '',
}) {
  final nav = _navOrNull(context);
  if (isDesktopLayout(context) && nav != null) {
    nav.open(PaneEntry(
          kind: PaneKind.album,
          title: name,
          source: source,
          id: id,
          cover: cover,
        ));
    return;
  }
  Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => PlaylistDetailScreen(
      source: source,
      id: id,
      name: name,
      cover: cover,
      isAlbum: true,
    ),
  ));
}

/// Opens an album when only its name (and maybe artist) is known: searches
/// albums for the best match, falling back to a normal track search.
Future<void> openAlbumByName(
  BuildContext context, {
  required String albumName,
  String artist = '',
}) async {
  final q = albumName.trim();
  if (q.isEmpty || q == '—') return;
  final engine = context.read<EngineClient>();
  try {
    final albums = await engine.searchAlbums(q);
    if (context.mounted && albums.isNotEmpty) {
      final want = q.toLowerCase();
      final artistLow = artist.toLowerCase();
      Playlist? best;
      for (final a in albums) {
        final nameMatch =
            a.name.toLowerCase().contains(want) || want.contains(a.name.toLowerCase());
        if (!nameMatch) continue;
        final creatorMatch = artistLow.isEmpty ||
            a.creator.toLowerCase().contains(artistLow) ||
            a.desc.toLowerCase().contains(artistLow);
        if (creatorMatch) {
          best = a;
          break;
        }
        best ??= a;
      }
      best ??= albums.first;
      openAlbum(context,
          source: best.source, id: best.id, name: best.name, cover: best.cover);
      return;
    }
  } catch (_) {}
  if (!context.mounted) return;
  openSearch(context, query: q, mode: 0);
}

/// Opens a singer detail page from structured refs.
void openArtist(
  BuildContext context, {
  String? source,
  String? id,
  required String name,
  String cover = '',
  List<ArtistRef>? refs,
}) {
  if (name.trim().isEmpty) return;
  final effectiveRefs = (refs != null && refs.isNotEmpty)
      ? refs
      : (source != null && source.isNotEmpty && id != null && id.isNotEmpty)
          ? [ArtistRef(source: source, id: id)]
          : const <ArtistRef>[];
  final nav = _navOrNull(context);
  if (isDesktopLayout(context) && nav != null) {
    nav.open(PaneEntry(
          kind: PaneKind.artist,
          title: name,
          source: source,
          id: id,
          cover: cover,
          artistRefs: effectiveRefs,
        ));
    return;
  }
  Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => ArtistDetailScreen(
      source: source,
      id: id,
      name: name,
      cover: cover,
      refs: effectiveRefs,
    ),
  ));
}

void openArtistModel(BuildContext context, Artist a) {
  openArtist(context,
      source: a.source,
      id: a.id,
      name: a.name,
      cover: a.cover,
      refs: a.allRefs);
}

/// Opens a singer page when only the singer's display name is available.
void openArtistByName(BuildContext context, String artistName) {
  final first = artistName.trim().split(RegExp(r'[、/,&]| feat\.| ft\.')).first.trim();
  if (first.isEmpty) return;
  openArtist(context, name: first);
}

/// Opens a search page (pane on desktop, pushed route on phone).
void openSearch(BuildContext context, {required String query, int mode = 0}) {
  final nav = _navOrNull(context);
  if (isDesktopLayout(context) && nav != null) {
    nav.lastSearchMode = mode;
    final entry =
        PaneEntry(kind: PaneKind.search, title: query, query: query, searchMode: mode);
    if (nav.current?.kind == PaneKind.search) {
      nav.replace(entry);
    } else {
      nav.open(entry);
    }
    return;
  }
  Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => SearchScreen(
      standalone: true,
      initialQuery: query,
      initialMode: mode,
    ),
  ));
}

/// Opens the track context that is currently playing, scrolled & highlighted.
void locateCurrentTrack(BuildContext context) {
  final player = context.read<PlayerController>();
  final song = player.currentSong;
  if (song == null) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('当前没有正在播放的歌曲'),
      behavior: SnackBarBehavior.floating,
    ));
    return;
  }
  final tracks = List<Song>.of(player.queue);
  final nav = _navOrNull(context);
  if (isDesktopLayout(context) && nav != null) {
    nav.open(PaneEntry(
          kind: PaneKind.playingQueue,
          title: '正在播放队列',
          localTracks: tracks,
        ));
    return;
  }
  Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => PlaylistDetailScreen(
      name: '正在播放队列',
      localTracks: tracks,
      scrollToCurrentOnStart: true,
    ),
  ));
}

void openNowPlaying(BuildContext context) {
  final nav = _navOrNull(context);
  if (isDesktopLayout(context) && nav != null) {
    nav.open(
        const PaneEntry(kind: PaneKind.nowPlaying, title: '正在播放'));
    return;
  }
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NowPlayingScreen()));
}

void openCarMode(BuildContext context) {
  Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => const CarModeScreen()),
  );
}

void openSettings(BuildContext context, {String? initialSection}) {
  final nav = _navOrNull(context);
  if (isDesktopLayout(context) && nav != null) {
    nav.open(PaneEntry(
          kind: PaneKind.settings,
          title: '设置',
          initialSection: initialSection,
        ));
    return;
  }
  Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => SettingsScreen(initialSection: initialSection),
  ));
}

void openCloudSync(BuildContext context) {
  final nav = _navOrNull(context);
  if (isDesktopLayout(context) && nav != null) {
    nav.open(
        const PaneEntry(kind: PaneKind.cloudSync, title: '云同步'));
    return;
  }
  Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => const CloudSyncDetailScreen()));
}

/// Opens a locally stored list (likes, history, user playlist).
void openLocalList(
  BuildContext context, {
  required String name,
  String cover = '',
  String? playlistId,
  List<Song>? tracks,
  String? localKind,
}) {
  final nav = _navOrNull(context);
  if (isDesktopLayout(context) && nav != null) {
    nav.open(PaneEntry(
          kind: PaneKind.localList,
          title: name,
          cover: cover,
          localPlaylistId: playlistId,
          localTracks: tracks,
          localKind: localKind,
        ));
    return;
  }
  Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => PlaylistDetailScreen(
      name: name,
      cover: cover,
      localPlaylistId: playlistId,
      localTracks: tracks,
      localKind: localKind,
    ),
  ));
}

/// Opens the local downloads page.
void openLocalMusic(BuildContext context) {
  final nav = _navOrNull(context);
  if (isDesktopLayout(context) && nav != null) {
    nav.open(const PaneEntry(kind: PaneKind.localMusic, title: '本地下载'));
    return;
  }
  Navigator.of(context)
      .push(MaterialPageRoute(builder: (_) => const LocalMusicScreen()));
}
