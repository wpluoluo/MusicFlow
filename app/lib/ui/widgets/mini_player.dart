import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/player_controller.dart';

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key, required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.watch<PlayerController>();
    final song = p.currentSong;
    if (song == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: scheme.primary.withValues(alpha: 0.16)),
            boxShadow: [
              BoxShadow(
                color: scheme.primary.withValues(alpha: 0.18),
                blurRadius: 24,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            children: [
              _art(song.cover, scheme),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(song.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Expanded(
                          child: Text(song.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 11.5,
                                  color: scheme.onSurface.withValues(alpha: 0.5))),
                        ),
                        if (p.current?.source != null && p.current!.source.isNotEmpty)
                          Text(p.current!.source,
                              style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.primary.withValues(alpha: 0.85))),
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: p.previous,
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.skip_previous_rounded,
                    size: 24, color: scheme.onSurface.withValues(alpha: 0.7)),
              ),
              _playButton(p, scheme),
              IconButton(
                onPressed: p.next,
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.skip_next_rounded,
                    size: 24, color: scheme.onSurface.withValues(alpha: 0.7)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _art(String cover, ColorScheme scheme) {
    return Stack(
      alignment: Alignment.center,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(11),
          child: SizedBox(
            width: 44,
            height: 44,
            child: cover.isEmpty
                ? Container(
                    color: scheme.primary.withValues(alpha: 0.18),
                    child: Icon(Icons.music_note, color: scheme.primary, size: 20))
                : CachedNetworkImage(imageUrl: cover, fit: BoxFit.cover),
          ),
        ),
      ],
    );
  }

  Widget _playButton(PlayerController p, ColorScheme scheme) {
    return StreamBuilder<Duration>(
      stream: p.player.positionStream,
      builder: (context, _) {
        final total = p.player.duration?.inMilliseconds ?? 0;
        final pos = p.player.position.inMilliseconds;
        final progress = total > 0 ? (pos / total).clamp(0.0, 1.0) : 0.0;
        return GestureDetector(
          onTap: p.toggle,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 42,
                  height: 42,
                  child: CircularProgressIndicator(
                    value: progress,
                    strokeWidth: 2,
                    backgroundColor: scheme.onSurface.withValues(alpha: 0.1),
                    valueColor: AlwaysStoppedAnimation(scheme.primary),
                  ),
                ),
                p.loading
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: scheme.primary))
                    : Icon(
                        p.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                        size: 24,
                        color: scheme.primary,
                      ),
              ],
            ),
          ),
        );
      },
    );
  }
}
