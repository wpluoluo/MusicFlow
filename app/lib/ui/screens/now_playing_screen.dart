import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/accent_extractor.dart';
import '../../core/desktop_nav.dart';
import '../../core/library_store.dart';
import '../../core/play_mode.dart';
import '../../core/settings_store.dart';
import '../../core/player_controller.dart';
import '../../core/theme_store.dart';
import '../nav_actions.dart';
import '../responsive.dart';
import '../widgets/anchored_button.dart';
import '../widgets/artwork.dart';
import '../widgets/lyrics_view.dart';
import '../widgets/play_queue_sheet.dart';
import '../widgets/song_actions.dart';
import 'equalizer_screen.dart';

/// Now-playing view in two shapes:
/// - [embedded] = true: a clean right-hand pane on desktop that leaves the
///   sidebar, search box and bottom transport bar visible;
/// - full-screen immersive route (mobile default, desktop optional): blurred
///   cover backdrop, swipe down to close and horizontal cover/lyrics swipe.
class NowPlayingScreen extends StatefulWidget {
  const NowPlayingScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  bool _showLyrics = false;
  bool _initialisedLyrics = false;
  String? _accentFor;
  double? _dragMs;
  PageController? _pageCtrl;

  @override
  void dispose() {
    _pageCtrl?.dispose();
    super.dispose();
  }

  Future<void> _syncAccent(String cover, String source) async {
    if (_accentFor == cover) return;
    _accentFor = cover;
    final c = await extractAccent(cover, source: source);
    if (!mounted) return;
    try {
      context.read<ThemeStore>().setAccentFromColor(c);
    } catch (_) {}
  }

  SettingsStore? _settingsOrNull() {
    try {
      return context.read<SettingsStore>();
    } catch (_) {
      return null;
    }
  }

  void _close() {
    if (widget.embedded) {
      try {
        final nav = context.read<DesktopNav>();
        if (nav.canGoBack) {
          nav.back();
          return;
        }
      } catch (_) {}
      return;
    }
    Navigator.of(context).maybePop();
  }

