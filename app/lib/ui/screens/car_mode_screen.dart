import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/library_store.dart';
import '../../core/play_mode.dart';
import '../../core/lyrics.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../../core/settings_store.dart';
import '../widgets/artwork.dart';

/// Car mode.
///
/// Constraints, not taste. A driver looks at this for well under a second, from
/// arm's length, often in daylight, while the car is moving. That drives the
/// target sizes (80-104dp), the type scale (18sp and up), and the rule that
/// nothing scrolls and nothing hides behind a gesture.
///
/// It is not a stripped player though: driving is when you most want to change
/// what is playing without picking the phone up. So the things actually reached
/// for are here -- the lyric line being sung, a pulse showing the track is alive,
/// and one sheet for switching source. Each is still a single oversized tap.
class CarModeScreen extends StatefulWidget {
  const CarModeScreen({super.key});

  @override
  State<CarModeScreen> createState() => _CarModeScreenState();
}

const Color _bg = Color(0xFF0A0A0C);
const Color _muted = Color(0xFFB9B9BE);
const Color _dim = Color(0xFF7C7C82);

class _CarModeScreenState extends State<CarModeScreen>
    with SingleTickerProviderStateMixin {
  /// Slow breathing used when the platform cannot meter audio, so the pulse
  /// still reads as playing instead of freezing.
  late final AnimationController _idle;

  List<LyricLine> _lyrics = const [];
  String _lyricKey = '';
  bool _showLyrics = true;
  bool _busy = false;
  bool _addingToPlaylist = false;

  @override
  void initState() {
    super.initState();
    // Created here rather than lazily: a late field would be built for the first
    // time inside dispose() when the page never showed a pulse, and creating a
    // Ticker while the tree is torn down throws.
    _idle = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat(reverse: true);
    // A dash-mounted phone that dims mid-track is unusable.
    unawaited(WakelockPlus.enable().catchError((_) {}));
  }

  @override
  void dispose() {
    unawaited(WakelockPlus.disable().catchError((_) {}));
    _idle.dispose();
    super.dispose();
  }

  /// Lyrics ride along with the resolved track, so this runs on song change.
  void _syncLyrics(Song song, String? raw) {
    final key = song.key;
    if (key == _lyricKey) return;
    _lyricKey = key;
    _lyrics = raw == null ? const [] : parseLrc(raw);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<PlayerController>();
    final song = p.currentSong;

    if (song == null) {
      return Scaffold(
        backgroundColor: _bg,
        body: SafeArea(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.directions_car_rounded,
                    size: 64, color: Colors.white24),
                const SizedBox(height: 20),
                const Text('没有正在播放的歌曲',
                    style: TextStyle(fontSize: 26, color: Colors.white)),
                const SizedBox(height: 28),
                SizedBox(
                  height: 88,
                  width: 240,
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('返回', style: TextStyle(fontSize: 24)),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    _syncLyrics(song, p.current?.lyric);

    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth > c.maxHeight;
            // Available height inside the outer padding. Both the artwork pulse
            // and the panel must fit within it; short landscape phones otherwise
            // overflowed even before the song-action row existed.
            final h = c.maxHeight - (wide ? 28.0 : 22.0);
            final fullBudget = wide ? 430.0 : 390.0;
            var art = wide
                ? (c.maxHeight - 44).clamp(110.0, 280.0)
                : (c.maxHeight * 0.30).clamp(110.0, 260.0);
            var compact = false;
            if (wide) {
              if (art * 1.18 + 50 > h || h < fullBudget) {
                compact = true;
                art = math.min(art, math.min(200.0, (h - 64) / 1.18));
              }
            } else if (art * 1.18 + 50 + fullBudget + 10 > h) {
              compact = true;
              art = ((h - 10 - 340 - 50) / 1.18).clamp(110.0, art);
            }
            art = art.clamp(110.0, 280.0);

            return Stack(
              children: [
                if (wide)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 14, 22, 14),
                    child: Row(
                      children: [
                        _pulse(art, p, song),
                        const SizedBox(width: 24),
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, lc) =>
                                _panel(p, song, wide, compact, lc.maxHeight),
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
                    child: Column(
                      children: [
                        _pulse(art, p, song),
                        const SizedBox(height: 10),
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, lc) =>
                                _panel(p, song, wide, compact, lc.maxHeight),
                          ),
                        ),
                      ],
                    ),
                  ),
                Positioned(
                  top: 4,
                  right: 4,
                  child: _RoundButton(
                    icon: Icons.close_rounded,
                    size: 60,
                    iconSize: 28,
                    filled: false,
                    onTap: () => Navigator.of(context).maybePop(),
                    semanticLabel: '退出车载模式',
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Artwork with a level-driven glow and a spectrum strip.
  Widget _pulse(double size, PlayerController p, Song song) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: size * 1.18,
          height: size * 1.18,
          child: Stack(
            alignment: Alignment.center,
            children: [
              ValueListenableBuilder<double>(
                valueListenable: p.pulse,
                builder: (context, level, _) => AnimatedBuilder(
                  animation: _idle,
                  builder: (context, _) {
                    // Real level where the platform meters audio; otherwise a
                    // slow breath. Either way the movement is large enough to see
                    // without staring.
                    final v = level > 0.01
                        ? level.clamp(0.0, 1.0)
                        : 0.30 + _idle.value * 0.28;
                    return Stack(
                      alignment: Alignment.center,
                      children: [
                        for (final f in [1.24, 1.14, 1.05])
                          Container(
                            width: size * (f + v * 0.18),
                            height: size * (f + v * 0.18),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white
                                    .withValues(alpha: 0.05 + v * 0.16),
                                width: 2,
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
              ValueListenableBuilder<double>(
                valueListenable: p.pulse,
                builder: (context, level, child) {
                  final v = level > 0.01
                      ? level.clamp(0.0, 1.0)
                      : 0.30 + _idle.value * 0.28;
                  return Transform.scale(scale: 1 + v * 0.05, child: child);
                },
                child: Artwork(
                  url: song.cover,
                  size: size,
                  radius: 16,
                  seed: song.name,
                  artist: song.artist,
                  source: song.sources.isNotEmpty ? song.sources.first : '',
                  playing: p.playing,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        _bars(p, size * 1.18),
      ],
    );
  }

  /// Spectrum strip: real metered levels when available, otherwise a travelling
  /// wave so the strip never sits dead on platforms without metering.
  Widget _bars(PlayerController p, double width) {
    return SizedBox(
      width: width,
      height: 42,
      child: AnimatedBuilder(
        animation: _idle,
        builder: (context, _) {
          final history = p.meter?.history;
          final hasReal = history != null && history.any((e) => e > 0.01);
          const n = 16;
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: List.generate(n, (i) {
              double raw;
              if (hasReal) {
                final idx = (i * history.length ~/ n).clamp(0, history.length - 1);
                raw = history[idx];
              } else {
                raw = 0.10 +
                    0.09 * (0.5 + 0.5 * math.sin(i * 0.7 + _idle.value * 6.3));
              }
              final h = raw.clamp(0.0, 1.0);
              return Container(
                width: 5,
                height: 6 + h * 34,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.35 + h * 0.6),
                  borderRadius: BorderRadius.circular(3),
                ),
              );
            }),
          );
        },
      ),
    );
  }

  Widget _panel(
      PlayerController p, Song song, bool wide, bool compact, double maxHeight) {
    // In the tightest landscape heights there is room for only the current lyric
    // line -- or, on extreme displays, none -- rather than overflowing buttons.
    final lyricsFit = _showLyrics && (!compact || maxHeight >= 318);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          song.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: compact ? 24 : (wide ? 30 : 26),
            height: 1.15,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            decoration: TextDecoration.none,
          ),
        ),
        SizedBox(height: compact ? 2 : 3),
        Text(
          song.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: compact ? 15 : 17,
            height: 1.2,
            color: _muted,
            decoration: TextDecoration.none,
          ),
        ),
        if (lyricsFit) ...[
          SizedBox(height: compact ? 4 : 8),
          _lyricLines(p, wide, compact),
        ],
        SizedBox(height: compact ? 6 : (wide ? 14 : 10)),
        _Progress(p: p, compact: compact),
        SizedBox(height: compact ? 8 : (wide ? 16 : 12)),
        _Transport(p: p, wide: wide, compact: compact),
        SizedBox(height: compact ? 6 : (wide ? 12 : 10)),
        _songActionRow(song, compact),
        SizedBox(height: compact ? 6 : 8),
        _sourceRow(p),
      ],
    );
  }

  /// Two lyric lines: the one being sung and the next. Not a scrolling wall of
  /// text -- the driver gets one glance, and a passenger gets context. Compact
  /// layouts keep only the line being sung.
  Widget _lyricLines(PlayerController p, bool wide, bool compact) {
    return StreamBuilder<Duration>(
      stream: p.positionStream,
      builder: (context, snap) {
        final pos = snap.data ?? Duration.zero;
        if (_lyrics.isEmpty) {
          // Placeholder rather than an empty gap: a blank band looks like a bug.
          return Text(
            '暂无歌词',
            style: TextStyle(
                fontSize: compact ? 15 : 16,
                color: _dim,
                decoration: TextDecoration.none),
          );
        }
        final i = activeLyricIndex(_lyrics, pos);
        final current = i >= 0 ? _lyrics[i].text : '';
        final next = compact ? '' : (i + 1 < _lyrics.length ? _lyrics[i + 1].text : '');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              current.isEmpty ? '...' : current,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 19 : (wide ? 24 : 21),
                height: 1.25,
                fontWeight: FontWeight.w600,
                color: Colors.white,
                decoration: TextDecoration.none,
              ),
            ),
            if (next.isNotEmpty) ...[
              const SizedBox(height: 1),
              Text(
                next,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  height: 1.2,
                  color: _dim,
                  decoration: TextDecoration.none,
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  /// Actions on the current track: like, add to playlist, download. Three equal
  /// targets with words, never a bare icon-only popup menu.
  Widget _songActionRow(Song song, bool compact) {
    return Row(
      children: [
        Expanded(
          child: _LikeActionButton(song: song, height: compact ? 54 : 56),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _CarActionButton(
            icon: Icons.playlist_add_rounded,
            label: '加歌单',
            semanticLabel: '添加到歌单',
            height: compact ? 54 : 56,
            onTap: () => _openAddToPlaylist(song),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _DownloadActionButton(
            song: song,
            height: compact ? 54 : 56,
            onToast: _toast,
          ),
        ),
      ],
    );
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(milliseconds: 2200),
      ));
  }

  /// Bottom action row: switch source, change play mode, toggle lyrics. Three
  /// targets, each at least 52dp tall, all single taps.
  Widget _sourceRow(PlayerController p) {
    return Row(
      children: [
        Expanded(
          child: _WideButton(
            icon: Icons.auto_awesome_rounded,
            label: '漫游 / 歌单',
            onTap: _busy ? null : () => _openPicker(p),
          ),
        ),
        const SizedBox(width: 8),
        _ModeButton(mode: p.mode, onTap: p.cycleMode),
        const SizedBox(width: 8),
        _RoundButton(
          icon: _showLyrics ? Icons.lyrics_rounded : Icons.lyrics_outlined,
          size: 52,
          iconSize: 24,
          onTap: () => setState(() => _showLyrics = !_showLyrics),
          semanticLabel: '歌词开关',
        ),
      ],
    );
  }

  /// Add the playing track to a playlist: oversized rows in a dark sheet, plus
  /// a pinned "new playlist" button so saving never depends on reaching the end
  /// of a long list.
  Future<void> _openAddToPlaylist(Song song) async {
    final store = context.read<LibraryStore>();
    unawaited(store.refresh());
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _bg,
      isScrollControlled: true,
      builder: (sheetContext) {
        final maxH = MediaQuery.of(sheetContext).size.height * 0.86;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 20, 22, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('添加到歌单',
                          style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                              decoration: TextDecoration.none)),
                      const SizedBox(height: 4),
                      Text('${song.name} · ${song.artist}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 16,
                              color: _muted,
                              decoration: TextDecoration.none)),
                    ],
                  ),
                ),
                Flexible(
                  child: AnimatedBuilder(
                    animation: store,
                    builder: (context, _) {
                      final list = store.playlists;
                      if (list.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(
                              horizontal: 22, vertical: 28),
                          child: Text('还没有歌单，点击下方新建一个',
                              style: TextStyle(
                                  fontSize: 19,
                                  color: _muted,
                                  decoration: TextDecoration.none)),
                        );
                      }
                      return ListView.builder(
                        shrinkWrap: true,
                        itemCount: list.length,
                        itemBuilder: (context, i) {
                          final pl = list[i];
                          return _addSheetRow(pl, song, sheetContext);
                        },
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
                  child: GestureDetector(
                    onTap: _addingToPlaylist
                        ? null
                        : () => _createAndAddToPlaylist(sheetContext, song),
                    child: Container(
                      height: 72,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.add_rounded, size: 28, color: _bg),
                          SizedBox(width: 8),
                          Text('新建歌单并添加',
                              style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                  color: _bg,
                                  decoration: TextDecoration.none)),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _addSheetRow(
      UserPlaylist pl, Song song, BuildContext sheetContext) {
    return InkWell(
      onTap: _addingToPlaylist
          ? null
          : () => _addToPlaylist(sheetContext, pl, song),
      child: Container(
        constraints: const BoxConstraints(minHeight: 76),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
        child: Row(
          children: [
            const Icon(Icons.queue_music_rounded,
                size: 28, color: Colors.white70),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(pl.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                          decoration: TextDecoration.none)),
                  Text('${pl.count} 首',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 15,
                          height: 1.2,
                          color: _dim,
                          decoration: TextDecoration.none)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            const Icon(Icons.add_circle_outline_rounded,
                size: 28, color: Colors.white70),
          ],
        ),
      ),
    );
  }

  Future<void> _addToPlaylist(
      BuildContext sheetContext, UserPlaylist pl, Song song) async {
    if (_addingToPlaylist) return;
    _addingToPlaylist = true;
    var ok = false;
    try {
      ok = await context.read<LibraryStore>().addSong(pl.id, song);
    } catch (_) {
      ok = false;
    } finally {
      _addingToPlaylist = false;
    }
    if (!mounted) return;
    if (sheetContext.mounted) Navigator.of(sheetContext).pop();
    _toast(ok ? '已添加到「${pl.name}」' : '添加失败，请重试');
  }

  Future<void> _createAndAddToPlaylist(
      BuildContext sheetContext, Song song) async {
    if (_addingToPlaylist) return;
    final store = context.read<LibraryStore>();
    final name = await showDialog<String>(
      context: sheetContext,
      builder: (_) => const _PlaylistNameDialog(),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    _addingToPlaylist = true;
    try {
      final created = await store.create(name.trim());
      final ok = await store.addSong(created.id, song);
      if (!mounted) return;
      if (sheetContext.mounted) Navigator.of(sheetContext).pop();
      _toast(ok ? '已创建「${created.name}」并添加' : '创建成功但添加失败');
    } catch (_) {
      if (!mounted) return;
      if (sheetContext.mounted) Navigator.of(sheetContext).pop();
      _toast('创建失败，请重试');
    } finally {
      _addingToPlaylist = false;
    }
  }

  /// Source switcher: one sheet, oversized rows, one tap to start playing.
  Future<void> _openPicker(PlayerController p) async {
    final store = context.read<LibraryStore>();
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _bg,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 10),
          children: [
            _sheetTitle('换个来源'),
            _sheetRow('漫游', '按收听口味随机', Icons.auto_awesome_rounded, 'mixed'),
            _sheetRow('常听的', '重复听过的那些', Icons.headphones_rounded, 'familiar'),
            _sheetRow('发现', '没听过的新东西', Icons.explore_rounded, 'discover'),
            _sheetRow('继续听', '接着上次的印象', Icons.history_rounded, 'recent'),
            if (store.liked.isNotEmpty)
              _sheetRow('我喜欢的', '${store.liked.length} 首',
                  Icons.favorite_rounded, 'liked'),
            if (store.recent.isNotEmpty)
              _sheetRow('最近播放', '${store.recent.length} 首',
                  Icons.schedule_rounded, 'history'),
            if (store.playlists.isNotEmpty) ...[
              _sheetTitle('我的歌单'),
              for (final pl in store.playlists)
                _sheetRow(pl.name, '${pl.count} 首',
                    Icons.queue_music_rounded, 'pl:${pl.id}'),
            ],
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    await _applyChoice(choice, p);
  }

  Widget _sheetTitle(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
        child: Text(text,
            style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: Color(0xFF9A9AA0),
                decoration: TextDecoration.none)),
      );

  Widget _sheetRow(String label, String hint, IconData icon, String value) {
    return InkWell(
      onTap: () => Navigator.of(context).pop(value),
      child: Container(
        constraints: const BoxConstraints(minHeight: 72),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        child: Row(
          children: [
            Icon(icon, size: 24, color: Colors.white70),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                          decoration: TextDecoration.none)),
                  if (hint.isNotEmpty)
                    Text(hint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13,
                            color: _dim,
                            decoration: TextDecoration.none)),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded,
                size: 22, color: Colors.white24),
          ],
        ),
      ),
    );
  }

  Future<void> _applyChoice(String choice, PlayerController p) async {
    final store = context.read<LibraryStore>();
    setState(() => _busy = true);
    try {
      List<Song> songs;
      if (choice == 'liked') {
        songs = store.liked;
      } else if (choice == 'history') {
        songs = store.recent;
      } else if (choice.startsWith('pl:')) {
        songs = await _playlistSongs(choice.substring(3));
      } else {
        songs = await store.engine.roam(mode: choice, limit: 40);
      }
      if (!mounted) return;
      if (songs.isEmpty) {
        _toast('这里还没有足够的数据');
        return;
      }
      await p.playQueue(songs, 0);
    } catch (e) {
      _toast('切换失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Reads one playlist's tracks from the library payload: the store keeps
  /// playlists as metadata only, so the songs come from the same call the
  /// library page uses.
  Future<List<Song>> _playlistSongs(String id) async {
    final raw = await context.read<LibraryStore>().engine.library();
    final list = raw['playlists'];
    if (list is! List) return const [];
    for (final entry in list) {
      if (entry is! Map) continue;
      if ((entry['id'] ?? '').toString() != id) continue;
      final tracks = entry['tracks'];
      if (tracks is! List) return const [];
      return [
        for (final t in tracks)
          if (t is Map) Song.fromJson(Map<String, dynamic>.from(t)),
      ];
    }
    return const [];
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.p, this.compact = false});
  final PlayerController p;
  final bool compact;

  TextStyle get _time => TextStyle(
      fontSize: compact ? 13 : 15,
      height: 1.2,
      color: _muted,
      decoration: TextDecoration.none);

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: p.positionStream,
      builder: (context, snap) {
        final total = p.player.duration?.inMilliseconds ?? 0;
        final pos = (snap.data ?? Duration.zero).inMilliseconds;
        final v = total > 0 ? (pos / total).clamp(0.0, 1.0) : 0.0;
        final elapsed = Duration(milliseconds: pos);
        final remaining = Duration(milliseconds: total) - elapsed;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: v,
                minHeight: compact ? 8 : 10,
                backgroundColor: Colors.white.withValues(alpha: 0.14),
                valueColor: const AlwaysStoppedAnimation(Colors.white),
              ),
            ),
            SizedBox(height: compact ? 3 : 5),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(_fmt(elapsed), style: _time),
                Text('-${_fmt(remaining)}', style: _time),
              ],
            ),
          ],
        );
      },
    );
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0
        ? '${d.inHours}:$m:$s'
        : '$m:$s';
  }
}

