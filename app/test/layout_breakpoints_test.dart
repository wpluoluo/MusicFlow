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
import 'package:musicflow_app/ui/screens/desktop_shell.dart';
import 'package:musicflow_app/ui/screens/mobile_shell.dart';
import 'package:musicflow_app/ui/screens/root_shell.dart';
import 'package:musicflow_app/ui/themes.dart';

class _FakeEngine extends EngineClient {
	_FakeEngine() : super(port: 1);

	@override
	Future<List<Playlist>> discover() async => const [];

	@override
	Future<List<Song>> hotSongs(String source, {int limit = 20}) async => const [];

	@override
	Future<List<String>> hotKeywords() async => const [];

	@override
	Future<List<TopList>> topLists() async => const [];

	@override
	Future<Map<String, dynamic>> library() async => {
		'playlists': [],
		'liked': [],
		'recent': [],
		'taste': {},
		};
}

Widget _app(EngineClient engine) {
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
			home: const RootShell(),
		),
	);
}

void main() {
	// Every size class the app ships to: phone both ways, tablet both ways, desktop.
	const cases = <({String name, Size size, bool desktop})>[
		(name: 'phone portrait 390x844', size: Size(390, 844), desktop: false),
		(name: 'phone landscape 844x390', size: Size(844, 390), desktop: false),
		(name: 'small phone 360x640', size: Size(360, 640), desktop: false),
		(name: 'tablet portrait 820x1180', size: Size(820, 1180), desktop: true),
		(name: 'tablet landscape 1180x820', size: Size(1180, 820), desktop: true),
		(name: 'desktop 1280x760', size: Size(1280, 760), desktop: true),
		(name: 'wide desktop 1920x1080', size: Size(1920, 1080), desktop: true),
	];

	for (final c in cases) {
		testWidgets('${c.name} picks the right shell and does not overflow',
			(tester) async {
			tester.view.physicalSize = c.size;
			tester.view.devicePixelRatio = 1.0;
			addTearDown(tester.view.reset);

			await tester.pumpWidget(_app(_FakeEngine()));
			await tester.pump(const Duration(milliseconds: 500));

			// The wrong shell is the bug this test exists for: a phone turned sideways
			// used to be handed the desktop tree.
			expect(find.byType(DesktopShell), c.desktop ? findsOneWidget : findsNothing,
				reason: '${c.name} shell choice');
			expect(find.byType(MobileShell), c.desktop ? findsNothing : findsOneWidget,
				reason: '${c.name} shell choice');

			expect(tester.takeException(), isNull,
				reason: '${c.name} overflowed or threw');
			});
	}
}