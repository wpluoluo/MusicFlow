import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:musicflow_app/core/desktop_nav.dart';
import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/core/theme_store.dart';
import 'package:musicflow_app/ui/screens/mobile_shell.dart';
import 'package:musicflow_app/ui/themes.dart';

class _FakeEngine extends EngineClient {
  _FakeEngine() : super(port: 1);

  @override
  Future<List<Playlist>> discover() async => [
        Playlist(
            id: 'p1',
            name: 'P1',
            cover: '',
            trackCount: 1,
            playCount: 1,
            creator: '',
            desc: '',
            source: 'netease'),
      ];

  @override
  Future<List<Song>> hotSongs(String source,
          {int limit = 20}) async =>
      [
        Song(
            id: 's1',
            name: 'HOT-SONG',
            artist: 'A',
            album: '',
            duration: 100,
            source: 'netease',
            cover: '',
            bitrate: 0,
            isVip: false),
      ];

  @override
  Future<List<String>> hotKeywords() async => ['HOT-WORD'];

  @override
  Future<List<TopList>> topLists() async => [];

  @override
  Future<Map<String, dynamic>> library() async => {
        'playlists': [],
        'liked': [],
        'recent': [],
        'taste': {},
      };
}

void main() {
  testWidgets('mobile home renders cards at phone size', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _FakeEngine();
    final theme = buildThemeFromPalette(paletteById('midnight'));
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<EngineClient>.value(value: engine),
        ChangeNotifierProvider(create: (_) => ThemeStore()),
        ChangeNotifierProvider(create: (_) => SettingsStore()),
        ChangeNotifierProvider(create: (_) => LibraryStore(engine)),
        ChangeNotifierProvider(create: (_) => DesktopNav()),
        ChangeNotifierProvider(create: (_) => PlayerController(engine)),
      ],
      child: MaterialApp(theme: theme, home: const MobileShell()),
    ));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));

    // The four entry cards and their labels must be on screen.
    debugPrint('我的歌单 found: ' +
        tester.widgetList(find.text('我的歌单')).length.toString());
    expect(find.text('我的歌单'), findsOneWidget, reason: 'playlist card missing');
    expect(find.text('我喜欢的'), findsOneWidget, reason: 'liked card missing');
    expect(find.text('最近播放'), findsOneWidget, reason: 'recent card missing');
    expect(find.text('本地下载'), findsOneWidget, reason: 'downloads card missing');

    // And the roam row.
    expect(find.text('漫游'), findsOneWidget, reason: 'roam card missing');

    // No overflow anywhere on the page. An earlier version pushed the labels past
    // the card edge and Flutter reported an overflow instead of failing.
    expect(tester.takeException(), isNull, reason: 'layout overflow on mobile');

    // The title must actually fit inside its card at this width.
    final card = tester.getSize(find
        .ancestor(
          of: find.text('我的歌单'),
          matching: find.byType(ClipRRect),
        )
        .first);
    final label = tester.getSize(find.text('我的歌单'));
    debugPrint('card ${card.width.toStringAsFixed(1)}px, label ${label.width.toStringAsFixed(1)}px');
    expect(label.width, lessThan(card.width),
        reason: 'label wider than the card, so it will be clipped');

    // Height check: the row must be visibly shorter on a phone.
    debugPrint('entry row height: ${card.height.toStringAsFixed(1)}px');
    expect(card.height, lessThanOrEqualTo(120),
        reason: 'phone card row is too tall');
    debugPrint('all four cards + roam rendered, no overflow');
  });
}
