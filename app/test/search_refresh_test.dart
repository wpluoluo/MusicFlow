
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/ui/screens/search_screen.dart';

class _FakeEngine extends EngineClient {
  _FakeEngine() : super(port: 1);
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
    queries.add(query);
    return SearchResult(
      query: query,
      elapsedMs: 1,
      songs: [
        Song(
          id: 'id-$query',
          name: 'RESULT-$query',
          artist: 'A',
          album: '',
          duration: 100,
          source: 'netease',
          cover: '',
          bitrate: 0,
          isVip: false,
        )
      ],
      failedSources: const [],
      timedOutSources: const [],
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
  testWidgets('a second query refreshes the results list', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _FakeEngine();
    // First search.
    await tester.pumpWidget(_wrap(
        SearchScreen(embedded: true, hideField: true, initialQuery: 'first'), engine));
    await tester.pumpAndSettle();
    expect(find.text('RESULT-first'), findsOneWidget);
    debugPrint('first query rendered: YES');

    // Same State object, new query — this is what used to leave the old list.
    await tester.pumpWidget(_wrap(
        SearchScreen(embedded: true, hideField: true, initialQuery: 'second'), engine));
    await tester.pumpAndSettle();

    debugPrint('queries issued: ${engine.queries.join(",")}');
    expect(find.text('RESULT-second'), findsOneWidget,
        reason: 'the new query must replace the previous results');
    expect(find.text('RESULT-first'), findsNothing,
        reason: 'stale results must be cleared');
    debugPrint('second query rendered: YES');
  });
}
