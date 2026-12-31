import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/play_mode.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/core/sync_error_text.dart';

class _FakeAudio extends AudioPlayer {
  bool _playing = false;
  ProcessingState _state = ProcessingState.idle;
  double _volume = 1.0;
  Duration _position = Duration.zero;
  String? lastUrl;
  Duration? lastSeek;

  final _stateCtrl = StreamController<PlayerState>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _volCtrl = StreamController<double>.broadcast();

  void _emit() => _stateCtrl.add(PlayerState(_playing, _state));

  void completeTrack() {
    _playing = false;
    _state = ProcessingState.completed;
    _emit();
  }

  @override
  bool get playing => _playing;

  @override
  ProcessingState get processingState => _state;

  @override
  Duration get position => _position;

  @override
  Duration? get duration => const Duration(seconds: 180);

  @override
  double get volume => _volume;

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
    _state = ProcessingState.ready;
    _position = initialPosition ?? Duration.zero;
    _emit();
    return duration;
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
    _volume = v;
    _volCtrl.add(v);
  }

  @override
  Future<void> setSpeed(double s) async {}

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (position != null) {
      _position = position;
      lastSeek = position;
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

class _FakeEngine extends EngineClient {
  _FakeEngine() : super(port: 23456);

  final List<String> resolvedIds = [];
  int downloadCalls = 0;

  @override
  Future<Resolved> resolveWithRetry(Song song, {int attempts = 2}) async {
    resolvedIds.add(song.id);
    return Resolved(
        url: 'https://cdn.example/${song.id}.mp3',
        lyric: '',
        source: song.source,
        cover: song.cover,
        bitrate: 320);
  }

  @override
  Future<String> localLyric(String path) async => '[00:01.00]本地歌词';

  @override
  Future<void> recordPlay(Song song) async {}

  @override
  Future<String> startDownload(Song song, {String? dir}) async {
    downloadCalls++;
    return 'job-1';
  }
}

Song _song(String id, {String artist = '歌手', String source = 'netease'}) => Song(
      id: id,
      name: '歌$id',
      artist: artist,
      album: '',
      duration: 180,
      source: source,
      cover: '',
      bitrate: 0,
      isVip: false,
      owner: source,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('PlayerController priority playNext', () {
    test('FIFO order and return to original queue order', () async {
      final audio = _FakeAudio();
      final p = PlayerController(_FakeEngine(), player: audio);
      final x = _song('x'), n1 = _song('n1'), n2 = _song('n2');
      final a = _song('a'), b = _song('b');
      await p.playQueue([x, n1, n2], 0);

      p.playNext(a);
      p.playNext(b);
      expect(p.priorityCount, 2);
      expect(p.priorityTracks.map((s) => s.id), ['a', 'b']);

      await p.next();
      expect(p.currentSong!.id, 'a');
      await p.next();
      expect(p.currentSong!.id, 'b');
      await p.next();
      expect(p.currentSong!.id, 'n1');
      await p.next();
      expect(p.currentSong!.id, 'n2');
      p.dispose();
    });

    test('priority beats singleLoop and shuffle, including auto-complete',
        () async {
      final audio = _FakeAudio();
      final p = PlayerController(_FakeEngine(), player: audio);
      await p.playQueue([_song('x'), _song('n1'), _song('n2')], 0);

      p.setMode(PlayMode.singleLoop);
      p.playNext(_song('a'));
      p.playNext(_song('b'));
      audio.completeTrack();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(p.currentSong!.id, 'a');

      audio.completeTrack();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(p.currentSong!.id, 'b');

      p.setMode(PlayMode.shuffle);
      p.playNext(_song('c'));
      await p.next();
      expect(p.currentSong!.id, 'c');
      await p.next();
      // Back to original list (x was at index 0, so after a,b,c consumed index
      // is still x -> shuffle picks something in queue, not crashing).
      expect(p.queue.any((s) => s.id == p.currentSong!.id), isTrue);
      p.dispose();
    });

    test('playNextList keeps internal order behind earlier priority items',
        () async {
      final audio = _FakeAudio();
      final p = PlayerController(_FakeEngine(), player: audio);
      await p.playQueue([_song('x'), _song('n1')], 0);
      p.playNext(_song('p1'));
      p.playNextList([_song('l1'), _song('l2')]);
      expect(p.priorityTracks.map((s) => s.id), ['p1', 'l1', 'l2']);
      await p.next();
      expect(p.currentSong!.id, 'p1');
      await p.next();
      expect(p.currentSong!.id, 'l1');
      await p.next();
      expect(p.currentSong!.id, 'l2');
      await p.next();
      expect(p.currentSong!.id, 'n1');
      p.dispose();
    });
  });

  group('Volume, mute memory and ducking', () {
    test('toggleMute restores exact pre-mute volume', () async {
      final audio = _FakeAudio();
      final p = PlayerController(_FakeEngine(), player: audio);
      await p.setVolume(0.63);
      expect(p.volume, closeTo(0.63, 0.0001));
      await p.toggleMute();
      expect(p.volume, 0);
      await p.toggleMute();
      expect(p.volume, closeTo(0.63, 0.0001));
      p.dispose();
    });

    test('ducking restores prior volume unless user changed it', () async {
      final audio = _FakeAudio();
      final p = PlayerController(_FakeEngine(), player: audio);
      await p.setVolume(0.8);
      await p.duckVolume(0.1);
      expect(p.volume, closeTo(0.1, 0.0001));
      await p.restoreDuckVolume();
      expect(p.volume, closeTo(0.8, 0.0001));

      await p.duckVolume(0.1);
      await p.setVolume(0.5); // user manually changed volume during session
      await p.restoreDuckVolume();
      expect(p.volume, closeTo(0.5, 0.0001));

      await p.setVolume(0.9);
      await p.duckVolume(0.1);
      await p.playQueue([_song('new')], 0); // new track restores normal volume
      expect(p.volume, closeTo(0.9, 0.0001));
      p.dispose();
    });
  });

  group('Local song and persistence', () {
    test('local song streams directly without resolve or download', () async {
      final audio = _FakeAudio();
      final engine = _FakeEngine();
      final p = PlayerController(engine, player: audio);
      final l = LocalTrack(
              path: r'C:\Music\周杰伦 - 晴天.mp3',
              filename: '周杰伦 - 晴天.mp3',
              size: 1000,
              modTime: 1)
          .toSong();
      expect(l.isLocal, isTrue);
      expect(l.name, '晴天');
      expect(l.artist, '周杰伦');
      await p.playSong(l);
      expect(audio.lastUrl,
          contains('http://127.0.0.1:23456/local/stream?path='));
      expect(p.current?.lyric, contains('本地歌词'));
      expect(engine.resolvedIds, isEmpty);
      expect(engine.downloadCalls, 0);
      p.dispose();
    });

    test('persists queue/index/position and restores paused for resumeSaved',
        () async {
      SharedPreferences.setMockInitialValues({});
      final audio1 = _FakeAudio();
      final p1 = PlayerController(_FakeEngine(), player: audio1);
      await p1.enablePersistence(autoRestore: false);
      final list = [_song('s1'), _song('s2'), _song('s3')];
      await p1.playQueue(list, 1);
      await p1.seek(const Duration(seconds: 42));
      await p1.persistNow();
      p1.dispose();

      final audio2 = _FakeAudio();
      final p2 = PlayerController(_FakeEngine(), player: audio2);
      await p2.enablePersistence(autoRestore: false);
      final ok = await p2.restoreSavedQueue();
      expect(ok, isTrue);
      expect(p2.queue.length, 3);
      expect(p2.currentSong!.id, 's2');
      expect(audio2.lastSeek, const Duration(seconds: 42));
      expect(p2.playing, isFalse);

      await p2.resumeSaved();
      expect(p2.playing, isTrue);
      p2.dispose();
    });
  });

  test('SettingsStore persists lyric offsets and explainSyncError localizes',
      () async {
    final s = SettingsStore();
    await Future<void>.delayed(Duration.zero);
    s.setLyricOffset('晴天|周杰伦', 1500);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final s2 = SettingsStore();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(s2.lyricOffsetOf('晴天|周杰伦'), 1500);

    final advice = explainSyncError('TimeoutException after 0:02:00');
    expect(advice.title, contains('超时'));
    expect(advice.reason, isNot(contains('TimeoutException')));
    expect(advice.suggestion, isNotEmpty);
  });
}
