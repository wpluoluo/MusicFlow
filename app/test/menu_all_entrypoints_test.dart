
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/ui/widgets/song_actions.dart';
import 'package:musicflow_app/ui/widgets/song_tile.dart';
import 'package:musicflow_app/ui/widgets/track_table.dart';

Song _song(int i) => Song(
      id: 'id$i', name: 'Track $i', artist: 'Artist $i', album: 'Album',
      duration: 200, source: 'netease', cover: '', bitrate: 0, isVip: false,
    );

Widget _wrap(Widget child, EngineClient engine) => MultiProvider(
      providers: [
        Provider<EngineClient>.value(value: engine),
        ChangeNotifierProvider(create: (_) => LibraryStore(engine)),
        ChangeNotifierProvider(create: (_) => PlayerController(engine)),
      ],
      child: MaterialApp(home: Scaffold(body: child)),
    );

/// Verifies the menu panel sits adjacent to the tapped button.
Future<void> _expectHugsButton(
    WidgetTester tester, Finder button, Finder menuTitle) async {
  final btnRect = tester.getRect(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
  expect(menuTitle.evaluate().length, 1, reason: 'menu should open');

  final panel = find
      .ancestor(of: menuTitle, matching: find.byType(Material))
      .first;
  final menuRect = tester.getRect(panel);
  // Either directly below or directly above the button, never far away.
  final gapBelow = menuRect.top - btnRect.bottom;
  final gapAbove = btnRect.top - menuRect.bottom;
  final gap = gapBelow > 0 ? gapBelow : gapAbove;
  debugPrint('gap=$gap (below=$gapBelow above=$gapAbove)');
  expect(gap.abs() < 40, isTrue,
      reason: 'menu must hug the button, gap was $gap');
}

void main() {
  testWidgets('SongTile menu anchors (discover / search / library rows)',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final engine = EngineClient(port: 1);

    await tester.pumpWidget(_wrap(
      ListView(children: [
        for (var i = 0; i < 5; i++)
          SongTile(
            song: _song(i),
            onTap: () {},
            onShowActions: (rect) => showSongActions(
              tester.element(find.byType(Scaffold)),
              _song(i),
              anchorRect: rect,
            ),
          ),
      ]),
      engine,
    ));
    await tester.pumpAndSettle();

    final menuTitle = find.byWidgetPredicate((w) =>
        w is Text && w.data == 'Track 3' && w.style?.fontWeight == FontWeight.w700);
    await _expectHugsButton(
      tester,
      find.byIcon(Icons.more_horiz_rounded).at(3),
      menuTitle,
    );
  });

  testWidgets('TrackTable menu anchors (playlist detail rows)', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final engine = EngineClient(port: 1);

    await tester.pumpWidget(_wrap(
      TrackTable(songs: [for (var i = 0; i < 5; i++) _song(i)]),
      engine,
    ));
    await tester.pumpAndSettle();

    final menuTitle = find.byWidgetPredicate((w) =>
        w is Text && w.data == 'Track 2' && w.style?.fontWeight == FontWeight.w700);
    await _expectHugsButton(
      tester,
      find.byIcon(Icons.more_horiz_rounded).at(2),
      menuTitle,
    );
  });
}
