import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/engine_client.dart';
import '../../core/desktop_nav.dart';
import '../../core/library_store.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../nav_actions.dart';
import '../responsive.dart';
import '../widgets/adaptive_card_row.dart';
import '../widgets/cover_tile.dart';
import '../widgets/section_header.dart';
import '../widgets/song_actions.dart';
import '../widgets/song_tile.dart';
import 'library_screen.dart';
import 'my_playlists_screen.dart';
import 'car_mode_screen.dart';
import 'search_screen.dart';

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({super.key});
  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen> {
  List<Playlist> _playlists = [];
  List<Song> _hot = [];

  /// Start offset of the visible slice of [_playlists], advanced by 换一批.
  int _playlistOffset = 0;
  static const _playlistWindow = 20;

  /// Advances to the next batch of recommendations.
  void _shufflePlaylists() {
    if (_playlists.length <= _playlistWindow) {
      // Not enough to rotate: reshuffle in place so the action still does
      // something visible.
      setState(() {
        _playlists = List<Playlist>.of(_playlists)..shuffle();
      });
      return;
    }
    setState(() {
      _playlistOffset =
          (_playlistOffset + _playlistWindow) % _playlists.length;
    });
  }

  /// The slice currently on screen.
  List<Playlist> get _visiblePlaylists {
    if (_playlists.length <= _playlistWindow) return _playlists;
    final out = <Playlist>[];
    for (var i = 0; i < _playlistWindow; i++) {
      out.add(_playlists[(_playlistOffset + i) % _playlists.length]);
    }
    return out;
  }
  bool _loading = true;
  String? _error;

  /// Inline search state. The bar expands in place instead of pushing a page:
  /// desktop already behaves this way and a phone should not feel different.
  final _searchCtrl = TextEditingController();
  bool _searchOpen = false;
  String _searchQuery = '';
  List<String> _hotKeywords = const [];

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  /// Opens the inline search and loads suggestion words once.
  Future<void> _openSearch() async {
    setState(() => _searchOpen = true);
    if (_hotKeywords.isNotEmpty) return;
    try {
      final kw = await context.read<EngineClient>().hotKeywords();
      if (mounted) setState(() => _hotKeywords = kw);
    } catch (_) {}
  }

  void _closeSearch() {
    setState(() {
      _searchOpen = false;
      _searchQuery = '';
      _searchCtrl.clear();
    });
  }

  void _submitSearch(String raw) {
    final q = raw.trim();
    if (q.isEmpty) return;
    setState(() => _searchQuery = q);
  }

  /// Prefix-matching suggestions from hot keywords plus recent history.
  ///
  /// Cheap and instant: no network call while typing, which is what makes a
  /// suggestion list feel responsive rather than laggy.
  List<String> get _suggestions {
    final q = _searchCtrl.text.trim().toLowerCase();
    if (q.isEmpty) return _hotKeywords.take(10).toList();
    return _hotKeywords
        .where((k) => k.toLowerCase().contains(q))
        .take(8)
        .toList();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final engine = context.read<EngineClient>();
    // Load the three sections independently: a failing chart should not blank
    // out the whole home page when recommendations are available.
    List<Playlist> playlists = const [];
    List<Song> hot = const [];
    List<String> keywords = const [];
    Object? firstError;

    await Future.wait([
      engine.discover().then((v) => playlists = v).catchError((Object e) {
        firstError ??= e;
        return <Playlist>[];
      }),
      engine
          .hotSongs('netease', limit: 20)
          .then((v) => hot = v)
          .catchError((Object e) {
        firstError ??= e;
        return <Song>[];
      }),
      engine.hotKeywords().then((v) => keywords = v).catchError((Object e) {
        firstError ??= e;
        return <String>[];
      }),
    ]);

    if (!mounted) return;
    setState(() {
      _playlists = playlists;
      _hot = hot;
      // Only surface an error when nothing at all could be loaded.
      if (playlists.isEmpty && hot.isEmpty && keywords.isEmpty) {
        final startErr = engine.lastStartError;
        _error = startErr ?? firstError?.toString() ?? '加载失败';
      } else {
        _error = null;
      }
      _loading = false;
    });
    // Ask the engine to self-check so the error view can say what actually
    // failed instead of a generic "加载失败".
    if (_error != null) {
      try {
        final info = await context.read<EngineClient>().diagnose();
        if (mounted) setState(() => _diag = info);
      } catch (_) {
        // The engine is unreachable; the message above already covers it.
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // The home page is never replaced. Search renders as an overlay above it, so
    // dismissing returns to the exact same scroll position instead of a rebuilt
    // page — and the search field itself never moves.
    final home = RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: _header()),
          if (_loading)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _errorView(),
            )
          else ...[
            SliverToBoxAdapter(child: _entryCards(scheme)),
            SliverToBoxAdapter(child: _roamRow(scheme)),
            if (_playlists.isNotEmpty) SliverToBoxAdapter(child: _playlistGrid(scheme)),
            SliverToBoxAdapter(child: _recentSection(scheme)),
            if (_hot.isNotEmpty) SliverToBoxAdapter(child: _hotList(scheme)),
            SliverToBoxAdapter(
              child: SizedBox(
                  height: 24 + MediaQuery.paddingOf(context).bottom),
            ),
          ],
        ],
      ),
    );

    // No overlay: hand the page straight back. Wrapping it in a Stack here made
    // the whole screen collapse to zero height on a phone, because a Stack whose
    // children are all positioned sizes itself to nothing.
    if (!_searchOpen) return home;

    return Stack(
      fit: StackFit.expand,
      children: [
        // The page stays alive underneath.
        Positioned.fill(child: home),
        Positioned.fill(
            child: _SearchOverlay(
              controller: _searchCtrl,
              suggestions: _suggestions,
              query: _searchQuery,
              onQueryChanged: (v) => setState(() => _searchQuery = ''),
              onSubmitted: _submitSearch,
              onPickSuggestion: (word) {
                _searchCtrl.text = word;
                _submitSearch(word);
              },
              onClose: _closeSearch,
            ),
        ),
      ],
    );
  }

  Widget _header() {
    final scheme = Theme.of(context).colorScheme;
    final hour = DateTime.now().hour;
    final greet = hour < 6
        ? '夜深了'
        : hour < 12
            ? '早上好'
            : hour < 18
                ? '下午好'
                : '晚上好';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(greet,
              style: TextStyle(fontSize: 13, color: scheme.onSurface.withValues(alpha: 0.45))),
          const SizedBox(height: 4),
          Row(
            children: [
              const Text('发现音乐',
                  style: TextStyle(fontSize: 27, fontWeight: FontWeight.w700, letterSpacing: 0.2)),
              const Spacer(),
              // Car mode lives here because mounting the phone is a
              // before-you-drive action, and this is the one screen the driver
              // always starts from. It is large and clearly separated from the
              // profile button so it is not tapped by accident.
              IconButton(
                tooltip: '车载模式',
                onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const CarModeScreen())),
                icon: const Icon(Icons.directions_car_rounded, size: 24),
              ),
              IconButton(
                tooltip: '我的',
                onPressed: () {
                  if (isDesktopLayout(context)) {
                    context.read<DesktopNav>().selectSection(3);
                    return;
                  }
                  Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => const LibraryScreen(standalone: true)));
                },
                icon: const Icon(Icons.account_circle_outlined, size: 24),
              ),
            ],
          ),
          // Search bar rather than a bare icon: a field-shaped target is what
          // people reach for, and it states what can be searched.
          if (!isDesktopLayout(context)) ...[
            const SizedBox(height: 12),
            const _SearchBar(),
          ],
        ],
      ),
    );
  }

  /// Large entry cards, the way desktop libraries surface the three places
  /// people actually go: their likes, their history, and recently added music.
  Widget _entryCards(ColorScheme scheme) {
    final store = context.watch<LibraryStore>();
    // Four cards across, as the reference shows: near-square body, centred
    // icon, label at the bottom left. Equal widths are right here — the rhythm
    // is the point, not a fake hierarchy.
    final cards = <Widget>[
      _BigCard(
        title: '我的歌单',
        subtitle: '${store.playlists.length} 个',
        icon: Icons.queue_music_rounded,
        tint: scheme.primary,
        index: 0,
        onTap: _openMyPlaylists,
      ),
      _BigCard(
        title: '我喜欢的',
        subtitle: '${store.liked.length} 首',
        icon: Icons.favorite_rounded,
        tint: const Color(0xFFE5484D),
        index: 1,
        onTap: () => openLocalList(context,
            name: '我喜欢的音乐',
            cover: store.liked.isNotEmpty ? store.liked.first.cover : '',
            tracks: store.liked),
      ),
      _BigCard(
        title: '最近播放',
        subtitle: '${store.recent.length} 首',
        icon: Icons.history_rounded,
        tint: const Color(0xFF10B981),
        index: 2,
        onTap: () => openLocalList(context,
            name: '最近播放',
            cover: store.recent.isNotEmpty ? store.recent.first.cover : '',
            tracks: store.recent),
      ),
      _BigCard(
        title: '本地下载',
        subtitle: '离线可听',
        icon: Icons.folder_rounded,
        tint: const Color(0xFF8B5CF6),
        index: 3,
        onTap: () => openLocalMusic(context),
      ),
    ];
    // A phone gives each card roughly 85px, so the row is shorter there; the
    // same 150px height that breathes on a desktop just looks stretched.
    final compact = MediaQuery.sizeOf(context).width < 720;
    return Padding(
      padding: EdgeInsets.fromLTRB(compact ? 12 : 16, 10, compact ? 12 : 16, 0),
      child: _cardRow(cards, height: compact ? 112 : 150),
    );
  }

  /// Four cards across, equal widths.
  Widget _cardRow(List<Widget> cards, {required double height}) {
    return SizedBox(
      height: height,
      child: Row(
        children: [
          for (var i = 0; i < cards.length; i++) ...[
            if (i > 0) SizedBox(width: cards.length > 3 && height < 100 ? 7 : 9),
            Expanded(child: cards[i]),
          ],
        ],
      ),
    );
  }

  /// Which roam mode is currently fetching, if any.
  String? _roamBusy;

  Widget _roamRow(ColorScheme scheme) {
    final modes = <({String mode, String label, IconData icon, Color tint})>[
      (mode: 'mixed', label: '漫游', icon: Icons.auto_awesome_rounded, tint: scheme.primary),
      (mode: 'familiar', label: '常听的', icon: Icons.headphones_rounded, tint: const Color(0xFFE5484D)),
      (mode: 'discover', label: '发现', icon: Icons.explore_rounded, tint: const Color(0xFF8B5CF6)),
      (mode: 'recent', label: '继续听', icon: Icons.history_toggle_off_rounded, tint: const Color(0xFF10B981)),
    ];
    final cards = <Widget>[
      for (var i = 0; i < modes.length; i++)
        _SmallCard(
          title: modes[i].label,
          icon: modes[i].icon,
          tint: modes[i].tint,
          busy: _roamBusy == modes[i].mode,
          index: i,
          onTap: () => _startRoam(modes[i].mode),
        ),
    ];
    // Half the height of the row above: same rhythm, clearly secondary.
    final compact = MediaQuery.sizeOf(context).width < 720;
    return Padding(
      padding: EdgeInsets.fromLTRB(compact ? 12 : 16, 8, compact ? 12 : 16, 2),
      child: _cardRow(cards, height: compact ? 56 : 74),
    );
  }

  /// Fetches a roam queue and starts playing it.
  Future<void> _startRoam(String mode) async {
    if (_roamBusy != null) return;
    setState(() => _roamBusy = mode);
    try {
      final songs = await context.read<EngineClient>().roam(mode: mode, limit: 40);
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
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('漫游失败：$e'),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
      ));
    } finally {
      if (mounted) setState(() => _roamBusy = null);
    }
  }

  /// Opens the playlist index: a pane on desktop, a page on a phone.
  void _openMyPlaylists() {
    if (isDesktopLayout(context)) {
      context.read<DesktopNav>().open(
          const PaneEntry(kind: PaneKind.myPlaylists, title: '我的歌单'));
      return;
    }
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const MyPlaylistsScreen()));
  }

  /// Roaming entry points.
  ///
  /// Each card asks the engine to build a queue from the local listening
  /// profile, so pressing it plays immediately instead of opening another list.
  Widget _playlistGrid(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: '推荐歌单',
          subtitle: '${_playlists.length} 个',
          onRefresh: _shufflePlaylists,
          onMore: () {
            if (isDesktopLayout(context)) {
              context.read<DesktopNav>().open(PaneEntry(
                    kind: PaneKind.playlistGrid,
                    title: '推荐歌单',
                    playlists: _playlists,
                  ));
              return;
            }
            Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => PlaylistGridScreen(playlists: _playlists, title: '推荐歌单')));
          },
        ),
        Builder(
          builder: (context) {
            // Sized per screen: a phone fits three of these across, a desktop
            // several more, and the metal tile must match the card or the text
            // detaches from the artwork.
            final compact = MediaQuery.sizeOf(context).width < 720;
            final cardW = compact ? 116.0 : 140.0;
            return AdaptiveCardRow(
          itemCount: _visiblePlaylists.length,
          cardWidth: cardW,
          cardHeight: cardW + 64,
          itemBuilder: (context, i) {
            final p = _visiblePlaylists[i];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CoverTile(
                  url: p.cover,
                  seed: p.name,
                  size: cardW,
                  badge: _sourceBadge(p.source, scheme),
                  onTap: () => openPlaylist(context,
                      source: p.source,
                      id: p.id,
                      name: p.name,
                      cover: p.cover),
                ),
                const SizedBox(height: 7),
                Text(p.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, height: 1.3)),
                if (p.playCountText.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(p.playCountText,
                        style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurface.withValues(alpha: 0.35))),
                  ),
              ],
            );
          },
              );
          },
        ),
      ],
    );
  }

  Widget _sourceBadge(String source, ColorScheme scheme) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(source,
            style: TextStyle(
                fontSize: 9, color: scheme.onSurface.withValues(alpha: 0.85), fontWeight: FontWeight.w600)),
      );

  /// Recently played, with a play-all action. This is the list people expect to
  /// resume from, so it gets a first-class entry rather than only living in the
  /// library tab.
  Widget _recentSection(ColorScheme scheme) {
    final store = context.watch<LibraryStore>();
    final player = context.watch<PlayerController>();
    if (store.recent.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: '最近播放',
          subtitle: '${store.recent.length} 首',
          moreLabel: '播放全部',
          onMore: () => player.playQueue(store.recent, 0),
        ),
        for (var i = 0; i < store.recent.length && i < 6; i++)
          SongTile(
            song: store.recent[i],
            index: i + 1,
            highlighted: player.currentSong?.key == store.recent[i].key,
            onTap: () => player.playQueue(store.recent, i),
            onShowActions: (rect) => _showSongActions(store.recent[i], rect),
          ),
      ],
    );
  }

  Widget _hotList(ColorScheme scheme) {
    final player = context.watch<PlayerController>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: '热歌榜', subtitle: '网易云'),
        for (var i = 0; i < _hot.length; i++)
          SongTile(
            song: _hot[i],
            index: i + 1,
            highlighted: player.currentSong?.key == _hot[i].key,
            onTap: () {
              player.playSong(_hot[i], context: _hot);
            },
            onShowActions: (rect) => _showSongActions(_hot[i], rect),
          ),
      ],
    );
  }

  void _showSongActions(Song song, Rect anchorRect) {
    showSongActions(context, song, anchorRect: anchorRect);
  }

  /// Diagnostics gathered on the last failed load.
  Map<String, dynamic>? _diag;

  Widget _errorView() {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, size: 46, color: Colors.white24),
            const SizedBox(height: 12),
            Text(_error!,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13.5)),
            if (_diag != null) ...[
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: scheme.onSurface.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: scheme.onSurface.withValues(alpha: 0.08)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _diagRow('域名解析', _diag!['dns'] == true
                        ? '正常'
                        : (_diag!['dnsError']?.toString() ?? '失败')),
                    _diagRow('外网访问', _diag!['http'] == true
                        ? '正常 (HTTP ${_diag!['httpStatus']})'
                        : (_diag!['httpError']?.toString() ?? '失败')),
                    _diagRow('数据文件', _diag!['libraryExists'] == true
                        ? '已创建'
                        : '尚未创建'),
                    _diagRow('存放位置',
                        _diag!['libraryPath']?.toString() ?? '未知'),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 18),
            FilledButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      ),
    );
  }

  Widget _diagRow(String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(label,
                style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurface.withValues(alpha: 0.45))),
          ),
          Expanded(
            child: Text(value,
                style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurface.withValues(alpha: 0.72))),
          ),
        ],
      ),
    );
  }
}

