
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
  testWidgets('menu stays near button when tapped near the bottom', (tester) async {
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
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                height: 60,
                child: SongTile(
                  song: _song(9),
                  onTap: () {},
                  onShowActions: (rect) => showSongActions(
                    tester.element(find.byType(Scaffold)),
                    _song(9),
                    anchorRect: rect,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final target = find.byIcon(Icons.more_horiz_rounded);
    final btnRect = tester.getRect(target);
    await tester.tap(target);
    await tester.pumpAndSettle();

    // Locate the menu panel itself (the Material that holds the menu items).
    final menuPanel = find.ancestor(
      of: find.text('喜欢'),
      matching: find.byType(Material),
    ).first;
    final menuRect = tester.getRect(menuPanel);
    debugPrint('button: $btnRect');
    debugPrint('menu panel: $menuRect');
    final gap = btnRect.top - menuRect.bottom;
    debugPrint('menu bottom -> button top gap: $gap');
    // 6px offset plus the panel's border/shadow padding.
    expect(gap.abs() < 24, isTrue,
        reason: 'menu should hug the button (gap was $gap)');
    debugPrint('PASS: menu hugs the button');
  });
}
