import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import 'core/desktop_audio.dart';
import 'core/desktop_nav.dart';
import 'core/engine_client.dart';
import 'core/library_store.dart';
import 'core/car_audio_service.dart';
import 'core/player_controller.dart';
import 'core/settings_store.dart';
import 'core/theme_store.dart';
import 'core/update_service.dart';
import 'ui/screens/root_shell.dart';
import 'ui/widgets/cloud_sync_bootstrap.dart';
import 'ui/widgets/player_shortcuts.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  initDesktopAudio();
  // Frameless window on desktop: the stock Windows title bar is a grey strip
  // that clashes with the app's own surfaces, so we draw our own.
  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    await windowManager.ensureInitialized();
    const opts = WindowOptions(
      size: Size(1280, 760),
      minimumSize: Size(980, 620),
      center: true,
      backgroundColor: Colors.transparent,
      titleBarStyle: TitleBarStyle.hidden,
      windowButtonVisibility: false,
    );
    await windowManager.waitUntilReadyToShow(opts, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  }
  final engine = EngineClient();
  await engine.ensureRunning();
  runApp(MusicFlowApp(engine: engine));
}

class MusicFlowApp extends StatefulWidget {
  const MusicFlowApp({super.key, required this.engine});
  final EngineClient engine;

  @override
  State<MusicFlowApp> createState() => _MusicFlowAppState();
}

class _MusicFlowAppState extends State<MusicFlowApp> {
  /// Owned here rather than by a provider factory so the media session can be
  /// started against it before the first frame.
  late final PlayerController _player = PlayerController(widget.engine);

  @override
  void initState() {
    super.initState();
    // Android only: on desktop the audio service adds nothing and the platform
    // channel does not exist.
    if (!kIsWeb && Platform.isAndroid) {
      startAudioService(_player);
    }
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<EngineClient>.value(value: widget.engine),
        ChangeNotifierProvider(create: (_) => ThemeStore()),
        ChangeNotifierProvider(create: (_) => SettingsStore()),
        ChangeNotifierProvider(
            create: (_) => LibraryStore(widget.engine)..startAutoRefresh()),
        ChangeNotifierProvider(create: (_) => DesktopNav()),
        ChangeNotifierProvider<PlayerController>.value(value: _player),
        ChangeNotifierProvider(create: (_) => UpdateService()..start()),
      ],
      child: Consumer2<ThemeStore, SettingsStore>(
        builder: (context, themes, settings, _) {
          // Mirror the setting into the player after the frame: mutating a
          // listenable during build would trigger a rebuild loop.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!context.mounted) return;
            final player = context.read<PlayerController>();
            if (player.autoNext != settings.autoNext) {
              player.autoNext = settings.autoNext;
            }
            if (player.cacheOnPlay != settings.cacheOnPlay) {
              player.cacheOnPlay = settings.cacheOnPlay;
            }
            // Restore the saved playback speed on launch.
            if (player.player.speed != settings.speed) {
              player.setSpeed(settings.speed);
            }
          });
          return MaterialApp(
          title: 'MusicFlow',
          debugShowCheckedModeBanner: false,
          theme: themes.theme,
          builder: (context, child) =>
              PlayerShortcuts(child: child ?? const SizedBox()),
          home: const CloudSyncBootstrap(child: RootShell()),
        );
        },
      ),
    );
  }
}
