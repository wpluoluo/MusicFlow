import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_navigator.dart';
import 'library_store.dart';
import 'player_controller.dart';
import 'settings_store.dart';
import '../ui/screens/car_mode_screen.dart';

/// Coordinates Bluetooth car detection between Android native callbacks and the
/// Flutter UI.
///
/// Rules (locked by product spec):
/// - Only devices explicitly remembered as "我的车" trigger the 10s entry banner.
/// - Unknown A2DP devices get at most one gentle question per app session asking
///   whether to remember them; headphones/speakers never auto-enter car mode.
/// - Ignored device ids are never prompted again.
/// - HFP/A2DP duplicate connect callbacks within 4 seconds are deduplicated.
/// - Any touch or key outside the banner itself cancels the 10s countdown and
///   turns it into a passive manual prompt that never auto-enters.
/// - In background, native only posts a high-priority notification with an
///   `open_car_mode` intent after 10s; it never launches the activity itself.
///
/// No Timer is created in the constructor; every timer/observer is cancelled in
/// [resetForTest] or [disposeForTest].
class CarBluetoothService extends ChangeNotifier with WidgetsBindingObserver {
  CarBluetoothService._({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('musicflow/bluetooth');

  /// Shared app-wide instance attached in `main.dart`.
  static final CarBluetoothService instance = CarBluetoothService._();

  /// Isolated instance for tests (own channel, streams and timers).
  factory CarBluetoothService.forTest({MethodChannel? channel}) =>
      CarBluetoothService._(channel: channel);

  final MethodChannel _channel;

  final StreamController<String> _connectedCtrl =
      StreamController<String>.broadcast();
  final StreamController<String> _disconnectedCtrl =
      StreamController<String>.broadcast();

  /// Emits a remembered car id when it connects (also on reconnect, so the car
  /// screen can cancel a pending disconnect prompt).
  Stream<String> get carConnectedEvents => _connectedCtrl.stream;

  /// Emits when the active/remembered car disconnects.
  Stream<String> get carDisconnectedEvents => _disconnectedCtrl.stream;

  String? connectedCarId;
  String? connectedCarName;

  /// Set by [CarModeScreen] while mounted so duplicate routes are never pushed.
  bool isCarScreenOpen = false;

  SettingsStore? _settings;
  LibraryStore? _library;
  PlayerController? _player;

  bool _started = false;
  bool _disposed = false;
  bool _appInForeground = true;
  bool _pointerInsideBanner = false;
  bool _askingDialog = false;
  Route<void>? _askDialogRoute;
  NavigatorState? _askDialogNavigator;
  String? _askDeviceId;

  final Map<String, DateTime> _lastConnectAt = {};
  final Set<String> _askedThisSession = {};
  final Set<String> _nativeConnectedIds = <String>{};

  // Countdown banner state.
  OverlayEntry? _overlayEntry;
  Timer? _promptTimer;
  bool _counting = false;
  int _promptElapsedMs = 0;
  String? _promptCarId;
  String? _promptCarName;
  bool _promptManual = false;
  String? _backgroundPromptCarId;
  Duration promptDuration = const Duration(seconds: 10);
  Duration connectDebounce = const Duration(seconds: 4);

  /// Test/navigation override. When set, entering car mode calls this instead of
  /// pushing a route on [rootNavigatorKey].
  Future<void> Function()? openCarScreenOverride;

  /// Called after entering car mode (for diagnostics or tests).
  void Function()? onCarScreenOpened;

  bool get appInForeground => _appInForeground;
  bool get isPromptShowing => _overlayEntry != null;
  bool get isCountdownActive => _promptTimer != null && !_promptManual;
  bool get isManualPrompt => _promptManual && _overlayEntry != null;
  String? get promptCarName => _promptCarName;

  @visibleForTesting
  double get promptProgress {
    if (_promptManual) return 1.0;
    final total = promptDuration.inMilliseconds;
    if (total <= 0) return 1.0;
    return (_promptElapsedMs / total).clamp(0.0, 1.0);
  }

  @visibleForTesting
  int get promptRemainingSeconds {
    if (_promptManual) return 0;
    final leftMs = promptDuration.inMilliseconds - _promptElapsedMs;
    if (leftMs <= 0) return 0;
    return (leftMs / 1000.0).ceil();
  }

  void attach({
    required SettingsStore settings,
    required LibraryStore library,
    required PlayerController player,
  }) {
    _settings = settings;
    _library = library;
    _player = player;
  }

  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    try {
      _channel.setMethodCallHandler(_onNativeMethod);
    } catch (_) {}
    await _safeInvoke('startBluetoothMonitor');
    await _syncAlreadyConnectedCar();
    final pending = await _safeInvoke<bool>('consumeCarLaunchRequest');
    if (pending == true) {
      await handleCarLaunchRequest();
    }
  }

  Future<void> _syncAlreadyConnectedCar() async {
    final settings = _settings;
    if (settings == null) return;
    final list = await _safeInvoke<List<dynamic>>('getConnectedBluetoothDevices');
    if (list == null || _disposed) return;
    for (final e in list) {
      if (e is! Map) continue;
      final id = (e['id'] ?? '').toString();
      if (id.isEmpty ||
          id.startsWith('a2dp:') ||
          !settings.rememberedCars.containsKey(id)) {
        continue;
      }
      if (settings.ignoredBluetoothDevices.contains(id)) continue;
      connectedCarId = id;
      connectedCarName = settings.rememberedCars[id];
      _nativeConnectedIds.add(id);
      notifyListeners();
      return;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setAppForeground(state == AppLifecycleState.resumed);
  }

  void setAppForeground(bool foreground) {
    if (_appInForeground == foreground) return;
    _appInForeground = foreground;
    if (!foreground && _overlayEntry != null && !_promptManual) {
      // App went to background while the 10s banner was counting: hand over to
      // the native scheduler so background launch / notification still works.
      final name = _promptCarName ?? connectedCarName ?? '我的车机';
      final carId = _promptCarId;
      _dismissPrompt(callNativeCancel: false);
      _backgroundPromptCarId = carId;
      unawaited(_safeInvoke('scheduleBackgroundCarOpen',
          {'deviceName': name, 'carId': carId ?? ''}));
    } else if (foreground && _backgroundPromptCarId != null) {
      // Returning to foreground cancels the pending native reminder so it
      // cannot fire handleCarLaunchRequest on top of the user later.
      final bgId = _backgroundPromptCarId!;
      _backgroundPromptCarId = null;
      unawaited(_safeInvoke('cancelBackgroundCarOpen'));
      final settings = _settings;
      final rememberedName =
          bgId.startsWith('a2dp:') ? null : settings?.rememberedCars[bgId];
      final stillConnected =
          _nativeConnectedIds.contains(bgId) || connectedCarId == bgId;
      if (rememberedName != null &&
          stillConnected &&
          !(settings?.ignoredBluetoothDevices.contains(bgId) ?? true) &&
          !isCarScreenOpen &&
          _overlayEntry == null &&
          !_askingDialog) {
        showConnectCountdown(bgId, rememberedName);
      }
    }
  }

  Future<T?> _safeInvoke<T>(String method, [Object? arguments]) async {
    if (_disposed) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } catch (_) {
      return null;
    }
  }

  Future<dynamic> _onNativeMethod(MethodCall call) async {
    switch (call.method) {
      case 'onBluetoothEvent':
        final args = call.arguments;
        if (args is Map) {
          final type = (args['type'] ?? '').toString();
          final id = (args['id'] ?? '').toString();
          final name = (args['name'] ?? '').toString();
          handleBluetoothEvent(type: type, id: id, name: name);
        }
        break;
      case 'openCarModeRequested':
        await handleCarLaunchRequest();
        break;
      case 'appForegroundState':
        final args = call.arguments;
        if (args is Map && args['foreground'] is bool) {
          setAppForeground(args['foreground'] as bool);
        }
        break;
    }
    return null;
  }

  /// Entry point for native Bluetooth events and unit tests.
  void handleBluetoothEvent({
    required String type,
    required String id,
    required String name,
  }) {
    if (_disposed) return;
    final cleanId = id.trim();
    final cleanName = name.trim().isEmpty ? '蓝牙音频设备' : name.trim();
    if (cleanId.isEmpty) return;

    if (type == 'disconnected') {
      final wasTracked = _nativeConnectedIds.remove(cleanId);
      // A real disconnect resets the 4s prompt debounce so a quick reconnect
      // restores connection state immediately.
      _lastConnectAt.remove(cleanId);
      final settings = _settings;
      final wasCurrent = connectedCarId == cleanId;
      final wasRemembered = !cleanId.startsWith('a2dp:') &&
          (settings?.rememberedCars.containsKey(cleanId) ?? false);
      if (_promptCarId == cleanId && _overlayEntry != null) {
        _dismissPrompt(callNativeCancel: true);
      }
      if (_backgroundPromptCarId == cleanId) {
        _backgroundPromptCarId = null;
        unawaited(_safeInvoke('cancelBackgroundCarOpen'));
      }
      if (_askDeviceId == cleanId && _askingDialog) {
        _closeAskDialog();
      }
      if (wasCurrent) {
        connectedCarId = null;
        connectedCarName = null;
        notifyListeners();
      }
      if (wasCurrent || wasRemembered || wasTracked) {
        // Only notify car-mode listeners when this was a tracked/remembered
        // audio device, never an arbitrary BLE tag.
        if (wasCurrent || wasRemembered) {
          _disconnectedCtrl.add(cleanId);
        }
      }
      return;
    }

    if (type != 'connected') return;
    _nativeConnectedIds.add(cleanId);

    final settings = _settings;
    if (settings == null) return;

    if (settings.ignoredBluetoothDevices.contains(cleanId)) return;

    final last = _lastConnectAt[cleanId];
    final now = DateTime.now();
    final inDebounce =
        last != null && now.difference(last) < connectDebounce;

    final rememberedName = cleanId.startsWith('a2dp:')
        ? null
        : settings.rememberedCars[cleanId];
    if (rememberedName != null) {
      // Restore connection state BEFORE the prompt debounce so a fast reconnect
      // never leaves connectedCarId null and trips CarModeScreen's exit timer.
      final alreadyActive = connectedCarId == cleanId;
      connectedCarId = cleanId;
      connectedCarName = rememberedName;
      if (!alreadyActive) {
        _connectedCtrl.add(cleanId);
      }
      notifyListeners();

      if (inDebounce) return;
      _lastConnectAt[cleanId] = now;

      _backgroundPromptCarId = null;
      unawaited(_safeInvoke('cancelBackgroundCarOpen'));
      if (isCarScreenOpen || _askingDialog) return;
      if (_appInForeground) {
        showConnectCountdown(cleanId, rememberedName);
      } else {
        _backgroundPromptCarId = cleanId;
        unawaited(_safeInvoke('scheduleBackgroundCarOpen',
            {'deviceName': rememberedName, 'carId': cleanId}));
      }
      return;
    }

    if (inDebounce) return;
    _lastConnectAt[cleanId] = now;

    // Not a remembered car: ask at most once this session, never auto-enter.
    if (!_appInForeground) return;
    if (_askedThisSession.contains(cleanId) || _askingDialog) return;
    _askedThisSession.add(cleanId);
    unawaited(_askFirstTimeCar(cleanId, cleanName));
  }

  /// Shows the top 10s countdown card on the root overlay.
  void showConnectCountdown(String carId, String carName) {
    if (_disposed || _askingDialog) return;
    final overlay = rootNavigatorKey.currentState?.overlay;
    if (overlay == null) {
      // Never create a silent auto-entry timer without a visible banner.
      return;
    }
    _dismissPrompt(callNativeCancel: true);
    _promptCarId = carId;
    _promptCarName = carName;
    _promptManual = false;
    _promptElapsedMs = 0;
    _counting = true;

    final entry = OverlayEntry(builder: _buildBanner);
    _overlayEntry = entry;
    overlay.insert(entry);

    // Period timer lives only while a banner is on screen and is always
    // cancelled by _dismissPrompt / resetForTest.
    _promptTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      _tickCountdown();
    });
    notifyListeners();
  }

  void _tickCountdown() {
    if (_disposed || !_counting) {
      _cancelPromptTimerOnly();
      return;
    }
    if (_promptManual) return;
    _promptElapsedMs += 100;
    if (_promptElapsedMs >= promptDuration.inMilliseconds) {
      final carId = _promptCarId;
      _dismissPrompt(callNativeCancel: false);
      unawaited(_enterCarAndMaybePlay(carId));
      return;
    }
    _overlayEntry?.markNeedsBuild();
  }

  void _cancelPromptTimerOnly() {
    _promptTimer?.cancel();
    _promptTimer = null;
    _counting = false;
    _promptElapsedMs = 0;
  }

  /// Called by the global pointer/key listener outside the banner.
  /// Touching or typing anywhere else cancels auto-entry immediately.
  void notifyUserInteraction() {
    if (_disposed) return;
    if (_overlayEntry == null || _promptManual) return;
    if (_pointerInsideBanner) return;
    _cancelPromptTimerOnly();
    _promptManual = true;
    _overlayEntry?.markNeedsBuild();
    unawaited(_safeInvoke('cancelBackgroundCarOpen'));
    notifyListeners();
  }

  /// Marks a pointer event that landed on the banner itself so the bubbling
  /// root listener ignores it (inner Listeners dispatch before outer ones).
  void noteBannerPointerDown() {
    _pointerInsideBanner = true;
    scheduleMicrotask(() {
      _pointerInsideBanner = false;
    });
  }

  Widget _buildBanner(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final manual = _promptManual;
    final name = _promptCarName ?? '我的车机';
    return Positioned(
      top: MediaQuery.of(context).padding.top + 12,
      left: 0,
      right: 0,
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Material(
        color: Colors.transparent,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => noteBannerPointerDown(),
          child: Container(
            key: const Key('car_bt_prompt_banner'),
            constraints: const BoxConstraints(maxWidth: 680),
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
              boxShadow: const [
                BoxShadow(
                    color: Color(0x33000000), blurRadius: 24, offset: Offset(0, 8)),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: scheme.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(Icons.directions_car_filled_rounded,
                          color: scheme.primary, size: 28),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('已连接「$name」',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface)),
                          const SizedBox(height: 2),
                          Text(
                            manual
                                ? '已暂停自动进入，可手动打开车载模式'
                                : '$promptRemainingSeconds 秒后自动进入车载模式',
                            style: TextStyle(
                                fontSize: 14,
                                color:
                                    scheme.onSurface.withValues(alpha: 0.68)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: manual ? 1.0 : promptProgress,
                    minHeight: 5,
                    backgroundColor: scheme.primary.withValues(alpha: 0.12),
                    valueColor: AlwaysStoppedAnimation<Color>(
                        manual ? scheme.outline : scheme.primary),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 52,
                        child: OutlinedButton(
                          key: const Key('car_bt_prompt_cancel'),
                          onPressed: cancelPrompt,
                          style: OutlinedButton.styleFrom(
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14)),
                          ),
                          child: const Text('取消',
                              style: TextStyle(
                                  fontSize: 17, fontWeight: FontWeight.w600)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: SizedBox(
                        height: 52,
                        child: FilledButton.icon(
                          key: const Key('car_bt_prompt_enter'),
                          onPressed: enterCarNow,
                          style: FilledButton.styleFrom(
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14)),
                          ),
                          icon: const Icon(Icons.directions_car_rounded,
                              size: 22),
                          label: const Text('立即进入',
                              style: TextStyle(
                                  fontSize: 18, fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
          ),
        ),
      ),
    );
  }

  Future<void> enterCarNow() async {
    final carId = _promptCarId ?? connectedCarId;
    final wasShowing = _overlayEntry != null || _backgroundPromptCarId != null;
    _dismissPrompt(callNativeCancel: true);
    _backgroundPromptCarId = null;
    unawaited(_safeInvoke('cancelBackgroundCarOpen'));
    if (wasShowing || carId != null) {
      await _enterCarAndMaybePlay(carId);
    }
  }

  void cancelPrompt() {
    _dismissPrompt(callNativeCancel: true);
    _backgroundPromptCarId = null;
    unawaited(_safeInvoke('cancelBackgroundCarOpen'));
  }

  void _dismissPrompt({required bool callNativeCancel}) {
    _cancelPromptTimerOnly();
    final entry = _overlayEntry;
    _overlayEntry = null;
    _promptManual = false;
    _promptCarId = null;
    _promptCarName = null;
    if (entry != null) {
      // An OverlayEntry inserted this frame is not `mounted` yet, but remove()
      // is valid as soon as it has been inserted (and only once).
      try {
        entry.remove();
      } catch (_) {}
    }
    if (callNativeCancel) {
      unawaited(_safeInvoke('cancelBackgroundCarOpen'));
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> _enterCarAndMaybePlay(String? carId) async {
    _dismissPrompt(callNativeCancel: true);
    _closeAskDialog();
    await openCarScreen();
    await _applyAutoPlayOnConnect();
  }

  Future<void> openCarScreen() async {
    if (isCarScreenOpen) return;
    final override = openCarScreenOverride;
    if (override != null) {
      await override();
    } else {
      final nav = rootNavigatorKey.currentState;
      if (nav == null) return;
      isCarScreenOpen = true;
      final pushed = nav.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => _buildCarScreen(),
        ),
      );
      // push Future completes only when car mode is popped; never await it
      // here or auto-play would be delayed until the user exits car mode.
      unawaited(pushed.then<void>((_) {
        isCarScreenOpen = false;
      }, onError: (Object _, StackTrace __) {
        isCarScreenOpen = false;
      }));
    }
    onCarScreenOpened?.call();
  }

  /// Builds the car mode route body. Overridable in tests.
  Widget Function() carScreenBuilder = _defaultCarScreenBuilder;

  static Widget _defaultCarScreenBuilder() => const CarModeScreen();

  Widget _buildCarScreen() => carScreenBuilder();

  Future<void> _applyAutoPlayOnConnect() async {
    final settings = _settings;
    final player = _player;
    final library = _library;
    if (settings == null || player == null || library == null) return;
    if (!settings.carAutoPlayOnConnect) return;
    if (player.audioRunning) return; // never restart music already playing
    // Another app is audible (short video, radio, another player): do not start
    // music on top of it just because the car connected.
    final canPlay = await _safeInvoke<bool>('canAutoPlayAudio');
    if (canPlay == false) return;
    try {
      if (settings.carAutoPlaySource == 'liked' && library.liked.isNotEmpty) {
        await player.playQueue(library.liked, 0);
      } else {
        await player.resumeSaved();
      }
    } catch (_) {}
  }

  /// Called when the app is opened with `open_car_mode=true` (user tapped the
  /// reminder notification).
  Future<void> handleCarLaunchRequest() async {
    if (_disposed) return;
    _dismissPrompt(callNativeCancel: true);
    _backgroundPromptCarId = null;
    await _enterCarAndMaybePlay(connectedCarId);
  }

  void _closeAskDialog() {
    final route = _askDialogRoute;
    _askDialogRoute = null;
    _askDeviceId = null;
    if (route != null && route.isCurrent) {
      try {
        (route.navigator ?? _askDialogNavigator)?.pop();
      } catch (_) {}
    }
    _askDialogNavigator = null;
  }

  Future<void> _rememberStableCar(
      SettingsStore settings, String id, String name) async {
    // Request BLUETOOTH_CONNECT lazily on explicit user confirmation, never on
    // cold start, so AudioDeviceInfo.address returns the stable MAC.
    await _safeInvoke<bool>('requestBluetoothPermissions');
    if (_disposed || !_nativeConnectedIds.contains(id)) return;

    String? stableId;
    final list =
        await _safeInvoke<List<dynamic>>('getConnectedBluetoothDevices');
    if (_disposed || !_nativeConnectedIds.contains(id)) return;
    if (list != null && list.isNotEmpty) {
      Map<dynamic, dynamic>? idMatch;
      Map<dynamic, dynamic>? nameMatch;
      for (final e in list) {
        if (e is! Map) continue;
        final eid = (e['id'] ?? '').toString();
        if (eid.isEmpty || eid.startsWith('a2dp:')) continue;
        final ename = (e['name'] ?? '').toString();
        if (eid == id && idMatch == null) idMatch = e;
        if (ename == name && nameMatch == null) nameMatch = e;
      }
      final picked = nameMatch ?? idMatch;
      if (picked != null) {
        stableId = (picked['id'] ?? '').toString();
      } else if (!id.startsWith('a2dp:')) {
        stableId = id;
      }
    } else if (!id.startsWith('a2dp:')) {
      // Tests or older native handlers may return null/empty list: keep the
      // already stable original id.
      stableId = id;
    }

    if (stableId != null &&
        stableId.isNotEmpty &&
        !stableId.startsWith('a2dp:')) {
      settings.rememberCar(stableId, name);
    }
  }

  Future<void> _askFirstTimeCar(String id, String name) async {
    final settings = _settings;
    final ctx = rootNavigatorKey.currentContext;
    final nav = rootNavigatorKey.currentState;
    if (settings == null || ctx == null || !ctx.mounted || nav == null) return;
    // Never stack the first-time dialog and the countdown banner together.
    if (_overlayEntry != null) {
      _dismissPrompt(callNativeCancel: true);
    }
    _askingDialog = true;
    _askDeviceId = id;
    final route = DialogRoute<void>(
      context: ctx,
      barrierDismissible: true,
      builder: (dctx) => AlertDialog(
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22)),
        title: const Text('发现蓝牙音频设备',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
        content: Text(
          '「$name」已连接。\n是否设为我的车？设为我的车后，下次连接才会提示进入车载模式。',
          style: const TextStyle(fontSize: 16, height: 1.4),
        ),
        actionsAlignment: MainAxisAlignment.spaceBetween,
        actions: [
          TextButton(
            key: const Key('car_first_ask_never'),
            onPressed: () {
              settings.ignoreBluetoothDevice(id);
              Navigator.of(dctx).pop();
            },
            child: const Text('不再提示', style: TextStyle(fontSize: 15)),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton(
                key: const Key('car_first_ask_later'),
                onPressed: () => Navigator.of(dctx).pop(),
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size(88, 48)),
                child:
                    const Text('忽略', style: TextStyle(fontSize: 16)),
              ),
              const SizedBox(width: 10),
              FilledButton(
                key: const Key('car_first_ask_remember'),
                onPressed: () {
                  if (!_nativeConnectedIds.contains(id)) return;
                  Navigator.of(dctx).pop();
                  unawaited(_rememberStableCar(settings, id, name));
                },
                style: FilledButton.styleFrom(
                    minimumSize: const Size(118, 48)),
                child: const Text('设为我的车',
                    style: TextStyle(fontSize: 16)),
              ),
            ],
          ),
        ],
      ),
    );
    _askDialogRoute = route;
    _askDialogNavigator = nav;
    try {
      await nav.push(route);
    } finally {
      if (_askDialogRoute == route) {
        _askDialogRoute = null;
        _askDialogNavigator = null;
      }
      if (_askDeviceId == id) _askDeviceId = null;
      _askingDialog = false;
    }
  }

  /// Cancels timers/overlays/subscriptions and allows the singleton to be reused
  /// cleanly by a subsequent widget test. Does not close broadcast controllers.
  void resetForTest() {
    _dismissPrompt(callNativeCancel: false);
    _closeAskDialog();
    _lastConnectAt.clear();
    _askedThisSession.clear();
    _nativeConnectedIds.clear();
    _backgroundPromptCarId = null;
    connectedCarId = null;
    connectedCarName = null;
    isCarScreenOpen = false;
    _appInForeground = true;
    _askingDialog = false;
    _pointerInsideBanner = false;
    openCarScreenOverride = null;
    onCarScreenOpened = null;
    _settings = null;
    _library = null;
    _player = null;
  }

  /// Full teardown for per-test instances created by [CarBluetoothService.forTest].
  Future<void> disposeForTest() async {
    if (_disposed) return;
    resetForTest();
    _disposed = true;
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
      _started = false;
    }
    try {
      _channel.setMethodCallHandler(null);
    } catch (_) {}
    await _connectedCtrl.close();
    await _disconnectedCtrl.close();
    super.dispose();
  }

  @override
  void dispose() {
    resetForTest();
    _disposed = true;
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
      _started = false;
    }
    _connectedCtrl.close();
    _disconnectedCtrl.close();
    super.dispose();
  }
}