class _Transport extends StatelessWidget {
  const _Transport(
      {required this.p, required this.wide, this.compact = false});
  final PlayerController p;
  final bool wide;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _RoundButton(
          icon: Icons.skip_previous_rounded,
          size: wide && !compact ? 80 : 72,
          iconSize: 40,
          filled: false,
          onTap: p.previous,
          semanticLabel: '上一首',
        ),
        _PrimaryButton(
            p: p, size: wide && !compact ? 96 : (compact ? 80 : 88)),
        _RoundButton(
          icon: Icons.skip_next_rounded,
          size: wide && !compact ? 80 : 72,
          iconSize: 40,
          filled: false,
          onTap: p.next,
          semanticLabel: '下一首',
        ),
      ],
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({required this.p, required this.size});
  final PlayerController p;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: p.audioRunning ? '暂停' : '播放',
      child: GestureDetector(
        onTap: p.toggle,
        child: Container(
          width: size,
          height: size,
          decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white),
          child: p.loading && !p.audioRunning
              ? const Padding(
                  padding: EdgeInsets.all(26),
                  child: CircularProgressIndicator(strokeWidth: 3, color: _bg),
                )
              : Icon(
                  p.audioRunning ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: size * 0.56,
                  color: _bg,
                ),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.size,
    required this.iconSize,
    required this.onTap,
    required this.semanticLabel,
    this.filled = true,
  });

  final IconData icon;
  final double size;
  final double iconSize;
  final VoidCallback onTap;
  final String semanticLabel;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: filled ? Colors.white.withValues(alpha: 0.10) : null,
          ),
          child: Icon(icon, size: iconSize, color: Colors.white),
        ),
      ),
    );
  }
}

