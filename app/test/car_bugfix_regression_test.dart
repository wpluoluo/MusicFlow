import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:musicflow_app/core/app_navigator.dart';
import 'package:musicflow_app/core/car_bluetooth_service.dart';
import 'package:musicflow_app/core/car_voice_bridge.dart';
import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/ui/screens/car_mode_screen.dart';

class _FakeAudioPlayer extends AudioPlayer {
  bool _playing = false;
  final _stateCtrl = StreamController<PlayerState>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();

  void _emit() =>
      _stateCtrl.add(PlayerState(_playing, ProcessingState.ready));

  @override
  bool get playing => _playing;

  @override
  ProcessingState get processingState => ProcessingState.ready;

  @override
  Duration? get duration => const Duration(seconds: 180);

  @override
  Stream<PlayerState> get playerStateStream => _stateCtrl.stream;

  @override
  Stream<ProcessingState> get processingStateStream =>
      _stateCtrl.stream.map((s) => s.processingState).distinct();

  @override
  Stream<Duration> get positionStream => _posCtrl.stream;

  @override
  Stream<double> get volumeStream => const Stream.empty();

  @override
  Future<Duration?> setUrl(String url,
          {Map<String, String>? headers,
          Duration? initialPosition,
          bool preload = true,
          dynamic tag}) async =>
      const Duration(seconds: 180);

  @override
  Future<void> play() async {
    _playing = true;
    _emit();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _emit();
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _emit();
  }

  @override
  Future<void> setLoopMode(LoopMode mode) async {}

  @override
  Future<void> setVolume(double v) async {}

  @override
  Future<void> setSpeed(double s) async {}

  @override
  Future<void> seek(Duration? position, {int? index}) async {}

  @override
  Future<void> dispose() async {
    await _stateCtrl.close();
    await _posCtrl.close();
  }
}

class _FakeEngine extends EngineClient {
  _FakeEngine() : super(port: 1);

  final List<Map<String, dynamic>> playlists = [
    {'id': 'pl-1', 'name': '通勤', 'count': 0, 'tracks': <dynamic>[]},
  ];

  @override
  Future<Resolved> resolve(Song song) async => Resolved(
        url: 'https://example.com/${song.id}.mp3',
        lyric: '',
        source: 'netease',
        cover: '',
        bitrate: 128,
      );

  @override
  Future<void> recordPlay(Song song) async {}

  @override
  Future<Map<String, dynamic>> library() async => {
        'playlists': playlists,
        'liked': <dynamic>[],
        'recent': <dynamic>[],
      };
}

