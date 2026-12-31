import 'dart:async';

import 'package:flutter/foundation.dart';

import 'engine_client.dart';
import 'library_store.dart';

/// Coordinates automatic cloud sync without any manual sync buttons:
///
/// - [syncOnOpen]: runs once per app launch (memoised so bootstrap and the
///   settings summary card never trigger a second open sync).
/// - [runAutoSync]: single-flight automatic run (login, foreground return,
///   banner retry / tests). Concurrent callers share the same in-flight run
///   instead of queueing extra full syncs on the engine lock.
/// - [syncOnExit]: bounded-time automatic sync when quitting (desktop window
///   close) or going to background (mobile). Never blocks quitting for more
///   than [maxWait]; never starts a duplicate when a sync is already running.
/// - [syncOnForeground]: throttled refresh when returning to foreground.
///
/// Only runs when logged in and the user's `autoSync` switch is enabled.
/// Creates NO Timer in constructor/attach; all work is event-driven Futures.
class CloudSyncCoordinator extends ChangeNotifier {
  CloudSyncCoordinator._();

  static final CloudSyncCoordinator instance = CloudSyncCoordinator._();

  factory CloudSyncCoordinator.forTest(
          {EngineClient? engine, LibraryStore? library}) =>
      CloudSyncCoordinator._()
        .._engine = engine
        .._library = library;

  EngineClient? _engine;
  LibraryStore? _library;
  bool _disposed = false;

  Future<Map<String, dynamic>?>? _openFuture;
  Future<Map<String, dynamic>?>? _autoFuture;
  Future<void>? _exitFuture;

  int _lastAutoAttemptMs = 0;
  int _lastExitAttemptMs = 0;

  /// Optional clock override for deterministic tests.
  int Function()? nowMsForTest;

  int _nowMs() => nowMsForTest?.call() ?? DateTime.now().millisecondsSinceEpoch;

  Map<String, dynamic>? _lastResult;
  int resultVersion = 0;

  bool get autoRunning => _autoFuture != null;
  bool get exitRunning => _exitFuture != null;
  bool get isSyncing => autoRunning || exitRunning;
  Map<String, dynamic>? get lastResult => _lastResult;

  @visibleForTesting
  int get lastAutoAttemptMs => _lastAutoAttemptMs;

  @visibleForTesting
  int get lastExitAttemptMs => _lastExitAttemptMs;

  static const Duration minExitGap = Duration(seconds: 20);
  static const Duration minSinceLastRunOnExit = Duration(seconds: 15);
  static const Duration foregroundMinGap = Duration(minutes: 3);

  void attach({required EngineClient engine, LibraryStore? library}) {
    _engine = engine;
    if (library != null) _library = library;
  }

  /// Marks open sync as already satisfied for this launch (e.g. the mandatory
  /// post-login sync just ran) so opening Settings later won't run another one.
  void markOpenSyncDone() {
    _openFuture ??= Future<Map<String, dynamic>?>.value(null);
  }

  /// Call when another component already completed a sync just now.
  void noteExternalSyncCompleted() {
    _lastAutoAttemptMs = _nowMs();
  }

  Future<Map<String, dynamic>?> syncOnOpen() {
    if (_disposed) return Future.value(null);
    final existing = _openFuture;
    if (existing != null) return existing;
    final f = runAutoSync(refreshLibrary: true);
    _openFuture = f;
    return f;
  }

  Future<Map<String, dynamic>?> syncOnForeground() {
    if (_disposed || _engine == null) return Future.value(null);
    final now = _nowMs();
    if (_lastAutoAttemptMs != 0 &&
        now - _lastAutoAttemptMs < foregroundMinGap.inMilliseconds) {
      return Future.value(null);
    }
    return runAutoSync(refreshLibrary: true);
  }

  Future<Map<String, dynamic>?> runAutoSync({
    bool refreshLibrary = true,
    Duration timeout = const Duration(seconds: 60),
  }) {
    if (_disposed || _engine == null) return Future.value(null);
    final running = _autoFuture;
    if (running != null) return running;

    final f = _runBody(refreshLibrary: refreshLibrary, timeout: timeout);
    _autoFuture = f;
    unawaited(f.then((r) {
      if (identical(_autoFuture, f)) {
        _autoFuture = null;
        if (r != null) {
          _lastResult = r;
          resultVersion++;
        }
        _emit();
      }
    }));
    _emit();
    return f;
  }

  Future<Map<String, dynamic>?> _runBody({
    required bool refreshLibrary,
    required Duration timeout,
  }) async {
    final engine = _engine;
    if (engine == null || !await _eligible()) return null;
    final lib = _library;
    _lastAutoAttemptMs = _nowMs();
    try {
      final r = await engine.runSync().timeout(timeout);
      if (r['ok'] == true && refreshLibrary && lib != null) {
        try {
          await lib.refresh(silent: true);
        } catch (_) {}
      }
      return r;
    } catch (_) {
      return null;
    }
  }

  Future<void> syncOnExit({
    Duration maxWait = const Duration(seconds: 8),
    bool force = false,
  }) {
    if (_disposed || _engine == null) return Future<void>.value();
    final existing = _exitFuture;
    if (existing != null) return existing;

    final now = _nowMs();
    if (!force) {
      if (_lastExitAttemptMs != 0 &&
          now - _lastExitAttemptMs < minExitGap.inMilliseconds) {
        return Future<void>.value();
      }
      if (_lastAutoAttemptMs != 0 &&
          now - _lastAutoAttemptMs < minSinceLastRunOnExit.inMilliseconds) {
        return Future<void>.value();
      }
    }
    _lastExitAttemptMs = now;

    // Hard overall cap: even if syncConfig / status / runSync hang, callers
    // waiting on exit never block past [maxWait].
    final f = _exitBody(maxWait)
        .timeout(maxWait, onTimeout: () {})
        .catchError((_) {});
    _exitFuture = f;
    unawaited(f.whenComplete(() {
      if (identical(_exitFuture, f)) {
        _exitFuture = null;
        _emit();
      }
    }));
    _emit();
    return f;
  }

  Future<void> _exitBody(Duration maxWait) async {
    try {
      if (!await _eligible()) return;
      // If our own sync is already running, wait briefly for it instead of
      // queueing a redundant full sync behind the engine lock.
      final inFlight = _autoFuture;
      if (inFlight != null) {
        try {
          await inFlight.timeout(maxWait);
        } catch (_) {}
        return;
      }
      // Backend's own 3-minute timer may already be syncing: do not pile on.
      if (await _engineAlreadySyncing()) return;
      await runAutoSync(refreshLibrary: false, timeout: maxWait);
    } catch (_) {}
  }

  Future<bool> _eligible() async {
    final engine = _engine;
    if (engine == null || _disposed) return false;
    try {
      final cfg =
          await engine.syncConfig().timeout(const Duration(seconds: 3));
      if (cfg['loggedIn'] != true) return false;
      return cfg['autoSync'] != false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _engineAlreadySyncing() async {
    final engine = _engine;
    if (engine == null) return false;
    try {
      final st = await engine.syncStatus().timeout(const Duration(seconds: 2));
      return st['running'] == true || st['syncing'] == true;
    } catch (_) {
      return false;
    }
  }

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  void resetForTest() {
    // Never leave a live Future memoised across tests; in-flight runs still
    // complete harmlessly against their own captured instance/fakes.
    _openFuture = null;
    _autoFuture = null;
    _exitFuture = null;
    _lastAutoAttemptMs = 0;
    _lastExitAttemptMs = 0;
    _lastResult = null;
    resultVersion = 0;
    nowMsForTest = null;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
