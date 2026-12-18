import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/playback_phase.dart';
import 'package:musicflow_app/core/player_controller.dart';

/// Minimal stand-in for the platform audio backend (see player_bar_state_test).
class _FakePlayer extends AudioPlayer {
  bool _playing = false;
  ProcessingState _state = ProcessingState.idle;
  Duration? _duration;
  String? lastUrl;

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
    lastUrl = url;
    _duration = const Duration(seconds: 180);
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

/// Engine whose resolve calls finish only when the test says so, so a slow
/// earlier track can be completed after a newer one.
class _ManualEngine extends EngineClient {
  _ManualEngine() : super(port: 1);

  final Map<String, Completer<Resolved>> pending = {};

  /// Names that answer with an error straight away (used for the retry pass).
  final Set<String> alwaysFail = {};

  @override
  Future<Resolved> resolve(Song song) {
    if (alwaysFail.contains(song.name)) {
      return Future.error(EngineException('没有可用音源'));
    }
    final c = Completer<Resolved>();
    pending[song.name] = c;
    return c.future;
  }

  @override
  Future<void> recordPlay(Song song) async {}

  @override
  Future<String> startDownload(Song song, {String? dir}) async => '';

  void complete(Song song) => pending[song.name]!.complete(Resolved(
        url: 'https://example.com/${song.name}.mp3',
        lyric: '',
        source: 'netease',
        cover: '',
        bitrate: 128,
      ));

  void fail(Song song) {
    // resolveWithRetry retries once, so the retry must fail as well.
    alwaysFail.add(song.name);
    pending[song.name]!.completeError(EngineException('没有可用音源'));
  }
}

Song _song(String name) => Song(
      id: name,
      name: name,
      artist: '歌手',
      album: '',
      duration: 180,
      source: 'netease',
      cover: '',
      bitrate: 0,
      isVip: false,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('先点 A 后点 B，A 迟到解析不会抢走 B 的播放', () async {
    final engine = _ManualEngine();
    final player = _FakePlayer();
    final pc = PlayerController(engine, player: player);
    addTearDown(pc.dispose);

    final a = _song('A');
    final b = _song('B');

    // First tap starts resolving A but nothing has answered yet.
    final loadA = pc.playQueue([a, b], 0);
    // User changes their mind and taps B before A resolves.
    final loadB = pc.playSong(b);

    // B answers first: its audio is loaded and playing.
    engine.complete(b);
    await loadB;
    expect(pc.currentSong?.name, 'B');
    expect(pc.current?.url, contains('B'));
    expect(player.lastUrl, contains('B'));
    expect(pc.audioRunning, isTrue);

    // A answers late: it must not replace B or blank the player.
    engine.complete(a);
    await loadA;
    await Future<void>.delayed(Duration.zero);

    expect(pc.currentSong?.name, 'B');
    expect(pc.current?.url, contains('B'),
        reason: '迟到的 A 不能覆盖已经播放的 B');
    expect(player.lastUrl, contains('B'),
        reason: '播放器里装的必须还是 B');
    expect(pc.phase, PlaybackPhase.playing);
    expect(pc.error, isNull);
  });

  test('先点 A 后点 B，A 迟到失败不会让正在播放的 B 报错或停止', () async {
    final engine = _ManualEngine();
    final player = _FakePlayer();
    final pc = PlayerController(engine, player: player);
    addTearDown(pc.dispose);

    final a = _song('A');
    final b = _song('B');

    final loadA = pc.playQueue([a, b], 0);
    final loadB = pc.playSong(b);
    engine.complete(b);
    await loadB;
    expect(pc.audioRunning, isTrue);

    engine.fail(a);
    await loadA;
    await Future<void>.delayed(Duration.zero);

    expect(pc.error, isNull, reason: '迟到的失败属于已经被放弃的 A');
    expect(pc.phase, PlaybackPhase.playing);
    expect(player.playing, isTrue);
    expect(pc.currentSong?.name, 'B');
  });
}
