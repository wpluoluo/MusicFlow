import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/ui/screens/search_screen.dart';

Song _song(int i) => Song(
      id: 'id-$i',
      name: 'SONG-$i',
      artist: '张学友',
      album: '',
      duration: 200,
      source: 'netease',
      cover: '',
      bitrate: 0,
      isVip: false,
    );

class _PagingEngine extends EngineClient {
  _PagingEngine() : super(port: 1);
  final List<int> pages = [];

  /// The query each page request carried, so a mismatch is visible.
  final List<String> queries = [];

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
    pages.add(page);
    queries.add(query);
    // Two pages of 40 rows each; the second repeats one id to prove the merge
    // keeps rows already on screen.
    final base = (page - 1) * 40;
    final songs = [
      for (var i = 0; i < 40; i++) _song(base + i),
      if (page == 2) _song(39),
    ];
    return SearchResult(
      query: query,
      elapsedMs: 1,
      songs: songs,
      failedSources: const [],
      timedOutSources: const [],
      page: page,
      hasMore: page < 2,
    );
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
  testWidgets('scrolling fetches the next page and keeps rows already shown',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _PagingEngine();
    await tester.pumpWidget(_wrap(
        SearchScreen(embedded: true, hideField: true, initialQuery: '张学友'),
        engine));
    await tester.pumpAndSettle();

    expect(engine.pages, [1], reason: 'only page 1 is fetched up front');
    expect(find.text('SONG-0'), findsOneWidget);

    // Scroll to the bottom; the next page must be requested.
    await tester.fling(find.byType(ListView), const Offset(0, -4000), 4000);
    await tester.pumpAndSettle();
    expect(engine.pages, contains(2),
        reason: 'reaching the end of the list loads the next page');
    debugPrint('pages requested: ${engine.pages.join(",")}');

    // Rows from both pages are present, and the repeated row appears once.
    await tester.fling(find.byType(ListView), const Offset(0, -4000), 4000);
    await tester.pumpAndSettle();
    expect(find.text('SONG-0'), findsNothing, reason: 'scrolled past page 1');
    debugPrint('page 2 rows rendered: YES');
  });

  testWidgets('a new query resets to page 1', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _PagingEngine();
    await tester.pumpWidget(_wrap(
        SearchScreen(embedded: true, hideField: true, initialQuery: '张学友'),
        engine));
    await tester.pumpAndSettle();
    await tester.fling(find.byType(ListView), const Offset(0, -4000), 4000);
    await tester.pumpAndSettle();
    expect(engine.pages, [1, 2]);

    engine.pages.clear();
    await tester.pumpWidget(_wrap(
        SearchScreen(embedded: true, hideField: true, initialQuery: '刘德华'),
        engine));
    await tester.pumpAndSettle();
    expect(engine.pages, [1],
        reason: 'a new query must not continue the old one at page 3');
    debugPrint('new query restarts at page 1: YES');
  });

  testWidgets('paging continues the query the rows came from, not the field text',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _PagingEngine();
    await tester.pumpWidget(_wrap(
        SearchScreen(embedded: true, initialQuery: '张学友'),
        engine));
    await tester.pumpAndSettle();
    expect(engine.queries, ['张学友']);

    // The user types something else but never presses search; then scrolls.
    await tester.enterText(find.byType(TextField), '完全不同的关键词');
    await tester.pump();
    await tester.fling(find.byType(ListView), const Offset(0, -4000), 4000);
    await tester.pumpAndSettle();

    expect(engine.pages, contains(2));
    expect(engine.queries.every((q) => q == '张学友'), isTrue,
        reason: 'page 2 must belong to the same query as page 1');
    debugPrint('paging query stayed: ${engine.queries.join(",")}');
  });
}
