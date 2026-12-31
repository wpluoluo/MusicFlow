import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/player_controller.dart';
import '../../core/lyrics.dart';

/// Karaoke-style lyric list with:
/// - tap a line to seek straight to its timestamp;
/// - per-track timing offset adjustment (±0.5s steps);
/// - 4s manual-scroll hold so auto-centering never fights the user's finger,
///   with a floating "回到当前句" button.
class LyricsView extends StatefulWidget {
  const LyricsView({
    super.key,
    required this.raw,
    required this.position,
    this.fontSize = 16,
    this.alignment = TextAlign.center,
    this.offset = Duration.zero,
    this.onSeekTo,
    this.onOffsetChanged,
    this.manualHoldDuration = const Duration(seconds: 4),
    this.showOffsetControls = true,
  });

  final String raw;
  final Duration position;
  final double fontSize;
  final TextAlign alignment;

  /// Positive value delays lyrics (lyric shown later); negative advances them.
  final Duration offset;

  /// Seek callback in absolute track time (offset already applied by view).
  final ValueChanged<Duration>? onSeekTo;
  final ValueChanged<int>? onOffsetChanged;
  final Duration manualHoldDuration;
  final bool showOffsetControls;

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  final _scroll = ScrollController();
  List<LyricLine> _lines = const [];
  int _active = -1;
  double _lineHeight = 46;
  bool _manualScroll = false;
  bool _showBackToCurrent = false;
  Timer? _resumeTimer;
  bool _animating = false;
  Timer? _animGuardTimer;

