import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/desktop_nav.dart';
import '../core/models.dart';
import 'responsive.dart';
import 'screens/local_music_screen.dart';
import 'screens/playlist_detail_screen.dart';

/// Opens a playlist or chart.
///
/// On desktop it becomes a pane inside the shell so the sidebar stays visible;
/// on phones it is a normal full-screen push.
void openPlaylist(
  BuildContext context, {
  String? source,
  String? id,
  required String name,
  String cover = '',
  bool isChart = false,
}) {
  if (isDesktopLayout(context)) {
    context.read<DesktopNav>().open(PaneEntry(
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

/// Opens a locally stored list (likes, history, user playlist).
void openLocalList(
  BuildContext context, {
  required String name,
  String cover = '',
  String? playlistId,
  List<Song>? tracks,
  String? localKind,
}) {
  if (isDesktopLayout(context)) {
    context.read<DesktopNav>().open(PaneEntry(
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
  if (isDesktopLayout(context)) {
    context
        .read<DesktopNav>()
        .open(const PaneEntry(kind: PaneKind.localMusic, title: '本地下载'));
    return;
  }
  Navigator.of(context)
      .push(MaterialPageRoute(builder: (_) => const LocalMusicScreen()));
}
