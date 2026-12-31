import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Update source. Only GitHub Releases is used: the release tag carries the
/// version and the assets carry the installers.
const updateRepo = 'wpluoluo/MusicFlow';
const updateApiUrl = 'https://api.github.com/repos/$updateRepo/releases/latest';
const kFallbackAppVersion = '1.0.10';

/// GitHub 加速镜像，统一按“前缀反代”使用：把完整 GitHub 地址直接拼在镜像地址
/// 后面，release 查询与安装包下载走同一条规则。
///
/// 直连 GitHub（尤其 api.github.com）经常握手超时或被重置，因此更新检查
/// 会同时请求直连与所有镜像、取最先成功的那个；安装包下载先用检查成功的那条
/// 线路，失败再依次换其它候选。镜像失效、限流或返回自己的网页只算这条线路
/// 失败，不影响其余候选。
const updateMirrorBases = <String>[
  'https://gh-proxy.com/',
  'https://ghfast.top/',
  'https://ghproxy.net/',
  'https://github.moeyy.xyz/',
  'https://gh-proxy.org/',
  'https://github.cnxiaobai.com/',
];

/// A GitHub URL with every route it can be reached through: the original
/// address first, then each mirror, with [prefer] moved to the front.
List<({String base, String url})> _routes(String githubUrl,
    {String prefer = ''}) {
  final bases = <String>['', ...updateMirrorBases];
  if (bases.remove(prefer)) bases.insert(0, prefer);
  return [
    for (final b in bases) (base: b, url: '$b$githubUrl'),
  ];
}

/// Picks which route failure to show when none of the candidates answered: a
/// real GitHub answer (404/403/HTTP error) explains the most, then a timeout,
/// then whatever the connections threw.
Object _pickFetchFailure(Object? direct, List<Object> failures) {
  if (direct is HttpException) return direct;
  for (final e in failures) {
    if (e is HttpException) return e;
  }
  if (direct is TimeoutException) return direct;
  for (final e in failures) {
    if (e is TimeoutException) return e;
  }
  for (final e in failures) {
    if (e is FormatException) return e;
  }
  return direct ?? failures.first;
}

/// A failed download's most useful explanation: an HTTP answer from a route
/// says more than a checksum mismatch, which in turn says more than a
/// timeout on whichever route happened to hang.
Object _pickDownloadFailure(List<Object> failures) {
  for (final e in failures) {
    if (e is HttpException) return e;
  }
  for (final e in failures) {
    if (e is FormatException) return e;
  }
  for (final e in failures) {
    if (e is TimeoutException) return e;
  }
  return failures.first;
}

enum UpdateTarget { android, windows, other }

enum UpdateStatus { idle, checking, upToDate, downloading, ready, failed }

class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.url,
    this.notes = '',
    this.size,
    this.sha256,
  });

  final String version;
  final String url;
  final String notes;
  final int? size;
  final String? sha256;
}

/// Extracts the numeric version from a tag such as `v1.2.0`.
String? normalizeVersion(String raw) {
  var s = raw.trim();
  if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
  final m = RegExp(r'^(\d+(?:\.\d+)*)').firstMatch(s);
  return m?.group(1);
}

/// Compares dotted numeric versions; missing segments count as zero.
int compareVersions(String a, String b) {
  List<int> parts(String v) {
    final clean = normalizeVersion(v) ?? '0';
    final out = clean.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    while (out.length < 3) {
      out.add(0);
    }
    return out;
  }

  final pa = parts(a);
  final pb = parts(b);
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x > y ? 1 : -1;
  }
  return 0;
}

