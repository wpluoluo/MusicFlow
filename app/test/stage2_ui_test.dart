import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:musicflow_app/core/cloud_sync_coordinator.dart';
import 'package:musicflow_app/core/desktop_nav.dart';
import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/core/theme_store.dart';
import 'package:musicflow_app/ui/screens/cloud_sync_detail_screen.dart';
import 'package:musicflow_app/ui/screens/library_screen.dart';
import 'package:musicflow_app/ui/screens/mobile_shell.dart';
import 'package:musicflow_app/ui/screens/rank_screen.dart';
import 'package:musicflow_app/ui/screens/settings_screen.dart';
import 'package:musicflow_app/ui/themes.dart';
import 'package:musicflow_app/ui/widgets/fnos_sync_section.dart';

Song _song(String id, String name,
        {String cover = '', String artist = '歌手'}) =>
    Song(
      id: id,
      name: name,
      artist: artist,
      album: '专辑',
      duration: 180,
      source: 'netease',
      cover: cover,
      bitrate: 0,
      isVip: false,
    );

class _Stage2Engine extends EngineClient {
  _Stage2Engine() : super(port: 1);

  bool loggedIn = true;
  bool autoSync = true;
  int runSyncCalls = 0;
  Map<String, dynamic> nextSyncResult = {
    'ok': true,
    'uploaded': true,
    'addedTracks': 3,
    'addedPlaylists': 1,
    'uploadedLiked': 2,
    'playlists': 3,
    'liked': 5,
  };

  @override
  Future<Map<String, dynamic>> library() async => {
        'playlists': [
          {
            'id': 'pl-1',
            'name': '我的摇滚',
            'cover': '',
            'count': 4,
            'updatedAt': 1,
            'tracks': [
              {
                'song': _song('a1', '曲1',
                        cover: 'https://img.example.invalid/1.jpg')
                    .toJson()
              },
              {
                'song': _song('a2', '曲2',
                        cover: 'https://img.example.invalid/2.jpg')
                    .toJson()
              },
              {
                'song': _song('a3', '曲3',
                        cover: 'https://img.example.invalid/3.jpg')
                    .toJson()
              },
              {
                'song': _song('a4', '曲4',
                        cover: 'https://img.example.invalid/4.jpg')
                    .toJson()
              },
            ],
          },
          {
            'id': 'pl-2',
            'name': '爵士精选',
            'cover': '',
            'count': 1,
            'updatedAt': 2,
            'tracks': [
              {'song': _song('b1', '爵士曲').toJson()},
            ],
          },
          {
            'id': 'pl-3',
            'name': '安静钢琴',
            'cover': '',
            'count': 0,
            'updatedAt': 3,
            'tracks': const [],
          },
        ],
        'liked': [
          {'song': _song('l1', '喜欢甲').toJson()},
          {'song': _song('l2', '喜欢乙').toJson()},
        ],
        'recent': [
          {'song': _song('r1', '最近甲').toJson()},
        ],
        'taste': const {},
      };

  @override
  Future<List<Playlist>> discover() async => const [];

  @override
  Future<List<Song>> hotSongs(String source, {int limit = 30}) async =>
      const [];

  @override
  Future<List<TopList>> topLists() async => const [];

  @override
  Future<List<String>> hotKeywords() async => const [];

  @override
  Future<Map<String, dynamic>> syncConfig() async => {
        'ok': true,
        'loggedIn': loggedIn,
        'username': 'alice',
        'url': 'https://dav.example.test',
        'folder': 'MusicFlow',
        'autoSync': autoSync,
        'lastSyncAt': DateTime.now().millisecondsSinceEpoch,
        'lastError': '',
      };

  @override
  Future<Map<String, dynamic>> syncStatus() async => {
        'running': false,
        'stage': '',
        'history': _historyRows(),
      };

  List<Map<String, dynamic>> _historyRows() {
    final base = DateTime(2026, 1, 2, 3, 4, 5).millisecondsSinceEpoch;
    return [
      for (var i = 0; i < 12; i++)
        {
          'at': base - i * 60000,
          'ok': i != 1,
          'message': i == 1 ? '同步失败' : '同步完成，已更新',
          if (i == 1) 'error': '401 Unauthorized',
          'uploaded': false,
          'durationMs': 820,
          'manual': i.isEven,
        },
    ];
  }

