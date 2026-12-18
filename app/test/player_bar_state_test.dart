import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/playback_phase.dart';
import 'package:musicflow_app/core/player_controller.dart';

/// A stand-in for the platform audio backend.
///
/// just_audio has no implementation in the test environment, so its futures
/// never complete. Overriding the handful of members the controller reads and
/// writes keeps the whole state machine exercised for real.
class _FakePlayer extends AudioPlayer {
  bool _playing = false;
  ProcessingState _state = ProcessingState.idle;
  Duration? _duration;
  String? lastUrl;

  final _stateCtrl = StreamController<PlayerState>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _volCtrl = StreamController<double>.broadcast();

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
  Stream<double> get volumeStream => _volCtrl.stream;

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
  Future<void> setVolume(double v) async => _volCtrl.add(v);

  @override
  Future<void> setSpeed(double s) async {}

  @override
  Future<void> seek(Duration? position, {int? index}) async {}

  @override
  Future<void> dispose() async {
    await _stateCtrl.close();
    await _posCtrl.close();
    await _volCtrl.close();
  }
}

class _FakeEngine extends EngineClient {
  _FakeEngine() : super(port: 1);

  /// Names the engine refuses to resolve, so the failure path is reachable.
  final Set<String> dead = {};

  @override
  Future<Resolved> resolve(Song song) async {
    if (dead.contains(song.name)) {
      throw EngineException('没有可用音源');
    }
    return Resolved(
      url: 'https://example.com/${song.name}.mp3',
      lyric: '',
      source: 'netease',
      cover: '',
      bitrate: 128,
    );
  }

  @override
  Future<void> recordPlay(Song song) async {}

  @override
  Future<String> startDownload(Song song, {String? dir}) async => '';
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

/// The bar reads these five things. Any one of them left behind from the
/// previous track shows up as stale text or the wrong button.
void _expectBarShows(PlayerController pc, {
  required String title,
  required bool audioRunning,
  required bool loading,
  required String? error,
}) {
  expect(pc.currentSong?.name, title, reason: '播放条标题');
  expect(pc.audioRunning, audioRunning, reason: '播放/暂停按钮');
  expect(pc.loading, loading, reason: '加载指示');
  expect(pc.error, error, reason: '错误提示');
  debugPrint('bar: title=$title audioRunning=$audioRunning loading=$loading '
      'error=$error phase=${pc.phase.name}');
}

void main() {
  // AudioPlayer touches a MethodChannel in its constructor, which needs the
  // binding to exist even though the fake player never calls the platform.
  TestWidgetsFlutterBinding.ensureInitialized();

  test('跳到无法解析的歌时播放条不再显示上一首的播放状态', () async {
    final engine = _FakeEngine()..dead.add('坏歌');
    final player = _FakePlayer();
    final pc = PlayerController(engine, player: player);
    addTearDown(pc.dispose);

    await pc.playQueue([_song('好歌'), _song('坏歌')], 0);
    _expectBarShows(pc, title: '好歌', audioRunning: true, loading: false,
        error: null);

    await pc.next();
    expect(pc.phase, PlaybackPhase.error);
    _expectBarShows(pc, title: '坏歌', audioRunning: false, loading: false,
        error: '这首歌暂时无法播放：没有可用音源');
    expect(pc.current, isNull,
        reason: '失败后不能还留着上一首的解析结果');
    expect(player.playing, isFalse,
        reason: '上一首的音频必须停下，否则标题和声音不是同一首歌');
  });

  test('跳到能解析的歌时播放条切到新歌并继续播放', () async {
    final engine = _FakeEngine();
    final player = _FakePlayer();
    final pc = PlayerController(engine, player: player);
    addTearDown(pc.dispose);

    await pc.playQueue([_song('第一首'), _song('第二首')], 0);
    _expectBarShows(pc, title: '第一首', audioRunning: true, loading: false,
        error: null);

    await pc.next();
    _expectBarShows(pc, title: '第二首', audioRunning: true, loading: false,
        error: null);
    expect(pc.current?.url, contains('第二首'));
    expect(player.lastUrl, contains('第二首'),
        reason: '播放器里装的必须是新歌');
    debugPrint('切歌后 state switched: YES');
  });

  test('出错后重试成功，播放条回到播放中', () async {
    final engine = _FakeEngine()..dead.add('坏歌');
    final player = _FakePlayer();
    final pc = PlayerController(engine, player: player);
    addTearDown(pc.dispose);

    await pc.playQueue([_song('坏歌')], 0);
    expect(pc.phase, PlaybackPhase.error);

    engine.dead.clear();
    await pc.retryCurrent();
    _expectBarShows(pc, title: '坏歌', audioRunning: true, loading: false,
        error: null);
  });
}
