import 'package:flutter/widgets.dart';

/// Navigation state for the desktop content pane.
///
/// Desktop apps keep the sidebar and transport bar fixed and swap only the
/// right-hand pane. This controller models that pane as a back/forward history
/// stack so drilling down, going back and returning forward all behave like a
/// browser, while sidebar root switches never stack duplicates endlessly.
class DesktopNav extends ChangeNotifier {
  DesktopNav();

  /// Shared focus node for the shell's top search field (Ctrl+F focuses it).
  final FocusNode searchFocusNode = FocusNode(debugLabel: 'desktopSearch');

  /// Remembers the last category chip selected in search so reopening search
  /// restores both query and category.
  int lastSearchMode = 0;

  int _section = 0;
  int get section => _section;

  final List<PaneEntry> _stack = [];
  final List<PaneEntry> _forward = [];

  List<PaneEntry> get stack => List.unmodifiable(_stack);
  List<PaneEntry> get forwardStack => List.unmodifiable(_forward);

  PaneEntry? get current => _stack.isEmpty ? null : _stack.last;
  bool get canGoBack => _stack.isNotEmpty;
  bool get canGoForward => _forward.isNotEmpty;

  void selectSection(int index) {
    if (_section == index && _stack.isEmpty) return;
    _section = index;
    _stack.clear();
    _forward.clear();
    notifyListeners();
  }

  void open(PaneEntry entry) {
    final top = current;
    if (entry.kind == PaneKind.settings &&
        top != null &&
        top.kind == PaneKind.settings) {
      replace(entry);
      return;
    }
    if (top != null &&
        top.kind == entry.kind &&
        top.id == entry.id &&
        top.title == entry.title &&
        top.query == entry.query &&
        top.source == entry.source &&
        top.localPlaylistId == entry.localPlaylistId) {
      return;
    }
    _stack.add(entry);
    _forward.clear();
    notifyListeners();
  }

  /// Switches the sidebar root destination (playlists, liked, recent, etc.)
  /// without stacking on top of a previously opened sidebar pane.
  void openRoot(PaneEntry entry) {
    final top = current;
    if (_stack.length == 1 &&
        top != null &&
        top.kind == entry.kind &&
        top.id == entry.id &&
        top.localPlaylistId == entry.localPlaylistId) {
      return;
    }
    _stack
      ..clear()
      ..add(entry);
    _forward.clear();
    notifyListeners();
  }

  /// Replaces the top pane (e.g. refining a search query).
  void replace(PaneEntry entry) {
    if (_stack.isEmpty) {
      _stack.add(entry);
    } else {
      _stack[_stack.length - 1] = entry;
    }
    _forward.clear();
    notifyListeners();
  }

  /// Records the active search category silently into the search entry, so
  /// returning from an artist/album detail restores the exact chip.
  void updateTopSearchMode(int mode) {
    lastSearchMode = mode;
    final top = current;
    if (top != null && top.kind == PaneKind.search) {
      _stack[_stack.length - 1] = PaneEntry(
        kind: top.kind,
        title: top.title,
        query: top.query,
        searchMode: mode,
      );
    }
  }

  void back() {
    if (_stack.isEmpty) return;
    _forward.add(_stack.removeLast());
    notifyListeners();
  }

  void forward() {
    if (_forward.isEmpty) return;
    _stack.add(_forward.removeLast());
    notifyListeners();
  }

  /// Jumps back to [index] in [stack]; pass -1 to return to the section root.
  void popTo(int index) {
    if (_stack.isEmpty) return;
    if (index >= _stack.length - 1) return;
    final targetLen = (index + 1).clamp(0, _stack.length);
    while (_stack.length > targetLen) {
      _forward.add(_stack.removeLast());
    }
    notifyListeners();
  }

  void clearPanes() {
    if (_stack.isEmpty && _forward.isEmpty) return;
    _stack.clear();
    _forward.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    searchFocusNode.dispose();
    super.dispose();
  }
}

enum PaneKind {
  search,
  liked,
  recent,
  playlist,
  chart,
  album,
  localList,
  localMusic,
  settings,
  theme,
  equalizer,
  downloadJobs,
  playlistGrid,
  myPlaylists,
  nowPlaying,
  artist,
  cloudSync,
  playingQueue,
}

/// One entry in the content pane stack.
class PaneEntry {
  const PaneEntry({
    required this.kind,
    required this.title,
    this.source,
    this.id,
    this.cover = '',
    this.localPlaylistId,
    this.localTracks,
    this.localKind,
    this.playlists,
    this.query,
    this.searchMode = 0,
    this.artistRefs,
    this.initialSection,
  });

  final PaneKind kind;
  final String title;
  final String? source;
  final String? id;
  final String cover;
  final String? localPlaylistId;
  final List<dynamic>? localTracks;
  final String? localKind;
  final List<dynamic>? playlists;
  final String? query;
  final int searchMode;

  /// ArtistRef entries for a singer pane.
  final List<dynamic>? artistRefs;

  /// Optional section id for settings panes (e.g. `'backup'`, `'cloudSync'`).
  final String? initialSection;
}
