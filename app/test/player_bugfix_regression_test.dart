import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/ui/screens/playlist_detail_screen.dart';
import 'package:musicflow_app/ui/widgets/lyrics_view.dart';
import 'package:musicflow_app/ui/widgets/play_queue_sheet.dart';

class _FakeAudio extends AudioPlayer {
  bool _playing = false;
  ProcessingState _state = ProcessingState.idle;
  double _vol = 1.0;
  Duration _pos = Duration.zero;
  Duration? _duration = const Duration(seconds: 180);
  String? lastUrl;
  final List<double> volumes = [];

  final _stateCtrl = StreamController<PlayerState>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _volCtrl = StreamController<double>.broadcast();

  void _emit() => _stateCtrl.add(PlayerState(_playing, _state));

  set position(Duration d) => _pos = d;
  set duration(Duration? d) => _duration = d;

  @override
  bool get playing => _playing;

  @override
  ProcessingState get processingState => _state;

  @override
  Duration get position => _pos;

  @override
  Duration? get duration => _duration;

  @override
  double get volume => _vol;

  @override
  Stream<PlayerState> get playerStateStream => _stateCtrl.stream;

  @override
  Stream<ProcessingState> get processingStateStream =>
      _stateCtrl.stream.map((s) => s.processingState).distinct();

  @override
  Stream<Duration> get positionStream => _posCtrl.stream;

  @override
  Stream<double> get volumeStream => _volCtrl.stream;

  @override
  Future<Duration?> setUrl(String url,
      {Map<String, String>? headers,
      Duration? initialPosition,
      bool preload = true,
      dynamic tag}) async {
    lastUrl = url;
    _pos = initialPosition ?? Duration.zero;
    _state = ProcessingState.ready;
    _emit();
    return _duration;
  }

  @override
  Future<void> play() async {
    _playing = true;
    _state = ProcessingState.ready;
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
  Future<void> setVolume(double v) async {
    _vol = v;
    volumes.add(v);
    _volCtrl.add(v);
  }

  @override
  Future<void> setSpeed(double s) async {}

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (position != null) {
      _pos = position;
      _posCtrl.add(position);
    }
  }

  @override
  Future<void> dispose() async {
    await _stateCtrl.close();
    await _posCtrl.close();
    await _volCtrl.close();
  }
}

class _TestEngine extends EngineClient {
  _TestEngine() : super(port: 1);

  final Set<String> slowIds = {};
  final Map<String, Completer<Resolved>> pending = {};
  final List<Completer<Map<String, dynamic>>> libraryRequests = [];
  final List<String> libraryOrder = [];

  @override
  Future<Resolved> resolveWithRetry(Song song, {int attempts = 2}) {
    if (slowIds.contains(song.id)) {
      final c = Completer<Resolved>();
      pending[song.id] = c;
      return c.future;
    }
    return Future.value(Resolved(
      url: 'https://example.test/${song.id}.mp3',
      lyric: '',
      source: song.source,
      cover: '',
      bitrate: 128,
    ));
  }

  void complete(String id) {
    pending[id]!.complete(Resolved(
      url: 'https://example.test/$id.mp3',
      lyric: '',
      source: 'netease',
      cover: '',
      bitrate: 128,
    ));
  }

  @override
  Future<String> localLyric(String path) async => '';

  @override
  Future<void> recordPlay(Song song) async {}

  @override
  Future<String> startDownload(Song song, {String? dir}) async => '';

  @override
  Future<Map<String, dynamic>> library() {
    final c = Completer<Map<String, dynamic>>();
    libraryRequests.add(c);
    return c.future;
  }
}

Song _song(String id, {String? name, String source = 'netease'}) => Song(
      id: id,
      name: name ?? '歌$id',
      artist: '歌手',
      album: '',
      duration: 180,
      source: source,
      cover: '',
      bitrate: 0,
      isVip: false,
      owner: source,
    );

