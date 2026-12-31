import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/desktop_nav.dart';
import '../../core/engine_client.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../responsive.dart';
import '../widgets/artwork.dart';
import '../widgets/song_actions.dart';
import '../widgets/track_table.dart';

/// Singer detail page: avatar, name, hot/all songs and play/shuffle actions.
///
/// Reached from artist search results, song artist names, song action menus and
/// the now-playing page. On desktop it renders inside [DesktopNav] as a pane; on
/// phones it is pushed via [Navigator].
class ArtistDetailScreen extends StatefulWidget {
  const ArtistDetailScreen({
    super.key,
    this.source,
    this.id,
    required this.name,
    this.cover = '',
    this.refs,
    this.embedded = false,
  });

  final String? source;
  final String? id;
  final String name;
  final String cover;
  final List<ArtistRef>? refs;
  final bool embedded;

  @override
  State<ArtistDetailScreen> createState() => _ArtistDetailScreenState();
}

class _ArtistDetailScreenState extends State<ArtistDetailScreen> {
  List<Song> _songs = const [];
  List<ArtistRef> _refs = const [];
  String _cover = '';
  bool _loading = true;
  String? _error;
  String _filter = '';
  String _activePlatform = '';

  @override
  void initState() {
    super.initState();
    _cover = widget.cover;
    _refs = _initialRefs();
    _load();
  }

  List<ArtistRef> _initialRefs() {
    final out = <ArtistRef>[];
    if (widget.source != null &&
        widget.source!.isNotEmpty &&
        widget.id != null &&
        widget.id!.isNotEmpty) {
      out.add(ArtistRef(source: widget.source!, id: widget.id!));
    }
    for (final r in widget.refs ?? const <ArtistRef>[]) {
      if (!out.any((e) => e.source == r.source && e.id == r.id)) {
        out.add(r);
      }
    }
    return out;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final engine = context.read<EngineClient>();
    final refs = <ArtistRef>[..._refs];
    try {
      // When only a singer name is known, look up their platform ids first.
      if (refs.isEmpty) {
        final found = await engine.searchArtists(widget.name);
        for (final a in found) {
          if (a.name == widget.name || a.name.contains(widget.name)) {
            if (_cover.isEmpty && a.cover.isNotEmpty) _cover = a.cover;
            for (final r in a.allRefs) {
              if (!refs.any((e) => e.source == r.source && e.id == r.id)) {
                refs.add(r);
              }
            }
          }
          if (refs.isNotEmpty) break;
        }
        if (refs.isEmpty && found.isNotEmpty) {
          for (final r in found.first.allRefs) {
            refs.add(r);
          }
        }
      }

      for (final ref in refs) {
        try {
          final songs = await engine.artistSongs(ref.source, ref.id,
              name: widget.name);
          if (!mounted) return;
          if (songs.isNotEmpty) {
            setState(() {
              _songs = songs;
              _activePlatform = ref.source;
              _loading = false;
            });
            return;
          }
        } catch (_) {}
      }

      // Last-resort fallback: keyword search filtered by singer name.
      final res = await engine.search(widget.name);
      if (!mounted) return;
      final want = widget.name.toLowerCase();
      final matched = res.songs
          .where((s) => s.artist.toLowerCase().contains(want))
          .toList();
      setState(() {
        _songs = matched.isNotEmpty ? matched : res.songs;
        _loading = false;
        _activePlatform = '搜索';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  List<Song> get _filtered {
    final q = _filter.trim().toLowerCase();
    if (q.isEmpty) return _songs;
    return _songs
        .where((s) =>
            s.name.toLowerCase().contains(q) ||
            s.artist.toLowerCase().contains(q) ||
            s.album.toLowerCase().contains(q))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final player = context.watch<PlayerController>();
    final wide = isDesktopLayout(context);
    final songs = _filtered;

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 16, 20, 16),
          child: Row(
            children: [
              Container(
                width: wide ? 136 : 104,
                height: wide ? 136 : 104,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.28),
                      blurRadius: 24,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: ClipOval(
                  child: _cover.isEmpty
                      ? Container(
                          color: scheme.primary.withValues(alpha: 0.16),
                          alignment: Alignment.center,
                          child: Text(
                            widget.name.isEmpty ? '歌' : widget.name[0],
                            style: TextStyle(
                              fontSize: 36,
                              fontWeight: FontWeight.w700,
                              color: scheme.primary,
                            ),
                          ),
                        )
                      : Artwork(
                          url: _cover,
                          size: wide ? 136 : 104,
                          radius: 100,
                          seed: widget.name,
                          icon: Icons.person_rounded,
                        ),
                ),
              ),
              const SizedBox(width: 22),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('歌手',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.2,
                          color: scheme.onSurface.withValues(alpha: 0.45),
                        )),
                    const SizedBox(height: 6),
                    Text(widget.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: wide ? 28 : 22,
                          fontWeight: FontWeight.w800,
                          color: scheme.onSurface,
                        )),
                    const SizedBox(height: 6),
                    Text(
                      _loading
                          ? '正在加载作品…'
                          : '${_songs.length} 首歌曲${_activePlatform.isEmpty ? '' : ' · 来源 $_activePlatform'}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onSurface.withValues(alpha: 0.5),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: songs.isEmpty
                              ? null
                              : () => player.playQueue(songs, 0),
                          icon: const Icon(Icons.play_arrow_rounded, size: 20),
                          label: const Text('播放全部'),
                        ),
                        OutlinedButton.icon(
                          onPressed: songs.isEmpty
                              ? null
                              : () {
                                  final list = List<Song>.of(_songs)..shuffle();
                                  player.playQueue(list, 0);
                                },
                          icon: const Icon(Icons.shuffle_rounded, size: 18),
                          label: const Text('随机播放'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (!_loading && _error == null && _songs.length >= 6)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: SizedBox(
              height: 38,
              child: TextField(
                onChanged: (v) => setState(() => _filter = v),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '筛选歌手作品…',
                  prefixIcon: const Icon(Icons.filter_alt_outlined, size: 18),
                  filled: true,
                  fillColor: scheme.onSurface.withValues(alpha: 0.05),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(19),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                ),
              ),
            ),
          ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!),
                          const SizedBox(height: 12),
                          FilledButton(onPressed: _load, child: const Text('重试')),
                        ],
                      ),
                    )
                  : songs.isEmpty
                      ? const Center(child: Text('没有读取到这位歌手的歌曲'))
                      : TrackTable(
                          songs: songs,
                          onRemove: null,
                        ),
        ),
      ],
    );

    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (widget.name.isNotEmpty)
            IconButton(
              tooltip: '更多操作',
              icon: const Icon(Icons.more_horiz_rounded),
              onPressed: () {
                if (_songs.isEmpty) return;
                showSongActions(context, _songs.first);
              },
            ),
        ],
      ),
      body: SafeArea(top: false, child: body),
    );
  }
}
