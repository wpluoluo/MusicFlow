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

class _StateEngine extends EngineClient {
  _StateEngine() : super(port: 1);

  /// Snapshots the fake stream yields for a song search, in order.
  List<SearchResult> snapshots = [];

  /// Held until the test releases it so the loading state can be observed.
  final Completer<void> artistGate = Completer<void>();
  List<Artist> artists = [];

  @override
  Stream<SearchResult> searchStreamed(String query,
      {Duration timeout = const Duration(seconds: 4),
      List<String>? sources,
      int page = 1}) async* {
    for (final r in snapshots) {
      yield r;
    }
  }

  @override
  Future<List<Artist>> searchArtists(String query) async {
    await artistGate.future;
    return artists;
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
  testWidgets('a streaming search says more rows may still arrive',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _StateEngine()
      ..snapshots = [
        // First platform lands: one row, and it filled its page.
        SearchResult(
          query: 'x',
          elapsedMs: 120,
          songs: [_song('A')],
          failedSources: const [],
          timedOutSources: const [],
          hasMore: true,
        ),
        // Everything has landed: two rows, no more pages.
        SearchResult(
          query: 'x',
          elapsedMs: 900,
          songs: [_song('A'), _song('B')],
          failedSources: const [],
          timedOutSources: const [],
          hasMore: false,
          finalSnapshot: true,
        ),
      ];

    await tester.pumpWidget(_wrap(
        SearchScreen(embedded: true, hideField: true, initialQuery: 'x'),
        engine));
    await tester.pumpAndSettle();

    expect(find.text('A'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
    // "2 首" would claim that is everything; with pages left the summary has
    // to admit there is more, and once it is final the plain count is right.
    expect(find.textContaining('还有更多'), findsNothing);
    expect(find.textContaining('2 首'), findsOneWidget);
  });

  testWidgets('summary admits more results on a non-final page',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _StateEngine()
      ..snapshots = [
        SearchResult(
          query: 'x',
          elapsedMs: 120,
          songs: [_song('A'), _song('B')],
          failedSources: const [],
          timedOutSources: const [],
          hasMore: true,
          finalSnapshot: true,
        ),
      ];

    await tester.pumpWidget(_wrap(
        SearchScreen(embedded: true, hideField: true, initialQuery: 'x'),
        engine));
    await tester.pumpAndSettle();

    expect(find.textContaining('已显示 2 首，还有更多'), findsOneWidget);
  });

  testWidgets('switching category shows a loading skeleton, not the empty state',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _StateEngine()
      ..snapshots = [
        SearchResult(
          query: '张学友',
          elapsedMs: 120,
          songs: [_song('A')],
          failedSources: const [],
          timedOutSources: const [],
          hasMore: true,
          finalSnapshot: true,
        ),
      ];

    await tester.pumpWidget(_wrap(
        SearchScreen(embedded: true, hideField: true, initialQuery: '张学友'),
        engine));
    await tester.pumpAndSettle();
    expect(find.text('A'), findsOneWidget);

    // Switch to 歌手 while its request is still in flight: the artists list
    // is empty, but that is "loading", not "no results".
    await tester.tap(find.text('歌手'));
    await tester.pump();
    expect(find.byKey(const ValueKey('search-loading')), findsOneWidget);
    expect(find.text('没有找到歌手'), findsNothing);
    expect(find.textContaining('还有更多'), findsNothing,
        reason: 'the previous mode summary must be cleared while loading');

    // The request comes back empty — now the empty state is the right answer.
    engine.artistGate.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('search-loading')), findsNothing);
    expect(find.text('没有找到歌手'), findsOneWidget);
  });
}