  @override
  Future<List<Map<String, dynamic>>> syncHistory() async => _historyRows();

  @override
  Future<Map<String, dynamic>> runSync() async {
    runSyncCalls++;
    return {
      ...nextSyncResult,
      if (nextSyncResult['ok'] == true) 'history': _historyRows(),
    };
  }

  @override
  Future<Map<String, dynamic>> saveSyncConfig({
    String? url,
    String? folder,
    String? username,
    String? password,
    bool? autoSync,
  }) async {
    if (autoSync != null) this.autoSync = autoSync;
    return {...await syncConfig(), 'ok': true, 'autoSync': this.autoSync};
  }

  @override
  Future<bool> clearCache() async => true;

  @override
  Future<List<Song>> roam({String mode = 'mixed', int limit = 40}) async =>
      [_song('roam1', '漫游曲')];
}

Widget _app({
  required _Stage2Engine engine,
  required LibraryStore store,
  required Widget home,
  bool light = true,
}) {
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
      theme: buildThemeFromPalette(
          paletteById(light ? 'catppuccin-latte' : 'midnight')),
      home: home,
    ),
  );
}

Future<void> _pumpN(WidgetTester tester,
    [int n = 12, Duration step = const Duration(milliseconds: 50)]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(step);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CloudSyncSession.resetForTest();
  });

  testWidgets('竖屏 MobileShell 有发现/排行/我的底栏并可切换页面',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _Stage2Engine();
    final store = LibraryStore(engine);
    await tester.pumpWidget(_app(
        engine: engine, store: store, home: const MobileShell()));
    await _pumpN(tester, 12);

    final navBar = find.byKey(const Key('mobile_bottom_nav_bar'));
    expect(navBar, findsOneWidget);
    final barRect = tester.getRect(navBar);
    expect(barRect.bottom, closeTo(844, 0.5));
    expect(find.byKey(const Key('mobile_nav_发现')), findsOneWidget);
    expect(find.byKey(const Key('mobile_nav_排行')), findsOneWidget);
    expect(find.byKey(const Key('mobile_nav_我的')), findsOneWidget);

    await tester.tap(find.byKey(const Key('mobile_nav_排行')));
    await _pumpN(tester, 8);
    expect(find.byType(RankScreen), findsOneWidget);

    await tester.tap(find.byKey(const Key('mobile_nav_我的')));
    await _pumpN(tester, 10);
    expect(find.byType(LibraryScreen), findsOneWidget);
    expect(find.text('我的音乐'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('浅色主题我的音乐首屏可见数据管理与清理缓存，支持本地筛选与云同步直达',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _Stage2Engine();
    final store = LibraryStore(engine);
    await store.refresh();
    expect(store.playlistCoverUrls['pl-1']?.length, 4,
        reason: 'playlist four-grid covers cached');

    await tester.pumpWidget(_app(
      engine: engine,
      store: store,
      home: const LibraryScreen(standalone: true),
    ));
    await _pumpN(tester, 10);

    expect(find.text('我的音乐'), findsOneWidget);
    final dataFinder = find.text('数据管理');
    final cacheFinder = find.text('清理缓存');
    expect(dataFinder, findsOneWidget);
    expect(cacheFinder, findsOneWidget);
    expect(tester.getRect(dataFinder).bottom, lessThanOrEqualTo(844));
    expect(tester.getRect(cacheFinder).bottom, lessThanOrEqualTo(844));

    // Theme-aware title colour, not hardcoded white.
    final titleText = tester.widget<Text>(find.text('我的歌单').first);
    expect(titleText.style?.color, isNot(Colors.white));

    // Local playlist search filters immediately.
    await tester.enterText(
        find.byKey(const Key('library_search_field')), '爵士');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('爵士精选'), findsOneWidget);
    expect(find.text('我的摇滚'), findsNothing);
    await tester.enterText(
        find.byKey(const Key('library_search_field')), '');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('我的摇滚'), findsOneWidget);

    // 数据管理 opens backup section of settings.
    await tester.tap(dataFinder);
    await _pumpN(tester, 14);
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面我的音乐歌单右键弹出播放/重命名/删除菜单', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _Stage2Engine();
    final store = LibraryStore(engine);
    await store.refresh();

    await tester.pumpWidget(_app(
      engine: engine,
      store: store,
      home: const Scaffold(body: LibraryScreen()),
    ));
    await _pumpN(tester, 10);

    final card = find.byKey(const ValueKey('my-playlist-pl-1'));
    expect(card, findsOneWidget);
    await tester.tap(card, buttons: kSecondaryButton);
    await _pumpN(tester, 6);

    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('删除歌单'), findsOneWidget);
    expect(find.text('下一首播放'), findsOneWidget);
    // Dismiss popup with Esc or barrier tap.
    await tester.tapAt(const Offset(20, 780));
    await _pumpN(tester, 4);
    expect(tester.takeException(), isNull);
  });

  testWidgets('云同步详情页无手动按钮、自动同步结果横幅不自动消失、失败人话与重试、历史限 10 条',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _Stage2Engine();
    final store = LibraryStore(engine);
    await store.refresh();

    await tester.pumpWidget(_app(
      engine: engine,
      store: store,
      home: const CloudSyncDetailScreen(),
    ));
    await _pumpN(tester, 12);

    expect(find.textContaining('https://dav.example.test'), findsWidgets);
    expect(find.text('打开、退出与每 3 分钟自动同步'), findsOneWidget);
    expect(find.byKey(const Key('detail_sync_now_button')), findsNothing);
    expect(find.text('立即同步'), findsNothing);
    expect(find.textContaining('手动同步'), findsNothing);

    // History list capped at 10 entries even though engine returned 12.
    expect(find.textContaining('2026-'), findsNWidgets(10));

    CloudSyncCoordinator.instance.attach(engine: engine, library: store);
    final coord = CloudSyncCoordinator.instance;
    final banner = find.byKey(const Key('sync_result_banner'));

    // 1) Auto sync with increments -> green update banner, persists after 8s.
    await coord.runAutoSync();
    await _pumpN(tester, 20);
    expect(engine.runSyncCalls, 1);
    expect(banner, findsOneWidget);
    expect(find.descendant(of: banner, matching: find.text('同步完成，已更新')),
        findsOneWidget);
    expect(find.descendant(of: banner, matching: find.textContaining('合并歌曲 +3')),
        findsOneWidget);
    expect(find.descendant(of: banner, matching: find.textContaining('上传喜欢 +2')),
        findsOneWidget);
    await tester.pump(const Duration(seconds: 8));
    await _pumpN(tester, 4);
    expect(banner, findsOneWidget, reason: 'result banner must not auto-dismiss');

    // 2) Already up to date -> blue-grey banner.
    engine.nextSyncResult = {
      'ok': true,
      'uploaded': false,
      'playlists': 3,
      'liked': 5,
    };
    await coord.runAutoSync();
    await _pumpN(tester, 20);
    expect(engine.runSyncCalls, 2);
    expect(
        find.descendant(
            of: banner, matching: find.text('已是最新，无需上传')),
        findsOneWidget);

    // 3) Failure -> explainSyncError in Chinese, no raw English exception,
    //    retry button re-triggers sync.
    engine.nextSyncResult = {
      'ok': false,
      'error': 'SocketException: Connection timed out on 10.0.0.1',
    };
    await coord.runAutoSync();
    await _pumpN(tester, 20);
    expect(engine.runSyncCalls, 3);
    expect(find.textContaining('SocketException'), findsNothing);
    final retry = find.byKey(const Key('detail_sync_retry_button'));
    expect(retry, findsOneWidget);
    await tester.ensureVisible(retry);
    await tester.pump();
    engine.nextSyncResult = {'ok': true, 'uploaded': false};
    await tester.tap(retry);
    await _pumpN(tester, 20);
    expect(engine.runSyncCalls, 4);
    expect(
        find.descendant(
            of: banner, matching: find.text('已是最新，无需上传')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
