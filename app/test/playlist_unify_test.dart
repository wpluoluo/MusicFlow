import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:musicflow_app/core/desktop_nav.dart';
import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/ui/screens/playlist_detail_screen.dart';
import 'package:musicflow_app/ui/widgets/content_pane.dart';

Song _song(
  String id,
  String name, {
  String artist = '歌手',
  String source = 'netease',
  String owner = '',
}) {
  return Song(
    id: id,
    name: name,
    artist: artist,
    album: '',
    duration: 200,
    source: source,
    owner: owner,
    cover: '',
    bitrate: 320,
    isVip: false,
  );
}

class _MemEngine extends EngineClient {
  _MemEngine() : super(port: 1);

  final Map<String, String> names = {};
  final Map<String, List<Song>> tracks = {};
  final List<Song> liked = [];
  final List<Song> recent = [];
  final List<String> removedFromIds = [];
  final Map<String, Completer<List<Song>>> pendingTrackLoads = {};
  int versionTick = 0;

  @override
  Future<Map<String, dynamic>> library() async {
    final list = [
      for (final entry in names.entries)
        {
          'id': entry.key,
          'name': entry.value,
          'cover': '',
          'count': (tracks[entry.key] ?? const []).length,
          'updatedAt': versionTick,
        },
    ];
    return {
      'playlists': list,
      'liked': [
        for (final s in liked) {'song': s.toJson(), 'addedAt': 1},
      ],
      'recent': [
        for (final s in recent) {'song': s.toJson(), 'addedAt': 1},
      ],
    };
  }

  @override
  Future<List<Song>> playlistTracks(String id) {
    final pending = pendingTrackLoads.remove(id);
    if (pending != null) return pending.future;
    return Future.value(List<Song>.of(tracks[id] ?? const []));
  }

  @override
  Future<List<Song>> playlistSongs(
    String source,
    String id, {
    bool isChart = false,
    bool isAlbum = false,
  }) async => [_song('online1', '在线歌曲')];

  @override
  Future<bool> removeFromPlaylist(String id, Song song) async {
    removedFromIds.add(id);
    final list = tracks[id];
    if (list == null) return false;
    final before = list.length;
    list.removeWhere((s) => s.sameTrack(song));
    if (list.length == before) return false;
    versionTick++;
    return true;
  }

  @override
  Future<void> renamePlaylist(String id, String name) async {
    if (names.containsKey(id)) {
      names[id] = name;
      versionTick++;
    }
  }

  @override
  Future<void> deletePlaylist(String id) async {
    names.remove(id);
    tracks.remove(id);
    versionTick++;
  }

  @override
  Future<bool> toggleLike(Song song) async {
    final i = liked.indexWhere((s) => s.sameTrack(song));
    if (i >= 0) {
      liked.removeAt(i);
      return false;
    }
    liked.insert(0, song);
    return true;
  }
}

