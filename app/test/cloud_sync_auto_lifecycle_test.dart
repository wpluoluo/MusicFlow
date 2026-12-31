import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:musicflow_app/core/cloud_sync_coordinator.dart';
import 'package:musicflow_app/core/desktop_nav.dart';
import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/core/theme_store.dart';
import 'package:musicflow_app/ui/screens/cloud_sync_detail_screen.dart';
import 'package:musicflow_app/ui/themes.dart';
import 'package:musicflow_app/ui/widgets/cloud_sync_bootstrap.dart';
import 'package:musicflow_app/ui/widgets/fnos_sync_section.dart';

class _LifecycleFakeEngine extends EngineClient {
  _LifecycleFakeEngine() : super(port: 1);

  bool loggedIn = true;
  bool autoSync = true;
  bool engineRunning = false;
  bool hangConfig = false;
  int doneSeq = 10;
  Map<String, dynamic>? lastResult;
  Map<String, dynamic> nextSyncResult = const {
    'ok': true,
    'uploaded': false,
    'playlists': 3,
    'liked': 5,
  };
  Completer<Map<String, dynamic>>? runSyncCompleter;
  int runSyncCalls = 0;
  int libraryCalls = 0;

  Map<String, dynamic> get _cfg => {
        'ok': true,
        'loggedIn': loggedIn,
        'username': 'alice',
        'autoSync': autoSync,
        'lastError': '',
        'lastSyncAt': 1766000000000,
        'folder': 'MusicFlow',
      };

  @override
  Future<Map<String, dynamic>> syncConfig() async {
    if (hangConfig) return Completer<Map<String, dynamic>>().future;
    return Map<String, dynamic>.from(_cfg);
  }

  @override
  Future<Map<String, dynamic>> syncStatus() async => {
        'running': engineRunning,
        'syncing': engineRunning,
        'stage': engineRunning ? '正在合并歌单' : '',
        'doneSeq': doneSeq,
        if (lastResult != null) 'lastResult': lastResult,
        'history': const [],
      };

  @override
  Future<Map<String, dynamic>> runSync() async {
    runSyncCalls++;
    final pending = runSyncCompleter;
    if (pending != null) return pending.future;
    doneSeq++;
    lastResult = Map<String, dynamic>.from(nextSyncResult);
    return Map<String, dynamic>.from(lastResult!);
  }

  @override
  Future<Map<String, dynamic>> library() async {
    libraryCalls++;
    return {
      'playlists': [],
      'liked': [],
      'recent': [],
    };
  }

  @override
  Future<Map<String, dynamic>> engineSettings() async => {
        'downloadDir': '/tmp/downloads',
        'libraryPath': '/tmp/library.json',
      };
}

Widget _wrap(EngineClient engine, LibraryStore store, Widget home) {
  return MultiProvider(
    providers: [
      Provider<EngineClient>.value(value: engine),
      ChangeNotifierProvider<LibraryStore>.value(value: store),
      ChangeNotifierProvider<ThemeStore>(create: (_) => ThemeStore()),
      ChangeNotifierProvider<SettingsStore>(create: (_) => SettingsStore()),
      ChangeNotifierProvider<DesktopNav>(create: (_) => DesktopNav()),
      ChangeNotifierProvider<PlayerController>(
          create: (_) => PlayerController(engine)),
    ],
    child: MaterialApp(
      theme: buildThemeFromPalette(paletteById('midnight')),
      home: home,
    ),
  );
}

