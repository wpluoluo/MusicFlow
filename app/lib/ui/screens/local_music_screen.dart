import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/desktop_nav.dart';
import '../../core/engine_client.dart';
import '../../core/library_store.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../responsive.dart';
import '../widgets/song_actions.dart';
import 'settings_screen.dart' show DownloadJobsScreen;

/// Downloaded songs on this device, playable offline with full track menus.
class LocalMusicScreen extends StatefulWidget {
  const LocalMusicScreen({super.key, this.embedded = false});
  final bool embedded;
  @override
  State<LocalMusicScreen> createState() => _LocalMusicScreenState();
}

class _LocalMusicScreenState extends State<LocalMusicScreen> {
  List<LocalTrack> _tracks = [];
  bool _loading = true;
  String _dir = '';
  String _filter = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final engine = context.read<EngineClient>();
      final info = await engine.engineSettings();
      final tracks = await engine.localTracks();
      if (!mounted) return;
      setState(() {
        _dir = (info['downloadDir'] ?? '').toString();
        _tracks = tracks;
      });
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _openDownloadJobs() {
    if (isDesktopLayout(context)) {
      context.read<DesktopNav>().open(
          const PaneEntry(kind: PaneKind.downloadJobs, title: '下载任务'));
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const DownloadJobsScreen()),
    );
  }

  Future<void> _confirmDelete(LocalTrack t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('删除文件'),
        content: Text('确定删除「${t.filename}」？此操作会从磁盘移除该音频文件。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(d).pop(false), child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(d).pop(true), child: const Text('删除')),
        ],
      ),
    );
    if (ok == true && mounted) {
      await context.read<EngineClient>().deleteLocal(t.path);
      if (mounted) _load();
    }
  }

  void _showLocalActions(LocalTrack t, {Offset? position, Rect? anchorRect}) {
    final song = t.toSong();
    final store = context.read<LibraryStore>();
    final player = context.read<PlayerController>();
    final scheme = Theme.of(context).colorScheme;

    if (isDesktopLayout(context)) {
      showSongActions(
        context,
        song,
        fromPointer: position != null,
        anchorRect: anchorRect ??
            (position != null
                ? Rect.fromLTWH(position.dx, position.dy, 1, 1)
                : null),
      );
      return;
    }

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(song.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(song.artist.isEmpty ? t.filename : song.artist),
            ),
            ListTile(
              leading: Icon(store.isLiked(song)
                  ? Icons.favorite_rounded
                  : Icons.favorite_border_rounded),
              title: Text(store.isLiked(song) ? '取消喜欢' : '喜欢'),
              onTap: () {
                Navigator.of(ctx).pop();
                store.toggleLike(song);
              },
            ),
            ListTile(
              leading: const Icon(Icons.playlist_add_rounded),
              title: const Text('用系统菜单添加/收藏'),
              subtitle: const Text('打开完整歌曲操作（加歌单、插播）'),
              onTap: () {
                Navigator.of(ctx).pop();
                showSongActions(context, song);
              },
            ),
            ListTile(
              leading: const Icon(Icons.playlist_play_rounded),
              title: const Text('下一首播放'),
              onTap: () {
                Navigator.of(ctx).pop();
                player.playNext(song);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded,
                  color: Color(0xFFE5484D)),
              title: const Text('删除本地文件',
                  style: TextStyle(color: Color(0xFFE5484D))),
              onTap: () {
                Navigator.of(ctx).pop();
                _confirmDelete(t);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final store = context.watch<LibraryStore>();
    final scheme = Theme.of(context).colorScheme;
    final wide = isDesktopLayout(context);

    final total = _tracks.fold<int>(0, (a, t) => a + t.size);
    final allSongs = _tracks.map((t) => t.toSong()).toList();
    final q = _filter.trim().toLowerCase();
    final visible = <({LocalTrack track, Song song})>[
      for (final t in _tracks)
        if (q.isEmpty ||
            t.filename.toLowerCase().contains(q) ||
            t.toSong().name.toLowerCase().contains(q))
          (track: t, song: t.toSong()),
    ];

    final body = Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(wide ? 20 : 16, 6, 12, 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        '${_tracks.length} 个文件 · ${(total / 1048576).toStringAsFixed(1)} MB · 可直接离线播放',
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface)),
                    const SizedBox(height: 3),
                    Text(_dir,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurface.withValues(alpha: 0.5))),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: _openDownloadJobs,
                icon: const Icon(Icons.downloading_rounded, size: 18),
                label: const Text('下载任务', style: TextStyle(fontSize: 12.5)),
              ),
              IconButton(
                tooltip: '刷新',
                onPressed: _load,
                icon: const Icon(Icons.refresh_rounded, size: 20),
              ),
            ],
          ),
        ),
        if (_tracks.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(wide ? 20 : 16, 0, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 36,
                    child: TextField(
                      onChanged: (v) => setState(() => _filter = v),
                      style: const TextStyle(fontSize: 12.5),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '筛选本地下载…',
                        prefixIcon: const Icon(Icons.search_rounded, size: 17),
                        filled: true,
                        fillColor: scheme.onSurface.withValues(alpha: 0.05),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(vertical: 8),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: allSongs.isEmpty
                      ? null
                      : () => player.playQueue(allSongs, 0),
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: const Text('播放全部',
                      style: TextStyle(fontSize: 12.5)),
                ),
              ],
            ),
          ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _tracks.isEmpty
                  ? Center(
                      child: Text('还没有下载任何歌曲',
                          style: TextStyle(
                              color: scheme.onSurface.withValues(alpha: 0.5))))
                  : visible.isEmpty
                      ? const Center(child: Text('没有匹配的文件'))
                      : ListView.builder(
                          padding: EdgeInsets.only(
                              bottom:
                                  24 + MediaQuery.paddingOf(context).bottom),
                          itemCount: visible.length,
                          itemBuilder: (context, i) {
                            final t = visible[i].track;
                            final s = visible[i].song;
                            final isCurrent = player.currentSong?.sameTrack(s) ??
                                false;
                            final liked = store.isLiked(s);
                            // Index in the full song list so playQueue keeps all.
                            final globalIndex = _tracks.indexOf(t);
                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 1),
                              child: Material(
                                color: isCurrent
                                    ? scheme.primary.withValues(alpha: 0.09)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(12),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(12),
                                  onTap: () {
                                    if (isCurrent) {
                                      player.toggle();
                                    } else if (globalIndex >= 0) {
                                      player.playQueue(allSongs, globalIndex);
                                    }
                                  },
                                  onLongPress: () => _showLocalActions(t),
                                  onSecondaryTapDown: (d) =>
                                      _showLocalActions(t, position: d.globalPosition),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 8),
                                    child: Row(
                                      children: [
                                        Container(
                                          width: 42,
                                          height: 42,
                                          decoration: BoxDecoration(
                                            color: scheme.primary
                                                .withValues(alpha: 0.1),
                                            borderRadius:
                                                BorderRadius.circular(9),
                                          ),
                                          child: Icon(
                                            isCurrent && player.audioRunning
                                                ? Icons.volume_up_rounded
                                                : Icons.audiotrack_rounded,
                                            size: 20,
                                            color: isCurrent
                                                ? scheme.primary
                                                : scheme.onSurface.withValues(
                                                    alpha: 0.55),
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(s.name,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 14,
                                                    fontWeight: FontWeight.w600,
                                                    color: isCurrent
                                                        ? scheme.primary
                                                        : scheme.onSurface,
                                                  )),
                                              const SizedBox(height: 2),
                                              Text(
                                                '${s.artist.isEmpty ? '未知歌手' : s.artist} · ${t.sizeText}',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  color: scheme.onSurface
                                                      .withValues(alpha: 0.58),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: liked ? '取消喜欢' : '喜欢',
                                          visualDensity: VisualDensity.compact,
                                          onPressed: () =>
                                              store.toggleLike(s),
                                          icon: Icon(
                                            liked
                                                ? Icons.favorite_rounded
                                                : Icons.favorite_border_rounded,
                                            size: 18,
                                            color: liked
                                                ? const Color(0xFFE5484D)
                                                : scheme.onSurface.withValues(
                                                    alpha: 0.45),
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: '更多操作',
                                          visualDensity: VisualDensity.compact,
                                          onPressed: () =>
                                              _showLocalActions(t),
                                          icon: Icon(Icons.more_horiz_rounded,
                                              size: 19,
                                              color: scheme.onSurface
                                                  .withValues(alpha: 0.55)),
                                        ),
                                        IconButton(
                                          tooltip: '删除本地文件',
                                          visualDensity: VisualDensity.compact,
                                          icon: Icon(Icons.delete_outline_rounded,
                                              size: 19,
                                              color: scheme.onSurface
                                                  .withValues(alpha: 0.45)),
                                          onPressed: () => _confirmDelete(t),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
        ),
      ],
    );

    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(
        title: const Text('本地下载'),
        actions: [
          TextButton.icon(
            onPressed: _openDownloadJobs,
            icon: const Icon(Icons.downloading_rounded, size: 18),
            label: const Text('下载任务'),
          ),
        ],
      ),
      body: SafeArea(top: false, child: body),
    );
  }
}