/// Parses a GitHub `releases/latest` body for [target].
///
/// Returns null when the release has no asset this platform can install, so a
/// Windows-only or malformed release never surfaces as an update prompt.
UpdateInfo? parseGitHubRelease(Map<String, dynamic> json, UpdateTarget target) {
  final version = normalizeVersion((json['tag_name'] ?? '').toString());
  if (version == null) return null;
  final assets = json['assets'];
  if (assets is! List) return null;
  Map? chosen;
  Map? fallback;
  for (final a in assets) {
    if (a is! Map) continue;
    final name = (a['name'] ?? '').toString().toLowerCase();
    final url = (a['browser_download_url'] ?? '').toString();
    if (url.isEmpty) continue;
    final matches = (target == UpdateTarget.android && name.endsWith('.apk')) ||
        (target == UpdateTarget.windows && name.endsWith('.exe'));
    if (!matches) continue;
    // Prefer the canonical asset names when a release carries extras.
    if (name == 'musicflow.exe' || name == 'musicflow-android.apk') {
      chosen = a;
      break;
    }
    fallback ??= a;
  }
  final a = chosen ?? fallback;
  if (a == null) return null;
  String? sha;
  final digest = (a['digest'] ?? '').toString().trim().toLowerCase();
  if (digest.startsWith('sha256:')) {
    final hex = digest.substring('sha256:'.length);
    if (RegExp(r'^[0-9a-f]{64}$').hasMatch(hex)) sha = hex;
  }
  final size = a['size'] is num ? (a['size'] as num).toInt() : null;
  return UpdateInfo(
    version: version,
    url: (a['browser_download_url'] ?? '').toString(),
    notes: (json['body'] ?? '').toString().trim(),
    size: size,
    sha256: sha,
  );
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Checks GitHub Releases in the background, downloads a newer build into
/// local storage, and then exposes it for a one-tap install.
///
/// The prompt is only offered once the file is on disk, so updating works
/// offline afterwards and never waits on the network at click time.
class UpdateService extends ChangeNotifier {
  UpdateService({
    http.Client? client,
    String? currentVersion,
    UpdateTarget? target,
    Future<Directory> Function()? updatesDir,
    this.checkInterval = const Duration(hours: 6),
    this.firstCheckDelay = const Duration(seconds: 8),
    this.downloadStallTimeout = const Duration(seconds: 30),
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _target = target ?? _defaultTarget(),
        _forcedVersion = currentVersion,
        _updatesDir = updatesDir ?? _defaultUpdatesDir;

  static const _skipKey = 'skippedUpdateVersion';

  final http.Client _client;
  final bool _ownsClient;
  final UpdateTarget _target;
  final String? _forcedVersion;
  final Future<Directory> Function() _updatesDir;
  final Duration checkInterval;
  final Duration firstCheckDelay;

  /// How long a download may go without receiving any bytes before it is
  /// abandoned. The stream used to wait forever, so a connection that stalled
  /// mid-transfer left the UI on "正在下载" with a frozen percentage.
  final Duration downloadStallTimeout;

  UpdateStatus _status = UpdateStatus.idle;
  UpdateInfo? _info;
  String? _readyPath;
  String? _error;
  String? _skipped;
  String? _resolvedVersion;
  double _progress = 0;
  bool _checking = false;
  bool _disposed = false;
  Timer? _timer;
  Timer? _firstTimer;

  /// The route the last successful release check used: '' for direct GitHub,
  /// otherwise one of [updateMirrorBases]. The download starts there so a
  /// network that needed a mirror for the check does not stall on direct
  /// GitHub again.
  String _mirrorBase = '';

  UpdateStatus get status => _status;
  UpdateInfo? get info => _info;
  String? get readyPath => _readyPath;
  String? get error => _error;
  double get progress => _progress;
  UpdateTarget get target => _target;

  /// Version of the running app, or [kFallbackAppVersion] until detected.
  String get currentVersion => _resolvedVersion ?? _forcedVersion ?? kFallbackAppVersion;

  /// The prompt is only shown for a fully downloaded update the user has not
  /// chosen to skip.
  bool get showPrompt =>
      _status == UpdateStatus.ready &&
      _info != null &&
      _readyPath != null &&
      _info!.version != _skipped;

  /// Starts periodic checks. Safe to call once from app startup.
  Future<void> start() async {
    if (_target == UpdateTarget.other) return;
    await _loadSkipped();
    await _resolveVersion();
    await _scanCached();
    _firstTimer = Timer(firstCheckDelay, () {
      check();
    });
    _timer = Timer.periodic(checkInterval, (_) {
      check();
    });
  }

  /// Checks the latest GitHub release and downloads it when newer.
  ///
  /// [manual] surfaces "already up to date" and failures in the UI; automatic
  /// checks stay silent and retry on the next tick.
  Future<void> check({bool manual = false}) async {
    if (_target == UpdateTarget.other) return;
    if (_checking || _status == UpdateStatus.downloading) return;
    _checking = true;
    final current = await _resolveVersion();
    if (manual && !_disposed) {
      _status = UpdateStatus.checking;
      _error = null;
      _notify();
    }
    try {
      final raw = jsonDecode(await _fetchLatestJson());
      final release =
          raw is Map<String, dynamic> ? parseGitHubRelease(raw, _target) : null;
      if (release == null || compareVersions(release.version, current) <= 0) {
        if (manual) {
          _status = UpdateStatus.upToDate;
          _error = null;
          _notify();
        }
        return;
      }
      _info = release;
      _error = null;
      final cached = await _cachedFile(release.version);
      if (cached != null) {
        _readyPath = cached.path;
        _status = UpdateStatus.ready;
        _progress = 1;
        _notify();
        return;
      }
      await _download(release);
    } catch (e) {
      if (manual) {
        _status = UpdateStatus.failed;
        _error = _friendlyError(e);
        _notify();
      }
    } finally {
      _checking = false;
    }
  }

  /// Fetches the `releases/latest` body from the first route that answers.
  ///
  /// Direct GitHub and every mirror are asked at once: direct
  /// api.github.com is routinely blocked while a mirror answers in a second,
  /// and waiting on the direct attempt first (with its retry, 40 s at worst)
  /// left “正在检查更新” spinning long before a mirror was even tried.
  Future<String> _fetchLatestJson() async {
    final routes = _routes(updateApiUrl);
    final winner = Completer<String>();
    final failures = <String, Object>{};
    var settled = false;

    for (final route in routes) {
      unawaited(() async {
        try {
          final body = await _fetchLatestBody(route.url,
              direct: route.base.isEmpty, stopped: () => settled);
          if (settled) return;
          settled = true;
          _mirrorBase = route.base;
          winner.complete(body);
        } catch (e) {
          if (settled) return;
          failures[route.url] = e;
          if (failures.length == routes.length) {
            settled = true;
            winner.completeError(_pickFetchFailure(
                failures[updateApiUrl], failures.values.toList()));
          }
        }
      }());
    }
    return winner.future;
  }

  /// One route's try at the latest-release JSON. The direct route retries
  /// once when its connection drops (GitHub's handshake is regularly cut
  /// short: a measured first attempt died after 13 s and the next one
  /// answered in 2 s); a mirror gets a single try because a failing one is
  /// skipped for the others anyway. HTTP error answers are answers, not
  /// drops, and are not retried.
  Future<String> _fetchLatestBody(String url,
      {required bool direct, required bool Function() stopped}) async {
    Object? last;
    final attempts = direct ? 2 : 1;
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (stopped()) break;
      try {
        final req = http.Request('GET', Uri.parse(url));
        req.headers['Accept'] = 'application/vnd.github+json';
        req.headers['User-Agent'] = 'MusicFlow-Updater';
        // 10 seconds was routinely hit on a slow route and surfaced as a raw
        // TimeoutException in Settings.
        final resp =
            await _client.send(req).timeout(const Duration(seconds: 20));
        if (direct && resp.statusCode == 404) {
          throw const HttpException('GitHub 上还没有已发布的版本');
        }
        if (direct && resp.statusCode == 403) {
          throw const HttpException('GitHub 访问受限，请稍后再试');
        }
        if (resp.statusCode != 200) {
          throw HttpException(direct
              ? 'GitHub 返回 HTTP ${resp.statusCode}'
              : '更新镜像暂时不可用（HTTP ${resp.statusCode}）');
        }
        final body = await resp.stream
            .bytesToString()
            .timeout(const Duration(seconds: 20));
        // A mirror that cannot reach GitHub often answers 200 with its own
        // landing page; only a real release object counts as an answer, or
        // that page would win the race and fail the parse.
        final decoded = jsonDecode(body);
        if (decoded is! Map<String, dynamic> ||
            !decoded.containsKey('tag_name')) {
          throw const FormatException('更新服务返回的内容无法识别');
        }
        return body;
      } on HttpException {
        rethrow;
      } on TimeoutException catch (e) {
        last = e;
      } on http.ClientException catch (e) {
        last = e;
      } on FormatException catch (e) {
        last = e;
      } on IOException catch (e) {
        last = e;
      }
      if (attempt + 1 < attempts && !stopped()) {
        await Future<void>.delayed(const Duration(milliseconds: 700));
      }
    }
    throw last ?? TimeoutException('update check cancelled');
  }

  /// Turns the exceptions a failed check throws into a sentence a user can act
  /// on. The raw text ("TimeoutException after 0:00:10.000000: Future not
  /// completed") was shown verbatim in Settings.
  String _friendlyError(Object e) {
    if (e is HttpException) {
      return e.message.trim().isEmpty ? '请求失败' : e.message.trim();
    }
    if (e is TimeoutException) return '连接 GitHub 超时，请检查网络后重试';
    if (e is IOException || e is http.ClientException) {
      // SocketException, HandshakeException, TlsException and friends.
      return '无法连接 GitHub，请检查网络后重试';
    }
    var text = e.toString();
    const prefix = 'FormatException: ';
    if (text.startsWith(prefix)) text = text.substring(prefix.length);
    return text;
  }

  /// Hides the prompt for this version until a newer one is published.
  Future<void> dismiss() async {
    final v = _info?.version;
    if (v == null) return;
    _skipped = v;
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_skipKey, v);
    } catch (_) {}
  }

  /// Applies the downloaded update. Returns a message to show, or null when
  /// the system installer / update helper took over.
  Future<String?> install() async {
    final path = _readyPath;
    if (path == null) return '没有已下载的更新';
    if (_target == UpdateTarget.android) {
      try {
        final r = await const MethodChannel('musicflow/native')
            .invokeMethod<String>('installApk', {'path': path});
        if (r == 'started') return null;
        if (r == 'permission') {
          return '请在系统设置中允许本应用安装未知应用，然后再点一次更新';
        }
        if (r != null && r.startsWith('manual:')) {
          final name = r.substring('manual:'.length);
          return '系统安装会话已满，安装包已保存到「下载（Download）/MusicFlow」文件夹中的 $name，请用文件管理器打开它安装（也可重启手机后再点更新）';
        }
        if ((r ?? '').contains('Too many active sessions')) {
          return '系统安装会话已满，请重启手机后再试，或用浏览器下载安装包手动覆盖安装';
        }
        return '无法启动安装：${r ?? '未知错误'}';
      } catch (e) {
        return '无法启动安装：$e';
      }
    }
    if (_target == UpdateTarget.windows) {
      final launcher = Platform.environment['MUSICFLOW_LAUNCHER'];
      if (launcher == null || launcher.isEmpty) {
        return '请手动运行下载的新版本：$path';
      }
      try {
        // The helper waits for this process and the old launcher to exit,
        // swaps the executable, and starts the new one.
        await Process.start(path, ['--apply-update', launcher],
            mode: ProcessStartMode.detached);
        await Future.delayed(const Duration(milliseconds: 400));
        exit(0);
      } catch (e) {
        return '无法启动更新：$e';
      }
    }
    return '当前平台暂不支持自动更新';
  }

  Future<void> _download(UpdateInfo info) async {
    final dir = await _updatesDir();
    if (!await dir.exists()) await dir.create(recursive: true);
    final target = File('${dir.path}/${_cacheName(info.version)}');
    final part = File('${target.path}.part');
    _status = UpdateStatus.downloading;
    _progress = 0;
    _error = null;
    _notify();
    final failures = <Object>[];
    Object? localFailure;
    // Try the route the check succeeded on first, then every other candidate:
    // a route that is blocked, rate-limited, answers its own error page or
    // drops mid-transfer only costs its own attempt.
    for (final route in _routes(info.url, prefer: _mirrorBase)) {
      if (_progress != 0) {
        _progress = 0;
        _notify();
      }
      try {
        await _downloadFrom(route.url, part, info);
      } catch (e) {
        failures.add(e);
        try {
          if (await part.exists()) await part.delete();
        } catch (_) {}
        continue;
      }
      try {
        if (await target.exists()) await target.delete();
        await part.rename(target.path);
      } catch (e) {
        // The file arrived intact; moving it into place failed locally.
        // Retrying other mirrors would download the same bytes for nothing.
        localFailure = e;
        try {
          if (await part.exists()) await part.delete();
        } catch (_) {}
        break;
      }
      _readyPath = target.path;
      _info = info;
      _progress = 1;
      _status = UpdateStatus.ready;
      _notify();
      return;
    }
    if (localFailure != null) {
      _error = '无法保存更新文件，请检查磁盘空间或文件占用后重试';
    } else {
      final reason = _pickDownloadFailure(failures);
      _error = reason is TimeoutException
          ? '下载超时，请检查网络后重试'
          : _friendlyError(reason);
    }
    _status = UpdateStatus.failed;
    _notify();
  }

  /// Streams the asset from one route into [part] and verifies its size and
  /// digest. Throws on any failure so the caller can try the next route.
  Future<void> _downloadFrom(String url, File part, UpdateInfo info) async {
    IOSink? sink;
    try {
      final req = http.Request('GET', Uri.parse(url));
      req.headers['User-Agent'] = 'MusicFlow-Updater';
      final resp = await _client.send(req).timeout(const Duration(seconds: 30));
      if (resp.statusCode != 200) {
        throw HttpException('下载失败（HTTP ${resp.statusCode}）');
      }
      final total = (resp.contentLength != null && resp.contentLength! > 0)
          ? resp.contentLength!
          : (info.size ?? 0);
      _DigestSink? digestSink;
      ByteConversionSink? hasher;
      if (info.sha256 != null) {
        digestSink = _DigestSink();
        hasher = sha256.startChunkedConversion(digestSink);
      }
      var received = 0;
      sink = part.openWrite();
      await for (final chunk in resp.stream.timeout(downloadStallTimeout)) {
        sink.add(chunk);
        hasher?.add(chunk);
        received += chunk.length;
        if (total > 0) {
          final p = (received / total).clamp(0.0, 1.0);
          if ((p - _progress).abs() >= 0.02 || received == total) {
            _progress = p;
            _notify();
          }
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      hasher?.close();
      if (info.size != null && received != info.size) {
        throw const FormatException('下载的文件大小不符');
      }
      if (info.sha256 != null &&
          digestSink?.value?.toString().toLowerCase() != info.sha256) {
        throw const FormatException('下载的文件校验失败');
      }
    } finally {
      // Close the sink before the caller deletes the partial file: Windows
      // refuses to remove a file that still has an open handle, so the .part
      // file was left behind whenever the failure happened mid-stream.
      try {
        await sink?.close();
      } catch (_) {}
    }
  }

  Future<String> _resolveVersion() async {
    if (_resolvedVersion != null) return _resolvedVersion!;
    String? found = _forcedVersion;
    if (found == null && _target == UpdateTarget.android) {
      try {
        final m = await const MethodChannel('musicflow/native')
            .invokeMethod<Map>('appVersion');
        final v = m?['version']?.toString();
        if (v != null && normalizeVersion(v) != null) {
          found = normalizeVersion(v);
        }
      } catch (_) {}
    }
    if (found == null) {
      final env = Platform.environment['MUSICFLOW_APP_VERSION'];
      final v = env == null ? null : normalizeVersion(env);
      if (v != null) found = v;
    }
    _resolvedVersion = normalizeVersion(found ?? '') ?? kFallbackAppVersion;
    return _resolvedVersion!;
  }

  Future<void> _loadSkipped() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _skipped = prefs.getString(_skipKey);
    } catch (_) {}
  }

  /// Offers an already downloaded update even before the next network check.
  Future<void> _scanCached() async {
    try {
      final dir = await _updatesDir();
      if (!await dir.exists()) return;
      final ext = _target == UpdateTarget.android ? 'apk' : 'exe';
      final re = RegExp(r'^MusicFlow-(\d+(?:\.\d+)*)\.' + ext + r'$');
      final current = await _resolveVersion();
      File? best;
      String? bestVersion;
      await for (final e in dir.list()) {
        if (e is! File) continue;
        final m = re.firstMatch(e.path.split(Platform.pathSeparator).last);
        if (m == null) continue;
        final v = m.group(1)!;
        if (compareVersions(v, current) <= 0) {
          // Left over after that version was installed: reclaim the space.
          try {
            await e.delete();
          } catch (_) {}
          continue;
        }
        if (bestVersion == null || compareVersions(v, bestVersion) > 0) {
          best = e;
          bestVersion = v;
        }
      }
      if (best != null && bestVersion != null) {
        _info = UpdateInfo(version: bestVersion, url: '');
        _readyPath = best.path;
        _progress = 1;
        _status = UpdateStatus.ready;
        _notify();
      }
    } catch (_) {}
  }

  String _cacheName(String version) =>
      'MusicFlow-$version${_target == UpdateTarget.android ? '.apk' : '.exe'}';

  Future<File?> _cachedFile(String version) async {
    try {
      final dir = await _updatesDir();
      final f = File('${dir.path}/${_cacheName(version)}');
      if (await f.exists() && await f.length() > 0) return f;
    } catch (_) {}
    return null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _firstTimer?.cancel();
    if (_ownsClient) _client.close();
    super.dispose();
  }

  static UpdateTarget _defaultTarget() {
    if (Platform.isAndroid) return UpdateTarget.android;
    if (Platform.isWindows) return UpdateTarget.windows;
    return UpdateTarget.other;
  }

  static Future<Directory> _defaultUpdatesDir() async {
    if (Platform.isWindows) {
      final local = Platform.environment['LOCALAPPDATA'];
      if (local != null && local.isNotEmpty) {
        return Directory('$local${Platform.pathSeparator}MusicFlow${Platform.pathSeparator}updates');
      }
    }
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}${Platform.pathSeparator}updates');
  }
}

/// The update service, or null in widget tests that do not provide one.
UpdateService? maybeUpdateService(BuildContext context) {
  try {
    return Provider.of<UpdateService>(context);
  } catch (_) {
    return null;
  }
}