/// Play mode as a labelled control, not a bare glyph: "随机" has to be readable
/// without decoding an icon from the driver's seat.
class _ModeButton extends StatelessWidget {
  const _ModeButton({required this.mode, required this.onTap});

  final PlayMode mode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final (icon, label) = switch (mode) {
      PlayMode.sequential => (Icons.format_list_numbered_rounded, '顺序'),
      PlayMode.listLoop => (Icons.repeat_rounded, '循环'),
      PlayMode.singleLoop => (Icons.repeat_one_rounded, '单曲'),
      PlayMode.shuffle => (Icons.shuffle_rounded, '随机'),
    };
    return Semantics(
      button: true,
      label: '播放模式：' + label,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: Colors.white),
              const SizedBox(width: 5),
              Text(label,
                  style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                      decoration: TextDecoration.none)),
            ],
          ),
        ),
      ),
    );
  }
}

class _WideButton extends StatelessWidget {
  const _WideButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 52,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(13),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 20, color: Colors.white),
            const SizedBox(width: 7),
            Text(label,
                style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                    decoration: TextDecoration.none)),
          ],
        ),
      ),
    );
  }
}

/// Labelled, rounded button matching the dark car surface. Words stay visible
/// so the driver never has to decode a glyph from the seat.
class _CarActionButton extends StatelessWidget {
  const _CarActionButton({
    required this.icon,
    required this.label,
    required this.semanticLabel,
    required this.onTap,
    required this.height,
    this.iconColor = Colors.white,
    this.backgroundColor,
    this.loading = false,
  });