  @override
  void initState() {
    super.initState();
    _lines = parseLrc(widget.raw);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final idx = activeLyricIndex(_lines, _effectivePos());
      _active = idx;
      _centerOn(idx, animate: false);
      setState(() {});
    });
  }

  Duration _effectivePos() {
    final ms = widget.position.inMilliseconds - widget.offset.inMilliseconds;
    return Duration(milliseconds: ms < 0 ? 0 : ms);
  }

  @override
  void didUpdateWidget(covariant LyricsView old) {
    super.didUpdateWidget(old);
    var rebuildList = false;
    if (old.raw != widget.raw) {
      _resumeTimer?.cancel();
      _manualScroll = false;
      _showBackToCurrent = false;
      _lines = parseLrc(widget.raw);
      _active = -1;
      rebuildList = true;
    }
    final idx = activeLyricIndex(_lines, _effectivePos());
    if (idx != _active) {
      _active = idx;
      if (!_manualScroll) {
        _centerOn(idx);
      } else {
        rebuildList = true;
      }
    }
    if (old.offset != widget.offset && idx == _active && !_manualScroll) {
      _centerOn(_active);
    }
    if (rebuildList) setState(() {});
  }

  void _noteManualScroll() {
    if (!mounted) return;
    _manualScroll = true;
    _resumeTimer?.cancel();
    if (!_showBackToCurrent) setState(() => _showBackToCurrent = true);
    _resumeTimer = Timer(widget.manualHoldDuration, () {
      if (!mounted) return;
      setState(() {
        _manualScroll = false;
        _showBackToCurrent = false;
      });
      _centerOn(_active);
    });
  }

  void _backToCurrent() {
    _resumeTimer?.cancel();
    setState(() {
      _manualScroll = false;
      _showBackToCurrent = false;
    });
    _centerOn(_active);
  }

  void _centerOn(int idx, {bool animate = true}) {
    if (idx < 0 || !_scroll.hasClients) return;
    final viewport = _scroll.position.viewportDimension;
    final target = (idx * _lineHeight) - (viewport / 2) + (_lineHeight / 2);
    final dest = target.clamp(0.0, _scroll.position.maxScrollExtent);
    if ((dest - _scroll.position.pixels).abs() < 2) return;
    _animGuardTimer?.cancel();
    _animating = true;
    if (animate) {
      _scroll.animateTo(
        dest,
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scroll.jumpTo(dest);
    }
    _animGuardTimer = Timer(const Duration(milliseconds: 450), () {
      _animating = false;
    });
  }

  void _seekToLine(LyricLine line) {
    var targetMs = line.time.inMilliseconds + widget.offset.inMilliseconds;
    if (targetMs < 0) targetMs = 0;
    try {
      final dur = context.read<PlayerController>().player.duration;
      if (dur != null && dur.inMilliseconds > 0) {
        final maxMs = (dur.inMilliseconds - 500).clamp(0, dur.inMilliseconds);
        if (targetMs > maxMs) targetMs = maxMs;
      }
    } catch (_) {}
    final target = Duration(milliseconds: targetMs);
    final cb = widget.onSeekTo;
    if (cb != null) {
      cb(target);
    } else {
      try {
        context.read<PlayerController>().seek(target);
      } catch (_) {}
    }
  }

  String _offsetLabel() {
    final ms = widget.offset.inMilliseconds;
    final sec = (ms / 1000).toStringAsFixed(1);
    return ms > 0 ? '+${sec}s' : '${sec}s';
  }

  @override
  void dispose() {
    _resumeTimer?.cancel();
    _animGuardTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_lines.isEmpty) {
      return Center(
        child: Text('暂无歌词',
            style: TextStyle(
                fontSize: 13,
                color: scheme.onSurface.withValues(alpha: 0.45))),
      );
    }

    _lineHeight = (widget.fontSize + 2.5) * 2.4;

    return Stack(
      children: [
        Positioned.fill(
          child: ShaderMask(
            shaderCallback: (rect) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent
              ],
              stops: [0, 0.12, 0.88, 1],
            ).createShader(rect),
            blendMode: BlendMode.dstIn,
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (n is ScrollStartNotification &&
                    n.dragDetails != null &&
                    !_animating) {
                  _noteManualScroll();
                } else if (n is ScrollUpdateNotification &&
                    n.dragDetails != null &&
                    !_animating) {
                  _noteManualScroll();
                }
                return false;
              },
              child: Listener(
                onPointerSignal: (event) {
                  if (event is PointerScrollEvent) _noteManualScroll();
                },
                child: ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.symmetric(vertical: 120),
                  itemCount: _lines.length,
                  itemBuilder: (context, i) {
                    final isActive = i == _active;
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _seekToLine(_lines[i]),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: AnimatedDefaultTextStyle(
                          duration: const Duration(milliseconds: 240),
                          curve: Curves.easeOut,
                          style: TextStyle(
                            fontSize: isActive
                                ? widget.fontSize + 2.5
                                : widget.fontSize,
                            height: 1.45,
                            fontWeight: isActive
                                ? FontWeight.w700
                                : FontWeight.w400,
                            color: isActive
                                ? scheme.primary
                                : scheme.onSurface.withValues(alpha: 0.52),
                          ),
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: (_lineHeight -
                                      (isActive
                                          ? widget.fontSize + 2.5
                                          : widget.fontSize) *
                                          1.45) /
                                  2,
                            ),
                            child: Text(_lines[i].text,
                                textAlign: widget.alignment,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
        if (widget.showOffsetControls && widget.onOffsetChanged != null)
          Positioned(
            top: 4,
            right: 10,
            child: Material(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.88),
              borderRadius: BorderRadius.circular(20),
              elevation: 1,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '歌词提前 0.5 秒',
                      onPressed: () => widget.onOffsetChanged!(
                          widget.offset.inMilliseconds - 500),
                      icon: const Icon(Icons.remove_rounded, size: 16),
                      iconSize: 16,
                      visualDensity: VisualDensity.compact,
                    ),
                    InkWell(
                      onTap: () => widget.onOffsetChanged!(0),
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 4),
                        child: Text(_offsetLabel(),
                            style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: scheme.onSurface
                                    .withValues(alpha: 0.8))),
                      ),
                    ),
                    IconButton(
                      tooltip: '歌词延后 0.5 秒',
                      onPressed: () => widget.onOffsetChanged!(
                          widget.offset.inMilliseconds + 500),
                      icon: const Icon(Icons.add_rounded, size: 16),
                      iconSize: 16,
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (_showBackToCurrent)
          Positioned(
            bottom: 18,
            right: 12,
            child: FilledButton.tonalIcon(
              key: const Key('lyrics_back_to_current'),
              onPressed: _backToCurrent,
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 34),
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              icon: const Icon(Icons.gps_fixed_rounded, size: 15),
              label: const Text('回到当前句', style: TextStyle(fontSize: 12)),
            ),
          ),
      ],
    );
  }
}
