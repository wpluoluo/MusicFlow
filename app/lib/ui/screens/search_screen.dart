import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/settings_store.dart';

import '../../core/engine_client.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../widgets/song_actions.dart';
import '../widgets/song_tile.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({
    super.key,
    this.standalone = false,
    this.initialQuery,
    this.showTitle = true,
    this.embedded = false,
    this.hideField = false,
  });
  final bool standalone;
  final String? initialQuery;

  /// The desktop shell already renders a page title area; hide the duplicate.
  final bool showTitle;

  /// Rendered inside the desktop content pane rather than as its own route.
  final bool embedded;

  /// Hides the internal search field. Used when the shell's own top bar is the
  /// input, so the page shows results only instead of a second search box.
  final bool hideField;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _ctrl = TextEditingController();
  List<Song> _songs = [];
  List<Playlist> _playlists = [];
  List<Playlist> _albums = [];
  List<Artist> _artists = [];
  bool _searching = false;
  bool _searched = false;
  String? _error;
  String _summary = '';

  /// Which kind of result is being shown. 0 songs, 1 playlists, 2 albums,
  /// 3 artists. Each one is a real search on the engine — the previous
  /// "全部/歌名/歌手/专辑" row only re-filtered the songs already on screen by
  /// substring, so a query like "刘德华" matched no title and the list went
  /// empty.
  int _mode = 0;

  List<String> _suggestions = [];
  List<String> _history = [];

  /// Increments per search so a slow earlier response cannot overwrite the
  /// results of a newer query.
  int _requestSeq = 0;

  /// The query whose results are on screen.
  ///
  /// Paging must continue the query the rows came from, not whatever is typed
  /// in the box right now: scrolling after editing the field without pressing
  /// search would otherwise append page 2 of the new text to page 1 of the old.
  String _query = '';

  /// How many pages of songs have been merged into [_songs], and whether the
  /// engine says there is another one. Paging is how the list stays instant
  /// while still reaching an artist's whole catalogue.
  int _page = 1;
  bool _hasMore = false;
  bool _loadingMore = false;

  /// Guards the infinite-scroll fetch so a fling cannot fire several at once.
  bool _moreRequested = false;

  /// Whether another page can still be fetched for the current query.
  bool get _canLoadMore => _mode == 0 && _hasMore && !_loadingMore;

  /// Whether the list the current mode would draw has no rows yet.
  ///
  /// Scoped to the mode on purpose: the other modes keep their rows while a new
  /// category loads, and counting those made the skeleton never appear.
  bool get _currentListEmpty => switch (_mode) {
        1 => _playlists.isEmpty,
        2 => _albums.isEmpty,
        3 => _artists.isEmpty,
        _ => _songs.isEmpty,
      };

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery != null) {
      _ctrl.text = widget.initialQuery!;
      WidgetsBinding.instance.addPostFrameCallback((_) => _doSearch());
    }
    _loadSuggestions();
    _loadHistory();
  }

  @override
  void didUpdateWidget(covariant SearchScreen old) {
    super.didUpdateWidget(old);
    // A second search reuses this State, so the initial-only search in
    // initState never fires again and the list looked stale.
    final q = widget.initialQuery;
    if (q != null && q != old.initialQuery) {
      _ctrl.text = q;
      _runSearch(q);
    }
  }

  Future<void> _loadHistory() async {
    final p = await SharedPreferences.getInstance();
    final list = p.getStringList('searchHistory') ?? const <String>[];
    if (mounted) setState(() => _history = list);
  }

  /// Keeps the last 10 queries, most recent first, de-duplicated.
  Future<void> _recordHistory(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    final next = [q, ..._history.where((e) => e != q)].take(10).toList();
    setState(() => _history = next);
    final p = await SharedPreferences.getInstance();
    await p.setStringList('searchHistory', next);
  }

  Future<void> _clearHistory() async {
    setState(() => _history = []);
    final p = await SharedPreferences.getInstance();
    await p.remove('searchHistory');
  }

  Future<void> _loadSuggestions() async {
    try {
      final kw = await context.read<EngineClient>().hotKeywords();
      if (mounted) setState(() => _suggestions = kw);
    } catch (_) {}
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  /// [guard] blocks re-entry while a request is already in flight. Only the
  /// text field's submit uses it; every other caller has just changed either
  /// the query or the result kind, so its search must not be dropped — dropping
  /// it left the mode chip showing a new category with the old list under it.
  Future<void> _doSearch({bool guard = true}) =>
      _runSearch(_ctrl.text.trim(), guard: guard);

  /// Performs a search. [guard] blocks re-entry from the text field while a
  /// request is already in flight; programmatic calls skip it so a new query is
  /// never dropped.
  Future<void> _runSearch(String rawQuery, {bool guard = false}) async {
    final q = rawQuery.trim();
    if (q.isEmpty) return;
    if (guard && _searching) return;
    FocusScope.of(context).unfocus();
    _recordHistory(q);
    final seq = ++_requestSeq;
    setState(() {
      _searching = true;
      _error = null;
      _searched = true;
      _query = q;
      // The previous query/mode's summary no longer describes what is being
      // fetched; leaving it up showed "已显示 137 首" while 歌手 was loading.
      _summary = '';
      // A new query starts from page 1; an in-flight page fetch for the old
      // query is discarded because seq no longer matches.
      _page = 1;
      _hasMore = false;
      _moreRequested = false;
      _loadingMore = false;
    });
    try {
      final engine = context.read<EngineClient>();
      switch (_mode) {
        case 1:
          final res = await engine.searchPlaylists(q);
          if (!mounted || seq != _requestSeq) return;
          setState(() {
            _playlists = res;
            _summary = '${res.length} 个歌单';
          });
        case 2:
          final res = await engine.searchAlbums(q);
          if (!mounted || seq != _requestSeq) return;
          setState(() {
            _albums = res;
            _summary = '${res.length} 张专辑';
          });
        case 3:
          final res = await engine.searchArtists(q);
          if (!mounted || seq != _requestSeq) return;
          setState(() {
            _artists = res;
            _summary = '${res.length} 位歌手';
          });
        default:
          final settings = context.read<SettingsStore>();
          // When "search all sources" is off, restrict to the fast, reliable
          // platforms so results come back quickly.
          final sources = settings.searchAllSources
              ? null
              : const ['netease', 'qq', 'kugou', 'kuwo'];
          // Streamed: one platform can take seconds to answer while the rest
          // are back in a few hundred milliseconds, and blocking on the slowest
          // left the screen empty the whole time. Each snapshot redraws the
          // list, so rows appear as they arrive.
          await for (final res in engine.searchStreamed(
            q,
            timeout: settings.searchTimeout,
            sources: sources,
          )) {
            if (!mounted || seq != _requestSeq) return;
            setState(() {
              _songs = res.songs;
              _page = res.page;
              _hasMore = res.hasMore;
              _moreRequested = false;
              _summary = _songSummary(res);
            });
          }
      }
    } catch (e) {
      if (mounted && seq == _requestSeq) setState(() => _error = '$e');
    } finally {
      if (mounted && seq == _requestSeq) setState(() => _searching = false);
    }
  }

  String _songSummary(SearchResult res) {
    // "266 首" reads as the total. It is not: the platforms keep answering for
    // later pages, so say so instead of letting the number look final.
    final parts = <String>[
      res.hasMore ? '已显示 ${res.songs.length} 首，还有更多' : '${res.songs.length} 首',
      '${res.elapsedMs}ms',
    ];
    if (res.timedOutSources.isNotEmpty) parts.add('超时: ${res.timedOutSources.join(",")}');
    if (res.failedSources.isNotEmpty) parts.add('失败: ${res.failedSources.join(",")}');
    return parts.join(' · ');
  }

  /// Summary for the merged rows, used after a page is appended or after a
  /// collection replaces the list.
  String _rowSummary(int count, {bool more = false}) =>
      more ? '已显示 $count 首，还有更多' : '$count 首';

  /// Fetches the next page of songs and appends it to the list.
  ///
  /// Called while the user scrolls, so the first page is never slowed down by
  /// results they may not reach. Rows already on screen win: the engine's pages
  /// come from live platform searches, and the same track can appear on two
  /// consecutive pages.
  Future<void> _loadMore() async {
    if (!_canLoadMore || _moreRequested) return;
    _moreRequested = true;
    // setState, not a bare assignment: the list draws an extra spinner row
    // while a page is on its way, and without a rebuild it never appeared.
    setState(() => _loadingMore = true);
    final seq = _requestSeq;
    try {
      final engine = context.read<EngineClient>();
      final settings = context.read<SettingsStore>();
      final res = await engine.search(
        _query,
        timeout: settings.searchTimeout,
        sources: settings.searchAllSources
            ? null
            : const ['netease', 'qq', 'kugou', 'kuwo'],
        page: _page + 1,
      );
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        final seen = _songs.map((s) => s.key).toSet();
        final fresh = res.songs.where((s) => seen.add(s.key)).toList();
        _songs = [..._songs, ...fresh];
        _page = res.page;
        _hasMore = res.hasMore;
        _summary = _rowSummary(_songs.length, more: _hasMore);
      });
    } catch (_) {
      // A failed page just stops the scroll; the rows already shown stay.
      if (mounted && seq == _requestSeq) setState(() => _hasMore = false);
    } finally {
      _moreRequested = false;
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = Column(
      children: [
        _header(),
        Expanded(child: _content()),
      ],
    );
    if (widget.standalone) {
      return Scaffold(
        appBar: AppBar(title: const Text('搜索')),
        body: SafeArea(child: body),
      );
    }
    if (widget.embedded) return body;
    return SafeArea(bottom: false, child: body);
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showTitle) ...[
            const Text('搜索',
                style: TextStyle(
                    fontSize: 27, fontWeight: FontWeight.w700, letterSpacing: 0.2)),
            const SizedBox(height: 14),
          ],
          if (!widget.hideField)
            TextField(
            controller: _ctrl,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _doSearch(),
            decoration: InputDecoration(
              hintText: switch (_mode) {
                0 => '歌曲、歌手、专辑',
                1 => '歌单名称',
                2 => '专辑名称',
                _ => '歌手名称',
              },
              prefixIcon: const Icon(Icons.search, size: 22),
              suffixIcon: _searching
                  ? const Padding(
                      padding: EdgeInsets.all(14),
                      child: SizedBox(
                          width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  : (_ctrl.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () => setState(() => _ctrl.clear()),
                        )),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.06),
              contentPadding: const EdgeInsets.symmetric(vertical: 14),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          if (!widget.hideField) const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _modeChip('歌曲', 0),
              _modeChip('歌单', 1),
              _modeChip('专辑', 2),
              _modeChip('歌手', 3),
            ],
          ),
          if (_searched && _summary.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_summary,
                  style: TextStyle(
                      fontSize: 11.5,
                      color: Colors.white.withValues(alpha: 0.4))),
            ),
        ],
      ),
    );
  }

  /// Mode chip for the result-kind row.
  Widget _modeChip(String label, int value) {
    final active = _mode == value;
    final primary = Theme.of(context).colorScheme.primary;
    return GestureDetector(
      onTap: () {
        if (_mode == value) return;
        setState(() => _mode = value);
        // Every mode is a different query, so switching re-runs the search
        // instead of re-filtering what is already on screen. Not guarded: the
        // category has already changed on screen, so this search must run.
        if (_searched) _doSearch(guard: false);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: active ? primary.withValues(alpha: 0.2) : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: active ? primary : Colors.white.withValues(alpha: 0.6))),
      ),
    );
  }

  Widget _content() {
    if (_error != null) {
      // Scrollable: an exception message can be arbitrarily long and would
      // otherwise overflow the centred column.
      return SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 48),
            const Icon(Icons.cloud_off, size: 48, color: Colors.white24),
            const SizedBox(height: 12),
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: _doSearch, child: const Text('重试')),
          ],
        ),
      );
    }
    // Loading must show a spinner, not the empty-state text. The check has to
    // be per mode: switching category left the previous category's rows in
    // place, so requiring every list to be empty never held and the new
    // category flashed "没有找到专辑" while its request was still in flight.
    if (_searching && _currentListEmpty) {
      return ListView.builder(
        key: const ValueKey('search-loading'),
        padding: EdgeInsets.only(
            left: 12, right: 12, bottom: MediaQuery.paddingOf(context).bottom),
        itemCount: 8,
        itemBuilder: (_, __) => const _SkeletonTile(),
      );
    }
    if (!_searched) return _suggestionsView();
    switch (_mode) {
      case 1:
        return _playlistList();
      case 2:
        return _albumList();
      case 3:
        return _artistList();
    }
    if (_songs.isEmpty) return const Center(child: Text('没有找到歌曲', style: TextStyle(color: Colors.white38)));
    final player = context.watch<PlayerController>();
    return NotificationListener<ScrollNotification>(
      // Paging is driven by the scroll position rather than a button: the next
      // page starts loading just before the list runs out, so scrolling never
      // hits a hard end while the platforms still have matches.
      onNotification: (n) {
        if (_canLoadMore && n.metrics.pixels >= n.metrics.maxScrollExtent - 400) {
          unawaited(_loadMore());
        }
        return false;
      },
      child: ListView.builder(
        padding: EdgeInsets.fromLTRB(
            12, 0, 12, 12 + MediaQuery.paddingOf(context).bottom),
        // One extra row for the spinner while a page is on its way.
        itemCount: _songs.length + (_loadingMore ? 1 : 0),
        itemBuilder: (context, i) {
          if (i >= _songs.length) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            );
          }
          final s = _songs[i];
          return SongTile(
            song: s,
            highlighted: player.currentSong?.key == s.key,
            // The visible list becomes the queue, so next/previous follow what
            // the user is actually looking at.
            onTap: () => player.playSong(s, context: _songs),
            onShowActions: (rect) => _showActions(s, rect),
          );
        },
      ),
    );
  }

  Widget _playlistList() {
    if (_playlists.isEmpty) {
      return const Center(child: Text('没有找到歌单', style: TextStyle(color: Colors.white38)));
    }
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
          12, 0, 12, 12 + MediaQuery.paddingOf(context).bottom),
      itemCount: _playlists.length,
      itemBuilder: (context, i) {
        final p = _playlists[i];
        return _collectionTile(
          p,
          placeholderIcon: Icons.queue_music,
          emptyMessage: '歌单为空或读取失败',
          load: (engine) => engine.playlistSongs(p.source, p.id),
        );
      },
    );
  }

  Widget _albumList() {
    if (_albums.isEmpty) {
      return const Center(child: Text('没有找到专辑', style: TextStyle(color: Colors.white38)));
    }
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
          12, 0, 12, 12 + MediaQuery.paddingOf(context).bottom),
      itemCount: _albums.length,
      itemBuilder: (context, i) {
        final p = _albums[i];
        return _collectionTile(
          p,
          placeholderIcon: Icons.album_outlined,
          emptyMessage: '专辑为空或读取失败',
          load: (engine) => engine.albumSongs(p.source, p.id),
        );
      },
    );
  }

  /// Shared row for playlist and album results: artwork, name, source + count,
  /// and a tap that replaces the list with that collection's tracks.
  Widget _collectionTile(
    Playlist p, {
    required IconData placeholderIcon,
    required String emptyMessage,
    required Future<List<Song>> Function(EngineClient) load,
  }) {
    return ListTile(
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: 48,
          height: 48,
          child: p.cover.isEmpty
              ? Container(color: Colors.white10, child: Icon(placeholderIcon, size: 20))
              : Image.network(p.cover, fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(color: Colors.white10)),
        ),
      ),
      title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text('${p.source} · ${p.trackCount} 首',
          style: TextStyle(fontSize: 11.5, color: Colors.white.withValues(alpha: 0.45))),
      onTap: () async {
        final songs = await load(context.read<EngineClient>());
        if (!mounted) return;
        if (songs.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(emptyMessage)));
          return;
        }
        setState(() {
          _songs = songs;
          _mode = 0;
          _summary = '${p.name} · ${songs.length} 首';
          // These rows are the whole collection, not a page of a search: stop
          // paging, or scrolling would append unrelated search results to it.
          _hasMore = false;
          _page = 1;
          _query = '';
        });
      },
    );
  }

  Widget _artistList() {
    if (_artists.isEmpty) {
      return const Center(child: Text('没有找到歌手', style: TextStyle(color: Colors.white38)));
    }
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
          12, 0, 12, 12 + MediaQuery.paddingOf(context).bottom),
      itemCount: _artists.length,
      itemBuilder: (context, i) {
        final a = _artists[i];
        final sub = <String>[
          if (a.songCount > 0) '${a.songCount} 首',
          if (a.albumCount > 0) '${a.albumCount} 张专辑',
          a.source,
        ].join(' · ');
        return ListTile(
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: SizedBox(
              width: 48,
              height: 48,
              child: a.cover.isEmpty
                  ? Container(
                      color: Colors.white10,
                      child: const Icon(Icons.person_outline, size: 22))
                  : Image.network(a.cover, fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(color: Colors.white10)),
            ),
          ),
          title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(sub,
              style: TextStyle(fontSize: 11.5, color: Colors.white.withValues(alpha: 0.45))),
          onTap: () => _openArtist(a),
        );
      },
    );
  }

  /// Loads an artist's songs, trying each platform they were found on until one
  /// returns a catalogue: not every platform exposes songs for every artist id.
  Future<void> _openArtist(Artist a) async {
    final engine = context.read<EngineClient>();
    List<Song> songs = const [];
    for (final ref in a.allRefs) {
      try {
        songs = await engine.artistSongs(ref.source, ref.id, name: a.name);
      } catch (_) {
        songs = const [];
      }
      if (songs.isNotEmpty) break;
    }
    if (!mounted) return;
    if (songs.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('没有读取到这位歌手的歌曲')));
      return;
    }
    setState(() {
      _songs = songs;
      _mode = 0;
      _summary = '${a.name} · ${songs.length} 首';
      // An artist's catalogue is not a search page: paging would append rows
      // for whatever keyword happens to be in the box.
      _hasMore = false;
      _page = 1;
      _query = '';
    });
  }

  Widget _suggestionsView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_history.isNotEmpty) ...[
            Row(
              children: [
                Text('搜索历史',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withValues(alpha: 0.45))),
                const Spacer(),
                TextButton(
                  onPressed: _clearHistory,
                  style: TextButton.styleFrom(
                      minimumSize: const Size(0, 26),
                      padding: const EdgeInsets.symmetric(horizontal: 8)),
                  child: Text('清空',
                      style: TextStyle(
                          fontSize: 11.5,
                          color: Theme.of(context)
                              .colorScheme
                              .onSurface
                              .withValues(alpha: 0.4))),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final h in _history)
                  GestureDetector(
                    onTap: () {
                      _ctrl.text = h;
                      _doSearch(guard: false);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 7),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withValues(alpha: 0.05),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Text(h, style: const TextStyle(fontSize: 12.5)),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 18),
          ],
          Text('大家都在搜',
              style: TextStyle(
                  fontSize: 13, color: Colors.white.withValues(alpha: 0.45), fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final k in _suggestions)
                GestureDetector(
                  onTap: () {
                    _ctrl.text = k;
                    _doSearch(guard: false);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text(k, style: const TextStyle(fontSize: 12.5)),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  void _showActions(Song song, Rect anchorRect) {
    showSongActions(context, song, anchorRect: anchorRect);
  }
}

class _SkeletonTile extends StatelessWidget {
  const _SkeletonTile();
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(height: 12, width: 160, color: Colors.white.withValues(alpha: 0.07)),
                const SizedBox(height: 8),
                Container(height: 10, width: 100, color: Colors.white.withValues(alpha: 0.05)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
