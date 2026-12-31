import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/engine_client.dart';
import '../../core/library_store.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../../core/settings_store.dart';
import '../responsive.dart';
import '../nav_actions.dart';
import 'song_action_sheet.dart';

/// Shows the track action menu.
///
/// On desktop it opens as a popup anchored to the invoking widget, so the menu
/// appears next to the button the user clicked. A modal bottom sheet would
/// pin itself to the bottom edge of a wide window, far from the pointer, which
/// is a phone pattern that reads as broken on desktop.
Future<void> showSongActions(
  BuildContext context,
  Song song, {
  VoidCallback? onRemovedFromPlaylist,
  /// Optional anchor in global coordinates. When the caller already knows the
  /// button's rect this is more reliable than walking the context's render
  /// object, which may belong to a whole page.
  Rect? anchorRect,

  /// True when opened by a right-click pointer position rather than a button.
  bool fromPointer = false,
}) async {
  if (!isDesktopLayout(context)) {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => SongActionSheet(
        song: song,
        onRemovedFromPlaylist: onRemovedFromPlaylist,
      ),
    );
    return;
  }

  // Desktop: anchor the menu to the widget that opened it.
  final overlayState = Overlay.of(context);
  final overlayBox = overlayState.context.findRenderObject() as RenderBox?;
  if (overlayBox == null) return;

  Rect rect;
  if (anchorRect != null) {
    rect = anchorRect;
  } else {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlayBox);
    rect = topLeft & box.size;
  }

  final screen = overlayBox.size;
  const menuWidth = 272.0;
  // Rough height used only to decide whether there is room below.
  const probeHeight = 360.0;

  var left = fromPointer ? rect.left : rect.right - menuWidth;
  left = left.clamp(8.0, (screen.width - menuWidth - 8).clamp(8.0, double.infinity));

  // Decide the side, then anchor by the edge that touches the button. Anchoring
  // by top on the flip-up case required knowing the menu height in advance, and
  // the guess was off by ~60px, which pushed the menu far from the button.
  final openAbove = rect.bottom + probeHeight > screen.height - 8;
  final top = openAbove ? null : rect.bottom + 6;
  final bottom = openAbove ? (screen.height - rect.top + 6) : null;

  late OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _AnchoredMenu(
      left: left,
      top: top,
      bottom: bottom,
      width: menuWidth,
      song: song,
      // Dialogs must be pushed with the page context, not this entry's: a
      // dialog built from the menu's own context gets laid out inside the
      // positioned entry and appears in a corner instead of centred.
      hostContext: context,
      onRemovedFromPlaylist: onRemovedFromPlaylist,
      onClose: () {
        if (entry.mounted) entry.remove();
      },
    ),
  );
  overlayState.insert(entry);
}

/// Popup container that dismisses on outside tap or Escape.
class _AnchoredMenu extends StatefulWidget {
  const _AnchoredMenu({
    required this.left,
    required this.width,
    this.top,
    this.bottom,
    required this.song,
    required this.onClose,
    required this.hostContext,
    this.onRemovedFromPlaylist,
  });

  final double left;

  /// Anchored from the top (menu opens downward).
  final double? top;

  /// Anchored from the bottom (menu opens upward, hugging the button).
  final double? bottom;
  final double width;
  final Song song;
  final VoidCallback onClose;

  /// Context of the page that opened the menu, used for dialogs.
  final BuildContext hostContext;
  final VoidCallback? onRemovedFromPlaylist;

  @override
  State<_AnchoredMenu> createState() => _AnchoredMenuState();
}