  final IconData icon;
  final String label;
  final String semanticLabel;
  final VoidCallback? onTap;
  final double height;
  final Color iconColor;
  final Color? backgroundColor;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: backgroundColor ?? Colors.white.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (loading)
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                      strokeWidth: 2.5, color: Colors.white),
                )
              else
                Icon(icon, size: 23, color: iconColor),
              const SizedBox(width: 6),
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                        decoration: TextDecoration.none)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LikeActionButton extends StatefulWidget {
  const _LikeActionButton({required this.song, required this.height});

  final Song song;
  final double height;

  @override
  State<_LikeActionButton> createState() => _LikeActionButtonState();
}

class _LikeActionButtonState extends State<_LikeActionButton> {
  bool _busy = false;

  Future<void> _toggle() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await context.read<LibraryStore>().toggleLike(widget.song);
    } catch (_) {
      // The heart keeps its last confirmed state; tapping again retries.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final liked = context.watch<LibraryStore>().isLiked(widget.song);
    return _CarActionButton(
      icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
      label: liked ? '已喜欢' : '喜欢',
      semanticLabel: liked ? '取消喜欢' : '喜欢',
      height: widget.height,
      iconColor: liked ? const Color(0xFFFF4D55) : Colors.white,
      backgroundColor: liked
          ? const Color(0xFFE5484D).withValues(alpha: 0.24)
          : null,
      onTap: _busy ? null : _toggle,
    );
  }
}

