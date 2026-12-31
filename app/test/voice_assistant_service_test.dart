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
import 'package:musicflow_app/core/play_mode.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/core/voice_assistant_service.dart';

class _FakeAudioPlayer extends AudioPlayer {
  bool _playing = false;
  double _vol = 0.6;
  final _stateCtrl = StreamController<PlayerState>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();

  void _emit() => _stateCtrl.add(PlayerState(_playing, ProcessingState.ready));

  @override
  bool get playing => _playing;

  @override
  double get volume => _vol;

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
  Stream<double> get volumeStream => const Stream<double>.empty();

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
  Future<void> setVolume(double v) async {
    _vol = v;
  }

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

  final List<String> searchQueries = [];
  List<Song> searchPool = [];
  List<Song> likedSongs = [];
  List<Song> recentSongs = [];
  List<Song> roamSongs = [];
  List<LocalTrack> localSongs = [];
  final List<UserPlaylist> playlists = [];
  final Map<String, List<Song>> tracksById = {};
  Completer<SearchResult>? pendingSearch;
  final List<String> createdNames = [];
  final List<String> addedPairs = [];
  int toggleLikeCount = 0;
  int seq = 1;

  @override
  Future<SearchResult> search(String query,
      {Duration timeout = const Duration(seconds: 4),
      List<String>? sources,
      int page = 1}) async {
    searchQueries.add(query);
    final pending = pendingSearch;
    if (pending != null) return pending.future;
    final list = searchPool
        .where((s) =>
            query.contains(s.name) ||
            s.name.contains(query) ||
            query.contains(s.artist))
        .toList();
    return SearchResult(
      query: query,
      elapsedMs: 1,
      songs: list.isNotEmpty ? list : searchPool,
      failedSources: const [],
      timedOutSources: const [],
    );
  }

  @override
  Future<Resolved> resolve(Song song) async => Resolved(
        url: 'https://example.com/${song.id}.mp3',
        lyric: '',
        source: song.source,
        cover: '',
        bitrate: 128,
      );

  @override
  Future<void> recordPlay(Song song) async {}

  @override
  Future<String> startDownload(Song song, {String? dir}) async => 'job-1';

  @override
  Future<List<Song>> roam({String mode = 'mixed', int limit = 40}) async =>
      List<Song>.of(roamSongs);

  @override
  Future<List<LocalTrack>> localTracks({String? dir}) async =>
      List<LocalTrack>.of(localSongs);

  @override
  Future<List<Song>> playlistTracks(String id) async =>
      List<Song>.of(tracksById[id] ?? const <Song>[]);

  @override
  Future<Map<String, dynamic>> library() async => {
        'playlists': [
          for (final p in playlists)
            {
              'id': p.id,
              'name': p.name,
              'count': (tracksById[p.id] ?? const []).length,
              'updatedAt': 0,
              'tracks': [
                for (final s in tracksById[p.id] ?? const <Song>[]) s.toJson()
              ],
            }
        ],
        'liked': [for (final s in likedSongs) s.toJson()],
        'recent': [for (final s in recentSongs) s.toJson()],
      };

  @override
  Future<UserPlaylist> createPlaylist(String name) async {
    createdNames.add(name);
    final id = 'pl-${seq++}';
    final p = UserPlaylist(
        id: id, name: name, cover: '', count: 0, updatedAt: 0);
    playlists.add(p);
    tracksById[id] = [];
    return p;
  }

  @override
  Future<bool> addToPlaylist(String id, Song song) async {
    tracksById.putIfAbsent(id, () => []).add(song);
    addedPairs.add('$id:${song.name}');
    return true;
  }

  @override
  Future<bool> toggleLike(Song song) async {
    toggleLikeCount++;
    final idx = likedSongs.indexWhere((s) => s.sameTrack(song));
    if (idx >= 0) {
      likedSongs.removeAt(idx);
      return false;
    }
    likedSongs.add(song);
    return true;
  }
}

Song _song(String id, String name, {String artist = '周杰伦'}) => Song(
      id: id,
      name: name,
      artist: artist,
      album: '测试专辑',
      duration: 180,
      source: 'netease',
      cover: '',
      bitrate: 0,
      isVip: false,
    );

LocalTrack _local(String filename) => LocalTrack(
    path: '/tmp/$filename', filename: filename, size: 1024, modTime: 1);

class _Env {
  late VoiceAssistantService svc;
  late MethodChannel channel;
  late SettingsStore settings;
  late _FakeEngine engine;
  late LibraryStore store;
  late PlayerController pc;
  final calls = <MethodCall>[];
  bool speechAvailable = true;
  bool micPermissionGranted = true;
  bool startStandbyResult = true;
  Map<String, dynamic>? offlineStatus;
  bool downloadOfflineResult = true;