class PlaylistGridScreen extends StatelessWidget {
  const PlaylistGridScreen({
    super.key,
    required this.playlists,
    required this.title,
    this.embedded = false,
  });
  final List<Playlist> playlists;
  final String title;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    // Cap the tile width rather than fixing the column count: on a wide window
    // two columns produced absurdly large covers.
    final body = LayoutBuilder(
      builder: (context, c) {
        final available = c.maxWidth - 32;
        final columns = (available / 190).floor().clamp(2, 7);
        return GridView.builder(
        padding: const EdgeInsets.all(16),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: 16,
          crossAxisSpacing: 16,
          childAspectRatio: 0.74,
        ),
        itemCount: playlists.length,
        itemBuilder: (context, i) {
          final p = playlists[i];
          return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: CoverTile(
                    url: p.cover,
                    seed: p.name,
                    onTap: () => openPlaylist(context,
                        source: p.source,
                        id: p.id,
                        name: p.name,
                        cover: p.cover),
                  ),
                ),
                const SizedBox(height: 7),
                Text(p.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, height: 1.3)),
              ],
            );
        },
        );
      },
    );

    if (embedded) return body;
    return Scaffold(appBar: AppBar(title: Text(title)), body: body);
  }
}

/// Big rounded shortcut card with a gradient and an icon, matching how desktop
/// libraries present the main destinations.

