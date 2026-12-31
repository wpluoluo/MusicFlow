import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/player_controller.dart';
import '../responsive.dart';
import 'artwork.dart';

/// Shows the current play queue:
/// - desktop: slides in as a narrow right-hand drawer over the content pane;
/// - phone: bottom sheet.
///
/// Supports drag-to-reorder, clear queue, locate current track and tapping the
/// current row to pause/resume instead of restarting it.
Future<void> showPlayQueue(BuildContext context) {
  final player = context.read<PlayerController>();
  if (isDesktopLayout(context)) {
    return showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭播放队列',
      barrierColor: Colors.black.withValues(alpha: 0.26),
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (ctx, anim, secondaryAnim) {
        final pad = MediaQuery.paddingOf(ctx);
        return Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: EdgeInsets.only(
              top: pad.top + 8,
              bottom: pad.bottom + 8,
              right: 8,
            ),
            child: ChangeNotifierProvider.value(
              value: player,
              child: const _QueueSheet(drawer: true),
            ),
          ),
        );
      },
      transitionBuilder: (context, anim, secondaryAnim, child) {
        final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        );
      },
    );
  }

  return showModalBottomSheet(
    context: context,
    backgroundColor: Theme.of(context).colorScheme.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (_) => ChangeNotifierProvider.value(
      value: player,
      child: const _QueueSheet(drawer: false),
    ),
  );
}

class _QueueSheet extends StatefulWidget {
  const _QueueSheet({required this.drawer});
  final bool drawer;

  @override
  State<_QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends State<_QueueSheet> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _locateCurrent(PlayerController player) {
    final cur = player.currentSong;
    final queue = player.queue;
    if (cur == null || queue.isEmpty) return;
    var idx = queue.indexWhere((s) => s.sameTrack(cur));
    if (idx < 0) idx = player.currentIndex < 0 ? 0 : player.currentIndex.clamp(0, queue.length - 1);
    const rowExtent = 58.0;
    final maxScroll = _scroll.hasClients ? _scroll.position.maxScrollExtent : 0.0;
    final viewport = _scroll.hasClients ? _scroll.position.viewportDimension : 300.0;
    final target = (idx * rowExtent - viewport / 2 + rowExtent / 2)
        .clamp(0.0, maxScroll > 0 ? maxScroll : double.infinity);
    if (_scroll.hasClients) {
      _scroll.animateTo(
        target.isFinite ? target : 0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final scheme = Theme.of(context).colorScheme;
    final queue = player.queue;

    final content = Material(
      color: scheme.surface,
      elevation: widget.drawer ? 20 : 0,
      shape: widget.drawer
          ? Border(
              left: BorderSide(color: scheme.onSurface.withValues(alpha: 0.1)),
            )
          : null,
      child: SafeArea(
        child: SizedBox(
          width: widget.drawer ? 380 : double.infinity,
          height: widget.drawer
              ? (MediaQuery.sizeOf(context).height - MediaQuery.paddingOf(context).vertical - 16)
              : MediaQuery.sizeOf(context).height * 0.66,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 10, 6),
                child: Row(
                  children: [
                    Text('播放队列',
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface)),
                    const SizedBox(width: 8),
                    Text('${queue.length} 首',
                        style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurface.withValues(alpha: 0.55))),
                    const Spacer(),
                    if (queue.isNotEmpty)
                      IconButton(
                        tooltip: '定位当前播放',
                        onPressed: () => _locateCurrent(player),
                        icon: const Icon(Icons.my_location_rounded, size: 20),
                      ),
                    if (queue.isNotEmpty)
                      TextButton(
                        onPressed: () {
                          player.clearQueue();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('已清空队列，保留当前正在播放的歌曲'),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        },
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 32),
                          padding:
                              const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        child: const Text('清空', style: TextStyle(fontSize: 12.5)),
                      ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20),
                      tooltip: '关闭队列',
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              if (player.priorityCount > 0)
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: scheme.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text('优先插播 ${player.priorityCount} 首，播完自动回原顺序',
                          style: TextStyle(
                              fontSize: 11, color: scheme.primary)),
                    ),
                  ),
                ),
              Divider(
                  height: 1,
                  color: scheme.onSurface.withValues(alpha: 0.08)),
              Expanded(
                child: queue.isEmpty
                    ? Center(
                        child: Text('队列为空',
                            style: TextStyle(
                                fontSize: 13,
                                color: scheme.onSurface
                                    .withValues(alpha: 0.5))),
                      )
                    : ReorderableListView.builder(
                        scrollController: _scroll,
                        buildDefaultDragHandles: false,
                        itemCount: queue.length,
                        onReorder: (oldIndex, newIndex) {
                          if (newIndex > oldIndex) newIndex--;
                          player.moveQueueItem(oldIndex, newIndex);
                        },
                        itemBuilder: (context, i) {
                          final s = queue[i];
                          final isCurrent = i == player.currentIndex;
                          final isPriority = i > player.currentIndex &&
                              i <=
                                  player.currentIndex +
                                      player.priorityCount;
                          return Padding(
                            key: ValueKey('queue-${s.key}-$i'),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6),
                            child: SizedBox(
                              height: 58,
                              child: ListTile(
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 8),
                                onTap: () => isCurrent
                                    ? player.toggle()
                                    : player.playAt(i),
                                leading: Artwork(
                                  url: s.cover,
                                  size: 36,
                                  radius: 6,
                                  seed: s.name,
                                  artist: s.artist,
                                  source: s.primarySource,
                                ),
                                title: Row(
                                  children: [
                                    Flexible(
                                      child: Text(s.name,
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
                                    ),
                                    if (isPriority) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 5, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: scheme.primary
                                              .withValues(alpha: 0.15),
                                          borderRadius:
                                              BorderRadius.circular(4),
                                        ),
                                        child: Text('插播',
                                            style: TextStyle(
                                                fontSize: 10,
                                                color: scheme.primary)),
                                      ),
                                    ],
                                  ],
                                ),
                                subtitle: Text(s.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 11,
                                        color: scheme.onSurface
                                            .withValues(alpha: 0.55))),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (isCurrent)
                                      Icon(
                                          player.audioRunning
                                              ? Icons.graphic_eq_rounded
                                              : Icons.pause_rounded,
                                          size: 16,
                                          color: scheme.primary)
                                    else
                                      Text(s.durationText,
                                          style: TextStyle(
                                              fontSize: 11,
                                              color: scheme.onSurface
                                                  .withValues(
                                                      alpha: 0.45))),
                                    InkResponse(
                                      onTap: () =>
                                          player.removeFromQueue(i),
                                      radius: 16,
                                      child: Padding(
                                        padding:
                                            const EdgeInsets.all(4),
                                        child: Icon(Icons.close_rounded,
                                            size: 15,
                                            color: scheme.onSurface
                                                .withValues(
                                                    alpha: 0.45)),
                                      ),
                                    ),
                                    ReorderableDragStartListener(
                                      index: i,
                                      child: Padding(
                                        padding:
                                            const EdgeInsets.all(4),
                                        child: Icon(Icons.drag_handle_rounded,
                                            size: 18,
                                            color: scheme.onSurface
                                                .withValues(
                                                    alpha: 0.4)),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );

    return content;
  }
}