  Future<void> cleanUp(WidgetTester tester) async {
    svc.closeOverlayFromUser();
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    svc.resetForTest();
    CarVoiceBridge.resetForTest();
    CarBluetoothService.instance.isCarScreenOpen = false;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    await svc.disposeForTest();
    store.dispose();
    settings.dispose();
    pc.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  var channelSeq = 0;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CarVoiceBridge.resetForTest();
    CarBluetoothService.instance.isCarScreenOpen = false;
  });

  tearDown(() {
    CarVoiceBridge.resetForTest();
    CarBluetoothService.instance.isCarScreenOpen = false;
  });

  Future<_Env> boot(WidgetTester tester) async {
    final env = _Env();
    env.channel = MethodChannel('musicflow/test_voice_${++channelSeq}');
    env.svc = VoiceAssistantService.forTest(channel: env.channel);
    env.engine = _FakeEngine();
    env.settings = SettingsStore();
    env.store = LibraryStore(env.engine);
    env.pc = PlayerController(env.engine, player: _FakeAudioPlayer())
      ..cacheOnPlay = false;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(env.channel, (call) async {
      env.calls.add(call);
      switch (call.method) {
        case 'isSpeechAvailable':
          return env.speechAvailable;
        case 'hasRecordAudioPermission':
        case 'requestRecordAudio':
          return env.micPermissionGranted;
        case 'startStandby':
          return env.startStandbyResult;
        case 'getOfflineAsrStatus':
          return env.offlineStatus;
        case 'downloadOfflineAsrModel':
          return env.downloadOfflineResult;
        default:
          return true;
      }
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(env.channel, null);
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: env.engine),
          ChangeNotifierProvider<SettingsStore>.value(value: env.settings),
          ChangeNotifierProvider<LibraryStore>.value(value: env.store),
          ChangeNotifierProvider<PlayerController>.value(value: env.pc),
        ],
        child: MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: const Scaffold(body: Center(child: Text('首页'))),
        ),
      ),
    );
    await tester.pump();
    env.settings.setVoiceContinuousChat(true);

    env.svc.attach(
        settings: env.settings, library: env.store, player: env.pc);
    await env.svc.start();
    await tester.pump();
    return env;
  }

  Future<void> openStandby(WidgetTester tester, _Env env) async {
    env.settings.setVoiceWakeCarScreen(true);
    env.svc.setCarScreenOpen(true);
    await tester.pump();
    await env.svc.syncFromSettings(force: true);
  }

  Future<void> manualSay(WidgetTester tester, _Env env, String text) async {
    await env.svc.triggerManualVoice();
    await tester.pump();
    expect(env.svc.phase, VoicePhase.listening);
    await env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'command', 'text': text});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  List<String> nativeMethods(_Env env) =>
      [for (final c in env.calls) c.method];

  testWidgets('待机无唤醒词不执行；唤醒词带指令剥前缀直达播放并压音量到 10%', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(true);
    await env.store.refresh(silent: true);
    await openStandby(tester, env);
    await tester.pump();

    expect(env.svc.phase, VoicePhase.standby);

    // Ambient speech without the wake word must never trigger anything.
    await env.svc.handleVoiceEvent({
      'type': 'utterance',
      'mode': 'standby',
      'text': '今天天气真不错我们聊会儿天',
    });
    await tester.pump();
    expect(env.engine.searchQueries, isEmpty);
    expect(env.pc.currentSong, isNull);
    expect(env.svc.phase, VoicePhase.standby);

    await env.pc.setVolume(0.7);
    final target = _song('s1', '晴天', artist: '周杰伦');
    final other = _song('s2', '烟花易冷', artist: '周杰伦');
    env.engine.searchPool = [other, target];

    await env.svc.handleVoiceEvent({
      'type': 'partial',
      'mode': 'standby',
      'text': '小乐小乐播放晴天',
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.engine.searchQueries, isEmpty);
    expect(env.pc.currentSong, isNull);
    expect(env.svc.phase, VoicePhase.standby);

    await env.svc.handleVoiceEvent({
      'type': 'utterance',
      'mode': 'standby',
      'text': '小乐小乐播放晴天',
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(env.pc.currentSong?.name, '晴天');
    expect(env.engine.searchQueries, isNotEmpty);
    expect(env.engine.searchQueries.first, isNot(contains('小乐小乐')));
    expect(env.svc.phase, VoicePhase.speaking);
    expect(env.svc.isDucked, isTrue);
    expect(env.pc.volume, closeTo(0.1, 0.0001));
    expect(find.byKey(const Key('voice_overlay_card')), findsOneWidget);
    expect(find.text('为你播放晴天'), findsOneWidget);

    await env.cleanUp(tester);
  });

  testWidgets('待机 partial 不截断指令也不提前滴声，utterance 才执行一次或进入聆听', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(false);
    env.settings.setVoiceContinuousChat(false);
    final a = _song('p1', '第一首');
    final b = _song('p2', '第二首');
    await env.pc.playQueue([a, b], 0);
    env.engine.searchPool = [_song('s1', '晴天')];
    await openStandby(tester, env);
    await tester.pump();
    expect(env.svc.phase, VoicePhase.standby);

    for (final partial in ['小乐小乐下', '小乐小乐播', '小乐小乐']) {
      await env.svc.handleVoiceEvent({
        'type': 'partial',
        'mode': 'standby',
        'text': partial,
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(env.engine.searchQueries, isEmpty);
      expect(env.pc.currentSong?.name, '第一首');
      expect(env.pc.currentIndex, 0);
      expect(env.svc.phase, VoicePhase.standby);
      expect(nativeMethods(env), isNot(contains('beepThenListen')));
    }

    // One final utterance executes exactly once (index advances 0 -> 1, not wrapping).
    await env.svc.handleVoiceEvent({
      'type': 'utterance',
      'mode': 'standby',
      'text': '小乐小乐下一首',
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.pc.currentIndex, 1);
    expect(env.engine.searchQueries, isEmpty);

    await tester.pump(const Duration(milliseconds: 100));
    expect(env.svc.phase, VoicePhase.standby);
    expect(nativeMethods(env), isNot(contains('beepThenListen')));

    await env.svc.handleVoiceEvent({
      'type': 'utterance',
      'mode': 'standby',
      'text': '小乐小乐',
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.phase, VoicePhase.listening);
    expect(nativeMethods(env), contains('beepThenListen'));

    await env.cleanUp(tester);
  });

  testWidgets('只喊唤醒词“滴”后聆听，实时上屏，裸歌名可播并展示 4 个快捷按钮', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(true);
    await openStandby(tester, env);

    await env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'standby', 'text': '小乐小乐'});
    await tester.pump();

    expect(env.svc.phase, VoicePhase.listening);
    expect(nativeMethods(env), contains('beepThenListen'));
    expect(find.byKey(const Key('voice_overlay_card')), findsOneWidget);
    expect(find.byKey(const Key('voice_quick_liked')), findsOneWidget);
    expect(find.byKey(const Key('voice_quick_next')), findsOneWidget);
    expect(find.byKey(const Key('voice_quick_play_pause')), findsOneWidget);
    expect(find.byKey(const Key('voice_quick_roam')), findsOneWidget);

    await env.svc.handleVoiceEvent(
        {'type': 'partial', 'mode': 'command', 'text': '晴天'});
    await tester.pump();
    expect(env.svc.heardText, '晴天');
    final heard = tester.widget<Text>(find.byKey(const Key('voice_heard_text')));
    expect(heard.data, '晴天');

    env.engine.searchPool = [_song('s1', '晴天')];
    await env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'command', 'text': '晴天'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.pc.currentSong?.name, '晴天');

    await env.cleanUp(tester);
  });

  testWidgets('快捷按钮点击直接执行且不冒泡关闭浮层', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(true);
    final a = _song('a', '歌A');
    final b = _song('b', '歌B');
    env.engine.likedSongs = [a, b];
    env.engine.roamSongs = [b, a];
    await env.store.refresh(silent: true);
    await env.pc.playQueue([a, b], 0);
    await tester.pump();

    await env.svc.triggerManualVoice();
    await tester.pump();
    expect(find.byKey(const Key('voice_overlay_card')), findsOneWidget);

    await tester.tap(find.byKey(const Key('voice_quick_next')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.isOverlayShowing, isTrue);
    expect(find.byKey(const Key('voice_overlay_card')), findsOneWidget);
    expect(env.pc.currentSong?.name, '歌B');

    await tester.tap(find.byKey(const Key('voice_quick_roam')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.isOverlayShowing, isTrue);
    expect(env.pc.currentSong?.name, '歌B');
    expect(env.svc.replyText, '为你播放漫游推荐');

    await tester.tap(find.byKey(const Key('voice_quick_liked')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.isOverlayShowing, isTrue);
    expect(env.pc.currentSong?.name, '歌A');

    await env.cleanUp(tester);
  });

  testWidgets('本地控制类口令不走搜索，喜欢幂等、模糊加歌单、快捷建单加当前', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(false);
    env.settings.setVoiceContinuousChat(false);

    final a = _song('a', '歌A');
    final b = _song('b', '歌B');
    env.engine.likedSongs = [a];
    env.engine.playlists.add(UserPlaylist(
        id: 'p1', name: '通勤路上', cover: '', count: 0, updatedAt: 0));
    env.engine.tracksById['p1'] = [a];
    await env.store.refresh(silent: true);
    await env.pc.setVolume(0.6);
    await env.pc.playQueue([a, b], 0);
    await tester.pump();
    env.engine.searchQueries.clear();

    await manualSay(tester, env, '下一首');
    expect(env.pc.currentIndex, 1);
    await manualSay(tester, env, '上一首');
    expect(env.pc.currentIndex, 0);

    await manualSay(tester, env, '暂停播放');
    expect(env.pc.audioRunning, isFalse);
    await manualSay(tester, env, '继续播放');
    expect(env.pc.audioRunning, isTrue);

    await manualSay(tester, env, '单曲循环');
    expect(env.pc.mode, PlayMode.singleLoop);

    await manualSay(tester, env, '音量调到百分之五十');
    expect(env.pc.volume, closeTo(0.5, 0.0001));
    await manualSay(tester, env, '静音');
    expect(env.pc.volume, 0);
    await manualSay(tester, env, '取消静音');
    expect(env.pc.volume, closeTo(0.5, 0.0001));
    await manualSay(tester, env, '音量调大');
    expect(env.pc.volume, closeTo(0.65, 0.0001));

    // Current song is '歌A' which is already liked -> idempotent.
    final likeCountBefore = env.engine.toggleLikeCount;
    await manualSay(tester, env, '喜欢');
    expect(env.engine.toggleLikeCount, likeCountBefore);
    expect(env.svc.replyText, contains('已经在喜欢列表'));
    await manualSay(tester, env, '取消喜欢');
    expect(env.store.isLiked(a), isFalse);
    await manualSay(tester, env, '喜欢');
    expect(env.store.isLiked(a), isTrue);

    await manualSay(tester, env, '把这首歌加到通勤歌单里');
    expect(env.engine.tracksById['p1']!.length, 2);
    expect(env.svc.replyText, contains('通勤路上'));

    await manualSay(tester, env, '新建歌单叫夜间高速');
    expect(env.store.playlists.any((p) => p.name == '夜间高速'), isTrue);
    final created = env.store.playlists.firstWhere((p) => p.name == '夜间高速');
    expect(env.engine.tracksById[created.id]!.first.name, '歌A');

    await manualSay(tester, env, '播放通勤路上歌单');
    expect(env.pc.queue.length, 2);
    await env.cleanUp(tester);
  });

  testWidgets('播放喜欢/最近/本地库快捷指令走本地库', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(false);
    env.settings.setVoiceContinuousChat(false);

    final a = _song('a', '歌A');
    final b = _song('b', '歌B');
    env.engine.likedSongs = [b, a];
    env.engine.recentSongs = [a, b];
    env.engine.localSongs = [_local('周杰伦 - 晴天.mp3')];
    await env.store.refresh(silent: true);

    await manualSay(tester, env, '播放我喜欢');
    expect(env.pc.currentSong?.name, '歌B');
    expect(env.pc.queue.length, 2);

    await manualSay(tester, env, '最近播放');
    expect(env.pc.currentSong?.name, '歌A');

    await manualSay(tester, env, '播放本地音乐');
    expect(env.pc.currentSong?.name, '晴天');
    expect(env.engine.searchQueries, isEmpty);

    await env.cleanUp(tester);
  });

  testWidgets('8 秒跟随窗口内听不懂不乱搜不乱播，喜欢库强匹配可播，静音超时静默收尾', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(true);
    env.settings.setVoiceContinuousChat(true);
    env.settings.setVoiceWakeCarScreen(true);

    final fav = _song('fav', '晴天');
    env.engine.likedSongs = [fav];
    env.engine.searchPool = [_song('s9', '不相关歌曲')];
    await env.store.refresh(silent: true);
    await env.pc.playQueue([_song('q1', '第一首'), _song('q2', '第二首')], 0);
    env.svc.setCarScreenOpen(true);
    await tester.pump();

    await env.svc.triggerManualVoice();
    await tester.pump();
    await env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'command', 'text': '下一首'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.phase, VoicePhase.speaking);

    // TTS done -> 8s wake-free window.
    await env.svc.handleVoiceEvent({'type': 'ttsDone'});
    await tester.pump();
    expect(env.svc.phase, VoicePhase.listening);
    expect(env.svc.followUpWindowActive, isTrue);
    expect(env.svc.isDucked, isTrue);

    // Gibberish inside follow-up window: no search, helpful reply + 4 buttons.
    final searchesBefore = env.engine.searchQueries.length;
    await env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'command', 'text': '今天晚饭吃了什么呀我们讨论一下'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.engine.searchQueries.length, searchesBefore);
    expect(env.svc.replyText, contains('没太听懂'));
    expect(find.byKey(const Key('voice_quick_liked')), findsOneWidget);
    expect(find.byKey(const Key('voice_quick_roam')), findsOneWidget);

    await env.svc.handleVoiceEvent({'type': 'ttsDone'});
    await tester.pump();
    expect(env.svc.followUpWindowActive, isTrue);

    // Bare liked-song title strongly matching library plays without wake word.
    await env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'command', 'text': '晴天'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.pc.currentSong?.name, '晴天');

    await env.svc.handleVoiceEvent({'type': 'ttsDone'});
    await tester.pump();

    // Result card auto-hides at ~3s, but follow-up mic window keeps running to 8s.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(env.svc.isOverlayShowing, isFalse);
    expect(env.svc.followUpWindowActive, isTrue);

    // Silence timeout inside follow-up window ends quietly without nagging TTS.
    final speaksBefore =
        env.calls.where((c) => c.method == 'speak').length;
    await env.svc.handleVoiceEvent({'type': 'commandTimeout'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.followUpWindowActive, isFalse);
    expect(env.svc.phase, VoicePhase.standby);
    expect(env.svc.isDucked, isFalse);
    expect(env.calls.where((c) => c.method == 'speak').length, speaksBefore);

    // Re-open window and let full 8s elapse naturally.
    await env.svc.triggerManualVoice();
    await tester.pump();
    await env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'command', 'text': '下一首'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await env.svc.handleVoiceEvent({'type': 'ttsDone'});
    await tester.pump();
    expect(env.svc.followUpWindowActive, isTrue);
    await tester.pump(const Duration(seconds: 8, milliseconds: 100));
    await tester.pump();
    expect(env.svc.followUpWindowActive, isFalse);
    expect(env.svc.phase, VoicePhase.standby);
    expect(env.svc.isDucked, isFalse);

    await env.cleanUp(tester);
  });

  testWidgets('浮层点按立即收起恢复音量，手动关闭后忽略迟到的 ttsDone', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(true);
    env.settings.setVoiceContinuousChat(true);

    await env.svc.triggerManualVoice();
    await tester.pump();
    await env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'command', 'text': '下一首'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.phase, VoicePhase.speaking);
    expect(env.svc.isDucked, isTrue);

    // Tap outside the card (backdrop) closes immediately.
    await tester.tapAt(const Offset(30, 30));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.isOverlayShowing, isFalse);
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.followUpWindowActive, isFalse);
    expect(env.svc.isDucked, isFalse);

    // Late TTS completion from cancelled speech must be ignored.
    await env.svc.handleVoiceEvent({'type': 'ttsDone'});
    await tester.pump(const Duration(seconds: 4));
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.followUpWindowActive, isFalse);
    expect(env.svc.isOverlayShowing, isFalse);

    await env.cleanUp(tester);
  });

  testWidgets('一键关麦停止会话清浮层；无系统语音服务与无权限给明确引导', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(true);

    await env.svc.triggerManualVoice();
    await tester.pump();
    expect(env.svc.phase, VoicePhase.listening);

    await env.svc.setMicEnabled(false);
    await tester.pump();
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.isOverlayShowing, isFalse);
    expect(CarVoiceBridge.micEnabled.value, isFalse);

    // Native mic state on from notification button also handled.
    await env.svc.handleVoiceEvent({'type': 'micState', 'enabled': true});
    expect(CarVoiceBridge.micEnabled.value, isTrue);

    // Speech recognizer service missing on device: a compact bottom notice
    // explains it and offers settings, never a full-screen blocking card.
    env.speechAvailable = false;
    await env.svc.triggerManualVoice();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.standbyBlockedByError, isTrue);
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.followUpWindowActive, isFalse);
    expect(env.svc.isDucked, isFalse);
    expect(env.svc.isOverlayShowing, isFalse);
    expect(find.byKey(const Key('voice_overlay_card')), findsNothing);
    expect(find.byKey(const Key('voice_notice_banner')), findsOneWidget);
    expect(find.byKey(const Key('voice_notice_action')), findsOneWidget);

    await tester.tap(find.byKey(const Key('voice_notice_action')));
    await tester.pump();
    expect(nativeMethods(env), contains('openSpeechSettings'));

    // The notice stays until dismissed and must not restart listening.
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(find.byKey(const Key('voice_notice_banner')), findsOneWidget);
    expect(env.svc.phase, VoicePhase.idle);

    // Mic permission denied path.
    await tester.tap(find.byKey(const Key('voice_notice_close')));
    await tester.pump();
    expect(find.byKey(const Key('voice_notice_banner')), findsNothing);
    env.speechAvailable = true;
    env.micPermissionGranted = false;
    await env.svc.triggerManualVoice();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.replyText, contains('麦克风权限'));
    expect(env.svc.isDucked, isFalse);
    expect(find.byKey(const Key('voice_notice_banner')), findsOneWidget);

    await env.cleanUp(tester);
  });

  testWidgets('退出车载只退出界面不停音乐；返回与关闭语音助手各自正确收尾', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(false);
    env.settings.setVoiceContinuousChat(false);

    await env.pc.playQueue([_song('a', '歌A'), _song('b', '歌B')], 0);
    await tester.pump();

    var exited = 0;
    CarVoiceBridge.onExitCarScreen = () => exited++;
    CarBluetoothService.instance.isCarScreenOpen = true;

    await manualSay(tester, env, '退出车载');
    expect(exited, 1);
    expect(env.pc.audioRunning, isTrue);
    expect(env.svc.replyText, contains('音乐继续播放'));

    CarBluetoothService.instance.isCarScreenOpen = false;
    await manualSay(tester, env, '返回');
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.isOverlayShowing, isFalse);
    expect(env.pc.audioRunning, isTrue);

    await manualSay(tester, env, '关闭语音助手');
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.isOverlayShowing, isFalse);
    expect(env.svc.isDucked, isFalse);
    expect(env.pc.audioRunning, isTrue);

    await env.cleanUp(tester);
  });

  testWidgets('小屏横屏车载尺寸浮层卡与 4 快捷按钮无溢出', (tester) async {
    tester.view.physicalSize = const Size(640, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final env = await boot(tester);
    await env.svc.triggerManualVoice();
    await tester.pump();
    expect(find.byKey(const Key('voice_overlay_card')), findsOneWidget);
    expect(find.byKey(const Key('voice_quick_liked')), findsOneWidget);
    expect(find.byKey(const Key('voice_quick_next')), findsOneWidget);
    expect(find.byKey(const Key('voice_quick_play_pause')), findsOneWidget);
    expect(find.byKey(const Key('voice_quick_roam')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await env.cleanUp(tester);
  });

  testWidgets('慢搜索在途时用户关闭浮层取消播放且不重新弹出', (tester) async {
    final env = await boot(tester);
    final slow = _song('slow1', '晴天');
    env.engine.searchPool = [slow];
    final completer = Completer<SearchResult>();
    env.engine.pendingSearch = completer;

    await env.svc.triggerManualVoice();
    await tester.pump();
    unawaited(env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'command', 'text': '播放晴天'}));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(env.svc.phase, VoicePhase.executing);
    expect(env.engine.searchQueries, isNotEmpty);
    expect(env.svc.isOverlayShowing, isTrue);

    env.svc.closeOverlayFromUser();
    await tester.pump();
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.isOverlayShowing, isFalse);

    completer.complete(SearchResult(
      query: '晴天',
      elapsedMs: 1,
      songs: [slow],
      failedSources: const [],
      timedOutSources: const [],
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(env.pc.currentSong, isNull);
    expect(env.svc.isOverlayShowing, isFalse);
    expect(find.byKey(const Key('voice_overlay_card')), findsNothing);
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.isDucked, isFalse);

    await env.cleanUp(tester);
  });

  testWidgets('慢搜索在途时关麦取消播放并保持 idle', (tester) async {
    final env = await boot(tester);
    await env.pc.setVolume(0.65);
    final slow = _song('slow2', '七里香');
    env.engine.searchPool = [slow];
    final completer = Completer<SearchResult>();
    env.engine.pendingSearch = completer;

    await env.svc.triggerManualVoice();
    await tester.pump();
    unawaited(env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'command', 'text': '播放七里香'}));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(env.svc.phase, VoicePhase.executing);
    expect(env.engine.searchQueries, isNotEmpty);

    await env.svc.setMicEnabled(false);
    await tester.pump();
    expect(env.svc.phase, VoicePhase.idle);

    completer.complete(SearchResult(
      query: '七里香',
      elapsedMs: 1,
      songs: [slow],
      failedSources: const [],
      timedOutSources: const [],
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(env.pc.currentSong, isNull);
    expect(env.svc.isOverlayShowing, isFalse);
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.isDucked, isFalse);
    expect(env.pc.volume, closeTo(0.65, 0.0001));

    await env.cleanUp(tester);
  });

  testWidgets('needPermission 闭锁静默不自动申请权限、不拉起待机，手动重试恢复', (tester) async {
    final env = await boot(tester);
    await openStandby(tester, env);
    expect(env.svc.phase, VoicePhase.standby);

    int countCall(String method) =>
        env.calls.where((c) => c.method == method).length;
    final reqBefore = countCall('requestRecordAudio');
    final standbyBefore = countCall('startStandby');

    await env.svc.handleVoiceEvent({'type': 'needPermission'});
    await tester.pump();
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.standbyBlockedByError, isTrue);
    // Automatic failures stay silent: no overlay and no bottom notice.
    expect(env.svc.isOverlayShowing, isFalse);
    expect(find.byKey(const Key('voice_overlay_card')), findsNothing);
    expect(find.byKey(const Key('voice_notice_banner')), findsNothing);
    expect(countCall('requestRecordAudio'), reqBefore);
    expect(countCall('startStandby'), standbyBefore);

    // Latch survives long waits and repeated native error callbacks.
    await env.svc.handleVoiceEvent({'type': 'unavailable'});
    await env.svc.handleVoiceEvent({'type': 'needPermission'});
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.replyText, contains('麦克风权限'));
    expect(find.byKey(const Key('voice_notice_banner')), findsNothing);
    expect(countCall('requestRecordAudio'), reqBefore);
    expect(countCall('startStandby'), standbyBefore);

    final standbyBeforeClose = countCall('startStandby');
    env.svc.closeOverlayFromUser();
    await tester.pump();
    expect(env.svc.isOverlayShowing, isFalse);
    expect(env.svc.phase, VoicePhase.idle);

    await env.svc.syncFromSettings(force: true);
    await tester.pump();
    expect(env.svc.phase, VoicePhase.idle);
    expect(countCall('startStandby'), standbyBeforeClose);

    // Explicit healthy manual tap clears latch and allows normal standby again.
    env.micPermissionGranted = true;
    await env.svc.triggerManualVoice();
    await tester.pump();
    expect(env.svc.standbyBlockedByError, isFalse);
    expect(env.svc.phase, VoicePhase.listening);

    env.svc.closeOverlayFromUser();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.phase, VoicePhase.standby);

    await env.cleanUp(tester);
  });

  testWidgets('跟随窗口第 6 秒 partial 取消 8 秒硬截止并可正常执行完整口令', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(true);
    env.settings.setVoiceContinuousChat(true);
    final a = _song('f1', '歌一');
    final b = _song('f2', '歌二');
    await env.pc.setVolume(0.7);
    await env.pc.playQueue([a, b], 0);

    await env.svc.triggerManualVoice();
    await tester.pump();
    await env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'command', 'text': '下一首'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.phase, VoicePhase.speaking);
    expect(env.pc.currentIndex, 1);

    await env.svc.handleVoiceEvent({'type': 'ttsDone'});
    await tester.pump();
    expect(env.svc.followUpWindowActive, isTrue);

    await tester.pump(const Duration(seconds: 6));
    expect(env.svc.phase, VoicePhase.listening);

    await env.svc.handleVoiceEvent(
        {'type': 'partial', 'mode': 'command', 'text': '下一'});
    await tester.pump();
    // 8.5s since TTS end, only 2.5s since partial (< 2.8s silence fallback).
    await tester.pump(const Duration(milliseconds: 2500));
    await tester.pump();
    expect(env.svc.phase, VoicePhase.listening);
    expect(env.svc.followUpWindowActive, isTrue);
    expect(env.svc.isDucked, isTrue);
    expect(env.pc.volume, closeTo(0.1, 0.0001));
    expect(env.pc.currentIndex, 1);

    await env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'command', 'text': '下一首'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.pc.currentIndex, 0);
    expect(env.svc.phase, VoicePhase.speaking);

    await env.cleanUp(tester);
  });

  testWidgets('「的」歌名误拆兜底：播放我们的爱用完整歌名重搜播放', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(false);
    env.settings.setVoiceContinuousChat(false);
    final fragmentSong = _song('frag', '爱', artist: '别人');
    final fullSong = _song('full', '我们的爱', artist: 'FIR');
    env.engine.searchPool = [fragmentSong, fullSong];

    await manualSay(tester, env, '播放我们的爱');

    expect(env.engine.searchQueries, contains('我们的爱'));
    expect(env.pc.currentSong?.id, 'full');
    expect(env.pc.currentSong?.name, '我们的爱');
    expect(env.svc.replyText, '为你播放我们的爱');

    await env.cleanUp(tester);
  });

  testWidgets('通知栏 micState 开启在唤醒开启时恢复待机，startStandby false 保持 idle', (tester) async {
    final env = await boot(tester);
    await openStandby(tester, env);
    expect(env.svc.phase, VoicePhase.standby);

    await env.svc.setMicEnabled(false);
    await tester.pump();
    expect(env.svc.phase, VoicePhase.idle);

    await env.svc.handleVoiceEvent({'type': 'micState', 'enabled': true});
    await tester.pump();
    expect(CarVoiceBridge.micEnabled.value, isTrue);
    expect(env.svc.phase, VoicePhase.standby);

    await env.svc.setMicEnabled(false);
    await tester.pump();
    env.startStandbyResult = false;
    await env.svc.handleVoiceEvent({'type': 'micState', 'enabled': true});
    await tester.pump();
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.standbyBlockedByError, isFalse);

    await env.cleanUp(tester);
  });

  testWidgets('Dart TTS 兜底晚于 native 看门狗不提前结束 speaking', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(true);
    env.settings.setVoiceContinuousChat(true);

    await env.svc.triggerManualVoice();
    await tester.pump();
    await env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'command', 'text': '下一首'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.phase, VoicePhase.speaking);

    // No native ttsDone at all: old 4.5s minimum must not fire at 4.6s.
    await tester.pump(const Duration(milliseconds: 4600));
    await tester.pump();
    expect(env.svc.phase, VoicePhase.speaking);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(env.svc.phase, VoicePhase.listening);

    await env.cleanUp(tester);
  });

  testWidgets('无系统语音服务但本地模型已就绪：手动收音与待机唤醒直接走端侧，不弹错误卡', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(false);
    env.settings.setVoiceContinuousChat(false);
    env.speechAvailable = false;
    env.offlineStatus = {
      'supported': true,
      'modelReady': true,
      'downloading': false,
      'progress': 1.0,
    };

    // Wake enabled in context starts standby without error latch.
    env.settings.setVoiceWakeCarScreen(true);
    env.svc.setCarScreenOpen(true);
    await env.svc.syncFromSettings(force: true);
    await tester.pump();
    expect(env.svc.phase, VoicePhase.standby);
    expect(env.svc.standbyBlockedByError, isFalse);
    expect(env.svc.isOverlayShowing, isFalse);

    // Wake word utterance from local backend behaves exactly like system ASR.
    await env.svc.handleVoiceEvent(
        {'type': 'utterance', 'mode': 'standby', 'text': '小乐小乐'});
    await tester.pump();
    expect(env.svc.phase, VoicePhase.listening);
    expect(find.byKey(const Key('voice_notice_banner')), findsNothing);
    expect(nativeMethods(env), contains('beepThenListen'));

    env.svc.closeOverlayFromUser();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Manual tap also bypasses missing system recognizer when model is ready.
    await env.svc.triggerManualVoice();
    await tester.pump();
    expect(env.svc.phase, VoicePhase.listening);
    expect(env.svc.standbyBlockedByError, isFalse);
    expect(nativeMethods(env), isNot(contains('downloadOfflineAsrModel')));

    await env.cleanUp(tester);
  });

  testWidgets('无系统识别且模型未下载：待机静默闭锁不弹窗，点语音才在底部轻提示下载并显示进度', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(false);
    env.settings.setVoiceWakeCarScreen(true);
    env.svc.setCarScreenOpen(true);
    env.speechAvailable = false;
    env.startStandbyResult = false;
    env.offlineStatus = {
      'supported': true,
      'modelReady': false,
      'downloading': false,
      'progress': 0.0,
    };
    await env.svc.syncFromSettings(force: true);
    await tester.pump();

    // Standby reporting "model needed" latches silently: no overlay, no
    // notice, no quick-command buttons pushed at the user.
    await env.svc.handleVoiceEvent({'type': 'offlineModelRequired'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));

    expect(env.svc.standbyBlockedByError, isTrue);
    expect(env.svc.phase, VoicePhase.idle);
    expect(env.svc.isOverlayShowing, isFalse);
    expect(find.byKey(const Key('voice_overlay_card')), findsNothing);
    expect(find.byKey(const Key('voice_notice_banner')), findsNothing);
    expect(nativeMethods(env), isNot(contains('downloadOfflineAsrModel')));

    // Explicit voice tap starts the download with a compact bottom notice.
    await env.svc.triggerManualVoice();
    await tester.pump();
    expect(env.svc.offlineModelDownloading, isTrue);
    expect(nativeMethods(env), contains('downloadOfflineAsrModel'));
    expect(find.byKey(const Key('voice_notice_banner')), findsOneWidget);
    expect(find.byKey(const Key('voice_notice_progress')), findsOneWidget);
    expect(find.byKey(const Key('voice_notice_close')), findsOneWidget);
    expect(find.byKey(const Key('voice_overlay_card')), findsNothing);
    expect(find.byKey(const Key('voice_quick_liked')), findsNothing);

    final dlCall = env.calls.lastWhere((c) => c.method == 'downloadOfflineAsrModel');
    final dlArgs = dlCall.arguments as Map;
    final urls = (dlArgs['urls'] as List).cast<String>();
    expect(urls.first, startsWith('https://github.com/k2-fsa/sherpa-onnx/'));
    expect(urls.length, greaterThan(1));

    await env.svc.handleVoiceEvent(
        {'type': 'offlineModelProgress', 'progress': 0.42, 'stage': 'download'});
    await tester.pump();
    expect(env.svc.offlineModelProgress, closeTo(0.42, 0.001));
    expect(find.textContaining('42%'), findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(
        find.byKey(const Key('voice_notice_progress')));
    expect(bar.value, closeTo(0.42, 0.001));
    expect(tester.takeException(), isNull);

    env.startStandbyResult = true;
    env.offlineStatus = {
      'supported': true,
      'modelReady': true,
      'downloading': false,
      'progress': 1.0,
    };
    await env.svc.handleVoiceEvent({'type': 'offlineModelReady'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Started from a manual tap: the pending listen session starts and the
    // notice disappears.
    expect(env.svc.offlineModelReady, isTrue);
    expect(env.svc.offlineModelDownloading, isFalse);
    expect(env.svc.standbyBlockedByError, isFalse);
    expect(find.byKey(const Key('voice_notice_banner')), findsNothing);
    expect(env.svc.phase, VoicePhase.listening);
    expect(nativeMethods(env), contains('beepThenListen'));

    await env.cleanUp(tester);
  });

  testWidgets('无系统识别时手动点语音：自动开始下载本地模型并在就绪后直接进入收音', (tester) async {
    final env = await boot(tester);
    env.speechAvailable = false;
    env.offlineStatus = {
      'supported': true,
      'modelReady': false,
      'downloading': false,
      'progress': 0.0,
    };

    await env.svc.triggerManualVoice();
    await tester.pump();
    expect(env.svc.offlineModelDownloading, isTrue);
    expect(env.svc.standbyBlockedByError, isTrue);
    expect(nativeMethods(env), contains('downloadOfflineAsrModel'));
    expect(find.byKey(const Key('voice_notice_banner')), findsOneWidget);
    expect(find.byKey(const Key('voice_notice_progress')), findsOneWidget);

    await env.svc.handleVoiceEvent({'type': 'offlineModelReady'});
    await tester.pump();
    expect(env.svc.phase, VoicePhase.listening);
    expect(env.svc.standbyBlockedByError, isFalse);
    expect(find.byKey(const Key('voice_notice_banner')), findsNothing);
    expect(nativeMethods(env), contains('beepThenListen'));

    await env.cleanUp(tester);
  });

  testWidgets('本地模型下载失败后可点按钮重试，不被永久锁死', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(false);
    env.speechAvailable = false;
    env.offlineStatus = {
      'supported': true,
      'modelReady': false,
      'downloading': false,
      'progress': 0.0,
    };

    await env.svc.triggerManualVoice();
    await tester.pump();
    expect(env.svc.offlineModelDownloading, isTrue);

    await env.svc.handleVoiceEvent({
      'type': 'offlineModelError',
      'message': '本地语音模型下载失败，请检查网络连接后重试',
    });
    await tester.pump();
    expect(env.svc.offlineModelDownloading, isFalse);
    expect(env.svc.offlineModelError, contains('下载失败'));
    expect(env.svc.phase, VoicePhase.idle);
    expect(find.byKey(const Key('voice_notice_banner')), findsOneWidget);
    expect(find.text('本地语音模型下载失败'), findsOneWidget);
    expect(find.textContaining('请检查网络连接后重试'), findsOneWidget);

    final btn = tester.widget<TextButton>(
        find.byKey(const Key('voice_notice_action')));
    expect(btn.onPressed, isNotNull);
    expect(
        find.descendant(
            of: find.byKey(const Key('voice_notice_action')),
            matching: find.text('重试')),
        findsOneWidget);
    await tester.tap(find.byKey(const Key('voice_notice_action')));
    await tester.pump();
    expect(env.svc.offlineModelDownloading, isTrue);
    expect(
        nativeMethods(env).where((m) => m == 'downloadOfflineAsrModel').length,
        2);
    expect(find.byKey(const Key('voice_notice_progress')), findsOneWidget);

    await env.cleanUp(tester);
  });

  testWidgets('从系统设置切回 App（resumed）自动重检解锁恢复待机，但不打断播报中的会话', (tester) async {
    final env = await boot(tester);
    env.settings.setVoiceTtsEnabled(false);
    await openStandby(tester, env);
    expect(env.svc.phase, VoicePhase.standby);

    env.speechAvailable = false;
    await env.svc.handleVoiceEvent({'type': 'unavailable'});
    await tester.pump();
    expect(env.svc.standbyBlockedByError, isTrue);
    expect(env.svc.phase, VoicePhase.idle);

    // Still unavailable on resume: latch stays, no stand-by churn.
    env.svc.didChangeAppLifecycleState(AppLifecycleState.paused);
    env.svc.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.standbyBlockedByError, isTrue);
    expect(env.svc.phase, VoicePhase.idle);

    // User enabled system speech service in settings and came back.
    env.speechAvailable = true;
    env.svc.didChangeAppLifecycleState(AppLifecycleState.paused);
    env.svc.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.standbyBlockedByError, isFalse);
    expect(find.byKey(const Key('voice_notice_banner')), findsNothing);
    expect(env.svc.phase, VoicePhase.standby);
    expect(env.svc.isOverlayShowing, isFalse);

    // Active speaking session must never be reset by a lifecycle resume.
    env.svc.phase = VoicePhase.speaking;
    env.svc.didChangeAppLifecycleState(AppLifecycleState.paused);
    env.svc.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.svc.phase, VoicePhase.speaking);

    await env.cleanUp(tester);
  });

  testWidgets('小屏 640x360 下底部模型轻提示、进度条与重试按钮无溢出', (tester) async {
    tester.view.physicalSize = const Size(640, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final env = await boot(tester);
    env.speechAvailable = false;
    env.offlineStatus = {
      'supported': true,
      'modelReady': false,
      'downloading': false,
      'progress': 0.0,
    };
    await env.svc.triggerManualVoice();
    await tester.pump();
    expect(find.byKey(const Key('voice_notice_banner')), findsOneWidget);
    expect(find.byKey(const Key('voice_notice_progress')), findsOneWidget);

    await env.svc.handleVoiceEvent(
        {'type': 'offlineModelProgress', 'progress': 0.3, 'stage': 'download'});
    await tester.pump();
    expect(find.byKey(const Key('voice_notice_progress')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await env.svc.handleVoiceEvent({
      'type': 'offlineModelError',
      'message': '本地语音模型下载失败，请检查网络连接后重试',
    });
    await tester.pump();
    expect(find.byKey(const Key('voice_notice_action')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await env.cleanUp(tester);
  });
}
