import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:musicflow_app/core/car_bluetooth_service.dart';
import 'package:musicflow_app/core/car_voice_bridge.dart';
import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/ui/screens/car_mode_screen.dart';

/// Stand-in for the platform audio backend (just_audio has none in tests).
class _FakeAudioPlayer extends AudioPlayer {
  bool _playing = false;
  ProcessingState _state = ProcessingState.idle;
  static const Duration _duration = Duration(seconds: 269);

  final _stateCtrl = StreamController<PlayerState>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();

  void _emit() => _stateCtrl.add(PlayerState(_playing, _state));

  @override
  bool get playing => _playing;

  @override
  ProcessingState get processingState => _state;

  @override
  Duration? get duration => _duration;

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
      dynamic tag}) async {
    _state = ProcessingState.ready;
    _emit();
    return _duration;
  }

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
    _state = ProcessingState.idle;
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

  final List<Song> likedSongs = [];
  final List<Map<String, dynamic>> playlists = [
    {
      'id': 'pl-1',
      'name': '通勤',
      'count': 2,
      'tracks': <dynamic>[],
    },
    {
      'id': 'pl-2',
      'name': '摇滚',
      'count': 5,
      'tracks': <dynamic>[],
    },
  ];

  int toggleLikeCalls = 0;
  final List<String> addedTo = [];
  final List<String> createdNames = [];
  int downloadCalls = 0;
  Completer<void>? downloadGate;
  bool failAdd = false;

  @override
  Future<Resolved> resolve(Song song) async => Resolved(
        url: 'https://example.com/${song.id}.mp3',
        lyric: '[00:00.00]故事的小黄花\n[00:10.00]从出生那年就飘着',
        source: 'netease',
        cover: '',
        bitrate: 128,
      );

  @override
  Future<void> recordPlay(Song song) async {}

  @override
  Future<String> startDownload(Song song, {String? dir}) async => '';

  @override
  Future<Map<String, dynamic>> library() async {
    return {
      'playlists': playlists,
      'liked': [
        for (final s in likedSongs) {'song': s.toJson()},
      ],
      'recent': <dynamic>[],
    };
  }

  @override
  Future<bool> toggleLike(Song song) async {
    toggleLikeCalls++;
    final i = likedSongs.indexWhere((s) => s.key == song.key);
    if (i >= 0) {
      likedSongs.removeAt(i);
      return false;
    }
    likedSongs.add(song);
    return true;
  }

  @override
  Future<bool> addToPlaylist(String id, Song song) async {
    if (failAdd) return false;
    for (final pl in playlists) {
      if (pl['id'] == id) {
        (pl['tracks'] as List).add(song.toJson());
        pl['count'] = (pl['tracks'] as List).length;
        addedTo.add('$id:${song.id}');
        return true;
      }
    }
    return false;
  }

  @override
  Future<UserPlaylist> createPlaylist(String name) async {
    createdNames.add(name);
    final row = <String, dynamic>{
      'id': 'pl-new-${playlists.length}',
      'name': name,
      'count': 0,
      'tracks': <dynamic>[],
    };
    playlists.add(row);
    return UserPlaylist.fromJson(row);
  }

  @override
  Future<DownloadResult> download(Song song,
      {String? dir, bool embedLyric = true}) async {
    downloadCalls++;
    if (downloadGate != null) await downloadGate!.future;
    return DownloadResult(
      ok: true,
      path: 'C:/music/${song.name}.mp3',
      filename: '${song.name}.mp3',
      bytes: 5 * 1048576,
      skipped: false,
      error: '',
    );
  }
}

Song _song() => Song(
      id: 's1',
      name: '晴天',
      artist: '周杰伦',
      album: '叶惠美',
      duration: 269,
      source: 'netease',
      cover: '',
      bitrate: 0,
      isVip: false,
    );

Future<void> _pumpFrames(WidgetTester tester, [int frames = 14]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  // Flush the beat-grid polling delays and any snackbar timers.
  await tester.pump(const Duration(seconds: 6));
}

