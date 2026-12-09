import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/ui/screens/playlist_detail_screen.dart';

class _FakeEngine extends EngineClient {
  _FakeEngine() : super(port: 1);
  int tracksCalls = 0;
  @override
  Future<List<Song>> playlistTracks(String id) async {
    tracksCalls++;
    return [
      Song(
        id: 's1',
        name: '晴天',
        artist: '周杰伦',
        album: '',
        duration: 269,
        source: 'netease',
        cover: '',
        bitrate: 0,
        isVip: false,
      )
    ];
  }
}

void main() {
  testWidgets('local playlist pane loads its tracks from the engine',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _FakeEngine();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider<LibraryStore>(
              create: (_) => LibraryStore(engine)),
          ChangeNotifierProvider<PlayerController>(
              create: (_) => PlayerController(engine)),
        ],
        child: const MaterialApp(
          home: PlaylistDetailScreen(
            name: '我的歌单',
            localPlaylistId: 'pl-1',
            localTracks: [],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The load is async; let the future resolve and the list rebuild.
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    // ignore: avoid_print
    print('playlistTracks() called: ' + engine.tracksCalls.toString());
    // ignore: avoid_print
    print('shows 晴天: ' + (find.text('晴天').evaluate().isEmpty ? 'NO' : 'YES'));
    // ignore: avoid_print
    print('shows empty state: ' +
        (find.text('这个歌单还没有歌曲').evaluate().isEmpty ? 'NO' : 'YES'));

    expect(find.text('这个歌单还没有歌曲'), findsNothing,
        reason: 'a playlist with tracks must not render as empty');
  });
}