class _DownloadActionButton extends StatefulWidget {
  const _DownloadActionButton({
    required this.song,
    required this.height,
    required this.onToast,
  });

  final Song song;
  final double height;
  final ValueChanged<String> onToast;

  @override
  State<_DownloadActionButton> createState() => _DownloadActionButtonState();
}

class _DownloadActionButtonState extends State<_DownloadActionButton> {
  bool _busy = false;

  Future<void> _download() async {
    if (_busy) return;
    final embedLyric = context.read<SettingsStore>().downloadLyric;
    final engine = context.read<LibraryStore>().engine;
    setState(() => _busy = true);
    var message = '下载失败，请重试';
    try {
      final res =
          await engine.download(widget.song, embedLyric: embedLyric);
      if (res.ok) {
        message = res.skipped
            ? '这首歌已在本地'
            : (res.sizeText.isEmpty
                ? '已下载'
                : '已下载 ${res.sizeText}');
      }
    } catch (_) {
      message = '下载失败，请重试';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    widget.onToast(message);
  }

  @override
  Widget build(BuildContext context) {
    return _CarActionButton(
      icon: Icons.download_rounded,
      label: _busy ? '下载中' : '下载',
      semanticLabel: _busy ? '正在下载当前歌曲' : '下载当前歌曲',
      height: widget.height,
      loading: _busy,
      onTap: _busy ? null : _download,
    );
  }
}

/// Car-sized name prompt: 24sp field and two 60dp buttons instead of a small
/// desktop-style alert that is hard to hit from a mount.
class _PlaylistNameDialog extends StatefulWidget {
  const _PlaylistNameDialog();

