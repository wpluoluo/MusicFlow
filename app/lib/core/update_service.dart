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
const kFallbackAppVersion = '1.0.2';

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

  /// Fetches the `releases/latest` body, retrying once when the connection is
  /// dropped mid-flight.
  ///
  /// GitHub's handshake is regularly cut short from some networks: a measured
  /// first attempt died after 13 s and the next one answered in 2 s. One
  /// retry turns that from a failed check into a short wait. HTTP error
  /// answers (403/404/5xx) are answers, not drops, and are not retried.
  Future<String> _fetchLatestJson() async {
    Object? last;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final req = http.Request('GET', Uri.parse(updateApiUrl));
        req.headers['Accept'] = 'application/vnd.github+json';
        req.headers['User-Agent'] = 'MusicFlow-Updater';
        // 10 seconds was routinely hit on a slow route and surfaced as a raw
        // TimeoutException in Settings.
        final resp =
            await _client.send(req).timeout(const Duration(seconds: 20));
        if (resp.statusCode == 404) {
          throw const HttpException('GitHub 上还没有已发布的版本');
        }
        if (resp.statusCode == 403) {
          throw const HttpException('GitHub 访问受限，请稍后再试');
        }
        if (resp.statusCode != 200) {
          throw HttpException('GitHub 返回 HTTP ${resp.statusCode}');
        }
        return await resp.stream
            .bytesToString()
            .timeout(const Duration(seconds: 20));
      } on HttpException {
        rethrow;
      } on TimeoutException catch (e) {
        last = e;
      } on http.ClientException catch (e) {
        last = e;
      } on IOException catch (e) {
        last = e;
      }
      if (attempt == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 700));
      }
    }
    throw last!;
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
    IOSink? sink;
    try {
      final req = http.Request('GET', Uri.parse(info.url));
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
      if (await target.exists()) await target.delete();
      await part.rename(target.path);
      _readyPath = target.path;
      _info = info;
      _progress = 1;
      _status = UpdateStatus.ready;
      _notify();
    } catch (e) {
      // Close the sink before deleting: Windows refuses to remove a file that
      // still has an open handle, so the .part file was left behind whenever
      // the failure happened mid-stream.
      try {
        await sink?.close();
      } catch (_) {}
      sink = null;
      _error = e is TimeoutException ? '下载超时，请检查网络后重试' : _friendlyError(e);
      _status = UpdateStatus.failed;
      _notify();
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
    } finally {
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