  void _setLyricsMode(bool show) {
    if (_showLyrics == show) return;
    setState(() => _showLyrics = show);
    final ctrl = _pageCtrl;
    if (ctrl != null && ctrl.hasClients) {
      ctrl.animateToPage(
        show ? 1 : 0,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _showEqualizerDialog() {
    final scheme = Theme.of(context).colorScheme;
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20)),
        backgroundColor: scheme.surface,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 560,
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.86,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 8, 4),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text('均衡器',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w700)),
                    ),
                    IconButton(
                      tooltip: '关闭均衡器',
                      onPressed: () => Navigator.of(ctx).pop(),
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ],
                ),
              ),
              const Flexible(
                child: SingleChildScrollView(
                  child: SizedBox(
                    height: 430,
                    child: EqualizerScreen(embedded: true),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  LibraryStore? _libraryOrNull() {
    try {
      return context.watch<LibraryStore>();
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final pl = context.watch<PlayerController>();
    final scheme = Theme.of(context).colorScheme;
    final song = pl.currentSong;
    final settings = _settingsOrNull();
    if (!_initialisedLyrics) {
      _initialisedLyrics = true;
      _showLyrics = settings?.showLyricsOnPlay ?? false;
    }

    final wide = widget.embedded || isDesktopLayout(context);

    if (song == null) {
      final empty = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.music_note_rounded,
                size: 48, color: scheme.onSurface.withValues(alpha: 0.25)),
            const SizedBox(height: 12),
            Text('当前没有正在播放的歌曲',
                style: TextStyle(
                    fontSize: 14,
                    color: scheme.onSurface.withValues(alpha: 0.6))),
          ],
        ),
      );
      if (widget.embedded) return Material(color: scheme.surface, child: empty);
      return Scaffold(
          appBar: AppBar(), body: empty);
    }

    if (!widget.embedded) {
      _syncAccent(song.cover, song.primarySource);
    }

    final offsetMs = settings?.lyricOffsetOf(song.groupKey) ?? 0;
    final lyrics = StreamBuilder<Duration>(
      stream: pl.player.positionStream,
      builder: (context, snap) => LyricsView(
        raw: pl.current?.lyric ?? '',
        position: snap.data ?? Duration.zero,
        fontSize: wide ? 17 : 16,
        offset: Duration(milliseconds: offsetMs),
        onSeekTo: (t) => pl.seek(t),
        onOffsetChanged: settings == null
            ? null
            : (ms) => settings.setLyricOffset(song.groupKey, ms),
      ),
    );
    final art = _artPanel(song, scheme, pl.playing, wide);

    Widget content = SafeArea(
      top: !widget.embedded,
      bottom: !widget.embedded,
      child: Column(
        children: [
          _topBar(pl, scheme, song),
          Expanded(
            child: wide
                ? Row(
                    children: [
                      Expanded(flex: 11, child: art),
                      Expanded(
                        flex: 10,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 20, top: 4),
                          child: lyrics,
                        ),
                      ),
                    ],
                  )
                : _mobileSwitcher(art, lyrics),
          ),
          _seekBar(pl, scheme),
          _controls(pl, scheme, song),
          SizedBox(height: widget.embedded ? 8 : 16),
        ],
      ),
    );

    if (widget.embedded) {
      return Material(color: scheme.surface, child: content);
    }

    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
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
                  source: song.primarySource,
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
          // Vertical swipe down closes the immersive player (ignores downward
          // swipes when scrolling through lyrics vertically? A fast fling down
          // from the top region or anywhere with strong downward velocity pops).
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onVerticalDragEnd: (details) {
              final v = details.primaryVelocity ?? 0;
              if (v > 420) _close();
            },
            child: content,
          ),
        ],
      ),
    );
  }

  Widget _mobileSwitcher(Widget art, Widget lyrics) {
    _pageCtrl ??= PageController(initialPage: _showLyrics ? 1 : 0);
    return Stack(
      children: [
        PageView(
          controller: _pageCtrl,
          onPageChanged: (i) {
            if (mounted && _showLyrics != (i == 1)) {
              setState(() => _showLyrics = i == 1);
            }
          },
          children: [
            GestureDetector(
              onTap: () => _setLyricsMode(true),
              behavior: HitTestBehavior.translucent,
              child: art,
            ),
            lyrics,
          ],
        ),
        Positioned(
          bottom: 2,
          left: 0,
          right: 0,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _dot(!_showLyrics),
              const SizedBox(width: 6),
              _dot(_showLyrics),
            ],
          ),
        ),
      ],
    );
  }

  Widget _dot(bool on) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      width: on ? 14 : 6,
      height: 6,
      decoration: BoxDecoration(
        color: on ? scheme.primary : scheme.onSurface.withValues(alpha: 0.25),
        borderRadius: BorderRadius.circular(3),
      ),
    );
  }

  Widget _topBar(PlayerController pl, ColorScheme scheme, dynamic song) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: Row(
        children: [
          IconButton(
            icon: Icon(
                widget.embedded
                    ? Icons.arrow_back_rounded
                    : Icons.keyboard_arrow_down_rounded,
                size: 26),
            tooltip: widget.embedded ? '返回' : '收起播放页',
            onPressed: _close,
          ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                InkWell(
                  onTap: () {
                    if (song.album != null &&
                        song.album.toString().isNotEmpty &&
                        song.album != '本地下载') {
                      openAlbumByName(context,
                          albumName: song.album.toString(),
                          artist: song.artist?.toString() ?? '');
                    } else {
                      locateCurrentTrack(context);
                    }
                  },
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 1),
                    child: Text(song.name ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            fontSize: 15.5, fontWeight: FontWeight.w700)),
                  ),
                ),
                InkWell(
                  onTap: () {
                    final artist = (song.artist ?? '').toString();
                    if (artist.isNotEmpty) openArtistByName(context, artist);
                  },
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 2),
                    child: Text(
                      song.artist ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 12,
                          color:
                              scheme.onSurface.withValues(alpha: 0.62)),
                    ),
                  ),
                ),
              ],
            ),
          ),
          _smallBtn(Icons.my_location_rounded, '定位到正在播放',
              () => locateCurrentTrack(context), scheme),
          _smallBtn(Icons.directions_car_rounded, '车载模式',
              () => openCarMode(context), scheme),
          if (widget.embedded)
            _smallBtn(
                Icons.fullscreen_rounded,
                '全屏沉浸',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const NowPlayingScreen())), scheme),
          _smallBtn(Icons.queue_music_rounded, '播放队列',
              () => showPlayQueue(context), scheme),
          _smallBtn(Icons.equalizer_rounded, '均衡器',
              _showEqualizerDialog, scheme),
          if (pl.currentSong != null)
            AnchoredButton(
              onPressed: (rect) => showSongActions(context, pl.currentSong!,
                  anchorRect: rect),
              padding: const EdgeInsets.all(8),
              child: Icon(Icons.more_horiz_rounded,
                  size: 20, color: scheme.onSurface),
            ),
        ],
      ),
    );
  }

  Widget _smallBtn(IconData icon, String tip, VoidCallback onTap,
      ColorScheme scheme) {
    return IconButton(
      icon: Icon(icon, size: 20, color: scheme.onSurface.withValues(alpha: 0.85)),
      tooltip: tip,
      onPressed: onTap,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      visualDensity: VisualDensity.compact,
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
                  color: scheme.primary.withValues(alpha: 0.32),
                  blurRadius: 56,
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
              source: song.primarySource,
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
        final pos = _dragMs != null
            ? Duration(milliseconds: _dragMs!.round())
            : (snap.data ?? Duration.zero);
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
                  thumbShape:
                      const RoundSliderThumbShape(enabledThumbRadius: 8),
                  overlayShape:
                      const RoundSliderOverlayShape(overlayRadius: 20),
                  thumbColor: scheme.primary,
                  activeTrackColor: scheme.primary,
                  inactiveTrackColor:
                      scheme.onSurface.withValues(alpha: 0.14),
                  trackShape: const RoundedRectSliderTrackShape(),
                ),
                child: Slider(
                  value: pos.inMilliseconds.toDouble().clamp(0.0, max).toDouble(),
                  max: max,
                  onChanged: (v) => setState(() => _dragMs = v),
                  onChangeEnd: (v) {
                    setState(() => _dragMs = null);
                    pl.seek(Duration(milliseconds: v.toInt()));
                  },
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
      TextStyle(fontSize: 11, color: s.onSurface.withValues(alpha: 0.55));

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  Widget _controls(PlayerController pl, ColorScheme scheme, dynamic song) {
    final store = _libraryOrNull();
    final liked = store?.isLiked(song) ?? false;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          IconButton(
            tooltip: pl.mode.label,
            icon: Icon(_modeIcon(pl.mode),
                size: 22,
                color: pl.mode == PlayMode.sequential
                    ? scheme.onSurface.withValues(alpha: 0.5)
                    : scheme.primary),
            onPressed: pl.cycleMode,
          ),
          IconButton(
            tooltip: '上一首',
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
            tooltip: '下一首',
            icon: const Icon(Icons.skip_next_rounded, size: 38),
            onPressed: pl.next,
          ),
          IconButton(
            key: const Key('now_playing_like_button'),
            tooltip: liked ? '取消喜欢' : '喜欢',
            icon: Icon(
              liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              size: 25,
              color: liked
                  ? const Color(0xFFE5484D)
                  : scheme.onSurface.withValues(alpha: 0.7),
            ),
            onPressed: song == null || store == null
                ? null
                : () => store.toggleLike(song),
          ),
        ],
      ),
    );
  }
}
