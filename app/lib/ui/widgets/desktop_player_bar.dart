import 'dart:async';
import 'dart:ui' show ImageFilter;
import 'package:flutter/gestures.dart';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/desktop_nav.dart';
import '../../core/library_store.dart';
import '../../core/play_mode.dart';
import '../../core/player_controller.dart';
import '../responsive.dart';
import '../screens/equalizer_screen.dart';
import '../screens/now_playing_screen.dart';
import '../nav_actions.dart';
import 'anchored_button.dart';
import 'artwork.dart';
import 'rhythm_pulse.dart';
import 'audio_pulse.dart';
import 'play_queue_sheet.dart';
import 'song_actions.dart';

/// Floating transport capsule.
///
/// A centred, width-capped pill with strong blur and low opacity, so the
/// artwork behind it shows through and the bar reads as floating rather than
/// as a strip glued to the bottom edge.
class DesktopPlayerBar extends StatelessWidget {
  const DesktopPlayerBar({super.key});

  /// Corner radius of the capsule.
  ///
  /// Half the 92px height, which makes the ends fully round — a true stadium
  /// shape. Anything less still reads as a rounded rectangle. Kept in one place
  /// so the clip, border and shadow cannot drift apart again.
  static const double _radius = 46;

  @override
  Widget build(BuildContext context) {
    final pl = context.watch<PlayerController>();
    final song = pl.currentSong;
    if (song == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;

    // The capsule and its contents are stacked rather than nested so the
    // visualiser can draw above the top edge without being clipped.
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 16),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 940),
          child: SizedBox(
            height: 92,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                // 1. Blurred, tinted capsule.
                Positioned.fill(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(_radius),
                    child: BackdropFilter(
                      // A heavy blur averages the content behind into a flat
                    // wash, which reads as a solid panel. A moderate blur keeps
                    // shapes recognisable so the bar looks like glass.
                    filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          // Much lower opacity so the artwork behind shows
                          // through: the bar should read as a floating pane of
                          // glass, not a solid slab.
                          // Low-alpha tint over the blurred content: enough to
                          // unify the surface, not enough to hide what is behind.
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Color.alphaBlend(
                                scheme.primary.withValues(alpha: 0.16),
                                scheme.surface.withValues(alpha: 0.10),
                              ),
                              scheme.surface.withValues(alpha: 0.08),
                              scheme.surface.withValues(alpha: 0.14),
                            ],
                            stops: const [0.0, 0.55, 1.0],
                          ),
                          borderRadius: BorderRadius.circular(_radius),
                          border: Border.all(
                            color: scheme.onSurface.withValues(alpha: 0.14),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // 2. Outer glow, painted behind the capsule.
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(_radius),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.5),
                            blurRadius: 40,
                            spreadRadius: -8,
                            offset: const Offset(0, 14),
                          ),
                          BoxShadow(
                            color:
                                scheme.primary.withValues(alpha: 0.14),
                            blurRadius: 28,
                            spreadRadius: -10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // 3. Content.
                Positioned.fill(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (pl.error != null)
                        _ErrorStrip(p: pl, scheme: scheme),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(18, 0, 18, 0),
                          child: Row(
                            children: [
                              _Transport(p: pl, scheme: scheme),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Row(
                                  children: [
                                    ConstrainedBox(
                                      constraints: const BoxConstraints(
                                          maxWidth: 230),
                                      child: _Track(
                                          p: pl, scheme: scheme),
                                    ),
                                    const SizedBox(width: 18),
                                    Expanded(
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          // Allowed to overflow upward.
                                          _RhythmStrip(
                                              p: pl, scheme: scheme),
                                          const SizedBox(height: 2),
                                          _Hairline(
                                              p: pl, scheme: scheme),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              _Utilities(p: pl, scheme: scheme),
                            ],
                          ),
                        ),
                      ),
                    ],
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

/// Inline failure notice with a retry action.
class _ErrorStrip extends StatelessWidget {
  const _ErrorStrip({required this.p, required this.scheme});
  final PlayerController p;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 5, 6, 5),
      color: scheme.error.withValues(alpha: 0.16),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 14, color: scheme.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              p.error!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                color: scheme.error,
                decoration: TextDecoration.none,
              ),
            ),
          ),
          TextButton(
            onPressed: p.retryCurrent,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 24),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              foregroundColor: scheme.error,
            ),
            child: const Text('重试', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
    );
  }
}