/// Interactive card surface.
///
/// Three behaviours, all subtle: it fades and rises slightly when it first
/// appears, lifts with a deeper shadow under the pointer, and presses down under
/// a finger. Without them a card is just a picture — with them it reads as
/// something you can hit.
class _Pressable extends StatefulWidget {
  const _Pressable({
    required this.child,
    required this.onTap,
    this.radius = 16,
    this.index = 0,
  });

  final Widget child;
  final VoidCallback onTap;
  final double radius;

  /// Position in the row, used to stagger the entrance.
  final int index;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable>
    with SingleTickerProviderStateMixin {
  bool _down = false;
  bool _hover = false;
  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  late final Animation<double> _fade = CurvedAnimation(
    parent: _enter,
    curve: Interval(
      (widget.index * 0.10).clamp(0.0, 0.5),
      1.0,
      curve: Curves.easeOut,
    ),
  );

  @override
  void initState() {
    super.initState();
    // A short delay per column makes the block assemble itself rather than
    // appear all at once.
    Future<void>.delayed(Duration(milliseconds: 40 * widget.index), () {
      if (mounted) _enter.forward();
    });
  }

  @override
  void dispose() {
    _enter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Press beats hover: a finger is unambiguous, a pointer is not.
    final scale = _down ? 0.955 : (_hover ? 1.015 : 1.0);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        onTap: widget.onTap,
        child: AnimatedBuilder(
          animation: _enter,
          builder: (context, child) => Opacity(
            opacity: _fade.value,
            child: Transform.translate(
              offset: Offset(0, (1 - _fade.value) * 14),
              child: child,
            ),
          ),
          child: AnimatedScale(
            scale: scale,
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(widget.radius),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black
                        .withValues(alpha: _hover ? 0.42 : 0.26),
                    blurRadius: _hover ? 26 : 16,
                    offset: Offset(0, _hover ? 10 : 6),
                  ),
                ],
              ),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

/// The upper-row card.
///
/// Vivid, near-opaque gradient rather than a tinted glass wash: the earlier
/// version blended down into the dark page and came out muddy. A centred icon
/// disc and a bottom-left label match the reference layout, and a soft highlight
/// drifts inside so the surface is alive rather than flat.
class _BigCard extends StatefulWidget {
  const _BigCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.tint,
    required this.onTap,
    this.index = 0,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color tint;
  final VoidCallback onTap;
  final int index;

  @override
  State<_BigCard> createState() => _BigCardState();
}

class _BigCardState extends State<_BigCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _drift = AnimationController(
    vsync: this,
    // Different periods per card so the row shimmers instead of pulsing together.
    duration: Duration(milliseconds: 4200 + widget.index * 620),
  )..repeat();

  @override
  void dispose() {
    _drift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tint = widget.tint;
    final phase = widget.index * 1.7;
    return _Pressable(
      onTap: widget.onTap,
      radius: 18,
      index: widget.index,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              // Opaque at both ends, with the far stop lightened toward white so
              // the card keeps the reference's glow instead of going flat.
              colors: [
                tint,
                Color.lerp(tint, Colors.white, 0.28)!,
              ],
            ),
          ),
          child: Stack(
            children: [
              // One pre-built glow layer, rotated. Rotation is a matrix
              // transform: the gradient is rasterised once and reused, so no
              // per-frame re-shading and the motion stays smooth.
              Positioned.fill(
                child: RepaintBoundary(
                  child: LayoutBuilder(
                    builder: (context, c) {
                      // A soft circle that fades to fully transparent, so its own
                      // edge is invisible wherever it travels. Moving it with
                      // Transform.translate is a compositor-only operation: the
                      // gradient is rasterised once and reused.
                      final d = c.maxWidth > c.maxHeight ? c.maxWidth : c.maxHeight;
                      final size = d * 1.15;
                      return AnimatedBuilder(
                        animation: _drift,
                        builder: (context, child) {
                          final t = _drift.value * 2 * 3.1415926 + phase * 1;
                          return Transform.translate(
                            offset: Offset(
                              math.cos(t) * c.maxWidth * 0.26 * 1,
                              math.sin(t * 1.15) * c.maxHeight * 0.30,
                            ),
                            child: child,
                          );
                        },
                        child: Center(
                          child: SizedBox(
                            width: size,
                            height: size,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: RadialGradient(colors: [
                                  Colors.white.withValues(alpha: 0.4),
                                  Colors.white.withValues(alpha: 0.11),
                                  Colors.white.withValues(alpha: 0),
                                ], stops: const [0.0, 0.45, 1.0]),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              // Static: the icon is the anchor of the card. Only the light
              // behind it moves, so the label and glyph stay easy to read.
              Center(
                child: LayoutBuilder(
                  builder: (context, c) {
                    final side = c.maxWidth < 110 ? 36.0 : 54.0;
                    return Container(
                      width: side,
                      height: side,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(alpha: 0.26),
                      ),
                      child: Icon(widget.icon,
                          size: side * 0.48, color: Colors.white),
                    );
                  },
                ),
              ),
              Positioned(
                left: 10,
                right: 8,
                bottom: 9,
                child: LayoutBuilder(
                  builder: (context, c) {
                    // Narrow cards get smaller type rather than an ellipsis:
                    // "我的歌单" must fit at four-across on a phone.
                    final narrow = c.maxWidth < 110;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: narrow ? 11.5 : 14,
                                height: 1.15,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                                decoration: TextDecoration.none)),
                        SizedBox(height: narrow ? 1 : 2),
                        Text(widget.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: narrow ? 9 : 10.5,
                                height: 1.1,
                                color: Colors.white.withValues(alpha: 0.82),
                                decoration: TextDecoration.none)),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The lower-row card: the same card, half the height.
///
/// Keeps the gradient, the centred disc and the bottom-left label — only the
/// proportions change. Making these thin pills is what broke the rhythm last
/// time: they stopped reading as cards at all.
class _SmallCard extends StatefulWidget {
  const _SmallCard({
    required this.title,
    required this.icon,
    required this.tint,
    required this.busy,
    required this.onTap,
    this.index = 0,
  });

  final String title;
  final IconData icon;
  final Color tint;
  final bool busy;
  final VoidCallback onTap;
  final int index;

  @override
  State<_SmallCard> createState() => _SmallCardState();
}

class _SmallCardState extends State<_SmallCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _drift = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: 5200 + widget.index * 480),
  )..repeat();

  @override
  void dispose() {
    _drift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tint = widget.tint;
    final phase = widget.index * 2.1;
    return _Pressable(
      onTap: widget.busy ? () {} : widget.onTap,
      radius: 15,
      index: widget.index,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(15),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(15),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color.lerp(tint, Colors.black, 0.22)!,
                Color.lerp(tint, Colors.white, 0.12)!,
              ],
            ),
          ),
          child: Stack(
            children: [
              Positioned.fill(
                child: RepaintBoundary(
                  child: LayoutBuilder(
                    builder: (context, c) {
                      // A soft circle that fades to fully transparent, so its own
                      // edge is invisible wherever it travels. Moving it with
                      // Transform.translate is a compositor-only operation: the
                      // gradient is rasterised once and reused.
                      final d = c.maxWidth > c.maxHeight ? c.maxWidth : c.maxHeight;
                      final size = d * 1.25;
                      return AnimatedBuilder(
                        animation: _drift,
                        builder: (context, child) {
                          final t = _drift.value * 2 * 3.1415926 + phase * 1.7;
                          return Transform.translate(
                            offset: Offset(
                              math.cos(t) * c.maxWidth * 0.26 * -1,
                              math.sin(t * 1.15) * c.maxHeight * 0.30,
                            ),
                            child: child,
                          );
                        },
                        child: Center(
                          child: SizedBox(
                            width: size,
                            height: size,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: RadialGradient(colors: [
                                  Colors.white.withValues(alpha: 0.36),
                                  Colors.white.withValues(alpha: 0.10),
                                  Colors.white.withValues(alpha: 0),
                                ], stops: const [0.0, 0.45, 1.0]),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              Center(
                child: widget.busy
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : LayoutBuilder(
                        builder: (context, c) {
                          final side = c.maxWidth < 100 ? 24.0 : 30.0;
                          return Container(
                            width: side,
                            height: side,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.white.withValues(alpha: 0.24),
                            ),
                            child: Icon(widget.icon,
                                size: side * 0.54, color: Colors.white),
                          );
                        },
                      ),
              ),
              Positioned(
                left: 8,
                right: 6,
                bottom: 6,
                child: LayoutBuilder(
                  builder: (context, c) => Text(widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: c.maxWidth < 100 ? 10 : 11.5,
                          height: 1.1,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                          decoration: TextDecoration.none)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Frosted translucent surface.
///
/// Uses a backdrop blur so whatever scrolls underneath shows through faintly —
/// the same glass language as the player bars, instead of the opaque gradient
/// tiles this page used to open with.
class _Glass extends StatelessWidget {
  const _Glass({required this.child, this.radius = 16, this.height});
  final Widget child;
  final double radius;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          height: height,
          decoration: BoxDecoration(
            color: scheme.onSurface.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
                color: scheme.onSurface.withValues(alpha: 0.08)),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// The home search bar.
///
/// A field-shaped target that also says what it can find. Tapping opens the
/// search page; the field itself is not editable here, which is the same model
/// the desktop shell uses for its top bar.
class _SearchBar extends StatelessWidget {
  const _SearchBar();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      // Opens the inline search on this page. Pushing a route here was the
      // source of the "search opens a new page" problem.
      onTap: () => context.findAncestorStateOfType<_DiscoverScreenState>()
          ?._openSearch(),
      child: _Glass(
        radius: 17,
        height: 34,
        child: Row(
          children: [
            const SizedBox(width: 11),
            Icon(Icons.search_rounded,
                size: 16, color: scheme.onSurface.withValues(alpha: 0.42)),
            const SizedBox(width: 7),
            Text('搜索歌曲、歌手、专辑或歌单',
                style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurface.withValues(alpha: 0.40),
                    decoration: TextDecoration.none)),
          ],
        ),
      ),
    );
  }
}


/// Search rendered above the home page.
///
/// Not a route and not a page swap: the home page keeps its state underneath,
/// so closing the overlay returns to the same scroll position. The field lives
/// in this layer, which is why no second search box ever appears.
class _SearchOverlay extends StatefulWidget {
  const _SearchOverlay({
    required this.controller,
    required this.suggestions,
    required this.query,
    required this.onQueryChanged,
    required this.onSubmitted,
    required this.onPickSuggestion,
    required this.onClose,
  });

  final TextEditingController controller;
  final List<String> suggestions;
  final String query;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<String> onPickSuggestion;
  final VoidCallback onClose;

  @override
  State<_SearchOverlay> createState() => _SearchOverlayState();
}

class _SearchOverlayState extends State<_SearchOverlay> {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 10, 12, 8),
            child: Row(
              children: [
                IconButton(
                  onPressed: () {
                    FocusScope.of(context).unfocus();
                    widget.onClose();
                  },
                  iconSize: 22,
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
                Expanded(
                  child: Container(
                    height: 38,
                    decoration: BoxDecoration(
                      color: scheme.onSurface.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(19),
                      border: Border.all(
                          color: scheme.primary.withValues(alpha: 0.35)),
                    ),
                    child: Row(
                      children: [
                        const SizedBox(width: 11),
                        Icon(Icons.search_rounded,
                            size: 16,
                            color: scheme.onSurface.withValues(alpha: 0.45)),
                        const SizedBox(width: 7),
                        Expanded(
                          child: TextField(
                            controller: widget.controller,
                            autofocus: true,
                            textInputAction: TextInputAction.search,
                            onChanged: widget.onQueryChanged,
                            onSubmitted: widget.onSubmitted,
                            style: TextStyle(
                                fontSize: 13, color: scheme.onSurface),
                            decoration: InputDecoration(
                              isDense: true,
                              border: InputBorder.none,
                              hintText: '搜索歌曲、歌手、专辑或歌单',
                              hintStyle: TextStyle(
                                  fontSize: 13,
                                  color:
                                      scheme.onSurface.withValues(alpha: 0.40)),
                            ),
                          ),
                        ),
                        if (widget.controller.text.isNotEmpty)
                          IconButton(
                            onPressed: () {
                              widget.controller.clear();
                              widget.onQueryChanged('');
                            },
                            iconSize: 16,
                            icon: const Icon(Icons.close_rounded),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: widget.query.isEmpty
                ? _suggestions(scheme)
                : SearchScreen(
                    embedded: true,
                    hideField: true,
                    showTitle: false,
                    initialQuery: widget.query,
                  ),
          ),
        ],
      ),
    );
  }

  /// Suggestion words, matched locally so typing never waits on the network.
  Widget _suggestions(ColorScheme scheme) {
    if (widget.suggestions.isEmpty) {
      return Center(
        child: Text('输入关键词开始搜索',
            style: TextStyle(
                fontSize: 13,
                color: scheme.onSurface.withValues(alpha: 0.35))),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      itemCount: widget.suggestions.length,
      itemBuilder: (context, i) {
        final word = widget.suggestions[i];
        return ListTile(
          dense: true,
          leading: Icon(Icons.search_rounded,
              size: 17, color: scheme.onSurface.withValues(alpha: 0.35)),
          title: Text(word,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13.5)),
          onTap: () => widget.onPickSuggestion(word),
        );
      },
    );
  }
}