  @override
  State<_PlaylistNameDialog> createState() => _PlaylistNameDialogState();
}

class _PlaylistNameDialogState extends State<_PlaylistNameDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _controller.text.trim();
    if (v.isEmpty) return;
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    final canSubmit = _controller.text.trim().isNotEmpty;
    return AlertDialog(
      backgroundColor: const Color(0xFF151518),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22)),
      titlePadding: const EdgeInsets.fromLTRB(26, 24, 26, 12),
      contentPadding: const EdgeInsets.fromLTRB(26, 0, 26, 8),
      actionsPadding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      title: const Text('新建歌单',
          style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              color: Colors.white)),
      content: SizedBox(
        width: 420,
        child: TextField(
          controller: _controller,
          autofocus: true,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
          textInputAction: TextInputAction.done,
          style: const TextStyle(fontSize: 24, color: Colors.white),
          cursorColor: Colors.white,
          decoration: InputDecoration(
            hintText: '输入歌单名称',
            hintStyle: const TextStyle(fontSize: 22, color: _dim),
            filled: true,
            fillColor: Colors.white.withValues(alpha: 0.08),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ),
      actions: [
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 60,
                child: TextButton(
                  style: TextButton.styleFrom(
                    backgroundColor: Colors.white.withValues(alpha: 0.10),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消',
                      style: TextStyle(fontSize: 20, color: Colors.white)),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: SizedBox(
                height: 60,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: _bg,
                    disabledBackgroundColor:
                        Colors.white.withValues(alpha: 0.16),
                    disabledForegroundColor: Colors.white38,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: canSubmit ? _submit : null,
                  child: const Text('创建',
                      style: TextStyle(
                          fontSize: 20, fontWeight: FontWeight.w700)),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
