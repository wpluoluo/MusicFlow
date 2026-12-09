
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:musicflow_app/core/desktop_nav.dart';
import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/core/theme_store.dart';
import 'package:musicflow_app/ui/screens/desktop_shell.dart';

void main() {
  testWidgets('search opens as a pane, sidebar stays', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final engine = EngineClient(port: 1);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider(create: (_) => ThemeStore()),
          ChangeNotifierProvider(create: (_) => SettingsStore()),
          ChangeNotifierProvider(create: (_) => LibraryStore(engine)),
          ChangeNotifierProvider(create: (_) => DesktopNav()),
          ChangeNotifierProvider(create: (_) => PlayerController(engine)),
        ],
        child: const MaterialApp(home: DesktopShell()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    // Sidebar entries are visible before searching.
    expect(find.text('首页'), findsWidgets);

    // Open search through the pane API.
    final ctx = tester.element(find.byType(DesktopShell));
    ctx.read<DesktopNav>().open(
        const PaneEntry(kind: PaneKind.search, title: '搜索'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    // Sidebar must still be there, and the search field must be shown.
    expect(find.text('首页'), findsWidgets,
        reason: 'sidebar must remain visible while searching');
    expect(find.text('搜索'), findsWidgets);
    debugPrint('sidebar still visible: YES');

    // Back returns to the previous section.
    ctx.read<DesktopNav>().back();
    await tester.pump(const Duration(milliseconds: 100));
    expect(ctx.read<DesktopNav>().canGoBack, isFalse);
    debugPrint('back closes the pane: YES');
  });
}
