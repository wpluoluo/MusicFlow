import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:musicflow_app/core/app_navigator.dart';
import 'package:musicflow_app/core/car_bluetooth_service.dart';
import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';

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
        'playlists': <dynamic>[],
        'liked': <dynamic>[],
        'recent': <dynamic>[],
      };
}

Song _song(String id, String name) => Song(
      id: id,
      name: name,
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

  late MethodChannel channel;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    channel = MethodChannel(
        'musicflow/test_bt_${DateTime.now().microsecondsSinceEpoch}');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'consumeCarLaunchRequest') return false;
      return true;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
  });

  Future<void> pumpHost(
    WidgetTester tester,
    CarBluetoothService service, {
    SettingsStore? settings,
    LibraryStore? store,
    PlayerController? player,
    void Function()? onInnerTapped,
  }) async {
    final engine = _FakeEngine();
    final s = settings ?? SettingsStore();
    final lib = store ?? LibraryStore(engine);
    final pc = player ??
        PlayerController(engine, player: _FakeAudioPlayer());
    service.attach(settings: s, library: lib, player: pc);

    await tester.pumpWidget(
      Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => service.notifyUserInteraction(),
        child: MultiProvider(
          providers: [
            Provider<EngineClient>.value(value: engine),
            ChangeNotifierProvider<LibraryStore>.value(value: lib),
            ChangeNotifierProvider<PlayerController>.value(value: pc),
            ChangeNotifierProvider<SettingsStore>.value(value: s),
          ],
          child: MaterialApp(
            navigatorKey: rootNavigatorKey,
            home: Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: onInnerTapped ?? () {},
                  child: const Text('普通页面按钮'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> cleanUp(WidgetTester tester, CarBluetoothService service) async {
    await tester.pump(const Duration(seconds: 6));
    service.resetForTest();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    await service.disposeForTest();
  }

  testWidgets('已记住车机连上弹 10 秒提示；点外部触摸取消倒计时转手动提示且不再自动进入',
      (tester) async {
    final settings = SettingsStore();
    await tester.pump();
    settings.rememberCar('car-mac-1', '我的爱车');
    final service = CarBluetoothService.forTest(channel: channel);
    var entered = 0;
    service.openCarScreenOverride = () async => entered++;

    await pumpHost(tester, service, settings: settings);
    service.handleBluetoothEvent(
        type: 'connected', id: 'car-mac-1', name: 'BT-Car');
    await tester.pump();

    expect(find.byKey(const Key('car_bt_prompt_banner')), findsOneWidget);
    expect(service.isCountdownActive, isTrue);
    expect(service.isManualPrompt, isFalse);

    await tester.pump(const Duration(seconds: 3));
    expect(service.promptProgress, greaterThan(0.2));
    expect(service.promptProgress, lessThan(0.5));

    // Tap outside the banner (far below its rect).
    await tester.tapAt(const Offset(200, 520));
    await tester.pump();

    expect(service.isCountdownActive, isFalse);
    expect(service.isManualPrompt, isTrue);
    expect(service.isPromptShowing, isTrue);
    expect(find.text('已暂停自动进入，可手动打开车载模式'), findsOneWidget);

    await tester.pump(const Duration(seconds: 15));
    expect(entered, 0, reason: 'manual-cancelled banner never auto-enters');

    await tester.tap(find.byKey(const Key('car_bt_prompt_enter')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(entered, 1);
    expect(service.isPromptShowing, isFalse);

    await cleanUp(tester, service);
  });

  testWidgets('点击提示条自身区域不取消倒计时，10 秒无操作自动进入', (tester) async {
    final settings = SettingsStore();
    await tester.pump();
    settings.rememberCar('car-2', '公司的车');
    final service = CarBluetoothService.forTest(channel: channel);
    var entered = 0;
    service.openCarScreenOverride = () async => entered++;

    await pumpHost(tester, service, settings: settings);
    service.handleBluetoothEvent(
        type: 'connected', id: 'car-2', name: 'CorpCar');
    await tester.pump();

    // Tap the banner's own title text (non-button area inside banner).
    await tester.tap(find.text('已连接「公司的车」'));
    await tester.pump();

    expect(service.isCountdownActive, isTrue,
        reason: 'pointer inside banner must not cancel countdown');
    expect(service.isManualPrompt, isFalse);

    await tester.pump(const Duration(seconds: 10, milliseconds: 400));
    await tester.pump();
    expect(entered, 1);
    expect(service.isPromptShowing, isFalse);
    expect(service.connectedCarName, '公司的车');

    await cleanUp(tester, service);
  });

  testWidgets('首次未知设备只问一次可设为我的车或拉黑，绝不自动进车载', (tester) async {
    final settings = SettingsStore();
    await tester.pump();
    final service = CarBluetoothService.forTest(channel: channel);
    var entered = 0;
    service.openCarScreenOverride = () async => entered++;

    await pumpHost(tester, service, settings: settings);

    service.handleBluetoothEvent(
        type: 'connected', id: 'bt-headset', name: '降噪耳机');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('设为我的车'), findsOneWidget);
    expect(find.text('忽略'), findsOneWidget);
    expect(find.text('不再提示'), findsOneWidget);
    expect(entered, 0);

    await tester.tap(find.byKey(const Key('car_first_ask_never')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(settings.ignoredBluetoothDevices, contains('bt-headset'));
    expect(find.byType(AlertDialog), findsNothing);

    await tester.pump(const Duration(seconds: 5));
    service.handleBluetoothEvent(
        type: 'connected', id: 'bt-headset', name: '降噪耳机');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(AlertDialog), findsNothing,
        reason: 'ignored device never prompts again');

    service.handleBluetoothEvent(
        type: 'connected', id: 'bt-speaker', name: '蓝牙音箱');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('设为我的车'), findsOneWidget);

    await tester.tap(find.byKey(const Key('car_first_ask_remember')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(settings.rememberedCars['bt-speaker'], '蓝牙音箱');
    expect(entered, 0, reason: 'marking as car does not itself auto-enter');

    await tester.pump(const Duration(seconds: 11));
    expect(entered, 0);

    await cleanUp(tester, service);
  });

  testWidgets('HFP/A2DP 重复连接去重；断连取消提示并广播断连事件', (tester) async {
    final settings = SettingsStore();
    await tester.pump();
    settings.rememberCar('car-dedup', '家用车');
    final service = CarBluetoothService.forTest(channel: channel);
    final disconnected = <String>[];
    final sub = service.carDisconnectedEvents.listen(disconnected.add);
    addTearDown(sub.cancel);

    await pumpHost(tester, service, settings: settings);
    service.handleBluetoothEvent(
        type: 'connected', id: 'car-dedup', name: 'Car');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    service.handleBluetoothEvent(
        type: 'connected', id: 'car-dedup', name: 'Car');
    await tester.pump();

    expect(find.byKey(const Key('car_bt_prompt_banner')), findsOneWidget);

    service.handleBluetoothEvent(
        type: 'disconnected', id: 'car-dedup', name: 'Car');
    await tester.pump();
    expect(service.isPromptShowing, isFalse);
    expect(service.connectedCarId, isNull);
    expect(disconnected, ['car-dedup']);

    await cleanUp(tester, service);
  });

  testWidgets('后台连车走原生 10 秒调度而非前台弹窗；拉起后按开关续播', (tester) async {
    final nativeCalls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      nativeCalls.add(call.method);
      if (call.method == 'consumeCarLaunchRequest') return false;
      return true;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final settings = SettingsStore();
    await tester.pump();
    settings.rememberCar('car-bg', '夜间通勤车');
    settings.setCarAutoPlayOnConnect(true);
    settings.setCarAutoPlaySource('resume');

    final engine = _FakeEngine();
    final pc = PlayerController(engine, player: _FakeAudioPlayer());
    addTearDown(pc.dispose);
    await pc.playQueue([_song('a', '稻香'), _song('b', '晴天')], 1);
    await pc.player.pause();
    expect(pc.audioRunning, isFalse);
    expect(pc.currentSong?.id, 'b');

    final service = CarBluetoothService.forTest(channel: channel);
    var entered = 0;
    service.openCarScreenOverride = () async => entered++;
    await pumpHost(tester, service,
        settings: settings, player: pc);
    // Re-attach player since pumpHost default created its own when not given.
    service.attach(
        settings: settings, library: LibraryStore(engine), player: pc);

    service.setAppForeground(false);
    service.handleBluetoothEvent(
        type: 'connected', id: 'car-bg', name: '夜间通勤车');
    await tester.pump(const Duration(milliseconds: 100));

    expect(service.isPromptShowing, isFalse);
    expect(nativeCalls, contains('scheduleBackgroundCarOpen'));

    await service.handleCarLaunchRequest();
    await tester.pump(const Duration(milliseconds: 100));
    expect(entered, 1);
    expect(pc.audioRunning, isTrue, reason: 'auto-play resume turned on');
    expect(pc.currentSong?.id, 'b');

    await cleanUp(tester, service);
  });

  testWidgets('其他 App 正在出声时连车不自动续播，避免抢占短视频与别的音乐', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'consumeCarLaunchRequest') return false;
      // Something else is audible right now (short video, radio, player).
      if (call.method == 'canAutoPlayAudio') return false;
      return true;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final settings = SettingsStore();
    await tester.pump();
    settings.rememberCar('car-other', '通勤车');
    settings.setCarAutoPlayOnConnect(true);
    settings.setCarAutoPlaySource('resume');

    final engine = _FakeEngine();
    final pc = PlayerController(engine, player: _FakeAudioPlayer());
    addTearDown(pc.dispose);
    await pc.playQueue([_song('a', '稻香')], 0);
    await pc.player.pause();
    expect(pc.audioRunning, isFalse);

    final service = CarBluetoothService.forTest(channel: channel);
    var entered = 0;
    service.openCarScreenOverride = () async => entered++;
    await pumpHost(tester, service, settings: settings, player: pc);
    service.attach(
        settings: settings, library: LibraryStore(engine), player: pc);

    await service.handleCarLaunchRequest();
    await tester.pump(const Duration(milliseconds: 100));
    expect(entered, 1);
    expect(pc.audioRunning, isFalse,
        reason: 'other audio is playing: MusicFlow must stay silent');

    await cleanUp(tester, service);
  });
}
