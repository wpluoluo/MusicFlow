import 'package:flutter/material.dart';

import '../../core/lyrics.dart';

/// Karaoke-style lyric list: the active line is highlighted and kept near the
/// vertical centre, which is what people expect from a music player.
class LyricsView extends StatefulWidget {
  const LyricsView({
    super.key,
    required this.raw,
    required this.position,
    this.fontSize = 16,
    this.alignment = TextAlign.center,
  });

  final String raw;
  final Duration position;
  final double fontSize;
  final TextAlign alignment;

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  final _scroll = ScrollController();
  List<LyricLine> _lines = const [];
  int _active = -1;
  double _lineHeight = 46;

  @override
  void initState() {
    super.initState();
    _lines = parseLrc(widget.raw);
  }

  @override
  void didUpdateWidget(covariant LyricsView old) {
    super.didUpdateWidget(old);
    if (old.raw != widget.raw) {
      _lines = parseLrc(widget.raw);
      _active = -1;
    }
    final idx = activeLyricIndex(_lines, widget.position);
    if (idx != _active) {
      _active = idx;
      _centerOn(idx);
    }
  }

  void _centerOn(int idx) {
    if (idx < 0 || !_scroll.hasClients) return;
    final target = (idx * _lineHeight) - 120;
    _scroll.animateTo(
      target.clamp(0.0, _scroll.position.maxScrollExtent),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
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
                fontSize: 13, color: scheme.onSurface.withValues(alpha: 0.3))),
      );
    }

    _lineHeight = widget.fontSize * 2.4;

    return ShaderMask(
      shaderCallback: (rect) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
        stops: [0, 0.14, 0.86, 1],
      ).createShader(rect),
      blendMode: BlendMode.dstIn,
      child: ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.symmetric(vertical: 120),
        itemCount: _lines.length,
        itemBuilder: (context, i) {
          final isActive = i == _active;
          return AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOut,
            style: TextStyle(
              fontSize: isActive ? widget.fontSize + 2.5 : widget.fontSize,
              height: 1.45,
              fontWeight: isActive ? FontWeight.w700 : FontWeight.w400,
              color: isActive
                  ? scheme.primary
                  : scheme.onSurface.withValues(alpha: 0.42),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                  horizontal: 24, vertical: (widget.fontSize * 2.4 - widget.fontSize * 1.45) / 2),
              child: Text(_lines[i].text, textAlign: widget.alignment),
            ),
          );
        },
      ),
    );
  }
}
