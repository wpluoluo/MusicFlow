import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/ui/widgets/song_actions.dart';

class _FakeEngine extends EngineClient {
  _FakeEngine() : super(port: 1);
  int addCalls = 0;
  @override
  Future<Map<String, dynamic>> library() async => <String, dynamic>{
        'playlists': [
          {'id': 'pl-1', 'name': '测试歌单', 'cover': '', 'count': 0, 'updatedAt': 0}
        ],
        'liked': [],
        'recent': [],
      };
  @override
  Future<bool> addToPlaylist(String id, Song song) async {
    addCalls++;
    return true;
  }
}

void main() {
  testWidgets('anchor menu -> 添加到歌单 expands an inline list and adds',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _FakeEngine();
    final store = LibraryStore(engine);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider<LibraryStore>.value(value: store),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () => showSongActions(
                    ctx,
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
                    ),
                    anchorRect: const Rect.fromLTWH(600, 400, 20, 20),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // The anchored menu must be on screen and anchored near the rect.
    expect(find.text('添加到歌单'), findsOneWidget, reason: 'menu did not open');

    await tester.tap(find.text('添加到歌单'));
    await tester.pumpAndSettle();

    // The playlist entry appears inline; no centred dialog any more.
    final entry = find.textContaining('测试歌单');
    // ignore: avoid_print
    print('inline playlist shown: ' + (entry.evaluate().isEmpty ? 'NO' : 'YES'));
    expect(entry, findsOneWidget,
        reason: 'the playlist list must expand inside the menu');

    await tester.tap(entry);
    await tester.pumpAndSettle();
    // ignore: avoid_print
    print('addToPlaylist calls: ' + engine.addCalls.toString());
    expect(engine.addCalls, 1,
        reason: 'tapping the inline playlist must actually add the track');
  });
}
