import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/library_store.dart';
import '../../core/models.dart';
import '../nav_actions.dart';
import '../widgets/cover_tile.dart';
import '../widgets/playlist_name_dialog.dart';

/// All of the user's own playlists, as a vertical list.
///
/// Reached from the "我的" tab. The home tab keeps a horizontal preview strip;
/// this page is the complete index, one row per playlist, so a phone user can
/// reach any playlist without horizontal scrolling.
class MyPlaylistsScreen extends StatelessWidget {
  const MyPlaylistsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LibraryStore>();
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text('我的歌单',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        actions: [
          IconButton(
            tooltip: '新建歌单',
            onPressed: () => _create(context),
            icon: const Icon(Icons.add_rounded, size: 22),
          ),
        ],
      ),
      body: store.playlists.isEmpty
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.queue_music_rounded,
                      size: 44,
                      color: scheme.onSurface.withValues(alpha: 0.22)),
                  const SizedBox(height: 12),
                  Text('还没有歌单',
                      style: TextStyle(
                          fontSize: 13.5,
                          color: scheme.onSurface.withValues(alpha: 0.45))),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: () => _create(context),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('新建歌单'),
                  ),
                ],
              ),
            )
          : ListView.builder(
              padding: EdgeInsets.only(
                  top: 6, bottom: 20 + MediaQuery.paddingOf(context).bottom),
              itemCount: store.playlists.length,
              itemBuilder: (context, i) {
                final p = store.playlists[i];
                return _PlaylistRow(playlist: p);
              },
            ),
    );
  }

  Future<void> _create(BuildContext context) async {
    final store = context.read<LibraryStore>();
    final name = await promptPlaylistName(context);
    if (name == null || name.trim().isEmpty) return;
    await store.create(name.trim());
  }
}

class _PlaylistRow extends StatelessWidget {
  const _PlaylistRow({required this.playlist});
  final UserPlaylist playlist;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final store = context.read<LibraryStore>();
    return InkWell(
      onTap: () => openLocalList(context,
          name: playlist.name,
          cover: playlist.cover,
          playlistId: playlist.id),
      onLongPress: () => _menu(context, store),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            CoverTile(
              url: playlist.cover,
              seed: playlist.name,
              size: 54,
              radius: 10,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 14.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 3),
                  Text('${playlist.count} 首',
                      style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurface.withValues(alpha: 0.42))),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                size: 20, color: scheme.onSurface.withValues(alpha: 0.25)),
          ],
        ),
      ),
    );
  }

  void _menu(BuildContext context, LibraryStore store) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined, size: 20),
              title: const Text('重命名', style: TextStyle(fontSize: 14.5)),
              onTap: () async {
                Navigator.of(sheet).pop();
                final name = await promptPlaylistName(context,
                    initial: playlist.name);
                if (name == null || name.trim().isEmpty) return;
                await store.rename(playlist.id, name.trim());
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded, size: 20),
              title: const Text('删除歌单', style: TextStyle(fontSize: 14.5)),
              onTap: () async {
                Navigator.of(sheet).pop();
                await _confirmDelete(context, store);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context, LibraryStore store) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('删除歌单', style: TextStyle(fontSize: 16)),
        content: Text('确定删除「${playlist.name}」？歌曲本身不会被删除。',
            style: const TextStyle(fontSize: 13.5)),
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
    if (ok == true) await store.remove(playlist.id);
  }
}
