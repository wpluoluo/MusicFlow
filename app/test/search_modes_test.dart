import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/ui/screens/search_screen.dart';

Song _song(String name) => Song(
      id: 'id-$name',
      name: name,
      artist: '张学友',
      album: '',
      duration: 100,
      source: 'netease',
      cover: '',
      bitrate: 0,
      isVip: false,
    );

class _FakeEngine extends EngineClient {
  _FakeEngine() : super(port: 1);
  final List<String> songQueries = [];
  final List<String> playlistQueries = [];
  final List<String> albumQueries = [];
  final List<String> artistQueries = [];

  @override
  Stream<SearchResult> searchStreamed(String query,
      {Duration timeout = const Duration(seconds: 4),
      List<String>? sources,
      int page = 1}) async* {
    yield await search(query, timeout: timeout, sources: sources, page: page);
  }

  @override
  Future<SearchResult> search(String query,
      {Duration timeout = const Duration(seconds: 4),
      List<String>? sources,
      int page = 1}) async {
    songQueries.add(query);
    return SearchResult(
      query: query,
      elapsedMs: 1,
      songs: [_song('SONG-$query')],
      failedSources: const [],
      timedOutSources: const [],
    );
  }

  @override
  Future<List<Playlist>> searchPlaylists(String query) async {
    playlistQueries.add(query);
    return [
      Playlist(
        id: 'pl-$query',
        name: 'PLAYLIST-$query',
        cover: '',
        trackCount: 3,
        playCount: 0,
        creator: '',
        desc: '',
        source: 'netease',
      )
    ];
  }

  @override
  Future<List<Playlist>> searchAlbums(String query) async {
    albumQueries.add(query);
    return [
      Playlist(
        id: 'al-$query',
        name: 'ALBUM-$query',
        cover: '',
        trackCount: 10,
        playCount: 0,
        creator: '张学友',
        desc: '',
        source: 'qq',
      )
    ];
  }

  @override
  Future<List<Artist>> searchArtists(String query) async {
    artistQueries.add(query);
    return [
      Artist(
        id: 'ar-$query',
        name: 'ARTIST-$query',
        cover: '',
        songCount: 2581,
        albumCount: 144,
        alias: '',
        desc: '',
        source: 'netease',
        platforms: const [],
      )
    ];
  }
}

Widget _wrap(Widget child, EngineClient engine) => MultiProvider(
      providers: [
        Provider<EngineClient>.value(value: engine),
        ChangeNotifierProvider(create: (_) => LibraryStore(engine)),
        ChangeNotifierProvider(create: (_) => PlayerController(engine)),
        ChangeNotifierProvider(create: (_) => SettingsStore()),
      ],
      child: MaterialApp(home: Scaffold(body: child)),
    );

void main() {
  testWidgets('each mode is a real search, not a filter of the songs list',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _FakeEngine();
    await tester.pumpWidget(_wrap(
        SearchScreen(embedded: true, hideField: true, initialQuery: '张学友'),
        engine));
    await tester.pumpAndSettle();

    // Songs mode: an artist-name query still lists songs (the removed field
    // filter used to require the query to appear in the song title).
    expect(find.text('SONG-张学友'), findsOneWidget);
    expect(find.text('没有匹配的歌曲'), findsNothing);

    // 歌手 mode must call the artist endpoint.
    await tester.tap(find.text('歌手'));
    await tester.pumpAndSettle();
    expect(engine.artistQueries, ['张学友'],
        reason: 'switching to 歌手 must search artists');
    expect(find.text('ARTIST-张学友'), findsOneWidget);

    // 专辑 mode.
    await tester.tap(find.text('专辑'));
    await tester.pumpAndSettle();
    expect(engine.albumQueries, ['张学友']);
    expect(find.text('ALBUM-张学友'), findsOneWidget);

    // 歌单 mode.
    await tester.tap(find.text('歌单'));
    await tester.pumpAndSettle();
    expect(engine.playlistQueries, ['张学友']);
    expect(find.text('PLAYLIST-张学友'), findsOneWidget);

    // Back to 歌曲 re-runs the song search.
    await tester.tap(find.text('歌曲'));
    await tester.pumpAndSettle();
    expect(engine.songQueries, ['张学友', '张学友']);
    expect(find.text('SONG-张学友'), findsOneWidget);

    debugPrint('modes are separate searches: YES');
  });

  testWidgets('the old 全部/歌名/歌手/专辑 field filter row is gone',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _FakeEngine();
    await tester.pumpWidget(_wrap(
        SearchScreen(embedded: true, hideField: true, initialQuery: '张学友'),
        engine));
    await tester.pumpAndSettle();

    expect(find.text('歌名'), findsNothing);
    expect(find.text('全部'), findsNothing);
    debugPrint('field filter chips removed: YES');
  });

  testWidgets('switching category while a search is in flight still searches',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _SlowEngine();
    await tester.pumpWidget(_wrap(
        SearchScreen(embedded: true, hideField: true, initialQuery: '张学友'),
        engine));
    await tester.pump(); // first search is still in flight

    // Tap the category chip while the first search has not come back yet.
    await tester.tap(find.text('歌手'));
    await tester.pump();
    engine.gate.complete();
    await tester.pumpAndSettle();

    expect(engine.artistQueries, ['张学友'],
        reason: 'the chip already shows 歌手, so the list must follow it');
    expect(find.text('ARTIST-张学友'), findsOneWidget);
    debugPrint('category switch during a pending search: OK');
  });
}

/// Holds every response until released, so a tap can land mid-flight.
class _SlowEngine extends _FakeEngine {
  final Completer<void> gate = Completer<void>();

  @override
  Stream<SearchResult> searchStreamed(String query,
      {Duration timeout = const Duration(seconds: 4),
      List<String>? sources,
      int page = 1}) async* {
    songQueries.add(query);
    await gate.future;
    yield SearchResult(
      query: query,
      elapsedMs: 1,
      songs: [_song('SONG-$query')],
      failedSources: const [],
      timedOutSources: const [],
    );
  }

  @override
  Future<SearchResult> search(String query,
      {Duration timeout = const Duration(seconds: 4),
      List<String>? sources,
      int page = 1}) async {
    songQueries.add(query);
    await gate.future;
    return SearchResult(
      query: query,
      elapsedMs: 1,
      songs: [_song('SONG-$query')],
      failedSources: const [],
      timedOutSources: const [],
    );
  }

  @override
  Future<List<Artist>> searchArtists(String query) async {
    artistQueries.add(query);
    await gate.future;
    return [
      Artist(
        id: 'ar-$query',
        name: 'ARTIST-$query',
        cover: '',
        songCount: 1,
        albumCount: 1,
        alias: '',
        desc: '',
        source: 'netease',
        platforms: const [],
      )
    ];
  }
}
