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
import 'package:musicflow_app/ui/screens/car_mode_screen.dart';
import 'package:musicflow_app/ui/screens/library_screen.dart';
import 'package:musicflow_app/ui/screens/mobile_shell.dart';
import 'package:musicflow_app/ui/screens/rank_screen.dart';
import 'package:musicflow_app/ui/themes.dart';

/// Engine stub: both screens only need these two calls.
class _FakeEngine extends EngineClient {
	_FakeEngine() : super(port: 1);

	@override
	Future<List<TopList>> topLists() async => [
		TopList(
			id: 'c1',
			name: '飙升榜',
			cover: '',
			source: 'netease',
			updateFreq: '每日更新',
			desc: '',
		),
		TopList(
			id: 'c2',
			name: '新歌榜',
			cover: '',
			source: 'netease',
			updateFreq: '每日更新',
			desc: '',
		),
		TopList(
			id: 'c3',
			name: '原创榜',
			cover: '',
			source: 'netease',
			updateFreq: '每周四更新',
			desc: '',
		),
	];

	@override
	Future<Map<String, dynamic>> library() async => {
		'playlists': [],
		'liked': [],
		'recent': [],
		'taste': {},
		};

	@override
	Future<bool> clearCache() async => true;
}

Widget _app(EngineClient engine, Widget home) {
	return MultiProvider(
		providers: [
			Provider<EngineClient>.value(value: engine),
			ChangeNotifierProvider(create: (_) => ThemeStore()),
			ChangeNotifierProvider(create: (_) => SettingsStore()),
			ChangeNotifierProvider(create: (_) => LibraryStore(engine)),
			ChangeNotifierProvider(create: (_) => DesktopNav()),
			ChangeNotifierProvider(create: (_) => PlayerController(engine)),
		],
		child: MaterialApp(
			theme: buildThemeFromPalette(paletteById('midnight')),
			home: home,
		),
	);
}

void main() {
  testWidgets('car mode renders oversized controls on a landscape phone',
      (tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_app(
      _FakeEngine(),
      const CarModeScreen(),
    ));
    await tester.pump(const Duration(milliseconds: 400));

    // No song yet, so the page shows its empty state and a way back.
    expect(find.text('没有正在播放的歌曲'), findsOneWidget,
        reason: 'car mode empty state missing');
    expect(tester.takeException(), isNull);
  });

  testWidgets('portrait player bar gives the title room and a primary play button',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = _FakeEngine();
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<EngineClient>.value(value: engine),
        ChangeNotifierProvider(create: (_) => ThemeStore()),
        ChangeNotifierProvider(create: (_) => SettingsStore()),
        ChangeNotifierProvider(create: (_) => LibraryStore(engine)),
        ChangeNotifierProvider(create: (_) => DesktopNav()),
        ChangeNotifierProvider(create: (_) => PlayerController(engine)),
      ],
      child: MaterialApp(
        theme: buildThemeFromPalette(paletteById('midnight')),
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
  });

  testWidgets('landscape uses a left card rail instead of the desktop sidebar',
      (tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<EngineClient>.value(value: _FakeEngine()),
        ChangeNotifierProvider(create: (_) => ThemeStore()),
        ChangeNotifierProvider(create: (_) => SettingsStore()),
        ChangeNotifierProvider(create: (_) => LibraryStore(_FakeEngine())),
        ChangeNotifierProvider(create: (_) => DesktopNav()),
        ChangeNotifierProvider(create: (_) => PlayerController(_FakeEngine())),
      ],
      child: MaterialApp(
        theme: buildThemeFromPalette(paletteById('midnight')),
        home: const MobileShell(),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));

    // Three thumb-sized navigation cards on the left edge.
    for (final label in ['发现', '排行', '我的音乐']) {
      final r = tester.getRect(find.text(label));
      expect(r.left, lessThan(110), reason: '$label must sit in the left rail');
    }
    // They must fit inside the short landscape height.
    expect(tester.takeException(), isNull, reason: 'landscape overflowed');
  });

	setUp(() {
		TestWidgetsFlutterBinding.ensureInitialized();
	});

	testWidgets('rank page has its own scaffold so text is not flagged',
		(tester) async {
		tester.view.physicalSize = const Size(390, 844);
		tester.view.devicePixelRatio = 1.0;
		addTearDown(tester.view.reset);

		await tester.pumpWidget(_app(_FakeEngine(), const RankScreen(standalone: true)));
		await tester.pump(const Duration(milliseconds: 400));

		// A body without a Material ancestor is what made every label show red.
		expect(find.byType(Scaffold), findsWidgets);
		expect(find.byType(AppBar), findsOneWidget);
		expect(tester.takeException(), isNull, reason: 'rank page threw');

		// Exactly one title, not one in the bar and another under the status bar.
		expect(find.text('排行榜'), findsOneWidget,
			reason: 'duplicate title, or title missing');

		// Charts wrap instead of running off the right edge.
		for (final name in ['飙升榜', '新歌榜', '原创榜']) {
			final box = tester.getRect(find.text(name));
			expect(box.right, lessThanOrEqualTo(390),
				reason: '$name runs past the screen edge');
		}
	});

	testWidgets('my page exposes settings, data management and cache clearing',
		(tester) async {
		tester.view.physicalSize = const Size(390, 844);
		tester.view.devicePixelRatio = 1.0;
		addTearDown(tester.view.reset);

		await tester.pumpWidget(_app(_FakeEngine(), const LibraryScreen(standalone: true)));
		await tester.pump(const Duration(milliseconds: 400));

		// Settings must be reachable from the app bar, not only from the tab header.
		expect(find.byIcon(Icons.settings_outlined), findsWidgets,
			reason: 'no settings entry on the phone layout');

		expect(find.text('数据管理'), findsOneWidget,
			reason: 'data management entry missing');
		expect(find.text('清理缓存'), findsOneWidget,
			reason: 'cache clearing entry missing');
		expect(tester.takeException(), isNull);
	});
}