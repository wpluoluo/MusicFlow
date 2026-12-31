import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;

import 'models.dart';
import 'engine_port.dart';

/// Talks to the local Go engine over loopback HTTP.
///
/// The same engine binary runs on phone and desktop, so search and discovery
/// behave identically everywhere and the UI never branches by platform.
class EngineClient {
  /// [port] defaults to whatever the launcher chose for this launch. Tests pass
  /// a dead port (1) so nothing real is reached.
  EngineClient({int? port}) : port = port ?? enginePort;

  /// Mutable because Android may have to move off a port held by an engine it
  /// cannot stop; see [ensureRunning].
  int port;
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

  Future<bool> health() async => await _healthInfo() != null;

  /// Parsed `/health` body, or null when nothing is listening.
  Future<Map<String, dynamic>?> _healthInfo() async {
    try {
      final r = await http.get(_uri('/health')).timeout(const Duration(seconds: 2));
      if (r.statusCode != 200) return null;
      final raw = jsonDecode(utf8.decode(r.bodyBytes));
      return raw is Map<String, dynamic> ? raw : <String, dynamic>{};
    } catch (_) {
      return null;
    }
  }

  /// Searches all platforms, or only [sources] when provided.
  ///
  /// [page] is 1-based. Page 1 is what the first search shows; later pages are
  /// fetched while the user scrolls, so the list stays instant without capping
  /// how far it can go.
  Future<SearchResult> search(String query,
      {Duration timeout = const Duration(seconds: 4),
      List<String>? sources,
      int page = 1}) async {
    final raw = await _get('/search', {
      'q': query,
      'timeout': '${timeout.inSeconds}s',
      if (sources != null && sources.isNotEmpty) 'sources': sources.join(','),
      if (page > 1) 'page': '$page',
    });
    return SearchResult.fromJson(
        raw is Map<String, dynamic> ? raw : <String, dynamic>{});
  }

