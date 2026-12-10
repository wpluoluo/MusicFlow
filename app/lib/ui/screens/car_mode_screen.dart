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
            final art = wide
                ? (c.maxHeight - 44).clamp(110.0, 280.0)
                : (c.maxHeight * 0.30).clamp(110.0, 260.0);
            final panel = _panel(p, song, wide);

            return Stack(
              children: [
                if (wide)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 14, 22, 14),
                    child: Row(
                      children: [
                        _pulse(art, p, song),
                        const SizedBox(width: 24),
                        Expanded(child: panel),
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
                        Expanded(child: panel),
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
                valueListenable: p.energy,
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
                valueListenable: p.energy,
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

  Widget _panel(PlayerController p, Song song, bool wide) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          song.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: wide ? 30 : 26,
            height: 1.15,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            decoration: TextDecoration.none,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          song.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 17,
            color: _muted,
            decoration: TextDecoration.none,
          ),
        ),
        if (_showLyrics) ...[
          const SizedBox(height: 8),
          _lyricLines(p, wide),
        ],
        SizedBox(height: wide ? 14 : 10),
        _Progress(p: p),
        SizedBox(height: wide ? 16 : 12),
        _Transport(p: p, wide: wide),
        SizedBox(height: wide ? 12 : 8),
        _sourceRow(p),
      ],
    );
  }

  /// Two lyric lines: the one being sung and the next. Not a scrolling wall of
  /// text -- the driver gets one glance, and a passenger gets context.
  Widget _lyricLines(PlayerController p, bool wide) {
    return StreamBuilder<Duration>(
      stream: p.positionStream,
      builder: (context, snap) {
        final pos = snap.data ?? Duration.zero;
        if (_lyrics.isEmpty) {
          // Placeholder rather than an empty gap: a blank band looks like a bug.
          return const Text(
            '暂无歌词',
            style: TextStyle(
                fontSize: 16, color: _dim, decoration: TextDecoration.none),
          );
        }
        final i = activeLyricIndex(_lyrics, pos);
        final current = i >= 0 ? _lyrics[i].text : '';
        final next = i + 1 < _lyrics.length ? _lyrics[i + 1].text : '';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              current.isEmpty ? '...' : current,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: wide ? 24 : 21,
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
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('这里还没有足够的数据'),
          behavior: SnackBarBehavior.floating,
        ));
        return;
      }
      await p.playQueue(songs, 0);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('切换失败：$e'),
          behavior: SnackBarBehavior.floating,
        ));
      }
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
  const _Progress({required this.p});
  final PlayerController p;

  static const _time =
      TextStyle(fontSize: 15, color: _muted, decoration: TextDecoration.none);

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
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: v,
                minHeight: 10,
                backgroundColor: Colors.white.withValues(alpha: 0.14),
                valueColor: const AlwaysStoppedAnimation(Colors.white),
              ),
            ),
            const SizedBox(height: 5),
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
  const _Transport({required this.p, required this.wide});
  final PlayerController p;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _RoundButton(
          icon: Icons.skip_previous_rounded,
          size: wide ? 80 : 72,
          iconSize: 40,
          filled: false,
          onTap: p.previous,
          semanticLabel: '上一首',
        ),
        _PrimaryButton(p: p, size: wide ? 96 : 88),
        _RoundButton(
          icon: Icons.skip_next_rounded,
          size: wide ? 80 : 72,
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