/// Thin progress line scoped to the track block.
/// Rhythm visualiser above the progress bar. Tapping cycles the style.
class _RhythmStrip extends StatefulWidget {
  const _RhythmStrip({required this.p, required this.scheme});
  final PlayerController p;
  final ColorScheme scheme;

  @override
  State<_RhythmStrip> createState() => _RhythmStripState();
}

class _RhythmStripState extends State<_RhythmStrip> {
  RhythmStyle _style = RhythmStyle.spectrum;

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    return LayoutBuilder(
      builder: (context, c) {
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Tooltip(
            message: '点击切换动画（${_style.label}）',
            waitDuration: const Duration(milliseconds: 600),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _style = _style.next),
              // OverflowBox lets the tallest bars rise above the capsule
              // instead of being clipped by the layout box.
              child: SizedBox(
                width: double.infinity,
                height: 22,
                child: OverflowBox(
                  minHeight: 0,
                  maxHeight: 54,
                  alignment: Alignment.bottomCenter,
                  child: SizedBox(
                    width: c.maxWidth,
                    height: 54,
                    child: ShaderMask(
                      // Without this the bars stop at a hard vertical edge and
                      // look pasted on; fading the ends blends them into the bar.
                      shaderCallback: (rect) => const LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          Colors.transparent,
                          Colors.white,
                          Colors.white,
                          Colors.transparent,
                        ],
                        stops: [0.0, 0.14, 0.86, 1.0],
                      ).createShader(rect),
                      blendMode: BlendMode.dstIn,
                      child: RhythmPulse(
                        color: scheme.primary,
                        style: _style,
                        active: widget.p.playing,
                        width: c.maxWidth,
                        height: 54,
                        baseline: 22,
                        position: widget.p.positionStream,
                        energy: widget.p.meter != null
                            ? widget.p.energy
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Seekable progress bar with elapsed / remaining time.
///
/// Drag support matters on both platforms: a mouse needs a grab target big
/// enough to hit, and a finger needs a hit area far taller than the visual line.
/// While dragging, the displayed position follows the pointer instead of the
/// audio stream so the thumb does not fight the playhead.
class _Hairline extends StatefulWidget {
  const _Hairline({required this.p, required this.scheme});
  final PlayerController p;
  final ColorScheme scheme;
  @override
  State<_Hairline> createState() => _HairlineState();
}

class _HairlineState extends State<_Hairline> {
  bool _hover = false;

  /// Non-null while the user is dragging; holds the fraction under the pointer.
  double? _dragFraction;

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds.remainder(60);
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    final touch = !isDesktopLayout(context);

    return StreamBuilder<Duration>(
      stream: widget.p.player.positionStream,
      builder: (context, snap) {
        final totalMs = widget.p.player.duration?.inMilliseconds ?? 0;
        final streamPos = (snap.data ?? Duration.zero).inMilliseconds;
        // While dragging, show where the finger/mouse is, not the playhead.
        final shownMs = _dragFraction == null
            ? streamPos
            : (totalMs * _dragFraction!).round();
        final v = totalMs > 0 ? (shownMs / totalMs).clamp(0.0, 1.0) : 0.0;
        final total = Duration(milliseconds: totalMs);
        final elapsed = Duration(milliseconds: shownMs);
        final remaining = total - elapsed;

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LayoutBuilder(
              builder: (context, c) => MouseRegion(
                cursor: SystemMouseCursors.click,
                onEnter: (_) => setState(() => _hover = true),
                onExit: (_) => setState(() => _hover = false),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  // Tap seeks; horizontal drag scrubs. A drag is tracked here
                  // rather than via a Slider so the bar keeps its custom look.
                  onTapDown: (d) {
                    if (totalMs <= 0) return;
                    final f = (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0);
                    widget.p
                        .seek(Duration(milliseconds: (totalMs * f).round()));
                  },
                  onHorizontalDragStart: (d) {
                    if (totalMs <= 0) return;
                    final f = (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0);
                    setState(() => _dragFraction = f);
                  },
                  onHorizontalDragUpdate: (d) {
                    if (totalMs <= 0) return;
                    final f = (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0);
                    setState(() => _dragFraction = f);
                  },
                  onHorizontalDragEnd: (_) {
                    final f = _dragFraction;
                    if (f != null && totalMs > 0) {
                      widget.p
                          .seek(Duration(milliseconds: (totalMs * f).round()));
                    }
                    setState(() => _dragFraction = null);
                  },
                  onHorizontalDragCancel: () =>
                      setState(() => _dragFraction = null),
                  child: SizedBox(
                    // A finger needs a much taller target than a mouse pointer.
                    height: touch ? 26 : (_hover ? 14 : 10),
                    child: Center(
                      child: SizedBox(
                        height: touch ? 5 : (_hover || _dragFraction != null ? 6 : 4),
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Positioned.fill(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color:
                                      scheme.onSurface.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(3),
                                ),
                              ),
                            ),
                            Positioned.fill(
                              child: FractionallySizedBox(
                                alignment: Alignment.centerLeft,
                                widthFactor: v,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [
                                        scheme.primary.withValues(alpha: 0.65),
                                        scheme.primary,
                                      ],
                                    ),
                                    borderRadius: BorderRadius.circular(3),
                                    boxShadow: [
                                      BoxShadow(
                                        color: scheme.primary.withValues(
                                            alpha: _hover ||
                                                    _dragFraction != null
                                                ? 0.75
                                                : 0.4),
                                        blurRadius:
                                            _hover || _dragFraction != null
                                                ? 12
                                                : 7,
                                        spreadRadius: _hover ||
                                                _dragFraction != null
                                            ? 1
                                            : 0,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            // Thumb: always visible while dragging, larger on
                            // touch, and scaled up on hover for the mouse.
                            Positioned(
                              left: 0,
                              right: 0,
                              top: 0,
                              bottom: 0,
                              child: Align(
                                alignment: Alignment((v * 2) - 1, 0),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 120),
                                  width: _thumbSize(touch),
                                  height: _thumbSize(touch),
                                  decoration: BoxDecoration(
                                    color: scheme.primary,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.white
                                          .withValues(alpha: touch ? 0.9 : 0.75),
                                      width: touch ? 2 : 1.5,
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: scheme.primary.withValues(
                                            alpha: _hover ||
                                                    _dragFraction != null
                                                ? 0.9
                                                : 0.5),
                                        blurRadius: _hover ||
                                                _dragFraction != null
                                            ? 14
                                            : 8,
                                        spreadRadius: 1,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Time labels sit under the bar so they never crowd the track.
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_fmt(elapsed), style: _timeStyle(scheme)),
                  Text(
                    remaining.isNegative ? '00:00' : '-${_fmt(remaining)}',
                    style: _timeStyle(scheme),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  double _thumbSize(bool touch) {
    if (touch) return _dragFraction != null ? 20 : 16;
    if (_dragFraction != null) return 18;
    return _hover ? 15 : 11;
  }

  TextStyle _timeStyle(ColorScheme scheme) => TextStyle(
        fontSize: 9.5,
        height: 1.1,
        fontFeatures: const [FontFeature.tabularFigures()],
        color: scheme.onSurface.withValues(alpha: 0.45),
        decoration: TextDecoration.none,
      );
}

class _Transport extends StatelessWidget {
  const _Transport({required this.p, required this.scheme});
  final PlayerController p;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Mode lives beside the transport controls: it belongs with playback
        // rather than with the utility actions on the right.
        Tooltip(
          message: p.mode.label,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: InkResponse(
              onTap: p.cycleMode,
              radius: 16,
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Icon(
                  _modeIcon(p.mode),
                  size: 20,
                  // Sequential used to be dimmed to 42%, which made the glyph
                  // unreadable and easy to mistake for decoration.
                  color: p.mode == PlayMode.sequential
                      ? scheme.onSurface.withValues(alpha: 0.72)
                      : scheme.primary,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 2),
        _btn(Icons.skip_previous_rounded, p.previous, 22),
        const SizedBox(width: 4),
        _play(),
        const SizedBox(width: 4),
        _btn(Icons.skip_next_rounded, p.next, 22),
      ],
    );
  }

  Widget _play() {
    return _GlowPlayButton(p: p, scheme: scheme);
  }

  Widget _btn(IconData icon, VoidCallback onTap, double size) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: InkResponse(
        onTap: onTap,
        radius: 18,
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Icon(icon,
              size: size, color: scheme.onSurface.withValues(alpha: 0.78)),
        ),
      ),
    );
  }
}

class _Track extends StatelessWidget {
  const _Track({required this.p, required this.scheme});
  final PlayerController p;
  final ColorScheme scheme;

  void _openEmbeddedNowPlaying(BuildContext context) {
    if (isDesktopLayout(context)) {
      try {
        context.read<DesktopNav>().open(
            const PaneEntry(kind: PaneKind.nowPlaying, title: '正在播放'));
        return;
      } catch (_) {}
    }
    _openPlayer(context);
  }

  @override
  Widget build(BuildContext context) {
    final song = p.currentSong!;
    return Row(
      children: [
        Tooltip(
          message: '打开正在播放（内嵌）',
          child: GestureDetector(
          onTap: () => _openEmbeddedNowPlaying(context),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Artwork(
              url: song.cover,
              size: 48,
              radius: 9,
              seed: song.name,
              artist: song.artist,
              source: song.primarySource,
              playing: p.playing,
            ),
          ),
          ),
        ),
        const SizedBox(width: 13),
        Expanded(
          child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _openEmbeddedNowPlaying(context),
          child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Row(
                children: [
                  // Live level indicator: shows at a glance that audio is
                  // actually running, and freezes when paused.
                  AudioPulse(
                    color: scheme.primary,
                    active: p.playing,
                    barCount: 4,
                    height: 13,
                    barWidth: 2.5,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(song.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.1,
                          color: scheme.onSurface,
                          decoration: TextDecoration.none,
                        )),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(song.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: scheme.onSurface.withValues(alpha: 0.58),
                    decoration: TextDecoration.none,
                  )),
            ],
          ),
          ),
          ),
        ),
      ],
    );
  }
}

/// Right-hand controls.
///
/// Only the essentials stay visible; the rest live behind a single "more"
/// button so the row is not a wall of icons. Volume reveals its slider on
/// hover instead of permanently occupying space.
class _Utilities extends StatefulWidget {
  const _Utilities({required this.p, required this.scheme});
  final PlayerController p;
  final ColorScheme scheme;

  @override
  State<_Utilities> createState() => _UtilitiesState();
}

class _UtilitiesState extends State<_Utilities> {
  bool _volumeOpen = false;
  OverlayEntry? _volumeEntry;
  Timer? _volumeTimer;

  @override
  void dispose() {
    _volumeTimer?.cancel();
    _volumeEntry?.remove();
    super.dispose();
  }

  PlayerController get p => widget.p;
  ColorScheme get scheme => widget.scheme;

  @override
  Widget build(BuildContext context) {
    // Two compact rows instead of one long strip: the capsule is not wide
    // enough for a single row of controls without crowding.
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _quickAddToPlaylist(context),
            const SizedBox(width: 2),
            _icon(Icons.queue_music_rounded, (_) => showPlayQueue(context),
                '播放队列'),
            const SizedBox(width: 2),
            _volume(),
          ],
        ),
        const SizedBox(height: 2),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _likeButton(context),
            const SizedBox(width: 2),
            _icon(Icons.equalizer_rounded, (_) => _openEq(context), '均衡器'),
            const SizedBox(width: 2),
            _icon(Icons.more_horiz_rounded, (_) => _showMore(context), '更多'),
          ],
        ),
      ],
    );
  }

  /// Overflow menu holding the less frequent actions.
  void _showMore(BuildContext context) {
    final overlay = Overlay.of(context);
    final box = context.findRenderObject() as RenderBox?;
    final size = MediaQuery.sizeOf(context);
    final anchor = box != null && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : Rect.fromLTWH(size.width - 200, size.height - 120, 24, 24);

    const menuWidth = 196.0;
    final left = (anchor.right - menuWidth)
        .clamp(8.0, (size.width - menuWidth - 8).clamp(8.0, double.infinity));
    final bottom = size.height - anchor.top + 8;

    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => entry.remove(),
              child: ColoredBox(color: Colors.black.withValues(alpha: 0.15)),
            ),
          ),
          Positioned(
            left: left,
            bottom: bottom,
            width: menuWidth,
            child: Material(
              color: scheme.surfaceContainerHighest,
              elevation: 14,
              borderRadius: BorderRadius.circular(11),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 喜欢 and 添加到歌单 both have dedicated buttons in the bar,
                    // so they are not repeated here.
                    _menuItem(Icons.playlist_play_rounded, '歌曲详情与操作', () {
                      entry.remove();
                      showSongActions(context, p.currentSong!,
                          anchorRect: anchor);
                    }),
                    _menuItem(Icons.equalizer_rounded, '均衡器', () {
                      entry.remove();
                      _openEq(context);
                    }),
                    _menuItem(Icons.my_location_rounded, '定位到正在播放', () {
                      entry.remove();
                      locateCurrentTrack(context);
                    }),
                    _menuItem(Icons.directions_car_rounded, '车载模式', () {
                      entry.remove();
                      openCarMode(context);
                    }),
                    _menuItem(Icons.fullscreen_rounded, '全屏沉浸', () {
                      entry.remove();
                      _openPlayer(context);
                    }),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    overlay.insert(entry);
  }

  Widget _menuItem(IconData icon, String label, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(
          children: [
            Icon(icon,
                size: 16, color: scheme.onSurface.withValues(alpha: 0.7)),
            const SizedBox(width: 10),
            Text(label,
                style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurface,
                    decoration: TextDecoration.none)),
          ],
        ),
      ),
    );
  }

  /// Like toggle, kept visible rather than buried in a menu.
  Widget _likeButton(BuildContext context) {
    final store = context.watch<LibraryStore>();
    final song = p.currentSong;
    final liked = song != null && store.isLiked(song);
    return Tooltip(
      message: liked ? '取消喜欢' : '喜欢',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: InkResponse(
          onTap: song == null ? null : () => store.toggleLike(song),
          radius: 16,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Icon(
              liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              size: 17,
              color: liked
                  ? const Color(0xFFE5484D)
                  : scheme.onSurface.withValues(alpha: 0.55),
            ),
          ),
        ),
      ),
    );
  }

  /// One-click add to an existing playlist.
  ///
  /// A compact popup listing the user's playlists, so adding the current track
  /// takes a single click from the bar instead of opening the full song menu.
  Widget _quickAddToPlaylist(BuildContext context) {
    return Tooltip(
      message: '添加到歌单',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: AnchoredButton(
          onPressed: (rect) => _showQuickAdd(context, rect),
          padding: const EdgeInsets.all(6),
          child: Icon(Icons.playlist_add_rounded,
              size: 17, color: scheme.onSurface.withValues(alpha: 0.55)),
        ),
      ),
    );
  }

  Future<void> _showQuickAdd(BuildContext context, Rect anchor) async {
    final song = p.currentSong;
    if (song == null) return;
    final store = context.read<LibraryStore>();
    await store.refresh();
    if (!context.mounted) return;

    final overlay = Overlay.of(context);
    final box = overlay.context.findRenderObject() as RenderBox?;
    final size = box?.size ?? MediaQuery.sizeOf(context);
    const menuWidth = 200.0;
    var left = anchor.right - menuWidth;
    left = left.clamp(8.0, (size.width - menuWidth - 8).clamp(8.0, double.infinity));
    final top = (anchor.top - 8).clamp(8.0, size.height - 60);

    late OverlayEntry entry;
    void close() {
      if (entry.mounted) entry.remove();
    }

    entry = OverlayEntry(
      builder: (_) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: close,
              child: ColoredBox(color: Colors.black.withValues(alpha: 0.2)),
            ),
          ),
          Positioned(
            left: left,
            top: top,
            width: menuWidth,
            child: Material(
              color: scheme.surfaceContainerHighest,
              elevation: 14,
              borderRadius: BorderRadius.circular(11),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (store.playlists.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 10),
                          child: Text('还没有歌单',
                              style: TextStyle(
                                  fontSize: 12.5,
                                  color:
                                      scheme.onSurface.withValues(alpha: 0.45),
                                  decoration: TextDecoration.none)),
                        ),
                      for (final pl in store.playlists)
                        InkWell(
                          onTap: () async {
                            close();
                            final ok = await store.addSong(pl.id, song);
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                              content: Text(ok
                                  ? '已添加到「${pl.name}」'
                                  : '添加失败，请重试'),
                              behavior: SnackBarBehavior.floating,
                              margin:
                                  const EdgeInsets.fromLTRB(16, 0, 16, 96),
                            ));
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 9),
                            child: Text('${pl.name}  ·  ${pl.count}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 12.5,
                                    color: scheme.onSurface,
                                    decoration: TextDecoration.none)),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    overlay.insert(entry);
  }

  Widget _icon(IconData icon, void Function(Rect rect) onTap, String tip,
      {bool active = false}) {
    return Tooltip(
      message: tip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: AnchoredButton(
          onPressed: onTap,
          padding: const EdgeInsets.all(6),
          child: Icon(icon,
              size: 17,
              color: active
                  ? scheme.primary
                  : scheme.onSurface.withValues(alpha: 0.55)),
        ),
      ),
    );
  }

  /// Volume control.
  ///
  /// The slider is inserted into the app Overlay rather than drawn inline: the
  /// player bar sits at the bottom of the window, so a popover anchored inside
  /// it would be clipped by the bar's own bounds.
  void _wheelVolume(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final step = event.scrollDelta.dy < 0 ? 0.05 : -0.05;
    p.setVolume((p.volume + step).clamp(0.0, 1.0));
  }

  Widget _volume() {
    return ListenableBuilder(
      listenable: p,
      builder: (context, _) {
        final v = p.volume.clamp(0.0, 1.0);
        return MouseRegion(
          onEnter: (_) => _openVolume(context, v),
          onExit: (_) => _scheduleVolumeClose(),
          child: Listener(
            onPointerSignal: _wheelVolume,
            child: Tooltip(
              message: '点击静音/恢复音量（滚轮调节）',
              child: InkResponse(
                onTap: () => p.toggleMute(),
                radius: 16,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Icon(
                    v == 0
                        ? Icons.volume_off_rounded
                        : v < 0.5
                            ? Icons.volume_down_rounded
                            : Icons.volume_up_rounded,
                    size: 17,
                    color: _volumeOpen
                        ? scheme.primary
                        : scheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Shows the vertical slider above the speaker icon.
  void _openVolume(BuildContext context, double initial) {
    _closeVolume();
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final overlay = Overlay.of(context);
    final origin = box.localToGlobal(Offset.zero);
    setState(() => _volumeOpen = true);

    _volumeEntry = OverlayEntry(
      builder: (_) => Positioned(
        left: origin.dx + box.size.width / 2 - 24,
        // Sits just above the icon, outside the bar.
        bottom: MediaQuery.sizeOf(context).height - origin.dy + 6,
        child: MouseRegion(
          onEnter: (_) => _volumeTimer?.cancel(),
          onExit: (_) => _scheduleVolumeClose(),
          child: ListenableBuilder(
            listenable: p,
            builder: (context, _) {
              final v = p.volume.clamp(0.0, 1.0);
              return Listener(
                onPointerSignal: _wheelVolume,
                child: _VolumePopover(
                  value: v,
                  scheme: scheme,
                  onChanged: p.setVolume,
                ),
              );
            },
          ),
        ),
      ),
    );
    overlay.insert(_volumeEntry!);
  }

  void _scheduleVolumeClose() {
    _volumeTimer?.cancel();
    // Small delay so moving from the icon to the slider does not close it.
    _volumeTimer = Timer(const Duration(milliseconds: 220), _closeVolume);
  }

  void _closeVolume() {
    _volumeTimer?.cancel();
    _volumeEntry?.remove();
    _volumeEntry = null;
    if (_volumeOpen && mounted) setState(() => _volumeOpen = false);
  }


}

IconData _modeIcon(PlayMode mode) => switch (mode) {
      PlayMode.sequential => Icons.format_list_numbered_rounded,
      PlayMode.listLoop => Icons.repeat_rounded,
      PlayMode.singleLoop => Icons.repeat_one_rounded,
      PlayMode.shuffle => Icons.shuffle_rounded,
    };

void _openEq(BuildContext context) {
  final player = context.read<PlayerController>();
  if (player.isDesktopAudio) {
    context.read<DesktopNav>().open(
          const PaneEntry(kind: PaneKind.equalizer, title: '均衡器'),
        );
    return;
  }
  Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => const EqualizerScreen()),
  );
}

void _openPlayer(BuildContext context) {
  Navigator.of(context).push(
    PageRouteBuilder(
      transitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (_, anim, __) => const NowPlayingScreen(),
      transitionsBuilder: (_, anim, __, child) =>
          FadeTransition(opacity: anim, child: child),
    ),
  );
}
/// Primary play/pause control.
///
/// Filled with the accent gradient and a soft glow, and it grows slightly on
/// hover so the most-used control in the bar has real presence.
class _GlowPlayButton extends StatefulWidget {
  const _GlowPlayButton({required this.p, required this.scheme});
  final PlayerController p;
  final ColorScheme scheme;

  @override
  State<_GlowPlayButton> createState() => _GlowPlayButtonState();
}

class _GlowPlayButtonState extends State<_GlowPlayButton> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    final p = widget.p;
    final scale = _down ? 0.90 : (_hover ? 1.08 : 1.0);

    // Plain glyph, no disc behind it. Filled circles in any shade read as a
    // blob; the reference players use a bare icon, which lets the artwork and
    // the bar itself carry the colour. Only a faint hover halo is added so the
    // control still feels clickable.
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        onTap: p.toggle,
        child: AnimatedScale(
          scale: scale,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: SizedBox(
            width: 40,
            height: 40,
            child: Stack(
              alignment: Alignment.center,
              children: [
                AnimatedOpacity(
                  opacity: _hover ? 1 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: scheme.onSurface.withValues(alpha: 0.08),
                    ),
                  ),
                ),
                p.loading && !p.audioRunning
                    ? SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: scheme.onSurface,
                        ),
                      )
                    : Icon(
                        p.audioRunning
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        size: 30,
                        color: scheme.onSurface,
                      ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Vertical volume slider shown above the speaker icon.
class _VolumePopover extends StatelessWidget {
  const _VolumePopover({
    required this.value,
    required this.scheme,
    required this.onChanged,
  });

  final double value;
  final ColorScheme scheme;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Container(
        width: 44,
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: scheme.onSurface.withValues(alpha: 0.12)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${(value * 100).round()}',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface.withValues(alpha: 0.7),
                  decoration: TextDecoration.none,
                )),
            const SizedBox(height: 6),
            SizedBox(
              height: 96,
              child: RotatedBox(
                // The material slider is horizontal; rotating gives a true
                // vertical control without reimplementing gesture handling.
                quarterTurns: 3,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 5),
                    overlayShape:
                        const RoundSliderOverlayShape(overlayRadius: 10),
                    thumbColor: scheme.primary,
                    activeTrackColor: scheme.primary,
                    inactiveTrackColor:
                        scheme.onSurface.withValues(alpha: 0.16),
                  ),
                  child: Slider(
                    value: value,
                    onChanged: onChanged,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 2),
            Icon(Icons.volume_up_rounded,
                size: 13, color: scheme.onSurface.withValues(alpha: 0.45)),
          ],
        ),
      ),
    );
  }
}
