
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/ui/widgets/song_actions.dart';

Song _song() => Song(
      id: 's1', name: '晴天', artist: '周杰伦', album: '', duration: 269,
      source: 'netease', cover: '', bitrate: 0, isVip: false,
    );

void main() {
  testWidgets('tapping 添加到歌单 opens the picker', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = EngineClient(port: 1);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider(create: (_) => LibraryStore(engine)),
          ChangeNotifierProvider(create: (_) => PlayerController(engine)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () => showSongActions(
                    ctx,
                    _song(),
                    anchorRect: const Rect.fromLTWH(500, 300, 24, 24),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('添加到歌单'), findsOneWidget);

    // Tap it: the list expands in place (no centred dialog).
    await tester.tap(find.text('添加到歌单'));
    await tester.pumpAndSettle(const Duration(milliseconds: 400));

    final hasDialog = find.byType(SimpleDialog).evaluate().isNotEmpty ||
        find.byType(AlertDialog).evaluate().isNotEmpty;
    debugPrint('centred dialog opened: ' + (hasDialog ? 'YES' : 'NO'));
    expect(hasDialog, isFalse,
        reason: 'the playlist list must expand in place, not float in a dialog');

    // The inline list should be present (empty state or playlists).
    final expanded = find.text('还没有歌单').evaluate().isNotEmpty ||
        find.text('新建歌单').evaluate().isNotEmpty;
    debugPrint('inline list expanded: ' + (expanded ? 'YES' : 'NO'));
    expect(expanded, isTrue,
        reason: 'tapping 添加到歌单 must reveal the inline playlist list');
  });
}
