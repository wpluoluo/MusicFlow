import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:musicflow_app/core/desktop_nav.dart';
import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/core/theme_store.dart';
import 'package:musicflow_app/ui/screens/search_screen.dart';
import 'package:musicflow_app/ui/themes.dart';
import 'package:musicflow_app/ui/widgets/lyrics_view.dart';
import 'package:musicflow_app/ui/widgets/song_tile.dart';

Song _song(String id, String name, {String artist = '周杰伦', String album = ''}) =>
    Song(
      id: id,
      name: name,
      artist: artist,
      album: album,
      duration: 200,
      source: 'netease',
      cover: '',
      bitrate: 0,
      isVip: false,
    );

class _Stage1Engine extends EngineClient {
  _Stage1Engine() : super(port: 1);

  final List<String> songSearches = [];
  final List<String> albumSearches = [];

  @override
  Future<SearchResult> search(String query,
      {Duration timeout = const Duration(seconds: 4),
      List<String>? sources,
      int page = 1}) async {
    songSearches.add(query);
    return SearchResult(
      query: query,
      elapsedMs: 5,
      songs: [_song('s1', '晴天', album: '叶惠美')],
      failedSources: const [],
      timedOutSources: const [],
    );
  }

  @override
  Stream<SearchResult> searchStreamed(String query,
      {Duration timeout = const Duration(seconds: 4),
      List<String>? sources,
      int page = 1}) async* {
    songSearches.add(query);
    yield SearchResult(
      query: query,
      elapsedMs: 5,
      songs: [_song('s1', '晴天', album: '叶惠美')],
      failedSources: const [],
      timedOutSources: const [],
    );
  }

  @override
  Future<List<String>> hotKeywords() async => const [];

  @override
  Future<List<Playlist>> searchAlbums(String query) async {
    albumSearches.add(query);
    return [
      Playlist(
        id: 'alb1',
        name: '范特西',
        cover: '',
        trackCount: 10,
        playCount: 0,
        creator: '周杰伦',
        desc: '',
        source: 'netease',
      ),
    ];
  }

  @override
  Future<Map<String, dynamic>> library() async => {
        'playlists': const [],
        'liked': const [],
        'recent': const [],
      };
}

class _FakePlayer extends PlayerController {
  _FakePlayer(super.engine);

  Song? fakeCurrent;
  bool fakeRunning = true;
  int toggleCalls = 0;
  int playSongCalls = 0;

  @override
  Song? get currentSong => fakeCurrent;

  @override
  bool get audioRunning => fakeRunning;

  @override
  Future<void> toggle() async {
    toggleCalls++;
  }

  @override
  Future<void> playSong(Song song, {List<Song>? context}) async {
    playSongCalls++;
  }
}

