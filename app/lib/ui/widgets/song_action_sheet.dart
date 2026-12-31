import 'package:flutter/material.dart';

import 'package:provider/provider.dart';

import '../../core/engine_client.dart';
import '../../core/library_store.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../nav_actions.dart';

/// Bottom sheet with the actions people expect on a track row: like, add to a
/// playlist, download, and copy the title.
class SongActionSheet extends StatefulWidget {
  const SongActionSheet({super.key, required this.song, this.onRemovedFromPlaylist});
  final Song song;
  final VoidCallback? onRemovedFromPlaylist;

  @override
  State<SongActionSheet> createState() => _SongActionSheetState();
}

class _SongActionSheetState extends State<SongActionSheet> {
  ScaffoldMessengerState? _messenger;
  bool _busy = false;
  String? _status;

  /// True when the inline playlist list is expanded.
  bool _playlistOpen = false;

  /// "添加到歌单" with an inline list, matching the desktop menu so the choice
  /// happens in place instead of in a separate centred dialog.
  Widget _playlistExpander(ColorScheme scheme) {
    final store = context.watch<LibraryStore>();
    final playlists = store.playlists;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _row(
          icon: Icons.playlist_add_rounded,
          label: '添加到歌单',
          trailing: AnimatedRotation(
            turns: _playlistOpen ? 0.25 : 0,
            duration: const Duration(milliseconds: 160),
            child: Icon(Icons.chevron_right_rounded,
                size: 18, color: scheme.onSurface.withValues(alpha: 0.4)),
          ),
          onTap: () {
            if (!_playlistOpen) store.refresh();
            setState(() => _playlistOpen = !_playlistOpen);
          },
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 170),
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: !_playlistOpen
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.fromLTRB(48, 0, 16, 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final pl in playlists)
                        ListTile(
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          contentPadding: EdgeInsets.zero,
                          title: Text('${pl.name}  ·  ${pl.count}',
                              style: const TextStyle(fontSize: 13)),
                          onTap: () async {
                            final ok = await store.addSong(pl.id, widget.song);
                            if (!mounted) return;
                            Navigator.of(context).pop();
                            _toast(ok ? '已添加到「${pl.name}」' : '添加失败，请重试');
                          },
                        ),
                      if (playlists.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text('还没有歌单',
                              style: TextStyle(
                                  fontSize: 12.5,
                                  color:
                                      scheme.onSurface.withValues(alpha: 0.4))),
                        ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: _createAndAdd,
                          icon: Icon(Icons.add_rounded,
                              size: 16, color: scheme.primary),
                          label: Text('新建歌单',
                              style: TextStyle(
                                  fontSize: 13, color: scheme.primary)),
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  /// Prompts for a name, creates the playlist and adds the track to it.
  Future<void> _createAndAdd() async {
    final store = context.read<LibraryStore>();
    final name = await promptPlaylistName(context);
    if (!mounted || name == null || name.trim().isEmpty) return;
    final created = await store.create(name.trim());
    final ok = await store.addSong(created.id, widget.song);
    if (!mounted) return;
    Navigator.of(context).pop();
    _toast(ok ? '已创建「${created.name}」并添加' : '创建成功但添加失败');
  }

  void _toast(String message) {
    final m = _messenger ?? (mounted ? ScaffoldMessenger.of(context) : null);
    m?.showSnackBar(SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
    ));
  }

  @override
  Widget build(BuildContext context) {
    _messenger = ScaffoldMessenger.of(context);
    final store = context.watch<LibraryStore>();
    final liked = store.isLiked(widget.song);
    final scheme = Theme.of(context).colorScheme;

    PlayerController? player;
    try {
      player = context.watch<PlayerController>();
    } catch (_) {
      player = null;
    }
    final cur = player?.currentSong;
    final isCurrent = cur != null && cur.sameTrack(widget.song);
    final maxH = MediaQuery.sizeOf(context).height * 0.82;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: SingleChildScrollView(
          child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 10),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.song.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 3),
                      Text(widget.song.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12.5,
                              color: scheme.onSurface.withValues(alpha: 0.62))),
                    ],
                  ),
                ),
                if (_busy)
                  const SizedBox(
                      width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
              ],
            ),
          ),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(_status!,
                    style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.primary)),
              ),
            ),
          const SizedBox(height: 6),
          if (isCurrent && player != null)
            _row(
              icon: player.audioRunning
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded,
              label: player.audioRunning ? '暂停播放' : '继续播放',
              onTap: () {
                Navigator.of(context).pop();
                player!.toggle();
              },
            ),
          _row(
            icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            iconColor: liked ? const Color(0xFFE5484D) : null,
            label: liked ? '取消喜欢' : '喜欢',
            onTap: () async {
              await store.toggleLike(widget.song);
              if (mounted) setState(() {});
            },
          ),
          _playlistExpander(scheme),
          _row(
            icon: Icons.playlist_play_rounded,
            label: '下一首播放',
            onTap: () {
              final player = context.read<PlayerController>();
              Navigator.of(context).pop();
              player.playNext(widget.song);
              _toast('已加入优先插播，下一首播放');
            },
          ),
          _row(
            icon: Icons.queue_rounded,
            label: '添加到播放队列',
            onTap: () {
              final player = context.read<PlayerController>();
              Navigator.of(context).pop();
              player.appendToQueue(widget.song);
              _toast('已添加到播放队列');
            },
          ),
          if (widget.song.artist.trim().isNotEmpty && !widget.song.isLocal)
            _row(
              icon: Icons.person_outline_rounded,
              label: '查看歌手',
              onTap: () {
                final host = Navigator.of(context).context;
                Navigator.of(context).pop();
                openArtistByName(host, widget.song.artist);
              },
            ),
          if (widget.song.album.trim().isNotEmpty &&
              !widget.song.isLocal &&
              widget.song.album != '—')
            _row(
              icon: Icons.album_outlined,
              label: '查看专辑',
              onTap: () {
                final host = Navigator.of(context).context;
                Navigator.of(context).pop();
                openAlbumByName(host,
                    albumName: widget.song.album, artist: widget.song.artist);
              },
            ),
          if (!widget.song.isLocal)
            _row(
              icon: Icons.download_rounded,
              label: '下载到本地',
              onTap: _download,
            ),
          if (widget.onRemovedFromPlaylist != null)
            _row(
              icon: Icons.remove_circle_outline_rounded,
              label: '从歌单移除',
              onTap: () {
                Navigator.of(context).pop();
                widget.onRemovedFromPlaylist!();
              },
            ),
          const SizedBox(height: 10),
        ],
          ),
        ),
      ),
    );
  }

  Widget _row({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    Color? iconColor,
    Widget? trailing,
  }) {
    return ListTile(
      dense: true,
      leading: Icon(icon,
          size: 22,
          color: iconColor ?? Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.78)),
      title: Text(label, style: const TextStyle(fontSize: 14.5)),
      trailing: trailing,
      onTap: onTap,
    );
  }

  Future<void> _download() async {
    setState(() {
      _busy = true;
      _status = '正在下载…';
    });
    try {
      final res = await context.read<EngineClient>().download(widget.song);
      if (!mounted) return;
      setState(() {
        _status = res.ok
            ? (res.skipped ? '已在本地：${res.filename}' : '已下载 ${res.sizeText}')
            : '失败：${res.error}';
      });
      if (res.ok) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(res.skipped ? '已存在于本地' : '下载完成：${res.filename}'),
          behavior: SnackBarBehavior.floating,
        ));
      }
    } catch (e) {
      if (mounted) setState(() => _status = '失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

}

Future<String?> promptPlaylistName(BuildContext context, {String? initial}) {
  final ctrl = TextEditingController(text: initial ?? '');
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(initial == null ? '新建歌单' : '重命名歌单'),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        decoration: const InputDecoration(hintText: '歌单名称'),
        onSubmitted: (v) => Navigator.of(ctx).pop(v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.of(ctx).pop(ctrl.text), child: const Text('确定')),
      ],
    ),
  );
}
