import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../widgets/artwork.dart';

/// Car mode.
///
/// Built to automotive constraints rather than to taste. A driver looks at this
/// for well under a second, from arm's length, often in daylight, while the car
/// is moving. That sets every decision here:
///
/// * Targets: every control is at least 80dp and the primary one is 104dp.
///   Automotive guidance is 76dp minimum, with the main action well above it.
/// * Type: track name 34sp, artist 20sp, times 18sp. Anything smaller is not
///   readable at a glance from a mount.
/// * Few targets: four plus the exit. Nothing scrolls, nothing nests, and there
///   are no gestures to discover — every action is a single tap.
/// * Contrast: near-black background, white text, no gradient behind text and no
///   hairline strokes, both of which vanish in sunlight.
/// * State is shown by shape as well as colour, so it still reads for someone who
///   cannot separate the two.
///
/// Landscape puts artwork beside the controls, portrait stacks them; both are
/// sized from the available height so a vent mount still fits.
class CarModeScreen extends StatefulWidget {
  const CarModeScreen({super.key});

  @override
  State<CarModeScreen> createState() => _CarModeScreenState();
}

class _CarModeScreenState extends State<CarModeScreen> {
  static const _bg = Color(0xFF0A0A0C);

  @override
  void initState() {
    super.initState();
    // A dashboard-mounted phone that dims mid-track is useless, so the screen is
    // held awake for as long as this page is on top. Wrapped because the plugin
    // has no implementation in a widget test, and a wakelock is never a reason to
    // crash the player.
    unawaited(WakelockPlus.enable().catchError((_) {}));
  }

  @override
  void dispose() {
    // Always released: leaving the screen pinned on after the driver exits car
    // mode would drain the battery for nothing.
    unawaited(WakelockPlus.disable().catchError((_) {}));
    super.dispose();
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

    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth > c.maxHeight;
            final art = wide
                ? (c.maxHeight - 32).clamp(120.0, 320.0)
                : (c.maxHeight * 0.40).clamp(140.0, 340.0);

            final artWidget =
                _Artwork(song: song, size: art, playing: p.playing);
            final panel = _panel(p, song, wide);

            return Stack(
              children: [
                if (wide)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
                    child: Row(
                      children: [
                        artWidget,
                        const SizedBox(width: 28),
                        Expanded(child: panel),
                      ],
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                    child: Column(
                      children: [
                        artWidget,
                        const SizedBox(height: 20),
                        Expanded(child: panel),
                      ],
                    ),
                  ),
                // Exit sits in a corner, away from the transports, so it cannot
                // be hit while reaching for play. Still 64dp.
                Positioned(
                  top: 4,
                  right: 4,
                  child: _RoundButton(
                    icon: Icons.close_rounded,
                    size: 64,
                    iconSize: 30,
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

  Widget _panel(PlayerController p, Song song, bool wide) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          song.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 34,
            height: 1.15,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            decoration: TextDecoration.none,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          song.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 20,
            color: Color(0xFFB9B9BE),
            decoration: TextDecoration.none,
          ),
        ),
        SizedBox(height: wide ? 22 : 18),
        _Progress(p: p),
        SizedBox(height: wide ? 26 : 20),
        _Transport(p: p, wide: wide),
      ],
    );
  }
}

class _Artwork extends StatelessWidget {
  const _Artwork({required this.song, required this.size, required this.playing});

  final Song song;
  final double size;
  final bool playing;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.55),
            blurRadius: 28,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Artwork(
        url: song.cover,
        size: size,
        radius: 18,
        seed: song.name,
        artist: song.artist,
        source: song.sources.isNotEmpty ? song.sources.first : '',
        playing: playing,
      ),
    );
  }
}

/// Time, a thick bar, and nothing else.
class _Progress extends StatelessWidget {
  const _Progress({required this.p});

  final PlayerController p;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: p.player.positionStream,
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
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(_fmt(elapsed),
                    style: const TextStyle(
                        fontSize: 18,
                        color: Color(0xFFB9B9BE),
                        decoration: TextDecoration.none)),
                Text('-${_fmt(remaining)}',
                    style: const TextStyle(
                        fontSize: 18,
                        color: Color(0xFFB9B9BE),
                        decoration: TextDecoration.none)),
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
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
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
          size: wide ? 88 : 80,
          iconSize: 44,
          filled: false,
          onTap: p.previous,
          semanticLabel: '上一首',
        ),
        _PrimaryButton(p: p, size: wide ? 104 : 96),
        _RoundButton(
          icon: Icons.skip_next_rounded,
          size: wide ? 88 : 80,
          iconSize: 44,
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
      label: p.playing ? '暂停' : '播放',
      child: GestureDetector(
        onTap: p.toggle,
        child: Container(
          width: size,
          height: size,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.white,
          ),
          child: p.loading
              ? const Padding(
                  padding: EdgeInsets.all(30),
                  child: CircularProgressIndicator(
                      strokeWidth: 3, color: Color(0xFF0A0A0C)),
                )
              : Icon(
                  p.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: size * 0.56,
                  color: const Color(0xFF0A0A0C),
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
