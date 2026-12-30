import 'package:flutter/foundation.dart';

/// Navigation state for the desktop content pane.
///
/// Desktop apps keep the sidebar and transport bar fixed and swap only the
/// right-hand pane. Pushing a full route would cover the sidebar, which is what
/// mobile does and what desktop users do not expect. This controller models that
/// pane as a stack so 'back' behaves like a breadcrumb rather than a page pop.
class DesktopNav extends ChangeNotifier {
  DesktopNav();

  /// Section index for the sidebar (home/search/rank/library).
  int _section = 0;
  int get section => _section;

  /// Pane stack: the last entry is what the content area renders.
  final List<PaneEntry> _stack = [];
  List<PaneEntry> get stack => List.unmodifiable(_stack);

  PaneEntry? get current => _stack.isEmpty ? null : _stack.last;
  bool get canGoBack => _stack.isNotEmpty;

  void selectSection(int index) {
    if (_section == index && _stack.isEmpty) return;
    _section = index;
    _stack.clear();
    notifyListeners();
  }

  void open(PaneEntry entry) {
    // Re-opening the pane already on top would stack duplicates and force the
    // user to press back twice for no reason.
    final top = current;
    if (top != null &&
        top.kind == entry.kind &&
        top.id == entry.id &&
        top.title == entry.title &&
        top.query == entry.query) {
      return;
    }
    _stack.add(entry);
    notifyListeners();
  }

  /// Replaces the top pane, used when drilling from a playlist into its tracks.
  void replace(PaneEntry entry) {
    if (_stack.isEmpty) {
      _stack.add(entry);
    } else {
      _stack[_stack.length - 1] = entry;
    }
    notifyListeners();
  }

  void back() {
    if (_stack.isEmpty) return;
    _stack.removeLast();
    notifyListeners();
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

  /// Search term for a search pane, supplied by the shell's top bar.
  final String? query;
}
