import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/engine_client.dart';
import '../../core/desktop_nav.dart';
import '../../core/library_store.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../nav_actions.dart';
import '../widgets/adaptive_card_row.dart';
import '../widgets/cover_tile.dart';
import '../widgets/section_header.dart';
import '../widgets/song_action_sheet.dart';
import '../widgets/song_actions.dart';
import '../responsive.dart';
import '../widgets/song_tile.dart';
import 'car_mode_screen.dart';
import 'rank_screen.dart';
import 'settings_screen.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, this.standalone = false});

  /// Pushed as its own page rather than shown as a tab.
  final bool standalone;
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<LibraryStore>().refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LibraryStore>();
    final player = context.watch<PlayerController>();

    final body = RefreshIndicator(
      onRefresh: store.refresh,
      child: ListView(
        // Leaves room for the floating transport bar.
        padding: EdgeInsets.only(
            bottom: 24 + MediaQuery.paddingOf(context).bottom),
        children: [
          if (!widget.standalone) _header(),
          _quickEntries(),
          if (store.liked.isNotEmpty) _likedSection(store, player),
          _playlistsSection(store),
          if (store.recent.isNotEmpty) _recentSection(store, player),
          _moreSection(),
        ],
      ),
    );

    if (widget.standalone) {
      return Scaffold(
        appBar: AppBar(
          leading: IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_back_rounded, size: 22),
          ),
          title: const Text('我的',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          actions: [
            // The settings entry used to live in the page header, which is
            // replaced by this AppBar on phones — leaving no way in at all.
            IconButton(
              onPressed: _openSettings,
              icon: const Icon(Icons.settings_outlined, size: 22),
              tooltip: '设置',
            ),
          ],
        ),
        body: SafeArea(top: false, child: body),
      );
    }
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: body,
    );
  }

  /// Header used only when this page is a tab.
  Widget _header() {
    return Padding(
      padding: EdgeInsets.fromLTRB(pagePadding(context), 18, 8, 6),
      child: Row(
        children: [
          const Text('我的',
              style: TextStyle(fontSize: 27, fontWeight: FontWeight.w700, letterSpacing: 0.2)),
          const Spacer(),
          IconButton(
            onPressed: _openSettings,
            icon: const Icon(Icons.settings_outlined, size: 22),
            tooltip: '设置',
          ),
        ],
      ),
    );
  }

  void _openSettings() {
    if (isDesktopLayout(context)) {
      context
          .read<DesktopNav>()
          .open(const PaneEntry(kind: PaneKind.settings, title: '设置'));
      return;
    }
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
  }

  /// Utility entries that belong on this page rather than buried in Settings.
  Widget _moreSection() {
    final rows = <({IconData icon, Color tint, String label, String hint, VoidCallback onTap})>[
      (
        icon: Icons.leaderboard_rounded,
        tint: const Color(0xFFA78BFA),
        label: '排行榜',
        hint: '五个平台的榜单',
        onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const RankScreen(standalone: true))),
      ),
      (
        icon: Icons.settings_outlined,
        tint: const Color(0xFF60A5FA),
        label: '设置',
        hint: '播放、音质、主题配色',
        onTap: _openSettings,
      ),
      (
        icon: Icons.swap_horiz_rounded,
        tint: const Color(0xFFF59E0B),
        label: '数据管理',
        hint: '备份、导出、导入',
        // Those controls live in Settings, grouped under one heading.
        onTap: _openSettings,
      ),
      (
        icon: Icons.cleaning_services_rounded,
        tint: const Color(0xFF10B981),
        label: '清理缓存',
        hint: '封面、歌词与图片缓存',
        onTap: _clearCache,
      ),
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(pagePadding(context), 18, pagePadding(context), 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(bottom: 8, left: 2),
            child: Text('更多',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          ),
          Container(
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              children: [
                for (var i = 0; i < rows.length; i++) ...[
                  if (i > 0)
                    Divider(
                        height: 1,
                        indent: 52,
                        color: Colors.white.withValues(alpha: 0.06)),
                  ListTile(
                    dense: true,
                    onTap: rows[i].onTap,
                    leading: Icon(rows[i].icon, size: 20, color: rows[i].tint),
                    title: Text(rows[i].label,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600)),
                    subtitle: Text(rows[i].hint,
                        style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.white.withValues(alpha: 0.42))),
                    trailing: Icon(Icons.chevron_right_rounded,
                        size: 18,
                        color: Colors.white.withValues(alpha: 0.25)),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Clears artwork, lyric and image caches. Playlists and downloads are untouched.
  Future<void> _clearCache() async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await context.read<EngineClient>().clearCache().catchError((_) => false);
    if (!mounted) return;
    messenger.showSnackBar(SnackBar(
      content: Text(ok ? '缓存已清理' : '清理失败，请重试'),
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
    ));
  }

  Widget _quickEntries() {
    final store = context.read<LibraryStore>();
    final entries = [
      _Entry(Icons.favorite_rounded, const Color(0xFFE5484D), '我喜欢的', '${store.liked.length}',
          () => _openLocalList('我喜欢的音乐', 'liked', store.liked)),
      _Entry(Icons.history_rounded, const Color(0xFF3B82F6), '最近播放', '${store.recent.length}',
          () => _openLocalList('最近播放', 'recent', store.recent)),
      _Entry(Icons.folder_rounded, const Color(0xFF10B981), '本地下载', '',
          () => openLocalMusic(context)),
      _Entry(Icons.auto_awesome_rounded, const Color(0xFF8B5CF6), '漫游', '按口味播放',
          () => _startRoam(store)),
      _Entry(Icons.directions_car_rounded, const Color(0xFF6366F1), '车载模式', '',
          () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const CarModeScreen()))),
      _Entry(Icons.download_done_rounded, const Color(0xFFF59E0B), '下载任务', '',
          () {
            if (isDesktopLayout(context)) {
              context.read<DesktopNav>().open(
                  const PaneEntry(kind: PaneKind.downloadJobs, title: '下载任务'));
              return;
            }
            Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const DownloadJobsScreen()));
          }),
    ];
    return AdaptiveCardRow(
      itemCount: entries.length,
      cardWidth: 108,
      cardHeight: 96,
      spacing: 10,
      runSpacing: 10,
      itemBuilder: (context, i) {
        final e = entries[i];
        return GestureDetector(
          onTap: e.onTap,
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Icon(e.icon, color: e.color, size: 22),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(e.label,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600)),
                    if (e.count.isNotEmpty)
                      Text(e.count,
                          style: TextStyle(
                              fontSize: 11,
                              color:
                                  Colors.white.withValues(alpha: 0.4))),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Starts a roaming queue from the local listening profile.
  Future<void> _startRoam(LibraryStore store) async {
    try {
      final songs = await store.engine.roam(mode: 'mixed', limit: 40);
      if (!mounted) return;
      if (songs.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('还没有足够的收听记录，先随便听几首吧'),
          behavior: SnackBarBehavior.floating,
          margin: EdgeInsets.fromLTRB(16, 0, 16, 96),
        ));
        return;
      }
      context.read<PlayerController>().playQueue(songs, 0);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('漫游失败：$e'),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
        ));
      }
    }
  }

  void _openLocalList(String title, String localKind, List<Song> songs) {
    openLocalList(context,
        name: title,
        cover: songs.isNotEmpty ? songs.first.cover : '',
        localKind: localKind);
  }

  Widget _likedSection(LibraryStore store, PlayerController player) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: '我喜欢的音乐'),
        for (var i = 0; i < store.liked.length && i < 5; i++)
          SongTile(
            song: store.liked[i],
            index: i + 1,
            highlighted: player.currentSong?.key == store.liked[i].key,
            onTap: () => player.playQueue(store.liked, i),
            onShowActions: (rect) => _actions(store.liked[i], rect),
          ),
      ],
    );
  }

  Widget _playlistsSection(LibraryStore store) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: '我的歌单',
          subtitle: '${store.playlists.length} 个',
          moreLabel: '新建',
          onMore: _createPlaylist,
        ),
        if (store.playlists.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Text('还没有歌单，点右上角新建一个',
                style: TextStyle(fontSize: 12.5, color: Colors.white.withValues(alpha: 0.4))),
          )
        else
          AdaptiveCardRow(
            itemCount: store.playlists.length + 1,
            cardWidth: 128,
            cardHeight: 176,
            itemBuilder: (context, i) {
              if (i == store.playlists.length) return _createTile();
              final p = store.playlists[i];
              return GestureDetector(
                onLongPress: () => _playlistMenu(p),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CoverTile(
                      url: p.cover,
                      seed: p.name,
                      size: 128,
                      onTap: () => _openPlaylist(p),
                      overlay: Align(
                        alignment: Alignment.bottomRight,
                        child: Container(
                          margin: const EdgeInsets.all(6),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text('${p.count} 首',
                              style: const TextStyle(fontSize: 9.5)),
                        ),
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(p.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5, height: 1.3)),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _createTile() {
    return SizedBox(
      width: 128,
      child: GestureDetector(
        onTap: _createPlaylist,
        child: Column(
          children: [
            Container(
              width: 128,
              height: 128,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
              ),
              child: Icon(Icons.add_rounded,
                  size: 30, color: Colors.white.withValues(alpha: 0.4)),
            ),
            const SizedBox(height: 7),
            Text('新建歌单',
                style: TextStyle(fontSize: 12.5, color: Colors.white.withValues(alpha: 0.5))),
          ],
        ),
      ),
    );
  }

  Future<void> _createPlaylist() async {
    final name = await promptPlaylistName(context);
    if (name == null || name.trim().isEmpty) return;
    await context.read<LibraryStore>().create(name.trim());
  }

  void _playlistMenu(UserPlaylist p) {
    final scheme = Theme.of(context).colorScheme;
    showModalBottomSheet(
      context: context,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(p.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline_rounded),
              title: const Text('重命名'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final name = await promptPlaylistName(context, initial: p.name);
                if (name != null && name.trim().isNotEmpty) {
                  await context.read<LibraryStore>().rename(p.id, name.trim());
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded, color: Color(0xFFE5484D)),
              title: const Text('删除歌单', style: TextStyle(color: Color(0xFFE5484D))),
              onTap: () async {
                Navigator.of(ctx).pop();
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (d) => AlertDialog(
                    title: const Text('删除歌单'),
                    content: Text('确定删除「${p.name}」？歌单内的歌曲不会从本地删除。'),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.of(d).pop(false), child: const Text('取消')),
                      FilledButton(
                          onPressed: () => Navigator.of(d).pop(true), child: const Text('删除')),
                    ],
                  ),
                );
                if (ok == true && mounted) {
                  await context.read<LibraryStore>().remove(p.id);
                }
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _openPlaylist(UserPlaylist p) async {
    openLocalList(context,
        name: p.name, cover: p.cover, playlistId: p.id);
  }

  Widget _recentSection(LibraryStore store, PlayerController player) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: '最近播放',
          subtitle: '${store.recent.length} 首',
          moreLabel: '播放全部',
          onMore: () => player.playQueue(store.recent, 0),
        ),
        for (var i = 0; i < store.recent.length && i < 5; i++)
          SongTile(
            song: store.recent[i],
            highlighted: player.currentSong?.key == store.recent[i].key,
            onTap: () => player.playQueue(store.recent, i),
            onShowActions: (rect) => _actions(store.recent[i], rect),
          ),
      ],
    );
  }

  void _actions(Song song, Rect anchorRect) {
    showSongActions(context, song, anchorRect: anchorRect);
  }
}

class _Entry {
  const _Entry(this.icon, this.color, this.label, this.count, this.onTap);
  final IconData icon;
  final Color color;
  final String label;
  final String count;
  final VoidCallback onTap;
}
