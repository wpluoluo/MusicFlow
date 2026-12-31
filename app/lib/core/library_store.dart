import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'engine_client.dart';
import 'models.dart';

/// Cached view of the persisted library so the UI can react instantly while
/// the engine keeps the source of truth on disk.
class LibraryStore extends ChangeNotifier {
  LibraryStore(this.engine);

  final EngineClient engine;

  List<UserPlaylist> playlists = [];
  List<Song> liked = [];
  List<Song> recent = [];

  /// First few track covers per playlist id, for four-grid cover collages.
  Map<String, List<String>> playlistCoverUrls = {};

  /// Tracks cached from `/library` per playlist id, so voice commands and car
  /// shortcuts can start a playlist without another network round trip.
  Map<String, List<Song>> playlistTracksCache = {};
  bool loading = false;
  bool loaded = false;
  String? error;

  String _pSig = '';
  String _lSig = '';
  String _rSig = '';
  bool _needLoudRefresh = false;
  bool _refreshAgain = false;
  Future<void>? _refreshLoop;

  Timer? _autoTimer;

  /// Periodically re-reads the engine library so changes written by the
  /// engine's background cloud sync show up in every page without restarting
  /// the app. Never started from the constructor (keeps widget tests free of
  /// pending periodic timers).
  void startAutoRefresh({Duration interval = const Duration(seconds: 12)}) {
    _autoTimer ??= Timer.periodic(interval, (_) {
      refresh(silent: true);
    });
  }

  Future<void> refresh({bool silent = false}) {
    if (!silent) _needLoudRefresh = true;
    _refreshAgain = true;
    final running = _refreshLoop;
    if (running != null) return running;
    final f = _runRefreshLoop();
    _refreshLoop = f;
    return f.whenComplete(() {
      if (identical(_refreshLoop, f)) _refreshLoop = null;
    });
  }

  Future<void> _runRefreshLoop() async {
    do {
      final loud = _needLoudRefresh;
      _needLoudRefresh = false;
      _refreshAgain = false;
      await _refreshOnce(loud: loud);
    } while (_needLoudRefresh || _refreshAgain);
  }

  Future<void> _refreshOnce({required bool loud}) async {
    if (loud) {
      loading = true;
      notifyListeners();
    }
    try {
      final raw = await engine.library();
      final rawPlaylists = (raw['playlists'] ?? const []) as List;
      final newPlaylists = rawPlaylists
          .map((e) => UserPlaylist.fromJson(e as Map<String, dynamic>))
          .toList();
      final newLiked = _tracksOf(raw['liked']);
      final newRecent = _tracksOf(raw['recent']);
      final covers = <String, List<String>>{};
      final tracksById = <String, List<Song>>{};
      for (final item in rawPlaylists.whereType<Map>()) {
        final m = item.cast<String, dynamic>();
        final id = (m['id'] ?? '').toString();
        if (id.isEmpty) continue;
        final songs = _tracksOf(m['tracks']);
        tracksById[id] = songs;
        final urls = <String>[];
        for (final s in songs) {
          if (s.cover.isNotEmpty && !urls.contains(s.cover)) {
            urls.add(s.cover);
          }
          if (urls.length >= 4) break;
        }
        if (urls.isNotEmpty) covers[id] = urls;
      }
      playlistCoverUrls = covers;
      playlistTracksCache = tracksById;
      final pSig = jsonEncode(rawPlaylists);
      final lSig = jsonEncode(raw['liked'] ?? const []);
      final rSig = jsonEncode(raw['recent'] ?? const []);
      final changed = pSig != _pSig || lSig != _lSig || rSig != _rSig;
      final hadError = error != null;
      playlists = newPlaylists;
      liked = newLiked;
      recent = newRecent;
      _pSig = pSig;
      _lSig = lSig;
      _rSig = rSig;
      error = null;
      loaded = true;
      loading = false;
      if (changed || loud || hadError) notifyListeners();
    } catch (e) {
      error = '$e';
      loading = false;
      if (loud) notifyListeners();
    }
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _autoTimer = null;
    super.dispose();
  }

  List<Song> _tracksOf(dynamic raw) {
    if (raw is! List) return [];
    final out = <Song>[];
    for (final e in raw) {
      if (e is! Map) continue;
      final inner = e['song'];
      final map = inner is Map ? inner.cast<String, dynamic>() : e.cast<String, dynamic>();
      if (map['name'] == null && map['id'] == null) continue;
      out.add(Song.fromJson(map));
    }
    return out;
  }

  Future<UserPlaylist> create(String name) async {
    final p = await engine.createPlaylist(name);
    await refresh();
    return p;
  }

  Future<void> rename(String id, String name) async {
    await engine.renamePlaylist(id, name);
    await refresh();
  }

  Future<void> remove(String id) async {
    await engine.deletePlaylist(id);
    await refresh();
  }

  Future<bool> addSong(String playlistId, Song song) async {
    final ok = await engine.addToPlaylist(playlistId, song);
    if (ok) await refresh();
    return ok;
  }

  Future<bool> removeSong(String playlistId, Song song) async {
    final ok = await engine.removeFromPlaylist(playlistId, song);
    if (ok) await refresh();
    return ok;
  }

  Future<bool> toggleLike(Song song) async {
    final likedNow = await engine.toggleLike(song);
    await refresh();
    return likedNow;
  }

  bool isLiked(Song song) => liked.any((s) => s.sameTrack(song));
}
