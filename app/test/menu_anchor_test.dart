
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/ui/widgets/song_tile.dart';

Song _song(int i) => Song(
      id: 'id$i',
      name: 'Track $i',
      artist: 'Artist $i',
      album: 'Album',
      duration: 200,
      source: 'netease',
      cover: '',
      bitrate: 0,
      isVip: false,
    );

void main() {
  testWidgets('song action menu opens next to the tapped button', (tester) async {
    final engine = EngineClient(port: 1);
    Rect? anchorSeen;

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider(create: (_) => LibraryStore(engine)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1200,
              height: 800,
              child: ListView(
                children: [
                  for (var i = 0; i < 6; i++)
                    SongTile(
                      song: _song(i),
                      onTap: () {},
                      onShowActions: (rect) => anchorSeen = rect,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Tap the "more" button of the 4th row.
    final buttons = find.byIcon(Icons.more_horiz_rounded);
    expect(buttons, findsNWidgets(6));
    final target = buttons.at(3);
    final btnRect = tester.getRect(target);
    await tester.tap(target);
    await tester.pumpAndSettle();

    debugPrint('button rect: $btnRect');
    debugPrint('anchor seen: $anchorSeen');
    expect(anchorSeen, isNotNull, reason: 'onShowActions should fire with a rect');
    // The reported anchor must match the real button position.
    expect((anchorSeen!.center.dy - btnRect.center.dy).abs() < 2, isTrue,
        reason: 'anchor y should match the button');
    expect((anchorSeen!.center.dx - btnRect.center.dx).abs() < 2, isTrue,
        reason: 'anchor x should match the button');
  });
}
