import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/accent_extractor.dart';
import '../../core/play_mode.dart';
import '../../core/settings_store.dart';
import '../../core/player_controller.dart';
import '../../core/theme_store.dart';
import '../responsive.dart';
import '../widgets/anchored_button.dart';
import '../widgets/artwork.dart';
import '../widgets/lyrics_view.dart';
import '../widgets/play_queue_sheet.dart';
import '../widgets/song_actions.dart';
import 'equalizer_screen.dart';

class NowPlayingScreen extends StatefulWidget {
  const NowPlayingScreen({super.key});
  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  bool _showLyrics = false;
  bool _initialisedLyrics = false;
  String? _accentFor;

  Future<void> _syncAccent(String cover, String source) async {
    if (_accentFor == cover) return;
    _accentFor = cover;
    final c = await extractAccent(cover, source: source);
    if (!mounted) return;
    context.read<ThemeStore>().setAccentFromColor(c);
  }

  @override
  Widget build(BuildContext context) {
    final pl = context.watch<PlayerController>();
    final scheme = Theme.of(context).colorScheme;
    final song = pl.currentSong;
    if (!_initialisedLyrics) {
      _initialisedLyrics = true;
      _showLyrics = context.read<SettingsStore>().showLyricsOnPlay;
    }
    if (song == null) {
      return Scaffold(appBar: AppBar(), body: const SizedBox.shrink());
    }
    _syncAccent(song.cover, song.sources.first);
    final wide = isDesktopLayout(context);

    final art = _artPanel(song, scheme, pl.playing, wide);
    final lyrics = StreamBuilder<Duration>(
      stream: pl.player.positionStream,
      builder: (context, snap) => LyricsView(
        raw: pl.current?.lyric ?? '',
        position: snap.data ?? Duration.zero,
        fontSize: wide ? 18 : 16,
      ),
    );

    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Blurred artwork backdrop, rendered through the same safe widget.
          Positioned.fill(
            child: Opacity(
              opacity: 0.5,
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(
                    sigmaX: 60, sigmaY: 60, tileMode: TileMode.clamp),
                child: Artwork(
                  url: song.cover,
                  size: 900,
                  radius: 0,
                  seed: song.name,
                  artist: song.artist,
                  source: song.sources.first,
                  icon: Icons.music_note_rounded,
                  iconScale: 0,
                ),
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  scheme.surface.withValues(alpha: 0.55),
                  scheme.surface.withValues(alpha: 0.9),
                  scheme.surface,
                ],
                stops: const [0, 0.5, 1],
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                _topBar(pl, scheme),
                Expanded(
                  child: wide
                      ? Row(
                          children: [
                            Expanded(child: art),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.only(right: 24),
                                child: lyrics,
                              ),
                            ),
                          ],
                        )
                      : GestureDetector(
                          onTap: () =>
                              setState(() => _showLyrics = !_showLyrics),
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 260),
                            child: _showLyrics ? lyrics : art,
                          ),
                        ),
                ),
                _seekBar(pl, scheme),
                _controls(pl, scheme),
                const SizedBox(height: 16),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _topBar(PlayerController pl, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 30),
            onPressed: () => Navigator.of(context).pop(),
          ),
          Expanded(
            child: Column(
              children: [
                Text(pl.currentSong?.name ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(
                  pl.currentSong?.artist ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurface.withValues(alpha: 0.5)),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.queue_music_rounded, size: 21),
            tooltip: '播放队列',
            onPressed: () => showPlayQueue(context),
          ),
          IconButton(
            icon: const Icon(Icons.equalizer_rounded, size: 21),
            tooltip: '均衡器',
            onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const EqualizerScreen())),
          ),
          AnchoredButton(
            onPressed: (rect) => showSongActions(context, pl.currentSong!,
                anchorRect: rect),
            padding: const EdgeInsets.all(12),
            child: const Icon(Icons.more_horiz_rounded, size: 22),
          ),
        ],
      ),
    );
  }

  Widget _artPanel(
      dynamic song, ColorScheme scheme, bool playing, bool wide) {
    return Center(
      key: const ValueKey('art'),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: wide ? 20 : 40, vertical: 8),
        child: AspectRatio(
          aspectRatio: 1,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(wide ? 24 : 28),
              boxShadow: [
                BoxShadow(
                  color: scheme.primary.withValues(alpha: 0.4),
                  blurRadius: 64,
                  spreadRadius: -14,
                  offset: const Offset(0, 16),
                ),
              ],
            ),
            child: Artwork(
              url: song.cover,
              size: 400,
              radius: wide ? 24 : 28,
              seed: song.name,
              artist: song.artist,
              source: song.sources.first,
              playing: playing,
              iconScale: 0.22,
            ),
          ),
        ),
      ),
    );
  }

  Widget _seekBar(PlayerController pl, ColorScheme scheme) {
    return StreamBuilder<Duration>(
      stream: pl.player.positionStream,
      builder: (context, snap) {
        final pos = snap.data ?? Duration.zero;
        final total = pl.player.duration ?? Duration.zero;
        final max =
            total.inMilliseconds.toDouble().clamp(1.0, double.infinity).toDouble();
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 22),
          child: Column(
            children: [
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 5,
                  // A fingertip needs a much bigger grab area than a mouse
                  // pointer, so the thumb and its halo are scaled up here.
                  thumbShape:
                      const RoundSliderThumbShape(enabledThumbRadius: 9),
                  overlayShape:
                      const RoundSliderOverlayShape(overlayRadius: 22),
                  thumbColor: scheme.primary,
                  activeTrackColor: scheme.primary,
                  inactiveTrackColor:
                      scheme.onSurface.withValues(alpha: 0.14),
                  trackShape: const RoundedRectSliderTrackShape(),
                ),
                child: Slider(
                  value: pos.inMilliseconds.toDouble().clamp(0.0, max).toDouble(),
                  max: max,
                  onChanged: (v) => pl.seek(Duration(milliseconds: v.toInt())),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(_fmt(pos), style: _timeStyle(scheme)),
                    Text(_fmt(total), style: _timeStyle(scheme)),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  IconData _modeIcon(PlayMode mode) => switch (mode) {
        PlayMode.sequential => Icons.format_list_numbered_rounded,
        PlayMode.listLoop => Icons.repeat_rounded,
        PlayMode.singleLoop => Icons.repeat_one_rounded,
        PlayMode.shuffle => Icons.shuffle_rounded,
      };

  TextStyle _timeStyle(ColorScheme s) =>
      TextStyle(fontSize: 11, color: s.onSurface.withValues(alpha: 0.45));

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  Widget _controls(PlayerController pl, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 26),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          IconButton(
            tooltip: pl.mode.label,
            icon: Icon(_modeIcon(pl.mode),
                size: 22,
                color: pl.mode == PlayMode.sequential
                    ? scheme.onSurface.withValues(alpha: 0.4)
                    : scheme.primary),
            onPressed: pl.cycleMode,
          ),
          IconButton(
            icon: const Icon(Icons.skip_previous_rounded, size: 38),
            onPressed: pl.previous,
          ),
          GestureDetector(
            onTap: pl.toggle,
            child: SizedBox(
              width: 76,
              height: 76,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // A faint halo only; the reference players use a bare glyph
                  // rather than a filled disc.
                  Container(
                    width: 70,
                    height: 70,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: scheme.primary.withValues(alpha: 0.10),
                    ),
                  ),
                  pl.loading && !pl.audioRunning
                      ? SizedBox(
                          width: 26,
                          height: 26,
                          child: CircularProgressIndicator(
                              strokeWidth: 2.4, color: scheme.primary),
                        )
                      : Icon(
                          pl.audioRunning
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 52,
                          color: scheme.onSurface,
                        ),
                ],
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.skip_next_rounded, size: 38),
            onPressed: pl.next,
          ),
          IconButton(
            tooltip: pl.mode.label,
            icon: Icon(_modeIcon(pl.mode),
                size: 22,
                color: pl.mode == PlayMode.sequential
                    ? scheme.onSurface.withValues(alpha: 0.4)
                    : scheme.primary),
            onPressed: pl.cycleMode,
          ),
        ],
      ),
    );
  }
}