Future<void> _pumpSteps(WidgetTester tester, [int n = 20]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CloudSyncSession.resetForTest();
  });

  group('CloudSyncCoordinator lifecycle', () {
    test('open sync is memoised and shared across concurrent callers', () async {
      final engine = _LifecycleFakeEngine();
      final lib = LibraryStore(engine);
      final coord = CloudSyncCoordinator.forTest(engine: engine, library: lib);
      var now = 1000000;
      coord.nowMsForTest = () => now;

      await Future.wait<void>([
        coord.syncOnOpen().then((_) {}),
        coord.syncOnOpen().then((_) {}),
      ]);
      await coord.syncOnOpen();
      expect(engine.runSyncCalls, 1);
      expect(engine.libraryCalls, 1);
    });

    test('markOpenSyncDone prevents a later open sync', () async {
      final engine = _LifecycleFakeEngine();
      final coord = CloudSyncCoordinator.forTest(engine: engine);
      coord.markOpenSyncDone();
      await coord.syncOnOpen();
      expect(engine.runSyncCalls, 0);
    });

    test('autoSync off or logged out skips open, exit and foreground', () async {
      final engine = _LifecycleFakeEngine()..autoSync = false;
      final coord = CloudSyncCoordinator.forTest(engine: engine);
      await coord.syncOnOpen();
      await coord.syncOnExit(maxWait: const Duration(seconds: 1), force: true);
      await coord.syncOnForeground();
      expect(engine.runSyncCalls, 0);

      engine
        ..autoSync = true
        ..loggedIn = false;
      coord.resetForTest();
      await coord.syncOnOpen();
      await coord.syncOnExit(maxWait: const Duration(seconds: 1), force: true);
      expect(engine.runSyncCalls, 0);
    });

    test('exit sync runs and throttles immediate repeats by clock', () async {
      final engine = _LifecycleFakeEngine();
      final coord = CloudSyncCoordinator.forTest(engine: engine);
      var now = 2000000;
      coord.nowMsForTest = () => now;

      await coord.syncOnExit(maxWait: const Duration(seconds: 1));
      expect(engine.runSyncCalls, 1);

      now += 1000;
      await coord.syncOnExit(maxWait: const Duration(seconds: 1));
      expect(engine.runSyncCalls, 1);

      now += 21000;
      await coord.syncOnExit(maxWait: const Duration(seconds: 1));
      expect(engine.runSyncCalls, 2);
    });

    test('exit skips when auto sync ran very recently (15s rule)', () async {
      final engine = _LifecycleFakeEngine();
      final coord = CloudSyncCoordinator.forTest(engine: engine);
      var now = 3000000;
      coord.nowMsForTest = () => now;

      await coord.runAutoSync();
      expect(engine.runSyncCalls, 1);
      now += 10000; // 10s after last auto attempt
      await coord.syncOnExit(maxWait: const Duration(seconds: 1));
      expect(engine.runSyncCalls, 1);

      now += 25000; // beyond both throttles
      await coord.syncOnExit(maxWait: const Duration(seconds: 1));
      expect(engine.runSyncCalls, 2);
    });

    test('exit joins in-flight auto sync without starting a second run', () async {
      final engine = _LifecycleFakeEngine();
      final completer = Completer<Map<String, dynamic>>();
      engine.runSyncCompleter = completer;
      final coord = CloudSyncCoordinator.forTest(engine: engine);

      final autoF = coord.runAutoSync();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(engine.runSyncCalls, 1);

      final exitF = coord.syncOnExit(
          maxWait: const Duration(milliseconds: 400), force: true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(engine.runSyncCalls, 1, reason: 'must not queue a second runSync');

      completer.complete({'ok': true, 'uploaded': false});
      await Future.wait<void>([autoF.then((_) {}), exitF]);
      expect(engine.runSyncCalls, 1);
    });

    test('exit skips when engine reports a sync already running', () async {
      final engine = _LifecycleFakeEngine()..engineRunning = true;
      final coord = CloudSyncCoordinator.forTest(engine: engine);
      await coord.syncOnExit(maxWait: const Duration(seconds: 1), force: true);
      expect(engine.runSyncCalls, 0);
    });

    test('exit returns within maxWait even when runSync hangs forever', () async {
      final engine = _LifecycleFakeEngine()
        ..runSyncCompleter = Completer<Map<String, dynamic>>();
      final coord = CloudSyncCoordinator.forTest(engine: engine);
      final sw = Stopwatch()..start();
      await coord.syncOnExit(
          maxWait: const Duration(milliseconds: 150), force: true);
      sw.stop();
      expect(engine.runSyncCalls, 1);
      expect(sw.elapsedMilliseconds, lessThan(1200));
    });

    test('exit hard cap covers hanging syncConfig as well', () async {
      final engine = _LifecycleFakeEngine()..hangConfig = true;
      final coord = CloudSyncCoordinator.forTest(engine: engine);
      final sw = Stopwatch()..start();
      await coord.syncOnExit(
          maxWait: const Duration(milliseconds: 150), force: true);
      sw.stop();
      expect(engine.runSyncCalls, 0);
      expect(sw.elapsedMilliseconds, lessThan(1200));
    });

    test('foreground sync throttled within 3 minutes of last attempt', () async {
      final engine = _LifecycleFakeEngine();
      final coord = CloudSyncCoordinator.forTest(engine: engine);
      var now = 5000000;
      coord.nowMsForTest = () => now;

      await coord.syncOnForeground();
      expect(engine.runSyncCalls, 1);
      now += const Duration(seconds: 60).inMilliseconds;
      await coord.syncOnForeground();
      expect(engine.runSyncCalls, 1);
      now += const Duration(minutes: 3).inMilliseconds;
      await coord.syncOnForeground();
      expect(engine.runSyncCalls, 2);
    });
  });

  testWidgets('启动 Bootstrap 与设置卡片同时挂载也只跑一次打开同步，且无手动按钮',
      (tester) async {
    final engine = _LifecycleFakeEngine();
    final store = LibraryStore(engine);
    await tester.pumpWidget(_wrap(
      engine,
      store,
      const CloudSyncBootstrap(
        initialDelay: Duration.zero,
        child: Scaffold(body: FnosSyncSection()),
      ),
    ));
    await _pumpSteps(tester, 30);

    expect(engine.runSyncCalls, 1);
    expect(engine.libraryCalls, greaterThan(0));
    expect(find.byKey(const Key('sync_now_button')), findsNothing);
    expect(find.text('立即同步'), findsNothing);
    expect(find.text('打开、退出与每 3 分钟自动同步'), findsOneWidget);
    expect(find.byKey(const Key('sync_logout_button')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpSteps(tester, 4);
  });

  testWidgets('详情页无手动按钮且能通过状态轮询展示后端定时同步的结果', (tester) async {
    tester.view.physicalSize = const Size(1280, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _LifecycleFakeEngine()..doneSeq = 10;
    final store = LibraryStore(engine);
    await tester.pumpWidget(_wrap(engine, store, const CloudSyncDetailScreen()));
    await _pumpSteps(tester, 30);

    expect(find.byKey(const Key('detail_sync_now_button')), findsNothing);
    expect(find.text('立即同步'), findsNothing);
    expect(find.byKey(const Key('sync_result_banner')), findsNothing);

    // Let the first 2s poll establish the baseline doneSeq.
    await tester.pump(const Duration(seconds: 2));
    await _pumpSteps(tester, 4);

    // Simulate the backend 3-minute timer finishing a sync on its own.
    engine.doneSeq = 11;
    engine.lastResult = {
      'ok': true,
      'uploaded': true,
      'addedTracks': 2,
      'playlists': 4,
      'liked': 6,
    };
    await tester.pump(const Duration(seconds: 2));
    await _pumpSteps(tester, 20);

    expect(engine.runSyncCalls, 0, reason: 'page observes backend, never re-runs');
    final banner = find.byKey(const Key('sync_result_banner'));
    expect(banner, findsOneWidget);
    expect(find.descendant(of: banner, matching: find.text('同步完成，已更新')),
        findsOneWidget);
    expect(find.descendant(of: banner, matching: find.textContaining('合并歌曲 +2')),
        findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpSteps(tester, 4);
  });
}