Map<String, dynamic> _libPayload(String likedId) => {
      'playlists': const [],
      'liked': [
        {'id': likedId, 'name': '喜欢$likedId', 'artist': '歌手', 'duration': 100}
      ],
      'recent': const [],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('PlayerController 静音与 duck 恢复', () {
    test('非 duck 下 toggleMute 往返恢复原音量且 unduckedVolume 静音时为 0', () async {
      final p = PlayerController(_TestEngine(), player: _FakeAudio());
      addTearDown(p.dispose);
      await p.setVolume(0.62);
      await p.toggleMute();
      expect(p.volume, 0);
      expect(p.unduckedVolume, 0);
      await p.toggleMute();
      expect(p.volume, closeTo(0.62, 0.0001));
      expect(p.unduckedVolume, closeTo(0.62, 0.0001));
    });

    test('duck 中 toggleMute 两次可取消静音，restoreDuckVolume 不归零', () async {
      final p = PlayerController(_TestEngine(), player: _FakeAudio());
      addTearDown(p.dispose);
      await p.setVolume(0.8);
      await p.duckVolume(0.1);
      expect(p.volume, closeTo(0.1, 0.0001));

      await p.toggleMute();
      expect(p.volume, 0);
      await p.toggleMute();
      expect(p.volume, greaterThan(0.001), reason: '第二次 toggleMute 必须取消静音');
      expect(p.volume, closeTo(0.8, 0.0001));

      await p.restoreDuckVolume();
      expect(p.volume, closeTo(0.8, 0.0001));
    });

    test('duck 中 setMuted(true) 后 restoreDuckVolume 保持 0，再 setMuted(false) 恢复', () async {
      final p = PlayerController(_TestEngine(), player: _FakeAudio());
      addTearDown(p.dispose);
      await p.setVolume(0.75);
      await p.duckVolume(0.1);
      await p.setMuted(true);
      expect(p.volume, 0);

      await p.restoreDuckVolume();
      expect(p.isDucking, isFalse);
      expect(p.volume, 0, reason: '用户明确静音不应被恢复 duck 破坏');
      expect(p.unduckedVolume, 0);

      await p.setMuted(false);
      expect(p.volume, closeTo(0.75, 0.0001));
      await p.restoreDuckVolume();
      expect(p.volume, closeTo(0.75, 0.0001));
    });

    test('duck 中先 setVolume(0.5) 再静音取消静音符合语音助手 0.5/0.65 断言链', () async {
      final p = PlayerController(_TestEngine(), player: _FakeAudio());
      addTearDown(p.dispose);
      await p.setVolume(0.9);
      await p.duckVolume(0.1);
      await p.setVolume(0.5);
      expect(p.volume, closeTo(0.5, 0.0001));
      await p.setMuted(true);
      expect(p.volume, 0);
      await p.setMuted(false);
      expect(p.volume, closeTo(0.5, 0.0001));
      await p.setVolume((p.unduckedVolume + 0.15).clamp(0.0, 1.0));
      expect(p.volume, closeTo(0.65, 0.0001));
    });
  });

  group('PlayerController 队列与插播回归', () {
    test('resolving 期间 persistNow 队列与索引落盘但位置写 0 而非旧曲进度', () async {
      final engine = _TestEngine();
      final audio = _FakeAudio();
      final p = PlayerController(engine, player: audio);
      addTearDown(p.dispose);
      await p.enablePersistence(autoRestore: false);

      final s1 = _song('s1');
      final s2 = _song('s2');
      engine.slowIds.add('s2');
      await p.playQueue([s1, s2], 0);
      await p.seek(const Duration(seconds: 42));
      expect(audio.position.inSeconds, 42);

      final loadingNext = p.playAt(1);
      expect(p.loading, isTrue);
      await p.persistNow();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('playerQueueIndex'), 1);
      expect(prefs.getInt('playerQueuePositionMs'), 0,
          reason: '解析新曲时不能把旧曲 42s 进度配到新索引上');

      engine.complete('s2');
      await loadingNext;
      await p.seek(const Duration(seconds: 7));
      await p.persistNow();
      expect(prefs.getInt('playerQueuePositionMs'), 7000);
    });

    test('playAt 跳到靠后普通歌时剩余未播插播紧跟其后且不丢失', () async {
      final p = PlayerController(_TestEngine(), player: _FakeAudio());
      addTearDown(p.dispose);
      final s = _song('s'), n1 = _song('n1'), n2 = _song('n2');
      final p1 = _song('p1'), p2 = _song('p2');
      await p.playQueue([s, n1, n2], 0);
      p.playNext(p1);
      p.playNext(p2);
      expect(p.priorityCount, 2);

      final targetIdx = p.queue.indexWhere((e) => e.id == 'n1');
      await p.playAt(targetIdx);
      expect(p.currentSong?.id, 'n1');
      expect(p.priorityCount, 2);
      expect(p.priorityTracks.map((e) => e.id), ['p1', 'p2']);
      final qIds = p.queue.map((e) => e.id).toList();
      expect(qIds.sublist(p.currentIndex, p.currentIndex + 3),
          ['n1', 'p1', 'p2'],
          reason: '插播必须紧接新当前曲之后');

      await p.next();
      expect(p.currentSong?.id, 'p1');
      await p.next();
      expect(p.currentSong?.id, 'p2');
    });

    test('playAt 点插播项本身时不重复插入自身且剩余插播不丢', () async {
      final p = PlayerController(_TestEngine(), player: _FakeAudio());
      addTearDown(p.dispose);
      await p.playQueue([_song('s'), _song('a')], 0);
      p.playNext(_song('p1'));
      p.playNext(_song('p2'));

      await p.playAt(2); // p2
      expect(p.currentSong?.id, 'p2');
      expect(p.queue.where((e) => e.id == 'p2').length, 1);
      expect(p.priorityCount, 1);
      expect(p.priorityTracks.map((e) => e.id), ['p1']);
    });

    test('previous 后 priorityCount 合法且未播插播不丢', () async {
      final p = PlayerController(_TestEngine(), player: _FakeAudio());
      addTearDown(p.dispose);
      await p.playQueue([_song('a'), _song('b'), _song('c')], 0);
      p.playNext(_song('p1'));
      p.playNext(_song('p2'));

      // previous from index 0 wraps to tail and keeps priority block valid.
      await p.previous();
      expect(p.currentSong?.id, 'c');
      expect(p.priorityCount,
          inInclusiveRange(0, p.queue.length - 1 - p.currentIndex));
      expect(p.priorityTracks.map((e) => e.id), ['p1', 'p2']);
      expect(p.queue.length, 5);

      // Advance into p1, queue another insert, then previous back.
      await p.next(); // p1 (consumes 1 priority)
      expect(p.currentSong?.id, 'p1');
      p.playNext(_song('p3'));
      expect(p.priorityCount, 2);
      await p.previous();
      expect(p.priorityCount,
          inInclusiveRange(0, p.queue.length - 1 - p.currentIndex));
      expect(p.priorityTracks.map((e) => e.id), ['p2', 'p3']);
      expect(p.queue.where((e) => e.id == 'p2').length, 1);
      expect(p.queue.where((e) => e.id == 'p3').length, 1);
    });

    test('moveQueueItem 拖动普通歌或当前曲不破坏插播标签与 FIFO', () async {
      final p = PlayerController(_TestEngine(), player: _FakeAudio());
      addTearDown(p.dispose);
      await p.playQueue([
        _song('s'),
        _song('a1'),
        _song('a2'),
        _song('a3'),
        _song('a4'),
        _song('a5'),
      ], 0);
      p.playNextList([_song('p1'), _song('p2'), _song('p3')]);
      expect(p.queue.length, 9);

      // Drag a5 right into the slot immediately after current (crossing boundary).
      p.moveQueueItem(8, 1);
      expect(p.currentSong?.id, 's');
      expect(p.priorityCount, 3);
      expect(p.priorityTracks.map((e) => e.id), ['p1', 'p2', 'p3']);
      final q1 = p.queue.map((e) => e.id).toList();
      expect(q1.sublist(p.currentIndex, p.currentIndex + 4),
          ['s', 'p1', 'p2', 'p3']);
      expect(q1.length, 9);

      // Move current song elsewhere: priority follows current track.
      final curOld = p.currentIndex;
      p.moveQueueItem(curOld, p.queue.length - 1);
      expect(p.currentSong?.id, 's');
      expect(p.priorityCount, 3);
      expect(p.priorityTracks.map((e) => e.id), ['p1', 'p2', 'p3']);
      expect(p.priorityCount,
          lessThanOrEqualTo(p.queue.length - 1 - p.currentIndex));
    });

    test('removeFromQueue 按删除下标决定是否扣减插播，删光队列作废加载', () async {
      final engine = _TestEngine();
      final p = PlayerController(engine, player: _FakeAudio());
      addTearDown(p.dispose);
      await p.playQueue([
        _song('s', source: 'local'),
        _song('a1', source: 'local'),
      ], 0);
      p.playNextList([_song('p1', source: 'local'), _song('p2', source: 'local')]);
      expect(p.priorityCount, 2);

      // Remove non-priority item after the priority block: count unchanged.
      final aIdx = p.queue.indexWhere((e) => e.id == 'a1');
      p.removeFromQueue(aIdx);
      expect(p.priorityCount, 2);
      expect(p.priorityTracks.map((e) => e.id), ['p1', 'p2']);

      // Remove an item inside the priority segment: count decreases by 1.
      final p1Idx = p.queue.indexWhere((e) => e.id == 'p1');
      p.removeFromQueue(p1Idx);
      expect(p.priorityCount, 1);
      expect(p.priorityTracks.map((e) => e.id), ['p2']);

      // Remove current song s from [s, p2]: p2 is promoted to current and plays,
      // no priority item disappears from the queue.
      p.removeFromQueue(p.currentIndex);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(p.queue.map((e) => e.id), ['p2']);
      expect(p.currentSong?.id, 'p2');
      expect(p.priorityCount, 0);

      // Fresh case: deleting current s while two priority inserts are queued.
      await p.playQueue([
        _song('s2', source: 'local'),
        _song('a2', source: 'local'),
      ], 0);
      p.playNextList([_song('q1', source: 'local'), _song('q2', source: 'local')]);
      expect(p.priorityCount, 2);
      p.removeFromQueue(p.currentIndex); // deletes s2 -> q1 promoted, q2 next
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(p.currentSong?.id, 'q1');
      expect(p.priorityCount, 1);
      expect(p.priorityTracks.map((e) => e.id), ['q2']);
      expect(p.queue.map((e) => e.id), ['q1', 'q2', 'a2']);

      // Drain to empty via clearQueue: currentSong null and priority reset.
      p.clearQueue(keepCurrent: false);
      await Future<void>.delayed(Duration.zero);
      expect(p.queue, isEmpty);
      expect(p.currentSong, isNull);
      expect(p.priorityCount, 0);
      expect(p.currentIndex, -1);
    });

    test('语音 next 后 restoreDuckVolume 幂等不抛且不把音量卡 0/0.1', () async {
      final p = PlayerController(_TestEngine(), player: _FakeAudio());
      addTearDown(p.dispose);
      await p.setVolume(0.8);
      await p.playQueue([_song('a'), _song('b'), _song('c')], 0);
      await p.duckVolume(0.1);
      await p.next(); // manual next clears duck once
      await p.restoreDuckVolume(); // voice _releaseDuck arriving later is safe
      await p.restoreDuckVolume();
      expect(p.volume, closeTo(0.8, 0.0001));

      // next(manual: false) does not force-clear duck by itself.
      await p.duckVolume(0.1);
      await p.next(manual: false);
      expect(p.isDucking, isTrue);
      await p.restoreDuckVolume();
      expect(p.volume, closeTo(0.8, 0.0001));
    });
  });

  group('LibraryStore 并发刷新不吞 silent', () {
    test('在途期间 silent 与 loud 请求都补刷，共享 Future 等最后一轮完成', () async {
      final engine = _TestEngine();
      final store = LibraryStore(engine);

      final f1 = store.refresh(silent: true);
      await Future<void>.delayed(Duration.zero);
      expect(engine.libraryRequests.length, 1);

      final f2 = store.refresh(silent: true);
      final f3 = store.refresh(silent: true);
      final fLoud = store.refresh(silent: false);
      expect(engine.libraryRequests.length, 1);

      engine.libraryRequests[0].complete(_libPayload('v1'));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(engine.libraryRequests.length, greaterThanOrEqualTo(2),
          reason: 'silent 刷新在途被调用必须触发补刷轮');

      // Complete all remaining rounds with v2 until settled.
      var idx = 1;
      while (idx < engine.libraryRequests.length) {
        engine.libraryRequests[idx].complete(_libPayload('v2'));
        await Future<void>.delayed(Duration.zero);
        idx++;
      }
      // Also answer any late scheduled extra pass, bounded loop.
      var guard = 0;
      while (engine.libraryRequests.length > idx && guard < 10) {
        engine.libraryRequests[idx].complete(_libPayload('v2'));
        await Future<void>.delayed(Duration.zero);
        idx++;
        guard++;
      }

      await Future.wait([f1, f2, f3, fLoud]);
      expect(store.liked.first.id, 'v2');
      expect(store.liked.first.name, '喜欢v2');
      expect(store.loading, isFalse);
      final settledCount = engine.libraryRequests.length;
      final f4 = store.refresh(silent: true);
      engine.libraryRequests[settledCount].complete(_libPayload('v3'));
      await f4;
      await Future<void>.delayed(Duration.zero);
      expect(engine.libraryRequests.length, settledCount + 1,
          reason: '补刷标志在循环结束后已清空，不会空转死循环');
      store.dispose();
    });
  });

  group('SettingsStore searchTimeout 范围钳制', () {
    test('SharedPreferences 越界值和 setter 越界值都钳到 2..10 秒', () async {
      SharedPreferences.setMockInitialValues({'searchTimeoutSec': 15});
      final s = SettingsStore();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(s.searchTimeout.inSeconds, 10);

      s.setSearchTimeout(const Duration(seconds: 1));
      expect(s.searchTimeout.inSeconds, 2);
      s.setSearchTimeout(const Duration(seconds: 15));
      expect(s.searchTimeout.inSeconds, 10);

      SharedPreferences.setMockInitialValues({'searchTimeoutSec': 0});
      final s2 = SettingsStore();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(s2.searchTimeout.inSeconds, 2);
    });
  });

  group('歌词点句上限钳制与切歌取消手动滚', () {
    testWidgets('点末句加正偏移时 seek 不超过 duration - 500ms', (tester) async {
      final audio = _FakeAudio()..duration = const Duration(seconds: 100);
      final pc = PlayerController(_TestEngine(), player: audio);
      addTearDown(pc.dispose);
      final seeks = <Duration>[];

      await tester.pumpWidget(MaterialApp(
        home: ChangeNotifierProvider<PlayerController>.value(
          value: pc,
          child: Scaffold(
            body: SizedBox(
              height: 400,
              child: LyricsView(
                raw: '[00:10.00]第一句\n[01:35.00]末句',
                position: const Duration(seconds: 10),
                offset: const Duration(seconds: 10),
                onSeekTo: seeks.add,
              ),
            ),
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tap(find.text('末句'));
      await tester.pump();
      expect(seeks.last, const Duration(milliseconds: 99500),
          reason: '95s + 10s 偏移应被钳到 100s - 0.5s');
      expect(tester.widget<Text>(find.text('末句')).maxLines, 1);
      expect(tester.widget<Text>(find.text('末句')).overflow,
          TextOverflow.ellipsis);
    });

    testWidgets('手动滚动出现回当前句按钮后换歌词立即取消手动状态与 Timer',
        (tester) async {
      String makeLrc(String label) => [
            for (var i = 1; i <= 30; i++)
              '[${(i ~/ 30).toString().padLeft(2, '0')}:${((i * 2) % 60).toString().padLeft(2, '0')}.00]$label$i'
          ].join('\n');
      var raw = makeLrc('旧歌词第');
      final newRaw = makeLrc('新歌词第');

      late StateSetter setOuter;
      await tester.pumpWidget(MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setOuter = setState;
            return Scaffold(
              body: SizedBox(
                width: 400,
                height: 400,
                child: LyricsView(
                  raw: raw,
                  position: const Duration(seconds: 40),
                  onSeekTo: (_) {},
                ),
              ),
            );
          },
        ),
      ));
      await tester.pump(const Duration(milliseconds: 500));

      await tester.drag(find.byType(ListView), const Offset(0, -220));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('lyrics_back_to_current')), findsOneWidget);

      setOuter(() {
        raw = newRaw;
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byKey(const Key('lyrics_back_to_current')), findsNothing,
          reason: '换歌词后回当前句按钮必须立即消失，不等 4s');
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(LyricsView),
          matching: find.byType(Scrollable),
        ),
      );
      expect(scrollable.position.pixels, greaterThan(0),
          reason: '恢复自动跟随当前句居中');

      // Advance past original 4s timer: it must have been cancelled (no button).
      await tester.pump(const Duration(seconds: 5));
      expect(find.byKey(const Key('lyrics_back_to_current')), findsNothing);
    });
  });

  group('PlaylistDetailScreen 窄屏按钮区不溢出', () {
    for (final size in [const Size(360, 640), const Size(375, 812)]) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()} 头部按钮完整可见无 overflow',
          (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final engine = _TestEngine();
        final player = PlayerController(engine, player: _FakeAudio());
        addTearDown(player.dispose);
        final songs = [_song('1'), _song('2')];

        await tester.pumpWidget(MultiProvider(
          providers: [
            Provider<EngineClient>.value(value: engine),
            ChangeNotifierProvider<LibraryStore>(
                create: (_) => LibraryStore(engine)),
            ChangeNotifierProvider<PlayerController>.value(value: player),
          ],
          child: MaterialApp(
            home: PlaylistDetailScreen(
              name: '窄屏测试歌单',
              localTracks: songs,
            ),
          ),
        ));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('播放全部'), findsOneWidget);
        for (final finder in [
          find.text('播放全部'),
          find.byIcon(Icons.shuffle_rounded),
          find.byIcon(Icons.more_horiz_rounded),
        ]) {
          expect(finder, findsWidgets);
          final rect = tester.getRect(finder.first);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(size.width));
          expect(rect.width, greaterThan(0));
        }
      });
    }
  });

  group('播放队列面板重复歌曲与插播标签', () {
    testWidgets('重复同曲只高亮当前索引行，点第二行执行 playAt(1) 而非 toggle',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final engine = _TestEngine();
      final pc = PlayerController(engine, player: _FakeAudio());
      addTearDown(pc.dispose);
      final dup = _song('dup', name: '同名曲', source: 'local');

      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider<PlayerController>.value(value: pc),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () => showPlayQueue(ctx),
                  child: const Text('打开队列'),
                ),
              ),
            ),
          ),
        ),
      ));

      await pc.playQueue([dup, dup], 0);
      expect(pc.currentIndex, 0);
      expect(pc.audioRunning, isTrue);

      await tester.tap(find.text('打开队列'));
      await tester.pumpAndSettle();
      expect(find.text('同名曲'), findsNWidgets(2));
      expect(find.byIcon(Icons.graphic_eq_rounded), findsOneWidget,
          reason: '两行相同曲目只有当前索引行显示播放图标');

      await tester.tap(find.text('同名曲').at(1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(pc.currentIndex, 1, reason: '点击第二行应 playAt(1) 而不是 toggle 暂停');
      expect(pc.audioRunning, isTrue);
      expect(find.byIcon(Icons.graphic_eq_rounded), findsOneWidget);

      // Priority tag and count consistent with queue state.
      pc.playNext(_song('px', name: '插播曲', source: 'local'));
      await tester.pump();
      expect(find.text('插播'), findsOneWidget);
      expect(find.text('优先插播 1 首，播完自动回原顺序'), findsOneWidget);

      Navigator.of(tester.element(find.text('同名曲').at(0))).pop();
      await tester.pumpAndSettle();
    });
  });
}
