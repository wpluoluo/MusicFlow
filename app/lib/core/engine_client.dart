import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;

import 'models.dart';

/// Talks to the local Go engine over loopback HTTP.
///
/// The same engine binary runs on phone and desktop, so search and discovery
/// behave identically everywhere and the UI never branches by platform.
class EngineClient {
  EngineClient({this.port = 7788});

  final int port;
  static const _readTimeout = Duration(seconds: 25);

  Uri _uri(String path, [Map<String, String>? q]) =>
      Uri.parse('http://127.0.0.1:$port$path').replace(queryParameters: q);

  /// Decodes a JSON array, tolerating a null body (the engine emits `null`
  /// when a source has nothing to return).
  List<dynamic> _asList(dynamic raw) => raw is List ? raw : const [];

  Future<dynamic> _get(String path, [Map<String, String>? q]) async {
    final r = await http.get(_uri(path, q)).timeout(_readTimeout);
    if (r.statusCode != 200) {
      throw EngineException('请求失败 (HTTP ${r.statusCode})');
    }
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  Future<bool> health() async {
    try {
      final r = await http.get(_uri('/health')).timeout(const Duration(seconds: 2));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Searches all platforms, or only [sources] when provided.
  Future<SearchResult> search(String query,
      {Duration timeout = const Duration(seconds: 4),
      List<String>? sources}) async {
    final raw = await _get('/search', {
      'q': query,
      'timeout': '${timeout.inSeconds}s',
      if (sources != null && sources.isNotEmpty) 'sources': sources.join(','),
    });
    return SearchResult.fromJson(
        raw is Map<String, dynamic> ? raw : <String, dynamic>{});
  }

  Future<List<Playlist>> discover() async => _asList(await _get('/discover'))
      .map((e) => Playlist.fromJson(e as Map<String, dynamic>))
      .toList();

  Future<List<TopList>> topLists() async => _asList(await _get('/toplists'))
      .map((e) => TopList.fromJson(e as Map<String, dynamic>))
      .toList();

  Future<List<Song>> hotSongs(String source, {int limit = 30}) async =>
      _asList(await _get('/hot', {'source': source, 'limit': '$limit'}))
          .map((e) => Song.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<List<String>> hotKeywords() async =>
      _asList(await _get('/keywords')).map((e) => e.toString()).toList();

  Future<List<Playlist>> searchPlaylists(String query) async =>
      _asList(await _get('/playlists/search', {'q': query}))
          .map((e) => Playlist.fromJson(e as Map<String, dynamic>))
          .toList();

  /// Loads tracks for a playlist, or for a chart when [isChart] is set —
  /// the two are different endpoints on every platform.
  Future<List<Song>> playlistSongs(String source, String id, {bool isChart = false}) async =>
      _asList(await _get('/playlist/songs', {
        'source': source,
        'id': id,
        if (isChart) 'kind': 'chart',
      }))
          .map((e) => Song.fromJson(e as Map<String, dynamic>))
          .toList();

  /// Builds a roaming queue from the local listening profile.
  /// mode: mixed | familiar | discover | recent
  Future<List<Song>> roam({String mode = 'mixed', int limit = 40}) async =>
      _asList(await _get('/roam', {'mode': mode, 'limit': '$limit'}))
          .map((e) => Song.fromJson(e as Map<String, dynamic>))
          .toList();

  /// Aggregate listening profile, used to show what the app has learned.
  Future<Map<String, dynamic>> taste() async {
    final raw = await _get('/taste');
    return raw is Map<String, dynamic> ? raw : <String, dynamic>{};
  }

  // ---- library ----

  Future<Map<String, dynamic>> library() async {
    final raw = await _get('/library');
    return raw is Map<String, dynamic> ? raw : <String, dynamic>{};
  }

  Future<UserPlaylist> createPlaylist(String name) async =>
      UserPlaylist.fromJson(await _post('/playlist/create', {'name': name}) as Map<String, dynamic>);

  Future<void> renamePlaylist(String id, String name) =>
      _post('/playlist/rename', {'id': id, 'name': name});

  Future<void> deletePlaylist(String id) => _post('/playlist/delete', {'id': id});

  Future<bool> addToPlaylist(String id, Song song) async {
    final r = await _post('/playlist/add', {'id': id, 'song': song.toJson()});
    return (r as Map<String, dynamic>)['ok'] == true;
  }

  Future<bool> removeFromPlaylist(String id, Song song) async {
    final r = await _post('/playlist/remove', {'id': id, 'song': song.toJson()});
    return (r as Map<String, dynamic>)['ok'] == true;
  }

  Future<List<Song>> playlistTracks(String id) async {
    final raw = await _get('/playlist/tracks', {'id': id});
    if (raw is! Map<String, dynamic>) return [];
    final r = raw;
    return _asList(r['tracks'])
        .map((e) => Song.fromJson((e as Map<String, dynamic>)['song'] as Map<String, dynamic>))
        .toList();
  }

  Future<bool> toggleLike(Song song) async {
    final r = await _post('/like', song.toJson());
    return (r as Map<String, dynamic>)['liked'] == true;
  }

  Future<bool> isLiked(Song song) async {
    final r = await _post('/like/check', song.toJson());
    return (r as Map<String, dynamic>)['liked'] == true;
  }

  Future<void> recordPlay(Song song) => _post('/history', song.toJson());

  // ---- downloads ----

  Future<DownloadResult> download(Song song,
          {String? dir, bool embedLyric = true}) async =>
      DownloadResult.fromJson(await _post('/download', {
        'song': song.toJson(),
        if (dir != null) 'dir': dir,
        'embed': embedLyric,
      }) as Map<String, dynamic>);

  Future<String> startDownload(Song song, {String? dir}) async {
    final r = await _post('/download/async', {
      'song': song.toJson(),
      if (dir != null) 'dir': dir,
    }) as Map<String, dynamic>;
    return (r['id'] ?? '').toString();
  }

  Future<List<DownloadJob>> downloadJobs() async =>
      _asList(await _get('/download/jobs'))
          .map((e) => DownloadJob.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<List<LocalTrack>> localTracks({String? dir}) async =>
      _asList(await _get('/local', dir == null ? null : {'dir': dir}))
          .map((e) => LocalTrack.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<bool> deleteLocal(String path) async {
    final r = await _post('/local/delete', {'path': path});
    return (r as Map<String, dynamic>)['ok'] == true;
  }

  /// Returns the portable backup as a JSON string.
  Future<String> exportLibrary() async {
    final raw = await _get('/library/export');
    return jsonEncode(raw);
  }

  /// Writes [json] into the engine's backup folder and returns the path.
  Future<String?> saveBackup(String json) async {
    final r = await _postRaw('/library/save-backup', json);
    if (r is Map && r['ok'] == true) return r['path'] as String?;
    return null;
  }

  /// Lists backups already on disk.
  Future<List<Map<String, dynamic>>> listBackups() async {
    final raw = await _get('/library/backups');
    return _asList(raw)
        .whereType<Map<String, dynamic>>()
        .toList(growable: false);
  }

  /// Reads one backup by path.
  Future<String> readBackup(String path) async {
    final raw = await _get('/library/read-backup', {'path': path});
    return jsonEncode(raw);
  }

  /// Merges a backup. Returns a human summary.
  Future<String> importLibrary(String json) async {
    // Sent as the raw body: _post would encode it again as a JSON string.
    final r = await _postRaw('/library/import', json);
    if (r is! Map) return '导入失败';
    if (r['ok'] != true) return (r['error'] as String?) ?? '导入失败';
    final pl = r['playlistsAdded'] ?? 0;
    final liked = r['likedAdded'] ?? 0;
    final recent = r['recentAdded'] ?? 0;
    return '歌单 +$pl，喜欢 +$liked，最近 +$recent';
  }

  /// Runs the engine's self-check: DNS, outbound HTTPS and data paths.
  ///
  /// Used by the error screen so a failure explains itself instead of showing a
  /// generic message.
  Future<Map<String, dynamic>> diagnose() async {
    final raw = await _get('/diag');
    return raw is Map<String, dynamic> ? raw : <String, dynamic>{};
  }

  /// Drops the engine's cached cover and lyric lookups.
  Future<bool> clearCache() async {
    final r = await _post('/cache/clear', <String, dynamic>{});
    return r is Map && r['ok'] == true;
  }

  Future<Map<String, dynamic>> engineSettings() async {
    final raw = await _get('/settings');
    return raw is Map<String, dynamic> ? raw : <String, dynamic>{};
  }

  /// POST with the body sent verbatim rather than JSON-encoded.
  Future<dynamic> _postRaw(String path, String body) async {
    final r = await http
        .post(_uri(path),
            headers: {'Content-Type': 'application/json'}, body: body)
        .timeout(_readTimeout);
    if (r.statusCode != 200) {
      throw EngineException('请求失败 (HTTP ${r.statusCode})');
    }
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  Future<dynamic> _post(String path, Object body) async {
    final r = await http
        .post(_uri(path), headers: {'Content-Type': 'application/json'}, body: jsonEncode(body))
        .timeout(_readTimeout);
    if (r.statusCode != 200) {
      throw EngineException('请求失败 (HTTP ${r.statusCode})');
    }
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  /// Resolves a song, retrying with different source preferences when the
  /// engine reports that nothing playable was found. A transient platform
  /// outage therefore does not surface as "cannot play" on the first attempt.
  Future<Resolved> resolveWithRetry(Song song, {int attempts = 2}) async {
    Object? lastError;
    for (var i = 0; i < attempts; i++) {
      try {
        return await resolve(song);
      } on EngineException catch (e) {
        lastError = e;
        // Second pass lets the engine pick any source instead of preferring the
        // one this song was listed under, which is often the one that just died.
        if (i == 0 && song.sources.isNotEmpty) {
          await Future.delayed(const Duration(milliseconds: 250));
          try {
            return await resolve(Song(
              id: '',
              name: song.name,
              artist: song.artist,
              album: song.album,
              duration: song.duration,
              source: '',
              cover: song.cover,
              bitrate: song.bitrate,
              isVip: song.isVip,
            ));
          } on EngineException catch (e2) {
            lastError = e2;
          }
        }
      }
    }
    throw EngineException(lastError?.toString() ?? '无法播放');
  }

  Future<Resolved> resolve(Song song) async {
    final r = await http
        .post(_uri('/resolve'),
            headers: {'Content-Type': 'application/json'}, body: jsonEncode(song.toJson()))
        .timeout(_readTimeout);
    if (r.statusCode != 200) {
      throw EngineException('无法播放: ${utf8.decode(r.bodyBytes)}');
    }
    return Resolved.fromJson(jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>);
  }

  /// Starts the bundled engine when nothing is listening yet.
  Future<void> ensureRunning({String? executablePath}) async {
    if (await health()) return;
    final exe = executablePath ?? await _defaultExecutable();
    if (exe == null) {
      lastStartError = '找不到引擎文件';
      return;
    }
    try {
      // On Android the engine has no usable home directory: os.UserHomeDir
      // fails and the only fallback is the read-only native library folder,
      // where every save would be rejected. Point it at app storage explicitly.
      final env = <String, String>{};
      if (Platform.isAndroid) {
        final base = await _androidDataDir();
        if (base != null) {
          env['MUSICFLOW_LIBRARY'] = '$base/library.json';
          env['MUSICFLOW_DOWNLOAD_DIR'] = '$base/downloads';
          env['MUSICFLOW_BACKUP_DIR'] = '$base/backups';
          // Android exposes no resolv.conf to a bundled binary, so the engine
          // would fail every lookup while loopback still worked.
          env['MUSICFLOW_DNS'] = '223.5.5.5,119.29.29.29';
          for (final d in ['downloads', 'backups']) {
            try {
              await Directory('$base/$d').create(recursive: true);
            } catch (_) {}
          }
        }
      }
      await Process.start(
        exe,
        const [],
        mode: ProcessStartMode.detached,
        environment: env.isEmpty ? null : env,
      );
    } catch (e) {
      lastStartError = '启动引擎失败：$e';
      return;
    }
    for (var i = 0; i < 80; i++) {
      await Future.delayed(const Duration(milliseconds: 150));
      if (await health()) {
        lastStartError = null;
        return;
      }
    }
    lastStartError = '引擎已启动但未响应，可能被系统限制';
  }

  /// Why the last startup attempt failed, for the error screen.
  String? lastStartError;

  /// Writable directory for engine data on Android.
  Future<String?> _androidDataDir() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return dir.path;
    } catch (_) {
      return null;
    }
  }

  /// Cached result of the Android native library lookup.
  static String? _androidLibDir;

  /// Asks the platform for nativeLibraryDir.
  ///
  /// Android installs the app's .so files under /data/app/<hash>/<pkg>-<n>/lib/
  /// <abi>, and the hash changes on every install, so the path cannot be
  /// hardcoded.
  Future<String?> _nativeLibraryDir() async {
    if (_androidLibDir != null) return _androidLibDir;
    try {
      const channel = MethodChannel('musicflow/native');
      final dir = await channel.invokeMethod<String>('nativeLibraryDir');
      if (dir != null && dir.isNotEmpty) _androidLibDir = dir;
      return _androidLibDir;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _defaultExecutable() async {
    // On Android the engine ships as a native library (lib*.so) because that is
    // the only directory from which the OS allows executing a bundled binary.
    if (Platform.isAndroid) {
      final dir = await _nativeLibraryDir();
      if (dir == null) return null;
      final path = '$dir/libmusicflow_engine.so';
      return File(path).existsSync() ? path : null;
    }
    final name = Platform.isWindows ? 'musicflow-engine.exe' : 'musicflow-engine';
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      '$exeDir${Platform.pathSeparator}$name',
      '$exeDir${Platform.pathSeparator}..${Platform.pathSeparator}$name',
      '${Directory.current.path}${Platform.pathSeparator}build${Platform.pathSeparator}$name',
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return null;
  }
}

class EngineException implements Exception {
  EngineException(this.message);
  final String message;
  @override
  String toString() => message;
}