Future<(PlayerController, LibraryStore, _FakeEngine)> _boot(
    WidgetTester tester,
    {Size size = const Size(390, 844)}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;

  final engine = _FakeEngine();
  final pc = PlayerController(engine, player: _FakeAudioPlayer());
  await pc.playQueue([_song()], 0);
  final store = LibraryStore(engine);

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<EngineClient>.value(value: engine),
        ChangeNotifierProvider<LibraryStore>.value(value: store),
        ChangeNotifierProvider<PlayerController>.value(value: pc),
        ChangeNotifierProvider<SettingsStore>(
            create: (_) => SettingsStore()),
      ],
      child: const MaterialApp(home: CarModeScreen()),
    ),
  );
  await _pumpFrames(tester);
  return (pc, store, engine);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('喜欢按钮切换喜欢状态并调用引擎接口', (tester) async {
    final (pc, store, engine) = await _boot(tester);
    addTearDown(pc.dispose);
    addTearDown(() => tester.view.reset());

    expect(find.text('喜欢'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);

    await tester.tap(find.text('喜欢'));
    await _pumpFrames(tester);

    expect(engine.toggleLikeCalls, 1);
    expect(store.isLiked(_song()), isTrue);
    expect(find.text('已喜欢'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);

    await tester.tap(find.text('已喜欢'));
    await _pumpFrames(tester);

    expect(engine.toggleLikeCalls, 2);
    expect(store.isLiked(_song()), isFalse);
    expect(find.text('喜欢'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _teardown(tester);
  });

  testWidgets('加歌单弹出大行列表并把当前歌曲加入所选歌单', (tester) async {
    final (pc, _, engine) = await _boot(tester);
    addTearDown(pc.dispose);
    addTearDown(() => tester.view.reset());

    await tester.tap(find.text('加歌单'));
    await _pumpFrames(tester);

    expect(find.text('添加到歌单'), findsOneWidget);
    expect(find.text('通勤'), findsOneWidget);
    expect(find.text('摇滚'), findsOneWidget);
    expect(find.text('新建歌单并添加'), findsOneWidget);

    await tester.tap(find.text('通勤'));
    await _pumpFrames(tester);

    expect(engine.addedTo, contains('pl-1:s1'));
    expect(find.text('新建歌单并添加'), findsNothing,
        reason: 'adding to a playlist should close the sheet');
    expect(find.text('已添加到「通勤」'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _teardown(tester);
  });

  testWidgets('加入歌单失败时关闭弹层并提示重试', (tester) async {
    final (pc, _, engine) = await _boot(tester);
    addTearDown(pc.dispose);
    addTearDown(() => tester.view.reset());

    engine.failAdd = true;
    await tester.tap(find.text('加歌单'));
    await _pumpFrames(tester);
    await tester.tap(find.text('摇滚'));
    await _pumpFrames(tester);

    expect(engine.addedTo, isEmpty);
    expect(find.text('新建歌单并添加'), findsNothing);
    expect(find.text('添加失败，请重试'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _teardown(tester);
  });

  testWidgets('新建歌单用大字号输入弹窗创建并加入当前歌曲', (tester) async {
    final (pc, _, engine) = await _boot(tester);
    addTearDown(pc.dispose);
    addTearDown(() => tester.view.reset());

    await tester.tap(find.text('加歌单'));
    await _pumpFrames(tester);
    await tester.tap(find.text('新建歌单并添加'));
    await _pumpFrames(tester);

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);

    FilledButton createBtn() => tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '创建'));
    expect(createBtn().onPressed, isNull,
        reason: 'empty playlist name cannot be submitted');

    await tester.enterText(find.byType(TextField), '夜间高速');
    await tester.pump(const Duration(milliseconds: 100));
    expect(createBtn().onPressed, isNotNull);

    await tester.tap(find.text('创建'));
    await _pumpFrames(tester, 24);

    expect(engine.createdNames, ['夜间高速']);
    expect(engine.addedTo, contains('pl-new-2:s1'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('新建歌单并添加'), findsNothing,
        reason: 'after creating and adding, the picker sheet closes');
    expect(find.text('已创建「夜间高速」并添加'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _teardown(tester);
  });

  testWidgets('下载按钮显示下载中并防止连点，完成后提示大小', (tester) async {
    final (pc, _, engine) = await _boot(tester);
    addTearDown(pc.dispose);
    addTearDown(() => tester.view.reset());

    engine.downloadGate = Completer<void>();
    await tester.tap(find.text('下载'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(engine.downloadCalls, 1);
    expect(find.text('下载中'), findsOneWidget);

    await tester.tap(find.text('下载中'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 100));
    expect(engine.downloadCalls, 1, reason: 'busy download ignores re-taps');

    engine.downloadGate!.complete();
    await _pumpFrames(tester);

    expect(find.text('下载'), findsOneWidget);
    expect(find.text('已下载 5.0 MB'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _teardown(tester);
  });

  testWidgets('横竖屏与矮屏横屏布局均无溢出，操作按钮高度不小于 52dp', (tester) async {
    addTearDown(() => tester.view.reset());
    final (pc, _, _) = await _boot(tester);
    addTearDown(pc.dispose);

    const sizes = [
      Size(390, 844),
      Size(360, 640),
      Size(1280, 720),
      Size(800, 480),
      Size(844, 390),
      Size(800, 360),
    ];
    for (final size in sizes) {
      tester.view.physicalSize = size;
      await _pumpFrames(tester, 4);

      expect(find.text('加歌单'), findsOneWidget, reason: '$size missing 加歌单');
      expect(find.text('下载'), findsOneWidget, reason: '$size missing 下载');
      expect(find.text('选歌/歌单'), findsOneWidget,
          reason: '$size missing source entry');

      for (final label in ['喜欢', '加歌单', '下载']) {
        final container = find
            .ancestor(
              of: find.text(label),
              matching: find.byType(Container),
            )
            .first;
        final h = tester.getSize(container).height;
        expect(h, greaterThanOrEqualTo(52),
            reason: '$label touch target too short ($h) at $size');
      }
      expect(tester.takeException(), isNull,
          reason: 'layout overflow at $size');
    }

    await _teardown(tester);
  });
  testWidgets('选曲大卡弹窗支持选曲播放与一键快捷新建歌单不弹键盘', (tester) async {
    final (pc, store, engine) = await _boot(tester);
    addTearDown(pc.dispose);
    addTearDown(() => tester.view.reset());

    final s1 = _song();
    final s2 = Song(
      id: 's2', name: '歌二', artist: '周杰伦', album: '范特西',
      duration: 200, source: 'netease', cover: '', bitrate: 0, isVip: false,
    );
    final s3 = Song(
      id: 's3', name: '歌三', artist: '林俊杰', album: '江南',
      duration: 210, source: 'netease', cover: '', bitrate: 0, isVip: false,
    );
    engine.playlists[0]['tracks'] = [s1.toJson(), s2.toJson(), s3.toJson()];
    engine.playlists[0]['count'] = 3;
    await store.refresh(silent: true);
    store.playlistTracksCache['pl-1'] = [s1, s2, s3];

    await tester.tap(find.text('选歌/歌单'));
    await _pumpFrames(tester);
    expect(find.text('选择播放内容'), findsOneWidget);
    expect(find.text('新建歌单'), findsOneWidget);
    expect(find.text('自定义名称…'), findsOneWidget);
    expect(find.text('继续上次'), findsOneWidget);
    expect(find.text('我喜欢'), findsOneWidget);
    expect(find.text('最近播放'), findsOneWidget);
    expect(find.text('漫游'), findsOneWidget);

    await tester.tap(find.text('选曲').first);
    await _pumpFrames(tester);
    expect(find.text('返回歌单'), findsOneWidget);
    expect(find.textContaining('歌三'), findsOneWidget);

    await tester.tap(find.textContaining('歌三'));
    await _pumpFrames(tester);
    expect(pc.currentSong?.name, '歌三');
    expect(pc.currentIndex, 2);
    expect(find.text('选择播放内容'), findsNothing);

    await tester.tap(find.text('选歌/歌单'));
    await _pumpFrames(tester);
    await tester.tap(find.byKey(const Key('car_quick_create_playlist')));
    await _pumpFrames(tester, 24);

    expect(engine.createdNames, contains('车载歌单'));
    expect(engine.addedTo, contains('pl-new-2:s3'));
    expect(find.byType(TextField), findsNothing,
        reason: 'quick create must not pop keyboard');
    expect(find.text('已创建「车载歌单」并加入当前歌曲'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await _pumpFrames(tester);
    expect(find.text('选择播放内容'), findsNothing);
    expect(tester.takeException(), isNull);

    await _teardown(tester);
  });

  testWidgets('歌词固定双行高度不跳动、麦开关一键切换与语音按钮回调', (tester) async {
    CarVoiceBridge.resetForTest();
    addTearDown(CarVoiceBridge.resetForTest);
    final (pc, _, _) = await _boot(tester);
    addTearDown(pc.dispose);
    addTearDown(() => tester.view.reset());

    final box = find.byKey(const Key('car_lyrics_box'));
    expect(box, findsOneWidget);
    expect(tester.getSize(box).height, 62.0);

    await tester.tap(find.byKey(const Key('car_lyric_toggle')));
    await _pumpFrames(tester, 4);
    expect(find.text('歌词已隐藏'), findsOneWidget);
    expect(tester.getSize(box).height, 62.0);

    await tester.tap(find.byKey(const Key('car_lyric_toggle')));
    await _pumpFrames(tester, 4);
    expect(find.text('歌词已隐藏'), findsNothing);
    expect(tester.getSize(box).height, 62.0);

    await tester.tap(find.byKey(const Key('car_mic_toggle')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(CarVoiceBridge.micEnabled.value, isFalse);
    expect(find.byIcon(Icons.mic_off_rounded), findsOneWidget);

    await tester.tap(find.byKey(const Key('car_mic_toggle')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(CarVoiceBridge.micEnabled.value, isTrue);

    var taps = 0;
    CarVoiceBridge.onVoiceTap = () async => taps++;
    await tester.tap(find.byKey(const Key('car_voice_button')));
    await _pumpFrames(tester, 4);
    expect(taps, 1);

    CarVoiceBridge.onVoiceTap = null;
    await tester.tap(find.byKey(const Key('car_voice_button')));
    await _pumpFrames(tester, 4);
    expect(find.text('语音助手正在初始化或未开启'), findsOneWidget);

    await _teardown(tester);
  });

  testWidgets('空态展示三大按钮与返回且文案唯一', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.reset());

    final engine = _FakeEngine();
    final pc = PlayerController(engine, player: _FakeAudioPlayer());
    addTearDown(pc.dispose);
    final store = LibraryStore(engine);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<PlayerController>.value(value: pc),
          ChangeNotifierProvider<SettingsStore>(
              create: (_) => SettingsStore()),
        ],
        child: const MaterialApp(home: CarModeScreen()),
      ),
    );
    await _pumpFrames(tester);

    expect(find.text('没有正在播放的歌曲'), findsOneWidget);
    expect(find.text('继续上次播放'), findsOneWidget);
    expect(find.text('播放我喜欢的'), findsOneWidget);
    expect(find.text('开始漫游'), findsOneWidget);
    expect(find.text('返回'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _teardown(tester);
  });

  testWidgets('车机断连防抖弹大提示：留在车载或自动退出均不停止音乐', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.reset());
    addTearDown(() => CarBluetoothService.instance.resetForTest());

    final engine = _FakeEngine();
    final pc = PlayerController(engine, player: _FakeAudioPlayer());
    addTearDown(pc.dispose);
    await pc.playQueue([_song()], 0);
    final store = LibraryStore(engine);
    final settings = SettingsStore();
    settings.rememberCar('car-x', '我的车');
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
    await _pumpFrames(tester);
    expect(find.text('选歌/歌单'), findsOneWidget);

    CarBluetoothService.instance.handleBluetoothEvent(
        type: 'disconnected', id: 'car-x', name: '我的车');
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('车机蓝牙已断开'), findsNothing,
        reason: 'debounce window prevents blip prompts');
    await tester.pump(const Duration(milliseconds: 1700));
    await _pumpFrames(tester, 8);
    expect(find.text('车机蓝牙已断开'), findsOneWidget);
    expect(find.text('退出车载（音乐继续播）'), findsOneWidget);
    expect(find.text('留在车载界面'), findsOneWidget);

    await tester.tap(find.text('留在车载界面'));
    await _pumpFrames(tester);
    expect(find.text('车机蓝牙已断开'), findsNothing);
    expect(find.text('选歌/歌单'), findsOneWidget);
    expect(pc.audioRunning, isTrue);

    settings.setCarAutoExitOnDisconnect(true);
    CarBluetoothService.instance.handleBluetoothEvent(
        type: 'disconnected', id: 'car-x', name: '我的车');
    await tester.pump(const Duration(milliseconds: 2700));
    await _pumpFrames(tester);
    expect(find.text('进入车载'), findsOneWidget,
        reason: 'auto-exit pops car screen route');
    expect(pc.audioRunning, isTrue, reason: 'exiting never stops music');

    await _teardown(tester);
  });
}