Song _song() => Song(
      id: 's1',
      name: '晴天',
      artist: '周杰伦',
      album: '叶惠美',
      duration: 180,
      source: 'netease',
      cover: '',
      bitrate: 0,
      isVip: false,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  var seq = 0;

  late MethodChannel channel;
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall call) mockResponder;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CarVoiceBridge.resetForTest();
    CarBluetoothService.instance.resetForTest();
    CarBluetoothService.instance.isCarScreenOpen = false;
    seq++;
    channel = MethodChannel('musicflow/test_bt_regr_$seq');
    calls = <MethodCall>[];
    mockResponder = (call) async {
      if (call.method == 'consumeCarLaunchRequest') return false;
      if (call.method == 'getConnectedBluetoothDevices') return <dynamic>[];
      return true;
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return mockResponder(call);
    });
  });

  tearDown(() async {
    CarBluetoothService.instance.resetForTest();
    CarVoiceBridge.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> pumpServiceHost(
    WidgetTester tester,
    CarBluetoothService service, {
    required SettingsStore settings,
    LibraryStore? lib,
    PlayerController? pc,
    bool attachRootKey = true,
  }) async {
    final engine = _FakeEngine();
    final library = lib ?? LibraryStore(engine);
    final player = pc ?? PlayerController(engine, player: _FakeAudioPlayer());
    service.attach(settings: settings, library: library, player: player);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider<LibraryStore>.value(value: library),
          ChangeNotifierProvider<PlayerController>.value(value: player),
          ChangeNotifierProvider<SettingsStore>.value(value: settings),
        ],
        child: MaterialApp(
          navigatorKey: attachRootKey ? rootNavigatorKey : null,
          home: const Scaffold(body: Center(child: Text('底层主页'))),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> cleanService(
      WidgetTester tester, CarBluetoothService service) async {
    service.resetForTest();
    CarBluetoothService.instance.resetForTest();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
    await service.disposeForTest();
  }

  testWidgets('1. 提示条 insert 后同帧取消或断连不会残留孤儿 OverlayEntry，也不会自动进入',
      (tester) async {
    final settings = SettingsStore();
    await tester.pump();
    settings.rememberCar('car-1', '我的爱车');
    final service = CarBluetoothService.forTest(channel: channel);
    var entered = 0;
    service.openCarScreenOverride = () async => entered++;
    await pumpServiceHost(tester, service, settings: settings);

    // Same frame: insert then cancel BEFORE the overlay ever builds.
    service.showConnectCountdown('car-1', '我的爱车');
    expect(service.isPromptShowing, isTrue);
    service.cancelPrompt();
    expect(service.isPromptShowing, isFalse);
    await tester.pump();
    expect(find.byKey(const Key('car_bt_prompt_banner')), findsNothing);
    expect(find.textContaining('秒后自动进入车载模式'), findsNothing);
    await tester.pump(const Duration(seconds: 11));
    expect(entered, 0);

    // Same frame: insert then disconnect BEFORE build.
    service.showConnectCountdown('car-1', '我的爱车');
    service.handleBluetoothEvent(
        type: 'disconnected', id: 'car-1', name: '我的爱车');
    await tester.pump();
    expect(find.byKey(const Key('car_bt_prompt_banner')), findsNothing);
    expect(service.isPromptShowing, isFalse);
    await tester.pump(const Duration(seconds: 11));
    expect(entered, 0);

    await cleanService(tester, service);
  });

  testWidgets('2. 后台排程 10s 拉起后回到前台取消原生调度、清空待拉起标记且不重复拉起',
      (tester) async {
    final settings = SettingsStore();
    await tester.pump();
    settings.rememberCar('car-bg', '夜间通勤车');
    final service = CarBluetoothService.forTest(channel: channel);
    var entered = 0;
    service.openCarScreenOverride = () async => entered++;
    await pumpServiceHost(tester, service, settings: settings);

    service.setAppForeground(false);
    service.handleBluetoothEvent(
        type: 'connected', id: 'car-bg', name: '夜间通勤车');
    await tester.pump(const Duration(seconds: 1));

    expect(service.isPromptShowing, isFalse);
    expect(calls.where((c) => c.method == 'scheduleBackgroundCarOpen'),
        hasLength(1));

    service.setAppForeground(true);
    await tester.pump();
    expect(calls.where((c) => c.method == 'cancelBackgroundCarOpen'),
        isNotEmpty);
    // Foreground prompt re-shown for the still-connected remembered car; cancel
    // it so we can verify no background launch fires over 11s.
    expect(service.isPromptShowing, isTrue);
    service.cancelPrompt();
    await tester.pump();
    await tester.pump(const Duration(seconds: 11));

    expect(entered, 0);
    expect(calls.where((c) => c.method == 'scheduleBackgroundCarOpen'),
        hasLength(1));

    await cleanService(tester, service);
  });

  testWidgets('3. 无 rootNavigator/Overlay 时 showConnectCountdown 直接返回不建静默 Timer',
      (tester) async {
    final settings = SettingsStore();
    await tester.pump();
    settings.rememberCar('car-noov', '测试车');
    final service = CarBluetoothService.forTest(channel: channel);
    var entered = 0;
    service.openCarScreenOverride = () async => entered++;
    await pumpServiceHost(tester, service,
        settings: settings, attachRootKey: false);
    expect(rootNavigatorKey.currentState, isNull);

    service.showConnectCountdown('car-noov', '测试车');
    expect(service.isPromptShowing, isFalse);
    expect(service.isCountdownActive, isFalse);
    await tester.pump(const Duration(seconds: 11));
    expect(entered, 0);
    expect(service.connectedCarId, isNull);

    await cleanService(tester, service);
  });

  testWidgets('4. 4s 防抖内快速重连立即恢复 connectedCarId，车载页 2.5s 后不误弹断连弹窗',
      (tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.reset());

    final service = CarBluetoothService.instance;
    final settings = SettingsStore();
    settings.rememberCar('car-fast', '快车');
    final engine = _FakeEngine();
    final store = LibraryStore(engine);
    final pc = PlayerController(engine, player: _FakeAudioPlayer());
    addTearDown(pc.dispose);
    await pc.playQueue([_song()], 0);
    service.attach(settings: settings, library: store, player: pc);
    final connEvents = <String>[];
    final sub = service.carConnectedEvents.listen(connEvents.add);
    addTearDown(sub.cancel);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<PlayerController>.value(value: pc),
          ChangeNotifierProvider<SettingsStore>.value(value: settings),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(ctx).push(
                      MaterialPageRoute(builder: (_) => const CarModeScreen())),
                  child: const Text('进入车载'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入车载'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    expect(find.byType(CarModeScreen), findsOneWidget);

    // t=0 connect.
    service.handleBluetoothEvent(
        type: 'connected', id: 'car-fast', name: '快车');
    await tester.pump(const Duration(milliseconds: 100));
    expect(service.connectedCarId, 'car-fast');
    expect(connEvents, hasLength(1));

    // Duplicate profile callback within 4s must not re-emit connected event.
    await tester.pump(const Duration(milliseconds: 500));
    service.handleBluetoothEvent(
        type: 'connected', id: 'car-fast', name: '快车');
    await tester.pump();
    expect(connEvents, hasLength(1));

    // t~1s disconnect -> connectedCarId cleared.
    service.handleBluetoothEvent(
        type: 'disconnected', id: 'car-fast', name: '快车');
    await tester.pump(const Duration(milliseconds: 100));
    expect(service.connectedCarId, isNull);

    // t~2s reconnect within 4s debounce of the first connect.
    await tester.pump(const Duration(milliseconds: 900));
    service.handleBluetoothEvent(
        type: 'connected', id: 'car-fast', name: '快车');
    await tester.pump(const Duration(milliseconds: 100));
    expect(service.connectedCarId, 'car-fast',
        reason: 'reconnect restores state immediately despite 4s debounce');
    expect(connEvents, hasLength(2));

    await tester.pump(const Duration(seconds: 3));
    expect(find.text('车机蓝牙已断开'), findsNothing);
    expect(find.byType(CarModeScreen), findsOneWidget);

    service.resetForTest();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('5a. 首次确认设为我的车时请求权限并重拉稳定 MAC 持久化，空列表回退原稳定 id',
      (tester) async {
    mockResponder = (call) async {
      if (call.method == 'requestBluetoothPermissions') return true;
      if (call.method == 'getConnectedBluetoothDevices') {
        return <dynamic>[
          {'id': 'a2dp:7', 'name': '我的车载音响'},
          {'id': 'AA:BB:CC:DD:EE:FF', 'name': '我的车载音响'},
        ];
      }
      if (call.method == 'consumeCarLaunchRequest') return false;
      return true;
    };
    final settings = SettingsStore();
    await tester.pump();
    final service = CarBluetoothService.forTest(channel: channel);
    await pumpServiceHost(tester, service, settings: settings);

    service.handleBluetoothEvent(
        type: 'connected', id: 'a2dp:7', name: '我的车载音响');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('car_first_ask_remember')), findsOneWidget);

    await tester.tap(find.byKey(const Key('car_first_ask_remember')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(settings.rememberedCars.containsKey('a2dp:7'), isFalse);
    expect(settings.rememberedCars['AA:BB:CC:DD:EE:FF'], '我的车载音响');
    expect(calls.any((c) => c.method == 'requestBluetoothPermissions'), isTrue);

    // Re-pull returns empty list -> stable original id is still kept.
    mockResponder = (call) async {
      if (call.method == 'requestBluetoothPermissions') return true;
      if (call.method == 'getConnectedBluetoothDevices') return <dynamic>[];
      return true;
    };
    service.handleBluetoothEvent(
        type: 'connected', id: '11:22:33:44:55:66', name: '第二台车');
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    await tester.tap(find.byKey(const Key('car_first_ask_remember')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(settings.rememberedCars['11:22:33:44:55:66'], '第二台车');

    await cleanService(tester, service);
  });

  testWidgets('5b. 权限拒绝只剩 a2dp 易变 id 时不持久化脏键，已有 a2dp 键不参与自动识别',
      (tester) async {
    mockResponder = (call) async {
      if (call.method == 'requestBluetoothPermissions') return false;
      if (call.method == 'getConnectedBluetoothDevices') {
        return <dynamic>[
          {'id': 'a2dp:7', 'name': '车载音响'}
        ];
      }
      if (call.method == 'consumeCarLaunchRequest') return false;
      return true;
    };
    final settings = SettingsStore();
    await tester.pump();
    final service = CarBluetoothService.forTest(channel: channel);
    await pumpServiceHost(tester, service, settings: settings);

    service.handleBluetoothEvent(
        type: 'connected', id: 'a2dp:7', name: '车载音响');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('car_first_ask_remember')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(settings.rememberedCars.containsKey('a2dp:7'), isFalse);

    settings.rememberedCars['a2dp:8'] = '历史脏记录';
    service.handleBluetoothEvent(
        type: 'connected', id: 'a2dp:8', name: '历史脏记录');
    await tester.pump(const Duration(milliseconds: 100));
    expect(service.connectedCarId, isNull);
    expect(service.isPromptShowing, isFalse);
    expect(calls.any((c) => c.method == 'scheduleBackgroundCarOpen'), isFalse);

    await cleanService(tester, service);
  });

  testWidgets('6a. 倒计时横幅与首次询问互斥；进入车机前主动关闭询问弹窗不压栈',
      (tester) async {
    final settings = SettingsStore();
    await tester.pump();
    settings.rememberCar('car-mut', '互斥测试车');
    final service = CarBluetoothService.forTest(channel: channel);
    await pumpServiceHost(tester, service, settings: settings);

    service.handleBluetoothEvent(
        type: 'connected', id: 'car-mut', name: '互斥测试车');
    await tester.pump();
    expect(service.isPromptShowing, isTrue);
    expect(find.byKey(const Key('car_bt_prompt_banner')), findsOneWidget);

    // Unknown device connects while banner is counting -> banner removed, dialog shown.
    service.handleBluetoothEvent(
        type: 'connected', id: 'unknown-1', name: '陌生耳机');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(service.isPromptShowing, isFalse);
    expect(find.byKey(const Key('car_bt_prompt_banner')), findsNothing);
    expect(find.text('设为我的车'), findsOneWidget);

    // Enter car mode while ask dialog is open -> dialog popped, CarModeScreen on top.
    await service.handleCarLaunchRequest();
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.byType(CarModeScreen), findsOneWidget);
    expect(find.text('设为我的车'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);

    CarVoiceBridge.onExitCarScreen?.call();
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.byType(CarModeScreen), findsNothing);
    expect(find.text('底层主页'), findsOneWidget);

    await cleanService(tester, service);
  });

  testWidgets('6b. 询问弹窗打开期间该设备断开自动关弹窗且不落盘，_askingDialog 时不出倒计时横幅',
      (tester) async {
    final settings = SettingsStore();
    await tester.pump();
    settings.rememberCar('car-remembered-2', '第二辆车');
    final service = CarBluetoothService.forTest(channel: channel);
    await pumpServiceHost(tester, service, settings: settings);

    service.handleBluetoothEvent(
        type: 'connected', id: 'bt-temp', name: '临时耳机');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('设为我的车'), findsOneWidget);

    // Remembered car connects while ask dialog is open -> no banner stacked.
    service.handleBluetoothEvent(
        type: 'connected', id: 'car-remembered-2', name: '第二辆车');
    await tester.pump();
    expect(service.isPromptShowing, isFalse);
    expect(service.connectedCarId, 'car-remembered-2');
    expect(find.text('设为我的车'), findsOneWidget);

    // Disconnect the asked device -> dialog auto closes and nothing persisted.
    service.handleBluetoothEvent(
        type: 'disconnected', id: 'bt-temp', name: '临时耳机');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AlertDialog), findsNothing);
    expect(settings.rememberedCars.containsKey('bt-temp'), isFalse);

    await cleanService(tester, service);
  });

  Future<void> bootCarScreenWithHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.reset());

    final settings = SettingsStore();
    settings.rememberCar('car-exit', '我的车');
    final engine = _FakeEngine();
    final store = LibraryStore(engine);
    final pc = PlayerController(engine, player: _FakeAudioPlayer());
    await pc.playQueue([_song()], 0);
    addTearDown(pc.dispose);
    CarBluetoothService.instance.attach(
        settings: settings, library: store, player: pc);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<PlayerController>.value(value: pc),
          ChangeNotifierProvider<SettingsStore>.value(value: settings),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(ctx).push(
                      MaterialPageRoute(builder: (_) => const CarModeScreen())),
                  child: const Text('进入车载'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入车载'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('8a. 弹窗开着时退出车载回调同时关掉弹窗与车载页、保留底层主页且不停音乐',
      (tester) async {
    await bootCarScreenWithHome(tester);

    // Case 1: source picker dialog open.
    await tester.tap(find.text('选歌/歌单'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('选择播放内容'), findsOneWidget);
    CarVoiceBridge.onExitCarScreen?.call();
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.byType(CarModeScreen), findsNothing);
    expect(find.text('选择播放内容'), findsNothing);
    expect(find.text('进入车载'), findsOneWidget);

    // Case 2: disconnect dialog open.
    await tester.tap(find.text('进入车载'));
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    CarBluetoothService.instance.handleBluetoothEvent(
        type: 'disconnected', id: 'car-exit', name: '我的车');
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('车机蓝牙已断开'), findsOneWidget);

    CarVoiceBridge.onExitCarScreen?.call();
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.byType(CarModeScreen), findsNothing);
    expect(find.text('车机蓝牙已断开'), findsNothing);
    expect(find.text('进入车载'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('8b. 断连弹窗重连自动关闭，再次断开与重复断开最多只有一个弹窗', (tester) async {
    await bootCarScreenWithHome(tester);
    final service = CarBluetoothService.instance;

    service.handleBluetoothEvent(
        type: 'connected', id: 'car-exit', name: '我的车');
    await tester.pump(const Duration(milliseconds: 100));
    service.handleBluetoothEvent(
        type: 'disconnected', id: 'car-exit', name: '我的车');
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('车机蓝牙已断开'), findsOneWidget);

    // Reconnect closes old dialog.
    service.handleBluetoothEvent(
        type: 'connected', id: 'car-exit', name: '我的车');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('车机蓝牙已断开'), findsNothing);

    // Disconnect again -> exactly one dialog; extra disconnect while dialog
    // open does not stack another.
    service.handleBluetoothEvent(
        type: 'disconnected', id: 'car-exit', name: '我的车');
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('车机蓝牙已断开'), findsOneWidget);

    service.handleBluetoothEvent(
        type: 'disconnected', id: 'car-exit', name: '我的车');
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('车机蓝牙已断开'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('9. 640x360 与 600x340（含上下 24 安全区）紧凑横屏无溢出且关键按钮可用',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => tester.view.reset());

    for (final size in const [Size(640, 360), Size(600, 340)]) {
      for (final inset in const [false, true]) {
        tester.view.reset();
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        final engine = _FakeEngine();
        final store = LibraryStore(engine);
        final pc = PlayerController(engine, player: _FakeAudioPlayer());
        await pc.playQueue([_song()], 0);
        addTearDown(pc.dispose);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              Provider<EngineClient>.value(value: engine),
              ChangeNotifierProvider<LibraryStore>.value(value: store),
              ChangeNotifierProvider<PlayerController>.value(value: pc),
              ChangeNotifierProvider<SettingsStore>(
                  create: (_) => SettingsStore()),
            ],
            child: MaterialApp(
              builder: inset
                  ? (ctx, child) => MediaQuery(
                        data: MediaQuery.of(ctx).copyWith(
                          padding: const EdgeInsets.only(top: 24, bottom: 24),
                        ),
                        child: child!,
                      )
                  : null,
              home: const CarModeScreen(),
            ),
          ),
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        expect(tester.takeException(), isNull,
            reason: 'overflow at $size withSafeArea=$inset');
        expect(find.byKey(const Key('car_exit_button')), findsOneWidget);
        expect(find.byKey(const Key('car_play_pause')), findsOneWidget);
        expect(find.text('加歌单'), findsOneWidget);
        expect(find.text('下载'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 6));
      }
    }
  });
}