class _AnchoredMenuState extends State<_AnchoredMenu> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'songMenu');
  String? _status;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  /// True when the inline playlist list under "添加到歌单" is expanded.
  bool _playlistOpen = false;

  void _close() => widget.onClose();


  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final store = context.watch<LibraryStore>();
    final liked = store.isLiked(widget.song);

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          _close();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Stack(
      children: [
        // Scrim: click anywhere else to dismiss.
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _close,
            child: ColoredBox(color: Colors.black.withValues(alpha: 0.25)),
          ),
        ),
        Positioned(
          left: widget.left,
          top: widget.top,
          bottom: widget.bottom,
          width: widget.width,
          child: Material(
            color: scheme.surface,
            elevation: 12,
            borderRadius: BorderRadius.circular(12),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height - 40),
              child: SingleChildScrollView(
              child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.song.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text(widget.song.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11.5,
                                color: scheme.onSurface.withValues(alpha: 0.5))),
                      ],
                    ),
                  ),
                  Divider(
                      height: 1,
                      color: scheme.onSurface.withValues(alpha: 0.07)),
                  Builder(builder: (ctx) {
                    PlayerController? player;
                    try {
                      player = ctx.watch<PlayerController>();
                    } catch (_) {
                      player = null;
                    }
                    final p = player;
                    if (p == null) return const SizedBox.shrink();
                    final cur = p.currentSong;
                    if (cur != null && cur.sameTrack(widget.song)) {
                      return _item(
                        p.audioRunning
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        p.audioRunning ? '暂停播放' : '继续播放',
                        onTap: () {
                          _close();
                          p.toggle();
                        },
                      );
                    }
                    return const SizedBox.shrink();
                  }),
                  _item(
                    liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                    liked ? '取消喜欢' : '喜欢',
                    iconColor: liked ? const Color(0xFFE5484D) : null,
                    onTap: () async {
                      await store.toggleLike(widget.song);
                      if (mounted) setState(() {});
                    },
                  ),
                  _playlistItem(scheme),
                  _item(Icons.playlist_play_rounded, '下一首播放',
                      onTap: _playNext),
                  _item(Icons.queue_rounded, '添加到播放队列',
                      onTap: _appendQueue),
                  if (widget.song.artist.trim().isNotEmpty && !widget.song.isLocal)
                    _item(Icons.person_outline_rounded, '查看歌手', onTap: () {
                      _close();
                      openArtistByName(widget.hostContext, widget.song.artist);
                    }),
                  if (widget.song.album.trim().isNotEmpty &&
                      !widget.song.isLocal &&
                      widget.song.album != '—')
                    _item(Icons.album_outlined, '查看专辑', onTap: () {
                      _close();
                      openAlbumByName(widget.hostContext,
                          albumName: widget.song.album, artist: widget.song.artist);
                    }),
                  if (!widget.song.isLocal)
                    _item(Icons.download_rounded, '下载到本地', onTap: _download),
                  if (widget.onRemovedFromPlaylist != null)
                    _item(Icons.remove_circle_outline_rounded, '从歌单移除',
                        onTap: () {
                      _close();
                      widget.onRemovedFromPlaylist!();
                    }),
                  if (_status != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
                      child: Text(_status!,
                          style: TextStyle(
                              fontSize: 11, color: scheme.primary)),
                    ),
                ],
              ),
            ),
            ),
            ),
          ),
        ),
      ],
      ),
    );
  }

  Widget _item(IconData icon, String label,
      {required VoidCallback onTap, Color? iconColor}) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        child: Row(
          children: [
            Icon(icon,
                size: 18,
                color: iconColor ?? scheme.onSurface.withValues(alpha: 0.7)),
            const SizedBox(width: 12),
            Text(label, style: const TextStyle(fontSize: 13.5)),
          ],
        ),
      ),
    );
  }

  /// "添加到歌单" row with an inline expander.
  ///
  /// The playlist list opens *inside* the menu rather than as a floating
  /// submenu or a centred dialog. A dialog appeared in the middle of the
  /// screen, far from the control that opened it, which felt broken; expanding
  /// in place keeps the choice next to the click.
  Widget _playlistItem(ColorScheme scheme) {
    final store = context.watch<LibraryStore>();
    final playlists = store.playlists;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () {
            // Opening the list also refreshes it so a playlist created a moment
            // ago is present.
            if (!_playlistOpen) store.refresh();
            setState(() => _playlistOpen = !_playlistOpen);
          },
          child: Container(
            color: _playlistOpen
                ? scheme.onSurface.withValues(alpha: 0.06)
                : null,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Row(
              children: [
                Icon(Icons.playlist_add_rounded,
                    size: 18, color: scheme.onSurface.withValues(alpha: 0.7)),
                const SizedBox(width: 12),
                const Text('添加到歌单', style: TextStyle(fontSize: 13.5)),
                const Spacer(),
                AnimatedRotation(
                  turns: _playlistOpen ? 0.25 : 0,
                  duration: const Duration(milliseconds: 160),
                  child: Icon(Icons.chevron_right_rounded,
                      size: 16,
                      color: scheme.onSurface.withValues(alpha: 0.35)),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 170),
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: !_playlistOpen
              ? const SizedBox(width: double.infinity)
              : Container(
                  margin: const EdgeInsets.only(left: 14, right: 8, bottom: 4),
                  constraints: const BoxConstraints(maxHeight: 190),
                  decoration: BoxDecoration(
                    color: scheme.onSurface.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final pl in playlists)
                          InkWell(
                            onTap: () async {
                              final ok = await store.addSong(pl.id, widget.song);
                              if (!mounted) return;
                              _close();
                              _toast(ok
                                  ? '已添加到「${pl.name}」'
                                  : '添加失败，请重试');
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 7),
                              child: Text(
                                '${pl.name}  ·  ${pl.count}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                          ),
                        if (playlists.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 7),
                            child: Text('还没有歌单',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurface
                                        .withValues(alpha: 0.4))),
                          ),
                        Divider(
                            height: 1,
                            color: scheme.onSurface.withValues(alpha: 0.08)),
                        InkWell(
                          onTap: _createAndAdd,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 7),
                            child: Row(
                              children: [
                                Icon(Icons.add_rounded,
                                    size: 15, color: scheme.primary),
                                const SizedBox(width: 6),
                                Text('新建歌单',
                                    style: TextStyle(
                                        fontSize: 12.5,
                                        color: scheme.primary)),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  /// Prompts for a name, creates the playlist and adds the track to it.
  Future<void> _createAndAdd() async {
    final host = widget.hostContext;
    final store = host.read<LibraryStore>();
    final song = widget.song;
    final name = await promptPlaylistName(host);
    if (name == null || name.trim().isEmpty) return;
    final created = await store.create(name.trim());
    final ok = await store.addSong(created.id, song);
    _close();
    _toast(ok ? '已创建「${created.name}」并添加' : '创建成功但添加失败');
  }

  void _playNext() {
    final player = _playerOrNull();
    if (player == null) {
      _close();
      return;
    }
    player.playNext(widget.song);
    _close();
    _toast('已加入优先插播，下一首播放');
  }

  PlayerController? _playerOrNull() {
    try {
      return widget.hostContext.read<PlayerController>();
    } catch (_) {
      return null;
    }
  }

  void _appendQueue() {
    final player = _playerOrNull();
    if (player == null) {
      _close();
      return;
    }
    player.appendToQueue(widget.song);
    _close();
    _toast('已添加到播放队列');
  }

  Future<void> _download() async {
    setState(() {
      _status = '正在下载…';
    });
    try {
      final settings = widget.hostContext.read<SettingsStore>();
      final res = await widget.hostContext
          .read<EngineClient>()
          .download(widget.song, embedLyric: settings.downloadLyric);
      if (!mounted) return;
      setState(() => _status = res.ok
          ? (res.skipped ? '已在本地' : '已下载 ${res.sizeText}')
          : '失败：${res.error}');
    } catch (e) {
      if (mounted) setState(() => _status = '失败：$e');
    }
  }

  /// The menu is gone by the time the add finishes, so feedback goes through a
  /// snackbar on the host page instead of the menu's own status line.
  void _toast(String message) {
    if (!widget.hostContext.mounted) return;
    ScaffoldMessenger.of(widget.hostContext).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
        duration: const Duration(seconds: 2),
      ),
    );
  }
}