Widget _wrap({
  required Widget child,
  required EngineClient engine,
  required DesktopNav nav,
  PlayerController? player,
}) {
  return MultiProvider(
    providers: [
      Provider<EngineClient>.value(value: engine),
      ChangeNotifierProvider<DesktopNav>.value(value: nav),
      ChangeNotifierProvider<ThemeStore>(create: (_) => ThemeStore()),
      ChangeNotifierProvider<SettingsStore>(create: (_) => SettingsStore()),
      ChangeNotifierProvider<LibraryStore>(create: (_) => LibraryStore(engine)),
      ChangeNotifierProvider<PlayerController>.value(
          value: player ?? PlayerController(engine)),
    ],
    child: MaterialApp(
      theme: buildThemeFromPalette(paletteById('midnight')),
      home: child,
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('歌词点句按偏移跳播、手动滚动 4 秒不抢居中且可回当前句',
      (tester) async {
    final seeks = <Duration>[];
    final offsets = <int>[];

    Widget buildView(Duration offset) => MaterialApp(
          theme: buildThemeFromPalette(paletteById('midnight')),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 420,
                height: 520,
                child: LyricsView(
                  raw: '[00:10.00]第一句\n[00:20.00]第二句\n[00:30.00]第三句\n'
                      '[00:40.00]第四句\n[00:50.00]第五句\n[01:00.00]第六句\n'
                      '[01:10.00]第七句\n[01:20.00]第八句\n[01:30.00]第九句',
                  position: const Duration(seconds: 20),
                  offset: offset,
                  onSeekTo: seeks.add,
                  onOffsetChanged: offsets.add,
                ),
              ),
            ),
          ),
        );

    await tester.pumpWidget(buildView(const Duration(milliseconds: 500)));
    await tester.pump(const Duration(milliseconds: 500));

    // Positive offset = lyric highlights at position - offset; tapping line 2
    // (time 20s) jumps to 20s + 0.5s = 20.5s.
    await tester.tap(find.text('第二句'));
    await tester.pump();
    expect(seeks, isNotEmpty);
    expect(seeks.last, const Duration(milliseconds: 20500));

    // Offset fine-tune buttons step by 500ms and label tap resets to 0.
    await tester.tap(find.byTooltip('歌词延后 0.5 秒'));
    await tester.tap(find.byTooltip('歌词提前 0.5 秒'));
    await tester.pump();
    expect(offsets, [1000, 0]);

    // Manual drag brings out "回到当前句" and holds off auto-centering.
    await tester.drag(find.byType(ListView), const Offset(0, -220));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('lyrics_back_to_current')), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const Key('lyrics_back_to_current')), findsOneWidget,
        reason: 'must still hold manual position within 4 seconds');

    // Tapping the pill returns immediately and hides the button.
    await tester.tap(find.byKey(const Key('lyrics_back_to_current')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const Key('lyrics_back_to_current')), findsNothing);

    // Manual scroll again; without touching it, the timer restores auto mode.
    await tester.drag(find.byType(ListView), const Offset(0, -160));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('lyrics_back_to_current')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 4300));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const Key('lyrics_back_to_current')), findsNothing);
  });

  testWidgets('桌面搜索切到专辑分类后进专辑详情，返回恢复搜索词与分类',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _Stage1Engine();
    final nav = DesktopNav();
    nav.open(const PaneEntry(
        kind: PaneKind.search, title: '范特西', query: '范特西', searchMode: 0));

    await tester.pumpWidget(_wrap(
      nav: nav,
      engine: engine,
      child: Scaffold(
        body: ListenableBuilder(
          listenable: nav,
          builder: (context, _) {
            final cur = nav.current;
            if (cur != null && cur.kind == PaneKind.search) {
              return SearchScreen(
                key: ValueKey('search-${cur.query}-${cur.searchMode}'),
                initialQuery: cur.query,
                initialMode: cur.searchMode,
              );
            }
            return Scaffold(
              appBar: AppBar(title: Text(cur?.title ?? '详情')),
              body: const Center(child: Text('详情占位内容')),
            );
          },
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('晴天'), findsOneWidget);

    // Switch to 专辑 category chip: DesktopNav's top search pane tracks it.
    await tester.tap(find.text('专辑'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(nav.current?.searchMode, 2);
    expect(nav.current?.query, '范特西');
    expect(find.widgetWithText(ListTile, '范特西'), findsOneWidget);

    // Tap album opens a real album pane on the nav stack, not in-place replace.
    await tester.tap(find.widgetWithText(ListTile, '范特西'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(nav.current?.kind, PaneKind.album);
    expect(nav.current?.title, '范特西');
    expect(nav.stack.length, greaterThanOrEqualTo(2));
    expect(find.text('详情占位内容'), findsOneWidget);

    // Back restores search pane with the same query and 专辑 chip selected.
    nav.back();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(nav.current?.kind, PaneKind.search);
    expect(nav.current?.query, '范特西');
    expect(nav.current?.searchMode, 2);
    expect(find.widgetWithText(ListTile, '范特西'), findsOneWidget);

    final scheme = Theme.of(tester.element(find.text('专辑'))).colorScheme;
    final albumChipText = tester.widget<Text>(find.text('专辑'));
    expect(albumChipText.style?.color, scheme.primary,
        reason: '专辑 chip should still be the active highlighted chip');

    nav.dispose();
  });

  testWidgets('搜索结果当前播放行点按暂停/继续而非重新起播', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _Stage1Engine();
    final player = _FakePlayer(engine)..fakeCurrent = _song('s1', '晴天');
    final nav = DesktopNav();

    await tester.pumpWidget(_wrap(
      nav: nav,
      engine: engine,
      player: player,
      child: const Scaffold(body: SearchScreen(initialQuery: '晴天')),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.widgetWithText(SongTile, '晴天'));
    await tester.pump();
    expect(player.toggleCalls, 1);
    expect(player.playSongCalls, 0);

    // Another song becomes current -> tapping our row starts it normally.
    player.fakeCurrent = _song('other', '稻香');
    await tester.pump();
    await tester.tap(find.widgetWithText(SongTile, '晴天'));
    await tester.pump();
    expect(player.playSongCalls, 1);
    expect(player.toggleCalls, 1);
  });
}
