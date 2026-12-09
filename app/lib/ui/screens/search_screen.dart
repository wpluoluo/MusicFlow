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
  bool _searching = false;
  bool _searched = false;
  String? _error;
  String _summary = '';
  int _mode = 0;

  /// Which field the query must match. 0 = any, 1 = title, 2 = artist,
  /// 3 = album. Filtering happens on the already-fetched results, so switching
  /// a filter is instant and costs no extra request.
  int _field = 0;

  /// Applies the active field filter to a song list.
  List<Song> _filtered(List<Song> songs) {
    final q = _ctrl.text.trim().toLowerCase();
    if (_field == 0 || q.isEmpty) return songs;
    bool hit(String s) => s.toLowerCase().contains(q);
    return songs.where((song) {
      switch (_field) {
        case 1:
          return hit(song.name);
        case 2:
          return hit(song.artist);
        case 3:
          return hit(song.album);
        default:
          return true;
      }
    }).toList(growable: false);
  } // 0 songs, 1 playlists
  List<String> _suggestions = [];
  List<String> _history = [];

  /// Increments per search so a slow earlier response cannot overwrite the
  /// results of a newer query.
  int _requestSeq = 0;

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

  Future<void> _doSearch() => _runSearch(_ctrl.text.trim(), guard: true);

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
    });
    try {
      final engine = context.read<EngineClient>();
      if (_mode == 0) {
        final settings = context.read<SettingsStore>();
        // When "search all sources" is off, restrict to the fast, reliable
        // platforms so results come back quickly.
        final res = await engine.search(
          q,
          timeout: settings.searchTimeout,
          sources: settings.searchAllSources
              ? null
              : const ['netease', 'qq', 'kugou', 'kuwo'],
        );
        if (!mounted || seq != _requestSeq) return;
        setState(() {
          _songs = res.songs;
          final parts = <String>['${res.songs.length} 首', '${res.elapsedMs}ms'];
          if (res.timedOutSources.isNotEmpty) parts.add('超时: ${res.timedOutSources.join(",")}');
          if (res.failedSources.isNotEmpty) parts.add('失败: ${res.failedSources.join(",")}');
          _summary = parts.join(' · ');
        });
      } else {
        final res = await engine.searchPlaylists(q);
        if (!mounted || seq != _requestSeq) return;
        setState(() {
          _playlists = res;
          _summary = '${res.length} 个歌单';
        });
      }
    } catch (e) {
      if (mounted && seq == _requestSeq) setState(() => _error = '$e');
    } finally {
      if (mounted && seq == _requestSeq) setState(() => _searching = false);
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
              hintText: _mode == 0 ? '歌曲、歌手' : '歌单名称',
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
          Row(
            children: [
              _modeChip('单曲', 0),
              const SizedBox(width: 8),
              _modeChip('歌单', 1),
            ],
          ),
          // Field filter: narrow the results to title, artist or album matches.
          // Only meaningful for song results, so it is hidden in playlist mode.
          if (_mode == 0) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _fieldChip('全部', 0),
                _fieldChip('歌名', 1),
                _fieldChip('歌手', 2),
                _fieldChip('专辑', 3),
              ],
            ),
          ],
          if (_searched && _summary.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_summaryText(),
                  style: TextStyle(
                      fontSize: 11.5,
                      color: Colors.white.withValues(alpha: 0.4))),
            ),
        ],
      ),
    );
  }

  /// Summary line, reflecting the active filter.
  ///
  /// Built at render time so the count updates when a field filter is switched
  /// instead of staying at the unfiltered total.
  String _summaryText() {
    if (_mode != 0 || _field == 0) return _summary;
    final shown = _filtered(_songs).length;
    return '$shown/${_songs.length} 首 · ${_summary.split(' · ').skip(1).join(' · ')}';
  }

  /// Small chip for the field filter row.
  Widget _fieldChip(String label, int value) {
    final active = _field == value;
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: () => setState(() => _field = value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: active
              ? scheme.primary.withValues(alpha: 0.18)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: active
                ? scheme.primary.withValues(alpha: 0.5)
                : scheme.onSurface.withValues(alpha: 0.10),
          ),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 11.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active
                    ? scheme.primary
                    : scheme.onSurface.withValues(alpha: 0.6),
                decoration: TextDecoration.none)),
      ),
    );
  }

  Widget _modeChip(String label, int value) {
    final active = _mode == value;
    final primary = Theme.of(context).colorScheme.primary;
    return GestureDetector(
      onTap: () {
        setState(() => _mode = value);
        if (_searched) _doSearch();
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
    if (_searching && _songs.isEmpty && _playlists.isEmpty) {
      return ListView.builder(
        padding: EdgeInsets.only(
            left: 12, right: 12, bottom: MediaQuery.paddingOf(context).bottom),
        itemCount: 8,
        itemBuilder: (_, __) => const _SkeletonTile(),
      );
    }
    if (!_searched) return _suggestionsView();
    if (_mode == 0) {
      if (_songs.isEmpty) return const Center(child: Text('没有找到歌曲', style: TextStyle(color: Colors.white38)));
      final player = context.watch<PlayerController>();
      final visible = _filtered(_songs);
      if (visible.isEmpty) {
        return const Center(
            child: Text('没有匹配的歌曲', style: TextStyle(color: Colors.white38)));
      }
      return ListView.builder(
        padding: EdgeInsets.fromLTRB(
            12, 0, 12, 12 + MediaQuery.paddingOf(context).bottom),
        itemCount: visible.length,
        itemBuilder: (context, i) {
          final s = visible[i];
          return SongTile(
            song: s,
            highlighted: player.currentSong?.key == s.key,
            // The visible list becomes the queue, so next/previous follow what
            // the user is actually looking at.
            onTap: () => player.playSong(s, context: visible),
            onShowActions: (rect) => _showActions(s, rect),
          );
        },
      );
    }
    if (_playlists.isEmpty) return const Center(child: Text('没有找到歌单', style: TextStyle(color: Colors.white38)));
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
          12, 0, 12, 12 + MediaQuery.paddingOf(context).bottom),
      itemCount: _playlists.length,
      itemBuilder: (context, i) {
        final p = _playlists[i];
        return ListTile(
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 48,
              height: 48,
              child: p.cover.isEmpty
                  ? Container(color: Colors.white10, child: const Icon(Icons.queue_music, size: 20))
                  : Image.network(p.cover, fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(color: Colors.white10)),
            ),
          ),
          title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text('${p.source} · ${p.trackCount} 首',
              style: TextStyle(fontSize: 11.5, color: Colors.white.withValues(alpha: 0.45))),
          onTap: () async {
            final songs = await context.read<EngineClient>().playlistSongs(p.source, p.id);
            if (!context.mounted) return;
            if (songs.isEmpty) {
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('歌单为空或读取失败')));
              return;
            }
            setState(() {
              _songs = songs;
              _mode = 0;
              _summary = '${p.name} · ${songs.length} 首';
            });
          },
        );
      },
    );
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
                      _doSearch();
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
                    _doSearch();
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
