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
  bool loading = false;
  String? error;

  Future<void> refresh() async {
    loading = true;
    notifyListeners();
    try {
      final raw = await engine.library();
      playlists = ((raw['playlists'] ?? []) as List)
          .map((e) => UserPlaylist.fromJson(e as Map<String, dynamic>))
          .toList();
      liked = _tracksOf(raw['liked']);
      recent = _tracksOf(raw['recent']);
      error = null;
    } catch (e) {
      error = '$e';
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  List<Song> _tracksOf(dynamic raw) {
    if (raw is! List) return [];
    return raw
        .map((e) => Song.fromJson((e as Map<String, dynamic>)['song'] as Map<String, dynamic>))
        .toList();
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

  bool isLiked(Song song) => liked.any((s) => s.key == song.key);
}
