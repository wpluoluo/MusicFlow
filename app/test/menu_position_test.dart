
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/ui/widgets/song_actions.dart';
import 'package:musicflow_app/ui/widgets/song_tile.dart';

Song _song(int i) => Song(
      id: 'id$i', name: 'Track $i', artist: 'Artist $i', album: 'Album',
      duration: 200, source: 'netease', cover: '', bitrate: 0, isVip: false,
    );

void main() {
  testWidgets('menu renders next to the button', (tester) async {
    final engine = EngineClient(port: 1);
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider(create: (_) => LibraryStore(engine)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                for (var i = 0; i < 6; i++)
                  SongTile(
                    song: _song(i),
                    onTap: () {},
                    onShowActions: (rect) => showSongActions(
                      tester.element(find.byType(Scaffold)),
                      _song(i),
                      anchorRect: rect,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final buttons = find.byIcon(Icons.more_horiz_rounded);
    final target = buttons.at(3);
    final btnRect = tester.getRect(target);
    await tester.tap(target);
    await tester.pumpAndSettle();

    // Find the menu container by its title text.
    // The menu title uses weight 700; the tile title uses 600.
    final title = find.byWidgetPredicate((w) =>
        w is Text && w.data == 'Track 3' && w.style?.fontWeight == FontWeight.w700);
    debugPrint('menu title found: ${title.evaluate().length}');
    if (title.evaluate().isNotEmpty) {
      final menuRect = tester.getRect(title);
      debugPrint('button rect: $btnRect');
      debugPrint('menu title rect: $menuRect');
      final dy = (menuRect.top - btnRect.bottom).abs();
      debugPrint('vertical gap button->menu: $dy');
    }
  });
}
