import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/player_controller.dart';
import 'artwork.dart';

/// Shows the current play queue.
///
/// Without this there was no way to see what would play next or jump to a
/// specific track, which is basic behaviour for a music player.
Future<void> showPlayQueue(BuildContext context) {
  final player = context.read<PlayerController>();
  return showModalBottomSheet(
    context: context,
    backgroundColor: Theme.of(context).colorScheme.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (_) => ChangeNotifierProvider.value(
      value: player,
      child: const _QueueSheet(),
    ),
  );
}

class _QueueSheet extends StatelessWidget {
  const _QueueSheet();

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final scheme = Theme.of(context).colorScheme;
    final queue = player.queue;
    final current = player.currentSong;

    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.6,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 12, 8),
              child: Row(
                children: [
                  Text('播放队列',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                          decoration: TextDecoration.none)),
                  const SizedBox(width: 8),
                  Text('${queue.length} 首',
                      style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurface.withValues(alpha: 0.45),
                          decoration: TextDecoration.none)),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Expanded(
              child: queue.isEmpty
                  ? Center(
                      child: Text('队列为空',
                          style: TextStyle(
                              fontSize: 13,
                              color: scheme.onSurface.withValues(alpha: 0.4))),
                    )
                  : ListView.builder(
                      itemCount: queue.length,
                      itemBuilder: (context, i) {
                        final s = queue[i];
                        final isCurrent = current?.key == s.key;
                        return ListTile(
                          dense: true,
                          onTap: () => player.playQueue(queue, i),
                          leading: Artwork(
                            url: s.cover,
                            size: 34,
                            radius: 6,
                            seed: s.name,
                            artist: s.artist,
                            source: s.sources.first,
                          ),
                          title: Text(s.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: isCurrent
                                    ? scheme.primary
                                    : scheme.onSurface,
                                fontWeight: isCurrent
                                    ? FontWeight.w700
                                    : FontWeight.w400,
                              )),
                          subtitle: Text(s.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11)),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isCurrent)
                                Icon(Icons.graphic_eq_rounded,
                                    size: 16, color: scheme.primary)
                              else
                                Text(s.durationText,
                                    style: TextStyle(
                                        fontSize: 11,
                                        color: scheme.onSurface
                                            .withValues(alpha: 0.35))),
                              const SizedBox(width: 4),
                              InkResponse(
                                onTap: () => player.removeFromQueue(i),
                                radius: 14,
                                child: Icon(Icons.close_rounded,
                                    size: 15,
                                    color: scheme.onSurface
                                        .withValues(alpha: 0.3)),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}