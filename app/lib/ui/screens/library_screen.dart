import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/engine_client.dart';
import '../../core/library_store.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../nav_actions.dart';
import '../responsive.dart';
import '../widgets/cover_tile.dart';
import '../widgets/section_card.dart';
import '../widgets/song_action_sheet.dart';
import '../widgets/song_actions.dart';
import '../widgets/song_tile.dart';

/// "我的音乐" page: stats & cloud pill, local playlist search, four quick cards,
/// compact data management card, lazy four-grid playlist wall and previews.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, this.standalone = false});

  /// Pushed as its own page rather than shown as a tab.
  final bool standalone;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  static const _paletteColors = <Color>[
    Color(0xFFE5484D),
    Color(0xFF3B82F6),
    Color(0xFF8B5CF6),
    Color(0xFF10B981),
    Color(0xFFF59E0B),
    Color(0xFF06B6D4),
    Color(0xFFEC4899),
    Color(0xFF6366F1),
  ];

  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  bool _roamBusy = false;

  /// null = unknown, 0 = logged out, 1 = ok, 2 = last sync had an error.
  int? _syncState;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(context.read<LibraryStore>().refresh());
    });
    unawaited(_loadSyncSummary());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSyncSummary() async {
    try {
      final cfg = await context
          .read<EngineClient>()
          .syncConfig()
          .timeout(const Duration(seconds: 4));
      if (!mounted) return;
      final loggedIn = cfg['loggedIn'] == true;
      final hasErr = (cfg['lastError'] ?? '').toString().isNotEmpty;
      setState(() {
        _syncState = !loggedIn ? 0 : (hasErr ? 2 : 1);
      });
    } catch (_) {}
  }

  void _openCar() => openCarMode(context);

  void _openSettingsPage() => openSettings(context);

  void _openDataSettings() =>
      openSettings(context, initialSection: 'backup');

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LibraryStore>();
    final player = context.watch<PlayerController>();

    final body = LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final pad = pagePadding(context);
        final innerW = (w - pad * 2).clamp(0.0, double.infinity);
        final cross = innerW >= 920 ? 4 : (innerW >= 560 ? 3 : 2);
        final cellW = cross > 0 ? (innerW - (cross - 1) * 12) / cross : 150.0;
        final aspect = cellW / (cellW + 28);

        final q = _query;
        final filtered = [
          for (final p in store.playlists)
            if (q.isEmpty || p.name.toLowerCase().contains(q)) p,
        ];

        return RefreshIndicator(
          onRefresh: () => store.refresh(),
          child: CustomScrollView(
            key: const PageStorageKey('my_music_scroll'),
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(child: _topArea(store, player, w, pad)),
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(pad, 16, pad, 8),
                  child: _playlistsHeader(store.playlists.length,
                      filtered.length, q.isNotEmpty),
                ),
              ),
              if (filtered.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(pad + 4, 4, pad + 4, 12),
                    child: Text(
                      q.isNotEmpty && store.playlists.isNotEmpty
                          ? '没有找到匹配「$_query」的歌单'
                          : '还没有歌单，点右上角新建一个',
                      style: TextStyle(
                          fontSize: 12.5,
                          color: Theme.of(context)
                              .colorScheme
                              .onSurface
                              .withValues(alpha: 0.58)),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: pad),
                  sliver: SliverGrid.builder(
                    gridDelegate:
                        SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cross,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      childAspectRatio: aspect,
                    ),
                    itemCount: filtered.length,
                    itemBuilder: (context, i) {
                      final p = filtered[i];
                      final tint = _paletteColors[
                          p.name.hashCode.abs() % _paletteColors.length];
                      return _PlaylistCard(
                        key: ValueKey('my-playlist-${p.id}'),
                        playlist: p,
                        covers:
                            store.playlistCoverUrls[p.id] ?? const <String>[],
                        accent: tint,
                        showInlinePlay: w < 860,
                        onOpen: () => _openPlaylist(p),
                        onPlay: () => unawaited(_playPlaylist(p)),
                        onMenu: (pos, rect) =>
                            unawaited(_showPlaylistMenu(p, pos, rect)),
                      );
                    },
                  ),
                ),
              if (store.liked.isNotEmpty)
                SliverToBoxAdapter(
                  child: _previewSection(
                    title: '我喜欢的音乐',
                    songs: store.liked,
                    localKind: 'liked',
                    player: player,
                    pad: pad,
                  ),
                ),
              if (store.recent.isNotEmpty)
                SliverToBoxAdapter(
                  child: _previewSection(
                    title: '最近播放',
                    songs: store.recent,
                    localKind: 'recent',
                    player: player,
                    pad: pad,
                  ),
                ),
              SliverToBoxAdapter(
                child: SizedBox(
                    height: 32 + MediaQuery.paddingOf(context).bottom),
              ),
            ],
          ),
        );
      },
    );

    if (widget.standalone) {
      return Scaffold(
        appBar: AppBar(
          leading: IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_back_rounded, size: 22),
          ),
          title: const Text('我的音乐',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          actions: [
            IconButton(
              onPressed: _openCar,
              icon: const Icon(Icons.directions_car_outlined, size: 22),
              tooltip: '车载模式',
            ),
            IconButton(
              onPressed: _openSettingsPage,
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
      child: SafeArea(bottom: false, child: body),
    );
  }

  Widget _playlistsHeader(int total, int shown, bool filtering) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Text('我的歌单',
            style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface)),
        const SizedBox(width: 8),
        Text(filtering ? '$shown / $total 个' : '$total 个',
            style: TextStyle(
                fontSize: 12,
                color: scheme.onSurface.withValues(alpha: 0.58))),
        const Spacer(),
        TextButton.icon(
          onPressed: _createPlaylist,
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          ),
          icon: Icon(Icons.add_rounded, size: 17, color: scheme.primary),
          label: Text('新建',
              style: TextStyle(fontSize: 13, color: scheme.primary)),
        ),
      ],
    );
  }

  Widget _topArea(LibraryStore store, PlayerController player, double width,
      double pad) {
    final scheme = Theme.of(context).colorScheme;
    final secondary = scheme.onSurface.withValues(alpha: 0.62);
    final dark = scheme.brightness == Brightness.dark;

    return Padding(
      padding: EdgeInsets.fromLTRB(pad, widget.standalone ? 8 : 14, pad, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!widget.standalone) ...[
            Row(
              children: [
                Text('我的音乐',
                    style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.2,
                        color: scheme.onSurface)),
                const Spacer(),
                IconButton(
                  tooltip: '车载模式',
                  onPressed: _openCar,
                  icon: const Icon(Icons.directions_car_outlined, size: 23),
                ),
                IconButton(
                  tooltip: '设置',
                  onPressed: _openSettingsPage,
                  icon: const Icon(Icons.settings_outlined, size: 22),
                ),
              ],
            ),
            const SizedBox(height: 6),
          ],
          _statsBanner(store, scheme, secondary, dark),
          const SizedBox(height: 10),
          _localSearchField(scheme),
          const SizedBox(height: 10),
          _quickCards(store, scheme, width - pad * 2, dark),
          const SizedBox(height: 10),
          SectionCard(
            separatorIndent: 60,
            children: [
              sectionCardTile(
                context: context,
                icon: Icons.swap_horiz_rounded,
                title: '数据管理',
                subtitle: '备份、导出与导入',
                color: const Color(0xFFF59E0B),
                onTap: _openDataSettings,
              ),
              sectionCardTile(
                context: context,
                icon: Icons.cleaning_services_rounded,
                title: '清理缓存',
                subtitle: '封面与图片缓存',
                color: const Color(0xFF10B981),
                onTap: () => unawaited(_clearCache()),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _statsBanner(LibraryStore store, ColorScheme scheme, Color secondary,
      bool dark) {
    final (icon, label, tint) = switch (_syncState) {
      1 => (Icons.cloud_done_rounded, '云同步正常', scheme.primary),
      2 => (Icons.cloud_off_rounded, '同步需检查', const Color(0xFFE5484D)),
      0 => (Icons.cloud_queue_rounded, '云同步未登录', secondary),
      _ => (Icons.cloud_sync_rounded, '云同步', scheme.primary),
    };

    Widget stat(String labelText, int value) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$value',
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: scheme.primary,
                  height: 1.1)),
          const SizedBox(height: 3),
          Text(labelText, style: TextStyle(fontSize: 11, color: secondary)),
        ],
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: dark ? 0.13 : 0.09),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: scheme.primary.withValues(alpha: dark ? 0.22 : 0.16)),
      ),
      child: Row(
        children: [
          Expanded(child: stat('歌单', store.playlists.length)),
          Expanded(child: stat('喜欢', store.liked.length)),
          Expanded(child: stat('最近', store.recent.length)),
          InkWell(
            key: const Key('library_cloud_sync_chip'),
            borderRadius: BorderRadius.circular(18),
            onTap: () => openCloudSync(context),
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
              decoration: BoxDecoration(
                color: scheme.surface.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                    color: tint.withValues(alpha: 0.25)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 15, color: tint),
                  const SizedBox(width: 4),
                  Text(label,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: tint)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _localSearchField(ColorScheme scheme) {
    return SizedBox(
      height: 38,
      child: TextField(
        key: const Key('library_search_field'),
        controller: _searchCtrl,
        onChanged: (v) =>
            setState(() => _query = v.trim().toLowerCase()),
        style: TextStyle(fontSize: 13, color: scheme.onSurface),
        decoration: InputDecoration(
          isDense: true,
          hintText: '搜索我的歌单',
          hintStyle: TextStyle(
              fontSize: 12.5,
              color: scheme.onSurface.withValues(alpha: 0.5)),
          prefixIcon: Icon(Icons.search_rounded,
              size: 18, color: scheme.onSurface.withValues(alpha: 0.55)),
          prefixIconConstraints:
              const BoxConstraints(minWidth: 34, minHeight: 34),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  tooltip: '清空',
                  icon: const Icon(Icons.close_rounded, size: 16),
                  onPressed: () {
                    _searchCtrl.clear();
                    setState(() => _query = '');
                  },
                ),
          suffixIconConstraints:
              const BoxConstraints(minWidth: 32, minHeight: 32),
          filled: true,
          fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(19),
            borderSide:
                BorderSide(color: scheme.onSurface.withValues(alpha: 0.08)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(19),
            borderSide:
                BorderSide(color: scheme.onSurface.withValues(alpha: 0.08)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(19),
            borderSide: BorderSide(
                color: scheme.primary.withValues(alpha: 0.5)),
          ),
        ),
      ),
    );
  }

  Widget _quickCards(LibraryStore store, ColorScheme scheme, double availW,
      bool dark) {
    final cards = <Widget>[
      _quickCard(
        icon: Icons.favorite_rounded,
        color: const Color(0xFFE5484D),
        label: '我喜欢的',
        sub: '${store.liked.length} 首',
        dark: dark,
        onTap: () => _openLocalList('我喜欢的音乐', 'liked', store.liked),
      ),
      _quickCard(
        icon: Icons.history_rounded,
        color: const Color(0xFF3B82F6),
        label: '最近播放',
        sub: '${store.recent.length} 首',
        dark: dark,
        onTap: () => _openLocalList('最近播放', 'recent', store.recent),
      ),
      _quickCard(
        icon: Icons.folder_rounded,
        color: const Color(0xFF10B981),
        label: '本地下载',
        sub: '离线可听',
        dark: dark,
        onTap: () => openLocalMusic(context),
      ),
      _quickCard(
        icon: Icons.auto_awesome_rounded,
        color: const Color(0xFF8B5CF6),
        label: '漫游',
        sub: _roamBusy ? '正在生成…' : '按口味播放',
        busy: _roamBusy,
        dark: dark,
        onTap: _startRoam,
      ),
    ];

    if (availW >= 680) {
      return SizedBox(
        height: 88,
        child: Row(
          children: [
            for (var i = 0; i < 4; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(child: cards[i]),
            ],
          ],
        ),
      );
    }
    return Column(
      children: [
        SizedBox(
          height: 84,
          child: Row(
            children: [
              Expanded(child: cards[0]),
              const SizedBox(width: 10),
              Expanded(child: cards[1]),
            ],
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 84,
          child: Row(
            children: [
              Expanded(child: cards[2]),
              const SizedBox(width: 10),
              Expanded(child: cards[3]),
            ],
          ),
        ),
      ],
    );
  }

  Widget _quickCard({
    required IconData icon,
    required Color color,
    required String label,
    required String sub,
    required bool dark,
    required VoidCallback onTap,
    bool busy = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: busy ? null : onTap,
        borderRadius: BorderRadius.circular(16),
        child: Ink(
          decoration: BoxDecoration(
            color: color.withValues(alpha: dark ? 0.16 : 0.11),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: color.withValues(alpha: 0.22)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: dark ? 0.24 : 0.16),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: busy
                    ? Padding(
                        padding: const EdgeInsets.all(9),
                        child: CircularProgressIndicator(
                            strokeWidth: 2.2, color: color),
                      )
                    : Icon(icon, size: 20, color: color),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface)),
                    const SizedBox(height: 3),
                    Text(sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurface.withValues(alpha: 0.62))),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _clearCache() async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await context
        .read<EngineClient>()
        .clearCache()
        .catchError((_) => false);
    imageCache.clear();
    imageCache.clearLiveImages();
    if (!mounted) return;
    messenger.showSnackBar(SnackBar(
      content: Text(ok ? '已清理封面与图片缓存' : '清理失败，请重试'),
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
    ));
  }

  void _openLocalList(String title, String localKind, List<Song> songs) {
    openLocalList(context,
        name: title,
        cover: songs.isNotEmpty ? songs.first.cover : '',
        localKind: localKind);
  }

  Future<void> _startRoam() async {
    if (_roamBusy) return;
    final store = context.read<LibraryStore>();
    setState(() => _roamBusy = true);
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
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('漫游暂时不可用，请稍后再试'),
          behavior: SnackBarBehavior.floating,
          margin: EdgeInsets.fromLTRB(16, 0, 16, 96),
        ));
      }
    } finally {
      if (mounted) setState(() => _roamBusy = false);
    }
  }

  Future<List<Song>> _loadPlaylistTracks(UserPlaylist p) async {
    final store = context.read<LibraryStore>();
    final cached = store.playlistTracksCache[p.id];
    if (cached != null && cached.isNotEmpty) return cached;
    try {
      return await store.engine
          .playlistTracks(p.id)
          .timeout(const Duration(seconds: 12));
    } catch (_) {
      return const <Song>[];
    }
  }

  Future<void> _playPlaylist(UserPlaylist p) async {
    final tracks = await _loadPlaylistTracks(p);
    if (!mounted) return;
    if (tracks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('「${p.name}」里还没有可播放的歌曲'),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
      ));
      return;
    }
    context.read<PlayerController>().playQueue(tracks, 0);
  }

  Future<void> _playNextPlaylist(UserPlaylist p) async {
    final tracks = await _loadPlaylistTracks(p);
    if (!mounted || tracks.isEmpty) return;
    context.read<PlayerController>().playNextList(tracks);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('已加入优先插播（共 ${tracks.length} 首）'),
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
    ));
  }

  Future<void> _createPlaylist() async {
    final name = await promptPlaylistName(context);
    if (!mounted || name == null || name.trim().isEmpty) return;
    await context.read<LibraryStore>().create(name.trim());
  }

  Future<void> _renamePlaylist(UserPlaylist p) async {
    final name = await promptPlaylistName(context, initial: p.name);
    if (!mounted || name == null || name.trim().isEmpty) return;
    await context.read<LibraryStore>().rename(p.id, name.trim());
  }

  Future<void> _deletePlaylist(UserPlaylist p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('删除歌单'),
        content: Text('确定删除「${p.name}」？歌单内的歌曲不会从本地删除。'),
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
    if (ok == true && mounted) {
      await context.read<LibraryStore>().remove(p.id);
    }
  }

  void _openPlaylist(UserPlaylist p) {
    openLocalList(context,
        name: p.name, cover: p.cover, playlistId: p.id);
  }

  Future<void> _showPlaylistMenu(
      UserPlaylist p, Offset? globalPos, Rect? anchorRect) async {
    final scheme = Theme.of(context).colorScheme;
    Widget row(IconData icon, String text, {Color? color}) =>
        Row(
          children: [
            Icon(icon, size: 19, color: color ?? scheme.onSurface.withValues(alpha: 0.78)),
            const SizedBox(width: 12),
            Text(text,
                style: TextStyle(fontSize: 14, color: color)),
          ],
        );

    // Use icon-bearing rows so both popup and sheet stay consistent.
    final popupItems = <PopupMenuEntry<String>>[
      PopupMenuItem(
          value: 'play',
          child: row(Icons.play_arrow_rounded, '播放',
              color: scheme.primary)),
      PopupMenuItem(
          value: 'next',
          child: row(Icons.playlist_play_rounded, '下一首播放')),
      PopupMenuItem(
          value: 'rename',
          child: row(Icons.drive_file_rename_outline_rounded, '重命名')),
      PopupMenuItem(
          value: 'delete',
          child: row(Icons.delete_outline_rounded, '删除歌单',
              color: const Color(0xFFE5484D))),
    ];

    String? choice;
    if (isDesktopLayout(context)) {
      var pos = globalPos;
      if (pos == null) {
        final r = anchorRect;
        pos = r != null ? Offset(r.right, r.bottom) : const Offset(300, 300);
      }
      final right = (MediaQuery.sizeOf(context).width - pos.dx - 4)
          .clamp(0.0, double.infinity);
      choice = await showMenu<String>(
        context: context,
        position: RelativeRect.fromLTRB(pos.dx, pos.dy, right, 0),
        items: popupItems,
      );
    } else {
      choice = await showModalBottomSheet<String>(
        context: context,
        backgroundColor: scheme.surface,
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w700)),
                ),
              ),
              ListTile(
                leading: Icon(Icons.play_arrow_rounded, color: scheme.primary),
                title: const Text('播放'),
                onTap: () => Navigator.of(ctx).pop('play'),
              ),
              ListTile(
                leading: const Icon(Icons.playlist_play_rounded),
                title: const Text('下一首播放'),
                onTap: () => Navigator.of(ctx).pop('next'),
              ),
              ListTile(
                leading: const Icon(Icons.drive_file_rename_outline_rounded),
                title: const Text('重命名'),
                onTap: () => Navigator.of(ctx).pop('rename'),
              ),
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded,
                    color: Color(0xFFE5484D)),
                title: const Text('删除歌单',
                    style: TextStyle(color: Color(0xFFE5484D))),
                onTap: () => Navigator.of(ctx).pop('delete'),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
    }

    if (!mounted || choice == null) return;
    switch (choice) {
      case 'play':
        unawaited(_playPlaylist(p));
        break;
      case 'next':
        unawaited(_playNextPlaylist(p));
        break;
      case 'rename':
        unawaited(_renamePlaylist(p));
        break;
      case 'delete':
        unawaited(_deletePlaylist(p));
        break;
    }
  }

  Widget _previewSection({
    required String title,
    required List<Song> songs,
    required String localKind,
    required PlayerController player,
    required double pad,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pad, 16, pad - 6, 4),
          child: Row(
            children: [
              Text(title,
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface)),
              const Spacer(),
              TextButton(
                onPressed: () => openLocalList(context,
                    name: title,
                    cover: songs.isNotEmpty ? songs.first.cover : '',
                    localKind: localKind),
                style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: scheme.onSurface.withValues(alpha: 0.7)),
                child: const Text('查看全部', style: TextStyle(fontSize: 12.5)),
              ),
              TextButton.icon(
                onPressed: songs.isEmpty
                    ? null
                    : () => player.playQueue(songs, 0),
                style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: scheme.primary),
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: const Text('播放全部', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: pad - 8),
          child: Column(
            children: [
              for (var i = 0; i < songs.length && i < 5; i++) ...[
                Builder(builder: (context) {
                  final s = songs[i];
                  final isCur =
                      player.currentSong?.sameTrack(s) ?? false;
                  return SongTile(
                    song: s,
                    index: i + 1,
                    highlighted: isCur,
                    onTap: () => isCur
                        ? player.toggle()
                        : player.playQueue(songs, i),
                    onShowActions: (rect) => showSongActions(
                        context, s,
                        anchorRect: rect),
                  );
                }),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Playlist card with 2x2 cover collage, fallback letter artwork, hover play
/// button and right-click / long-press menu.
class _PlaylistCard extends StatefulWidget {
  const _PlaylistCard({
    super.key,
    required this.playlist,
    required this.covers,
    required this.accent,
    required this.showInlinePlay,
    required this.onOpen,
    required this.onPlay,
    required this.onMenu,
  });

  final UserPlaylist playlist;
  final List<String> covers;
  final Color accent;
  final bool showInlinePlay;
  final VoidCallback onOpen;
  final VoidCallback onPlay;
  final void Function(Offset? globalPos, Rect? anchorRect) onMenu;

  @override
  State<_PlaylistCard> createState() => _PlaylistCardState();
}

class _PlaylistCardState extends State<_PlaylistCard> {
  bool _hover = false;

  Widget _letterTile(String ch, double fontSize, Color color) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ColoredBox(
      color: color.withValues(alpha: dark ? 0.26 : 0.18),
      child: Center(
        child: Text(
          ch,
          maxLines: 1,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.w800,
            color: dark ? Color.lerp(color, Colors.white, 0.35)! : color,
          ),
        ),
      ),
    );
  }

  String get _firstChar {
    final name = widget.playlist.name.trim();
    return name.isEmpty ? '乐' : name.characters.first;
  }

  Widget _cover() {
    final urls = [
      for (final u in widget.covers)
        if (u.trim().isNotEmpty) u,
    ];
    Widget inner;
    if (urls.isEmpty) {
      if (widget.playlist.cover.trim().isNotEmpty) {
        inner = CoverTile(
          url: widget.playlist.cover,
          seed: widget.playlist.name,
        );
      } else {
        inner = _letterTile(_firstChar, 44, widget.accent);
      }
    } else {
      Widget cell(int i) {
        if (i >= urls.length) {
          return _letterTile('${i + 1}', 20, widget.accent);
        }
        return CoverTile(
          url: urls[i],
          seed: '${widget.playlist.name}-$i',
          radius: 0,
        );
      }

      inner = ColoredBox(
        color: widget.accent.withValues(alpha: 0.2),
        child: Column(
          children: [
            Expanded(
              child: Row(
                children: [
                  Expanded(child: cell(0)),
                  const SizedBox(width: 2),
                  Expanded(child: cell(1)),
                ],
              ),
            ),
            const SizedBox(height: 2),
            Expanded(
              child: Row(
                children: [
                  Expanded(child: cell(2)),
                  const SizedBox(width: 2),
                  Expanded(child: cell(3)),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final showPlay = widget.showInlinePlay || _hover;
    return AspectRatio(
      aspectRatio: 1,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            inner,
            Positioned(
              left: 6,
              bottom: 6,
              child: IgnorePointer(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.58),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text('${widget.playlist.count} 首',
                      style: const TextStyle(
                          fontSize: 10, color: Colors.white, height: 1.2)),
                ),
              ),
            ),
            Positioned(
              top: 6,
              right: 6,
              child: Builder(
                builder: (btnCtx) => Material(
                  color: Theme.of(context)
                      .colorScheme
                      .surface
                      .withValues(alpha: 0.9),
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () {
                      final box = btnCtx.findRenderObject() as RenderBox?;
                      final rect = box != null && box.hasSize
                          ? box.localToGlobal(Offset.zero) & box.size
                          : Rect.zero;
                      widget.onMenu(null, rect);
                    },
                    child: SizedBox(
                      width: 26,
                      height: 26,
                      child: Icon(Icons.more_horiz_rounded,
                          size: 17,
                          color: Theme.of(context).colorScheme.onSurface),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 6,
              bottom: 6,
              child: IgnorePointer(
                ignoring: !showPlay,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 140),
                  opacity: showPlay ? 1 : 0,
                  child: Material(
                    color: Theme.of(context).colorScheme.primary,
                    shape: const CircleBorder(),
                    elevation: 3,
                    child: InkWell(
                      key: const Key('playlist_card_play'),
                      customBorder: const CircleBorder(),
                      onTap: widget.onPlay,
                      child: SizedBox(
                        width: 32,
                        height: 32,
                        child: Icon(Icons.play_arrow_rounded,
                            size: 20,
                            color: Theme.of(context).colorScheme.onPrimary),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onSecondaryTapDown: (d) => widget.onMenu(d.globalPosition, null),
          onLongPressStart: (d) => widget.onMenu(d.globalPosition, null),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: widget.onOpen,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _cover(),
                const SizedBox(height: 4),
                SizedBox(
                  height: 24,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(widget.playlist.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
