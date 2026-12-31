import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'core/desktop_audio.dart';
import 'core/app_navigator.dart';
import 'core/desktop_nav.dart';
import 'core/engine_client.dart';
import 'core/library_store.dart';
import 'core/car_audio_service.dart';
import 'core/car_bluetooth_service.dart';
import 'core/cloud_sync_coordinator.dart';
import 'core/player_controller.dart';
import 'core/settings_store.dart';
import 'core/theme_store.dart';
import 'core/update_service.dart';
import 'core/voice_assistant_service.dart';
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

class _MusicFlowAppState extends State<MusicFlowApp>
    with WidgetsBindingObserver, WindowListener {
  /// Owned here rather than by a provider factory so the media session can be
  /// started against it before the first frame.
  late final PlayerController _player = PlayerController(widget.engine);
  bool _carBtAttached = false;
  bool _windowListenerAttached = false;
  bool _closingWindow = false;

  static bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Restore last session's queue paused at its saved position, and persist
    // queue/index/position periodically while running. Timers are started here
    // only (never in constructors), so unit tests stay timer-free.
    unawaited(_player.enablePersistence(autoRestore: true));
    _player.startPositionPersistence();
    // Android only: on desktop the audio service adds nothing and the platform
    // channel does not exist.
    if (!kIsWeb && Platform.isAndroid) {
      startAudioService(_player);
    }
    if (_isDesktop) {
      try {
        windowManager.addListener(this);
        _windowListenerAttached = true;
        unawaited(_enableWindowCloseGuard());
      } catch (_) {}
    }
  }

  Future<void> _enableWindowCloseGuard() async {
    try {
      await windowManager.setPreventClose(true);
    } catch (_) {}
  }

  @override
  Future<void> onWindowClose() async {
    if (_closingWindow) return;
    _closingWindow = true;
    try {
      VoiceAssistantService.instance.stopForAppShutdown();
      await CloudSyncCoordinator.instance
          .syncOnExit(maxWait: const Duration(seconds: 8))
          .timeout(const Duration(seconds: 9));
    } catch (_) {}
    try {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } catch (_) {
      try {
        await windowManager.close();
      } catch (_) {}
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    CarBluetoothService.instance
        .setAppForeground(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      unawaited(_player.persistNow());
    }
    if (!_isDesktop) {
      if (state == AppLifecycleState.paused) {
        unawaited(CloudSyncCoordinator.instance
            .syncOnExit(maxWait: const Duration(seconds: 6)));
      } else if (state == AppLifecycleState.resumed) {
        unawaited(CloudSyncCoordinator.instance.syncOnForeground());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_windowListenerAttached) {
      try {
        windowManager.removeListener(this);
      } catch (_) {}
      _windowListenerAttached = false;
    }
    _player.stopPositionPersistence();
    VoiceAssistantService.instance.stopForAppShutdown();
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
            if (!_carBtAttached) {
              _carBtAttached = true;
              final bt = CarBluetoothService.instance;
              bt.attach(
                settings: context.read<SettingsStore>(),
                library: context.read<LibraryStore>(),
                player: context.read<PlayerController>(),
              );
              unawaited(bt.start());
              final voice = VoiceAssistantService.instance;
              voice.attach(
                settings: context.read<SettingsStore>(),
                library: context.read<LibraryStore>(),
                player: context.read<PlayerController>(),
              );
              unawaited(voice.start());
              CloudSyncCoordinator.instance.attach(
                engine: widget.engine,
                library: context.read<LibraryStore>(),
              );
            }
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
          navigatorKey: rootNavigatorKey,
          title: 'MusicFlow',
          debugShowCheckedModeBanner: false,
          theme: themes.theme,
          builder: (context, child) => Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) =>
                CarBluetoothService.instance.notifyUserInteraction(),
            child: Focus(
              skipTraversal: true,
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent) {
                  CarBluetoothService.instance.notifyUserInteraction();
                }
                return KeyEventResult.ignored;
              },
              child: PlayerShortcuts(
                rootNavigatorKey: rootNavigatorKey,
                child: child ?? const SizedBox(),
              ),
            ),
          ),
          home: const CloudSyncBootstrap(child: RootShell()),
        );
        },
      ),
    );
  }
}