  /// Searches the way [search] does, but yields a result every time another
  /// platform answers instead of waiting for the slowest one.
  ///
  /// The engine streams one JSON object per line; the first usually lands in a
  /// few hundred milliseconds while a lagging platform can take seconds to
  /// give up. Callers redraw from each snapshot, so rows appear progressively.
  ///
  /// A failure mid-stream ends the iteration without throwing: the snapshots
  /// already delivered are still worth showing, and the caller can tell a
  /// truncated stream from a complete one by whether it saw `hasMore`/final.
  Stream<SearchResult> searchStreamed(String query,
      {Duration timeout = const Duration(seconds: 4),
      List<String>? sources,
      int page = 1}) async* {
    final uri = _uri('/search/stream', {
      'q': query,
      'timeout': '${timeout.inSeconds}s',
      if (sources != null && sources.isNotEmpty) 'sources': sources.join(','),
      if (page > 1) 'page': '$page',
    });
    final client = http.Client();
    try {
      final req = http.Request('GET', uri);
      final resp = await client.send(req).timeout(_readTimeout);
      if (resp.statusCode != 200) {
        throw EngineException('请求失败 (HTTP ${resp.statusCode})');
      }
      final lines = resp.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      await for (final line in lines) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) continue;
        final raw = jsonDecode(trimmed);
        if (raw is Map<String, dynamic>) {
          yield SearchResult.fromJson(raw);
        }
      }
    } finally {
      client.close();
    }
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

  Future<List<Playlist>> searchAlbums(String query) async =>
      _asList(await _get('/albums/search', {'q': query}))
          .map((e) => Playlist.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<List<Artist>> searchArtists(String query) async =>
      _asList(await _get('/artists/search', {'q': query}))
          .map((e) => Artist.fromJson(e as Map<String, dynamic>))
          .toList();

  /// Loads an artist's songs on one platform. [name] is only used by platforms
  /// that cannot look songs up by artist id.
  Future<List<Song>> artistSongs(String source, String id, {String name = ''}) async =>
      _asList(await _get('/artist/songs', {
        'source': source,
        'id': id,
        if (name.isNotEmpty) 'name': name,
      }))
          .map((e) => Song.fromJson(e as Map<String, dynamic>))
          .toList();

  /// Loads tracks for a playlist, or for a chart / album when one of those is
  /// set — they are different endpoints on every platform.
  Future<List<Song>> playlistSongs(String source, String id,
          {bool isChart = false, bool isAlbum = false}) async =>
      _asList(await _get('/playlist/songs', {
        'source': source,
        'id': id,
        if (isChart) 'kind': 'chart',
        if (isAlbum) 'kind': 'album',
      }))
          .map((e) => Song.fromJson(e as Map<String, dynamic>))
          .toList();

  /// Loads the tracks of an album.
  Future<List<Song>> albumSongs(String source, String id) =>
      playlistSongs(source, id, isAlbum: true);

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
    final r = await clearCacheDetailed();
    return r['ok'] == true;
  }

  /// Clears engine caches and returns `{ok, freedBytes, bytes}` when available.
  Future<Map<String, dynamic>> clearCacheDetailed() async {
    try {
      final r = await _post('/cache/clear', <String, dynamic>{});
      if (r is Map) return r.cast<String, dynamic>();
      return {'ok': false};
    } catch (e) {
      return {'ok': false, 'error': '$e'};
    }
  }

  Future<Map<String, dynamic>> cacheStats() async {
    final raw = await _get('/cache/stats');
    return raw is Map<String, dynamic> ? raw : <String, dynamic>{};
  }

  /// Loopback HTTP URL that streams a downloaded audio file (supports Range).
  String localStreamUrl(String path) =>
      _uri('/local/stream', {'path': path}).toString();

  Future<String> localLyric(String path) async {
    try {
      final raw = await _get('/local/lyric', {'path': path});
      if (raw is Map && raw['lyric'] is String) return raw['lyric'] as String;
    } catch (_) {}
    return '';
  }

  Future<Map<String, dynamic>> engineSettings() async {
    final raw = await _get('/settings');
    return raw is Map<String, dynamic> ? raw : <String, dynamic>{};
  }

  // ---- fnOS WebDAV playlist/liked sync ----

  /// Reads persisted sync settings (never includes the password).
  Future<Map<String, dynamic>> syncConfig() async {
    return _syncRequest('GET', '/sync/config', null,
        const Duration(seconds: 15));
  }

  /// Logs in with only account and password; the server address comes from the
  /// engine's saved configuration (built-in default on first login).
  Future<Map<String, dynamic>> loginSync({
    required String username,
    required String password,
  }) {
    return _syncRequest('POST', '/sync/login', {
      'username': username,
      'password': password,
    }, const Duration(seconds: 75));
  }

  /// Edits saved sync settings. Omitted fields stay unchanged; an empty
  /// [password] keeps the saved password.
  Future<Map<String, dynamic>> saveSyncConfig({
    String? url,
    String? folder,
    String? username,
    String? password,
    bool? autoSync,
  }) {
    return _syncRequest('POST', '/sync/config', {
      if (url != null) 'url': url,
      if (folder != null) 'folder': folder,
      if (username != null) 'username': username,
      if (password != null && password.isNotEmpty) 'password': password,
      if (autoSync != null) 'autoSync': autoSync,
    }, const Duration(seconds: 75));
  }

  /// Live sync progress: `{running, stage, startedAt, doneSeq, lastResult, history}`.
  Future<Map<String, dynamic>> syncStatus() {
    return _syncRequest('GET', '/sync/status', null, const Duration(seconds: 8));
  }

  /// Most recent sync runs (newest first, up to 10 entries).
  Future<List<Map<String, dynamic>>> syncHistory() async {
    final r = await _syncRequest('GET', '/sync/history', null,
        const Duration(seconds: 10));
    final list = r['history'];
    if (list is! List) return const [];
    return list.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  /// Runs a bidirectional sync right now.
  ///
  /// The engine serialises concurrent runs instead of rejecting manual syncs.
  /// The HTTP wait is generous (300s) and if it still times out we poll
  /// `/sync/status` so a sync that actually succeeded in the background is never
  /// reported as a false failure to the user.
  Future<Map<String, dynamic>> runSync() async {
    final startedMs = DateTime.now().millisecondsSinceEpoch;
    int? baseSeq;
    try {
      final st = await syncStatus();
      baseSeq = (st['doneSeq'] as num?)?.toInt();
    } catch (_) {}

    Future<Map<String, dynamic>> postRun() => _syncRequest(
        'POST', '/sync/run', const {}, const Duration(seconds: 300));

    try {
      final res = await postRun();
      final msg = (res['error'] ?? res['message'] ?? '').toString();
      if (res['ok'] != true && _looksBusy(msg)) {
        final settled = await _pollSyncSettled(
          sinceMs: startedMs,
          baseSeq: baseSeq,
          maxWait: const Duration(seconds: 90),
        );
        if (settled != null) return settled;
        return postRun();
      }
      return res;
    } on TimeoutException {
      final settled = await _pollSyncSettled(
        sinceMs: startedMs,
        baseSeq: baseSeq,
        maxWait: const Duration(seconds: 120),
      );
      if (settled != null) return settled;
      return {
        'ok': false,
        'timeout': true,
        'error': '同步请求等待超时，后台可能仍在传输，请稍后在同步记录中确认结果',
      };
    }
  }

  static bool _looksBusy(String msg) =>
      msg.contains('正在同步中') || msg.toLowerCase().contains('already running');

  Future<Map<String, dynamic>?> _pollSyncSettled({
    required int sinceMs,
    required int? baseSeq,
    required Duration maxWait,
  }) async {
    final deadline = DateTime.now().add(maxWait);
    bool sawRunning = false;
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(seconds: 2));
      Map<String, dynamic>? st;
      try {
        st = await syncStatus();
      } catch (_) {
        continue;
      }
      final running = st['running'] == true || st['syncing'] == true;
      if (running) {
        sawRunning = true;
        continue;
      }
      final seq = (st['doneSeq'] as num?)?.toInt();
      final lrRaw = st['lastResult'];
      final lr = lrRaw is Map ? lrRaw.cast<String, dynamic>() : null;
      final endedAt = lr == null ? 0 : ((lr['endedAt'] as num?)?.toInt() ?? 0);
      final seqAdvanced = seq != null && (baseSeq == null || seq != baseSeq);
      if (lr != null && (endedAt >= sinceMs - 10000 || (sawRunning && seqAdvanced))) {
        return {
          ...lr,
          if (st['history'] != null) 'history': st['history'],
        };
      }
      if (!sawRunning && seqAdvanced && lr != null) {
        return {
          ...lr,
          if (st['history'] != null) 'history': st['history'],
        };
      }
      if (!sawRunning && baseSeq != null && seq == null) {
        // Old engine without doneSeq: fall back once to a real run.
        break;
      }
    }
    return null;
  }

  /// Clears saved account and password on this device.
  Future<Map<String, dynamic>> logoutSync() {
    return _syncRequest(
        'POST', '/sync/logout', const {}, const Duration(seconds: 25));
  }

  Future<Map<String, dynamic>> _syncRequest(String method, String path,
      Map<String, dynamic>? body, Duration timeout) async {
    final uri = _uri(path);
    final http.Response r;
    if (method == 'GET') {
      r = await http.get(uri).timeout(timeout);
    } else {
      r = await http
          .post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(body ?? const {}),
          )
          .timeout(timeout);
    }
    if (r.statusCode != 200) {
      throw EngineException('请求失败 (HTTP ${r.statusCode})');
    }
    final raw = jsonDecode(utf8.decode(r.bodyBytes));
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return raw.cast<String, dynamic>();
    return <String, dynamic>{'ok': false, 'error': '同步服务返回格式异常'};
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
    throw EngineException(lastError?.toString() ?? '没有找到可播放的音源');
  }

  Future<Resolved> resolve(Song song) async {
    final r = await http
        .post(_uri('/resolve'),
            headers: {'Content-Type': 'application/json'}, body: jsonEncode(song.toJson()))
        .timeout(_readTimeout);
    if (r.statusCode != 200) {
      throw EngineException(_resolveFailure(utf8.decode(r.bodyBytes)));
    }
    return Resolved.fromJson(jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>);
  }

  /// Starts the bundled engine when nothing is listening yet.
  ///
  /// On Android there is no launcher process to reap an engine left behind by
  /// an earlier install: it keeps the old port and the old code, and adopting
  /// it made the new UI run against stale search code. The health identity now
  /// says which file that engine came from; a different path (or no identity
  /// fields at all) means an old engine, so it is stopped before starting the
  /// bundled one. If it cannot be stopped the app moves to a free port rather
  /// than silently talking to the old process.
  Future<void> ensureRunning({String? executablePath}) async {
    final exe = executablePath ?? await _defaultExecutable();
    final info = await _healthInfo();
    if (info != null) {
      final stale = Platform.isAndroid && !isCurrentEngineInfo(info, exe);
      if (!stale) return;
      await _stopStaleEngine(info);
      if (!await _waitPortFree()) {
        final free = await _freePort();
        if (free != null) {
          port = free;
          overrideEnginePort(free);
        }
      }
    }
    if (exe == null) {
      lastStartError = '找不到引擎文件';
      return;
    }
    try {
      // On Android the engine has no usable home directory: os.UserHomeDir
      // fails and the only fallback is the read-only native library folder,
      // where every save would be rejected. Point it at app storage explicitly.
      final env = <String, String>{'MUSICFLOW_PORT': '$port'};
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
        environment: env,
      );
    } catch (e) {
      lastStartError = '启动引擎失败：$e';
      return;
    }
    for (var i = 0; i < 80; i++) {
      await Future.delayed(const Duration(milliseconds: 150));
      final info = await _healthInfo();
      if (info != null && (!Platform.isAndroid || isCurrentEngineInfo(info, exe))) {
        lastStartError = null;
        return;
      }
    }
    lastStartError = '引擎已启动但未响应，可能被系统限制';
  }

  /// Stops the engine [info] describes. Older builds do not report a pid, so
  /// the Android side also scans for any process of ours running the engine
  /// library.
  Future<void> _stopStaleEngine(Map<String, dynamic> info) async {
    final reportedPid = info['pid'];
    if (reportedPid is int && reportedPid > 0 && reportedPid != pid) {
      try {
        Process.killPid(reportedPid, ProcessSignal.sigkill);
      } catch (_) {}
    }
    if (Platform.isAndroid) {
      try {
        await const MethodChannel('musicflow/native').invokeMethod<int>('killEngines');
      } catch (_) {}
    }
  }

  /// Waits until nothing answers on our port any more.
  Future<bool> _waitPortFree() async {
    for (var i = 0; i < 20; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
      if (await _healthInfo() == null) return true;
    }
    return false;
  }

  /// Asks the OS for a free loopback port.
  Future<int?> _freePort() async {
    try {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final p = s.port;
      await s.close();
      return p;
    } catch (_) {
      return null;
    }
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

/// Turns an engine `/resolve` error body into something a listener can read.
///
/// The engine answers with its sentinel `no playable source` when no platform
/// produced a verified stream, and with a plain-text error otherwise. Both
/// used to be pasted behind "无法播放: " here and then prefixed again by the
/// player, so the bar read "这首歌暂时无法播放：无法播放: no playable source".
String _resolveFailure(String body) {
  final text = body.trim();
  if (text.isEmpty || text == 'no playable source') {
    return '没有找到可播放的音源';
  }
  return text;
}

/// Whether a `/health` body describes the engine at [exe].
///
/// Android reinstalls place the native library under a new `/data/app/...`
/// directory, so an engine answering from any other path is a build left
/// behind by an earlier install and still running the old code. A body with no
/// `app` field predates the identity fields altogether and is stale too.
bool isCurrentEngineInfo(Map<String, dynamic> info, String? exe) {
  if (info['app'] != 'musicflow-engine') return false;
  if (exe == null || exe.isEmpty) return true;
  return info['exe']?.toString() == exe;
}