Future<void> _pumpN(WidgetTester tester, [int steps = 8]) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(DesktopNav, LibraryStore, _MemEngine)> pumpDesktopPane(
    WidgetTester tester,
    _MemEngine engine,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final nav = DesktopNav();
    final store = LibraryStore(engine);
    await store.refresh();
    addTearDown(store.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<DesktopNav>.value(value: nav),
          ChangeNotifierProvider<PlayerController>(
            create: (_) => PlayerController(engine),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 1200, height: 820, child: ContentPane()),
          ),
        ),
      ),
    );
    await _pumpN(tester);
    return (nav, store, engine);
  }

  testWidgets('桌面侧栏直接切换歌单：曲目、数量与删除目标全部切到新歌单', (tester) async {
    final engine = _MemEngine()
      ..names['pl-a'] = '歌单A'
      ..names['pl-b'] = '歌单B'
      ..tracks['pl-a'] = [_song('1', '晴天'), _song('2', '稻香')]
      ..tracks['pl-b'] = [_song('3', '七里香')];
    final (nav, _, _) = await pumpDesktopPane(tester, engine);

    nav.open(
      const PaneEntry(
        kind: PaneKind.localList,
        title: '歌单A',
        localPlaylistId: 'pl-a',
      ),
    );
    await _pumpN(tester, 12);
    expect(find.text('晴天'), findsOneWidget);
    expect(find.text('稻香'), findsOneWidget);
    expect(find.text('共 2 首歌曲'), findsOneWidget);

    // Switch directly via the sidebar without pressing back first.
    nav.open(
      const PaneEntry(
        kind: PaneKind.localList,
        title: '歌单B',
        localPlaylistId: 'pl-b',
      ),
    );
    await _pumpN(tester, 12);
    expect(find.text('七里香'), findsOneWidget);
    expect(
      find.text('晴天'),
      findsNothing,
      reason: 'playlist A tracks must not remain under playlist B title',
    );
    expect(find.text('共 1 首歌曲'), findsOneWidget);

    // Removing a song from this page must target playlist B, not playlist A.
    await tester.tap(find.byIcon(Icons.more_horiz_rounded).at(1));
    await _pumpN(tester, 8);
    await tester.tap(find.text('从歌单移除'));
    await _pumpN(tester, 12);
    expect(engine.removedFromIds, ['pl-b']);
    expect(engine.tracks['pl-b'], isEmpty);
    expect(engine.tracks['pl-a'], hasLength(2));
  });

  testWidgets('前一个歌单慢响应晚到时不会覆盖后打开的歌单（也不用 key 兜底测试）', (tester) async {
    final engine = _MemEngine()
      ..names['pl-a'] = '歌单A'
      ..names['pl-b'] = '歌单B'
      ..tracks['pl-a'] = [_song('1', '晴天')]
      ..tracks['pl-b'] = [_song('3', '七里香')];
    final slowA = Completer<List<Song>>();
    engine.pendingTrackLoads['pl-a'] = slowA;

    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var currentId = 'pl-a';
    final store = LibraryStore(engine);
    await store.refresh();
    addTearDown(store.dispose);

    late StateSetter rebuildHost;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<PlayerController>(
            create: (_) => PlayerController(engine),
          ),
        ],
        child: MaterialApp(
          home: StatefulBuilder(
            builder: (context, setHost) {
              rebuildHost = setHost;
              return PlaylistDetailScreen(
                key: null,
                name: currentId == 'pl-a' ? '歌单A' : '歌单B',
                localPlaylistId: currentId,
              );
            },
          ),
        ),
      ),
    );
    await _pumpN(tester, 4);
    rebuildHost(() => currentId = 'pl-b');
    await _pumpN(tester, 12);
    expect(find.text('七里香'), findsOneWidget);

    // Old request finishes late: must be ignored.
    slowA.complete([_song('1', '晴天')]);
    await _pumpN(tester, 10);
    expect(find.text('七里香'), findsOneWidget);
    expect(find.text('晴天'), findsNothing);
  });

  testWidgets('在线歌单切到本地歌单不会把在线曲目留在本地标题下', (tester) async {
    final engine = _MemEngine()
      ..names['pl-b'] = '本地B'
      ..tracks['pl-b'] = [_song('3', '七里香')];
    final (nav, _, _) = await pumpDesktopPane(tester, engine);

    nav.open(
      const PaneEntry(
        kind: PaneKind.playlist,
        title: '平台歌单',
        source: 'netease',
        id: '9',
      ),
    );
    await _pumpN(tester, 10);
    expect(find.text('在线歌曲'), findsOneWidget);

    nav.open(
      const PaneEntry(
        kind: PaneKind.localList,
        title: '本地B',
        localPlaylistId: 'pl-b',
      ),
    );
    await _pumpN(tester, 12);
    expect(find.text('七里香'), findsOneWidget);
    expect(find.text('在线歌曲'), findsNothing);
  });

  testWidgets('我喜欢的音乐详情页跟随实时喜欢数据变化，与侧栏收藏一致', (tester) async {
    final s1 = _song('1', '偏爱', artist: '张芸京');
    final engine = _MemEngine()..liked.add(s1);
    final (nav, store, _) = await pumpDesktopPane(tester, engine);

    nav.open(const PaneEntry(kind: PaneKind.liked, title: '收藏'));
    await _pumpN(tester, 10);
    expect(find.text('偏爱'), findsOneWidget);
    expect(find.text('共 1 首歌曲'), findsOneWidget);

    // Unlike from outside the page (e.g. player bar heart): list updates live.
    await store.toggleLike(s1);
    await _pumpN(tester, 10);
    expect(find.text('偏爱'), findsNothing);
    expect(find.text('还没有喜欢的歌曲'), findsOneWidget);
    expect(find.text('共 0 首歌曲'), findsOneWidget);
  });

  testWidgets('详情页重命名同步改标题；删除（含被同步删掉）自动关闭详情页', (tester) async {
    final engine = _MemEngine()
      ..names['pl-a'] = '旧名字'
      ..tracks['pl-a'] = [_song('1', '晴天')];
    final (nav, store, _) = await pumpDesktopPane(tester, engine);

    nav.open(
      const PaneEntry(
        kind: PaneKind.localList,
        title: '旧名字',
        localPlaylistId: 'pl-a',
      ),
    );
    await _pumpN(tester, 12);
    expect(find.text('旧名字'), findsWidgets);

    await store.rename('pl-a', '新名字');
    await _pumpN(tester, 14);
    expect(find.text('新名字'), findsWidgets);

    // Explicit menu delete on desktop must leave the open detail pane.
    await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
    await _pumpN(tester, 10);
    await tester.tap(find.text('删除歌单'));
    await _pumpN(tester, 10);
    await tester.tap(find.widgetWithText(FilledButton, '删除').last);
    await _pumpN(tester, 14);
    expect(nav.canGoBack, isFalse);
    expect(store.playlists, isEmpty);

    // Simulate a playlist removed by background sync on disk.
    nav.open(const PaneEntry(kind: PaneKind.myPlaylists, title: '我的歌单'));
    await _pumpN(tester, 6);
    engine.names['pl-c'] = '临时歌单';
    engine.tracks['pl-c'] = [_song('9', '老歌')];
    await store.refresh(silent: true);
    nav.open(
      const PaneEntry(
        kind: PaneKind.localList,
        title: '临时歌单',
        localPlaylistId: 'pl-c',
      ),
    );
    await _pumpN(tester, 12);
    expect(find.text('老歌'), findsOneWidget);

    engine.names.remove('pl-c');
    engine.tracks.remove('pl-c');
    await store.refresh(silent: true);
    await _pumpN(tester, 14);
    expect(
      nav.current?.kind,
      PaneKind.myPlaylists,
      reason: 'sync-deleted playlist pane should close back to previous pane',
    );
  });

  test('LibraryStore 静默刷新只在数据变化时通知，isLiked 跨源一致', () async {
    final legacy = Song(
      id: '600929|E|SQ',
      name: '信仰',
      album: '',
      artist: '张信哲',
      source: 'kuwo,migu',
      duration: 252,
      cover: '',
      bitrate: 320,
      isVip: false,
    );
    final fresh = _song(
      '600929|E|SQ',
      '信仰',
      artist: '张信哲',
      source: 'migu,kuwo',
      owner: 'migu',
    );
    expect(legacy.key == fresh.key, isFalse);
    expect(legacy.sameTrack(fresh), isTrue);
    expect(_song('d', '信仰 (Live)', artist: '张信哲').sameTrack(fresh), isFalse);

    final engine = _MemEngine()
      ..names['pl-a'] = '歌单A'
      ..tracks['pl-a'] = [fresh]
      ..liked.add(legacy);
    final store = LibraryStore(engine);
    addTearDown(store.dispose);
    var notifyCount = 0;
    store.addListener(() => notifyCount++);
    await store.refresh(silent: true);
    expect(store.isLiked(fresh), isTrue, reason: 'cross-source like lookup');
    final afterInitial = notifyCount;
    await store.refresh(silent: true);
    expect(
      notifyCount,
      afterInitial,
      reason: 'unchanged background poll must not spam UI rebuilds',
    );

    // Engine background sync writes new tracks to disk without Dart knowing.
    engine.tracks['pl-a']!.add(_song('x', '手机新加的歌'));
    await store.refresh(silent: true);
    expect(store.playlists.first.count, 2);
    expect(notifyCount, greaterThan(afterInitial));
  });
}
