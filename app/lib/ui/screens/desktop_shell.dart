import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../responsive.dart';

import '../../core/desktop_nav.dart';
import '../widgets/app_logo.dart';
import '../../core/library_store.dart';
import '../../core/models.dart';
import '../../core/player_controller.dart';
import '../widgets/content_pane.dart';
import '../widgets/desktop_player_bar.dart';
import '../widgets/song_action_sheet.dart';
import '../widgets/window_title_bar.dart';
import 'discover_screen.dart';
import 'library_screen.dart';
import 'rank_screen.dart';
import 'search_screen.dart';

/// Desktop shell.
///
/// The sidebar, title bar and transport bar are permanent chrome. Opening a
/// playlist, chart or settings only swaps the right-hand content pane, the way
/// desktop library apps behave — pushing a full route would cover the sidebar
/// and make navigation feel like a phone app.
class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});
  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  /// Sidebar entries. [section] is the IndexedStack index; pane entries leave it
  /// null because they open a content pane instead of switching section.
  static const _nav = [
    _NavItem(Icons.home_outlined, Icons.home_rounded, '首页', section: 0),
    _NavItem(Icons.favorite_border_rounded, Icons.favorite_rounded, '收藏',
        pane: PaneKind.liked),
    _NavItem(Icons.history_rounded, Icons.history_rounded, '最近',
        pane: PaneKind.recent),
    _NavItem(Icons.leaderboard_outlined, Icons.leaderboard_rounded, '排行榜',
        section: 2),
    _NavItem(Icons.library_music_outlined, Icons.library_music_rounded, '我的音乐',
        section: 3),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<LibraryStore>().refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final player = context.watch<PlayerController>();
    final nav = context.watch<DesktopNav>();
    final hasTrack = player.currentSong != null;

    return Scaffold(
      body: Column(
        children: [
          const WindowTitleBar(),
          Expanded(
            child: Row(
              children: [
                _Sidebar(
                  index: nav.section,
                  items: _nav,
                  onSelect: nav.selectSection,
                  scheme: scheme,
                ),
                Expanded(
                  child: Column(
                    children: [
                      // Always present so the query can be edited at any time,
                      // including while results are on screen.
                      _TopSearchBar(scheme: scheme),
                      Expanded(
                        child: Stack(
                          children: [
                            // Content fills the pane and scrolls beneath the
                            // transport bar, which is what makes the bar read as
                            // floating rather than as a separate strip.
                            Positioned.fill(
                              child: MediaQuery(
                                // Reserve room at the bottom of every scroll
                                // view so the last row can still be scrolled
                                // clear of the floating bar, while the content
                                // itself paints underneath it.
                                data: MediaQuery.of(context).copyWith(
                                  padding: MediaQuery.of(context)
                                      .padding
                                      .copyWith(
                                          bottom: hasTrack
                                              ? MediaQuery.of(context)
                                                      .padding
                                                      .bottom +
                                                  76
                                              : MediaQuery.of(context)
                                                  .padding
                                                  .bottom),
                                ),
                                child: nav.canGoBack
                                    ? const ContentPane()
                                    : IndexedStack(
                                        index: nav.section,
                                        children: const [
                                          DiscoverScreen(),
                                          SearchScreen(showTitle: false),
                                          RankScreen(),
                                          LibraryScreen(),
                                        ],
                                      ),
                              ),
                            ),
                            if (hasTrack)
                              const Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: DesktopPlayerBar(),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.index,
    required this.items,
    required this.onSelect,
    required this.scheme,
  });

  final int index;
  final List<_NavItem> items;
  final ValueChanged<int> onSelect;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LibraryStore>();
    final nav = context.read<DesktopNav>();

    // Proportional to the window: 248px is right on a monitor and far too much of
    // an 820px-wide tablet.
    final railWidth = switch (formFactorOf(context)) {
      FormFactor.expanded => 248.0,
      FormFactor.medium => 200.0,
      FormFactor.compact => 0.0,
    };

    return Container(
      width: railWidth,
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.55),
        border: Border(
          right: BorderSide(color: scheme.onSurface.withValues(alpha: 0.05)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _brand(scheme),
          for (var i = 0; i < items.length; i++)
            _NavTile(
              icon: items[i].icon,
              selectedIcon: items[i].selected,
              label: items[i].label,
              pane: items[i].pane,
              active: _isActive(nav, items[i]),
              scheme: scheme,
              onTap: () {
                final p = items[i].pane;
                if (p != null) {
                  nav.openRoot(PaneEntry(kind: p, title: items[i].label));
                } else if (items[i].section != null) {
                  onSelect(items[i].section!);
                }
              },
            ),
          const SizedBox(height: 14),
          _playlistHeader(context, store, scheme),
          Expanded(
            child: store.playlists.isEmpty
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(24, 4, 20, 0),
                    child: Text(
                      '还没有歌单',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurface.withValues(alpha: 0.32),
                        decoration: TextDecoration.none,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    itemCount: store.playlists.length,
                    itemBuilder: (context, i) => _PlaylistTile(
                      playlist: store.playlists[i],
                      scheme: scheme,
                    ),
                  ),
          ),
          _footer(context, scheme),
        ],
      ),
    );
  }

  bool _isActive(DesktopNav nav, _NavItem item) {
    if (item.pane != null) {
      return nav.canGoBack && nav.current?.kind == item.pane;
    }
    return !nav.canGoBack && nav.section == item.section;
  }

  Widget _brand(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            child: const AppLogo(size: 30, radius: 9),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              'MusicFlow',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 17.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.1,
                color: scheme.onSurface,
                decoration: TextDecoration.none,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _playlistHeader(BuildContext context, LibraryStore store, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 12, 6),
      child: Row(
        children: [
          Text(
            '我的歌单',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
              color: scheme.onSurface.withValues(alpha: 0.42),
              decoration: TextDecoration.none,
            ),
          ),
          const Spacer(),
          Tooltip(
            message: '新建歌单',
            child: InkResponse(
              onTap: () async {
                final name = await promptPlaylistName(context);
                // The dialog can outlive this widget; only touch the store when
                // the name is valid, and never use context afterwards.
                if (name != null && name.trim().isNotEmpty) {
                  await store.create(name.trim());
                }
              },
              radius: 16,
              child: Icon(
                Icons.add_rounded,
                size: 17,
                color: scheme.onSurface.withValues(alpha: 0.45),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _footer(BuildContext context, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
      child: InkWell(
        onTap: () => context.read<DesktopNav>().open(
          const PaneEntry(kind: PaneKind.settings, title: '设置'),
        ),
        borderRadius: BorderRadius.circular(9),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: [
              Icon(
                Icons.settings_outlined,
                size: 20,
                color: scheme.onSurface.withValues(alpha: 0.58),
              ),
              const SizedBox(width: 13),
              Text(
                '设置',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurface.withValues(alpha: 0.72),
                  decoration: TextDecoration.none,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlaylistTile extends StatefulWidget {
  const _PlaylistTile({required this.playlist, required this.scheme});
  final UserPlaylist playlist;
  final ColorScheme scheme;

  @override
  State<_PlaylistTile> createState() => _PlaylistTileState();
}

class _PlaylistTileState extends State<_PlaylistTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    final p = widget.playlist;

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: () {
          context.read<DesktopNav>().openRoot(
            PaneEntry(
              kind: PaneKind.localList,
              title: p.name,
              cover: p.cover,
              localPlaylistId: p.id,
            ),
          );
        },
        onSecondaryTapDown: (details) => _menu(context, details.globalPosition),
        child: Container(
          color: _hover ? scheme.onSurface.withValues(alpha: 0.04) : null,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Icon(
                Icons.queue_music_rounded,
                size: 17,
                color: scheme.onSurface.withValues(alpha: 0.45),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Text(
                  p.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface.withValues(alpha: 0.78),
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
              // The count is replaced by the menu button on hover, so the row
              // width stays stable.
              if (_hover)
                _MiniButton(
                  icon: Icons.more_horiz_rounded,
                  scheme: scheme,
                  onTap: () => _menu(context, null),
                )
              else
                Text(
                  '${p.count}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurface.withValues(alpha: 0.32),
                    decoration: TextDecoration.none,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Rename/delete menu. Opened from the hover button or a right click.
  Future<void> _menu(BuildContext context, Offset? globalPos) async {
    // Capture everything needed up front: the overlay entry is removed before
    // the dialogs finish, so the context may no longer be valid afterwards.
    final store = context.read<LibraryStore>();
    final messenger = ScaffoldMessenger.of(context);
    final p = widget.playlist;
    final scheme = Theme.of(context).colorScheme;

    final overlay = Overlay.of(context);
    final box = overlay.context.findRenderObject() as RenderBox?;
    final size = box?.size ?? MediaQuery.sizeOf(context);

    // Anchor near the pointer, or next to the tile when invoked from the button.
    Offset origin = globalPos ?? Offset(size.width * 0.12, 200);
    if (globalPos == null) {
      final tileBox = context.findRenderObject() as RenderBox?;
      if (tileBox != null && box != null) {
        origin = tileBox.localToGlobal(Offset.zero, ancestor: box) +
            Offset(tileBox.size.width - 12, tileBox.size.height);
      }
    }

    const menuWidth = 176.0;
    final left = origin.dx.clamp(8.0, (size.width - menuWidth - 8).clamp(8.0, double.infinity));
    final top = origin.dy.clamp(8.0, (size.height - 140).clamp(8.0, double.infinity));

    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => entry.remove(),
              child: ColoredBox(color: Colors.black.withValues(alpha: 0.2)),
            ),
          ),
          Positioned(
            left: left,
            top: top,
            width: menuWidth,
            child: Material(
              color: scheme.surface,
              elevation: 12,
              borderRadius: BorderRadius.circular(10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _menuItem(
                    Icons.drive_file_rename_outline_rounded,
                    '重命名',
                    scheme,
                    () async {
                      entry.remove();
                      final name = await promptPlaylistName(context,
                          initial: p.name);
                      if (name != null && name.trim().isNotEmpty) {
                        await store.rename(p.id, name.trim());
                      }
                    },
                  ),
                  _menuItem(
                    Icons.delete_outline_rounded,
                    '删除歌单',
                    scheme,
                    () async {
                      entry.remove();
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (d) => AlertDialog(
                          title: const Text('删除歌单'),
                          content: Text('确定删除「${p.name}」？歌单里的歌曲不会从本地删除。'),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.of(d).pop(false),
                                child: const Text('取消')),
                            FilledButton(
                                onPressed: () => Navigator.of(d).pop(true),
                                child: const Text('删除')),
                          ],
                        ),
                      );
                      if (ok == true) {
                        await store.remove(p.id);
                        messenger.showSnackBar(SnackBar(
                          content: Text('已删除「${p.name}」'),
                          behavior: SnackBarBehavior.floating,
                          margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
                        ));
                      }
                    },
                    danger: true,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    overlay.insert(entry);
  }

  Widget _menuItem(IconData icon, String label, ColorScheme scheme,
      VoidCallback onTap, {bool danger = false}) {
    final color = danger ? const Color(0xFFE5484D) : scheme.onSurface;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(icon, size: 16, color: color.withValues(alpha: 0.8)),
            const SizedBox(width: 10),
            Text(label,
                style: TextStyle(
                    fontSize: 13,
                    color: color,
                    decoration: TextDecoration.none)),
          ],
        ),
      ),
    );
  }
}

class _MiniButton extends StatelessWidget {
  const _MiniButton({
    required this.icon,
    required this.scheme,
    required this.onTap,
  });
  final IconData icon;
  final ColorScheme scheme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkResponse(
      onTap: onTap,
      radius: 12,
      child: Icon(icon,
          size: 15, color: scheme.onSurface.withValues(alpha: 0.55)),
    );
  }
}

class _NavTile extends StatelessWidget {
  const _NavTile({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.active,
    required this.scheme,
    required this.onTap,
    this.pane,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool active;
  final ColorScheme scheme;
  final VoidCallback onTap;
  final PaneKind? pane;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
          decoration: BoxDecoration(
            color: active ? scheme.primary.withValues(alpha: 0.14) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Icon(
                active ? selectedIcon : icon,
                size: 20,
                color: active ? scheme.primary : scheme.onSurface.withValues(alpha: 0.62),
              ),
              const SizedBox(width: 13),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  letterSpacing: 0.1,
                  color: active ? scheme.primary : scheme.onSurface.withValues(alpha: 0.82),
                  decoration: TextDecoration.none,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A sidebar entry. Either switches a content section or opens a pane.
class _NavItem {
  const _NavItem(this.icon, this.selected, this.label,
      {this.pane, this.section});
  final IconData icon;
  final IconData selected;
  final String label;

  /// When set, tapping opens this pane instead of switching section.
  final PaneKind? pane;

  /// Index in the content IndexedStack. Null for pane entries.
  final int? section;
}

/// Persistent search field across the top of the content area, matching the
/// layout desktop libraries use so search is always one click away.
/// Global search input.
///
/// This is the single search field on desktop. It used to be a fake bar that
/// opened a pane containing *another* search box, which is why a second empty
/// input appeared after clicking. Now typing here performs the search and the
/// results pane renders results only.
class _TopSearchBar extends StatefulWidget {
  const _TopSearchBar({required this.scheme});
  final ColorScheme scheme;

  @override
  State<_TopSearchBar> createState() => _TopSearchBarState();
}

class _TopSearchBarState extends State<_TopSearchBar> {
  final _ctrl = TextEditingController();
  late final FocusNode _focus;
  bool _focused = false;

  /// Last query pushed into the controller, to avoid clobbering typing.
  String? _syncedQuery;

  @override
  void initState() {
    super.initState();
    _focus = context.read<DesktopNav>().searchFocusNode;
    _focus.addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (mounted) setState(() => _focused = _focus.hasFocus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Mirror the active search into the field so it can be edited in place
    // instead of forcing a new page.
    final q = Provider.of<DesktopNav>(context).current?.query;
    if (q != null && q != _syncedQuery) {
      _syncedQuery = q;
      _ctrl.text = q;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.removeListener(_onFocusChange);
    super.dispose();
  }

  void _submit() {
    final q = _ctrl.text.trim();
    if (q.isEmpty) return;
    final nav = context.read<DesktopNav>();
    final entry = PaneEntry(
      kind: PaneKind.search,
      title: q,
      query: q,
      searchMode: nav.lastSearchMode,
    );
    // Replacing an open search pane keeps the back stack one level deep no
    // matter how many queries are run.
    if (nav.current?.kind == PaneKind.search) {
      nav.replace(entry);
    } else {
      nav.open(entry);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 4),
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: scheme.onSurface.withValues(alpha: _focused ? 0.08 : 0.05),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: _focused
                ? scheme.primary.withValues(alpha: 0.5)
                : scheme.onSurface.withValues(alpha: 0.06),
          ),
        ),
        child: Row(
          children: [
            Icon(Icons.search_rounded,
                size: 18, color: scheme.onSurface.withValues(alpha: 0.4)),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _ctrl,
                focusNode: _focus,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _submit(),
                style: TextStyle(
                  fontSize: 13.5,
                  color: scheme.onSurface,
                  decoration: TextDecoration.none,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: '搜索歌曲/歌手/专辑/歌单',
                  hintStyle: TextStyle(
                    fontSize: 13.5,
                    color: scheme.onSurface.withValues(alpha: 0.4),
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
            ),
            if (_ctrl.text.isNotEmpty)
              InkResponse(
                onTap: () {
                  _ctrl.clear();
                  setState(() {});
                },
                radius: 14,
                child: Icon(Icons.close_rounded,
                    size: 16, color: scheme.onSurface.withValues(alpha: 0.4)),
              ),
          ],
        ),
      ),
    );
  }
}
