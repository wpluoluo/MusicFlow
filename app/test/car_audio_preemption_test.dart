import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';

import 'package:musicflow_app/core/car_audio_service.dart';
import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/player_controller.dart';

class _FakeAudioPlayer extends AudioPlayer {
  bool _playing = false;
  int playCalls = 0;
  int pauseCalls = 0;
  final _stateCtrl = StreamController<PlayerState>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();

  void _emit() => _stateCtrl.add(PlayerState(_playing, ProcessingState.ready));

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
    playCalls++;
    _playing = true;
    _emit();
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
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
  Future<String> startDownload(Song song, {String? dir}) async => 'job-1';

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

  test('媒体按键幂等：播放中再收到播放不暂停，暂停后再收到暂停不开始播放', () async {
    final pc = PlayerController(_FakeEngine(), player: _FakeAudioPlayer());
    addTearDown(pc.dispose);
    final handler = MusicFlowAudioHandler(pc);
    addTearDown(handler.detach);

    await pc.playQueue([_song('a', '歌A'), _song('b', '歌B')], 0);
    expect(pc.audioRunning, isTrue);

    // Car/headset sends play while already playing: must stay playing.
    await handler.play();
    expect(pc.audioRunning, isTrue);
    expect(pc.currentSong?.id, 'a');

    // Pause arrives twice: stays paused, never restarts playback.
    await handler.pause();
    expect(pc.audioRunning, isFalse);
    await handler.pause();
    expect(pc.audioRunning, isFalse);

    // Explicit play resumes the same track.
    await handler.play();
    expect(pc.audioRunning, isTrue);
    expect(pc.currentSong?.id, 'a');
  });

  test('暂停后对外发布 idle 并清空控制项，避免车机继续把 MusicFlow 当媒体源', () async {
    final pc = PlayerController(_FakeEngine(), player: _FakeAudioPlayer());
    addTearDown(pc.dispose);
    final handler = MusicFlowAudioHandler(pc);
    addTearDown(handler.detach);

    await pc.playQueue([_song('a', '歌A')], 0);
    expect(handler.playbackState.value.processingState,
        AudioProcessingState.ready);
    expect(handler.playbackState.value.playing, isTrue);
    expect(
        handler.playbackState.value.controls, contains(MediaControl.pause));
    expect(handler.playbackState.value.systemActions,
        contains(MediaAction.seek));
    expect(handler.mediaItem.value?.title, '歌A');

    await handler.pause();
    expect(handler.playbackState.value.processingState,
        AudioProcessingState.idle);
    expect(handler.playbackState.value.playing, isFalse);
    expect(handler.playbackState.value.controls, isEmpty);
    expect(handler.playbackState.value.systemActions, isEmpty);

    // Any later notification while paused must keep publishing idle.
    await pc.setVolume(0.5);
    expect(handler.playbackState.value.processingState,
        AudioProcessingState.idle);

    // stop() pauses too and ends in idle.
    await handler.play();
    expect(handler.playbackState.value.playing, isTrue);
    await handler.stop();
    expect(pc.audioRunning, isFalse);
    expect(handler.playbackState.value.processingState,
        AudioProcessingState.idle);
    expect(handler.playbackState.value.playing, isFalse);
  });

  test('队列为空时媒体按键不会凭空开始播放或跳转', () async {
    final pc = PlayerController(_FakeEngine(), player: _FakeAudioPlayer());
    addTearDown(pc.dispose);
    final handler = MusicFlowAudioHandler(pc);
    addTearDown(handler.detach);

    await handler.play();
    expect(pc.audioRunning, isFalse);
    expect(pc.currentSong, isNull);
    await handler.skipToNext();
    await handler.skipToPrevious();
    await handler.seek(const Duration(seconds: 5));
    expect(pc.currentSong, isNull);
    expect(pc.audioRunning, isFalse);
    expect(handler.playbackState.value.processingState,
        AudioProcessingState.idle);
    expect(handler.mediaItem.value, isNull);
  });

  test('controller.play/pause 幂等，toggle 仍可正常切换', () async {
    final pc = PlayerController(_FakeEngine(), player: _FakeAudioPlayer());
    addTearDown(pc.dispose);

    await pc.playQueue([_song('a', '歌A')], 0);
    expect(pc.audioRunning, isTrue);

    await pc.play();
    expect(pc.audioRunning, isTrue);

    await pc.toggle();
    expect(pc.audioRunning, isFalse);
    await pc.pause();
    expect(pc.audioRunning, isFalse);

    await pc.toggle();
    expect(pc.audioRunning, isTrue);

    // Clearing the queue stops audio and publishes idle.
    final handler = MusicFlowAudioHandler(pc);
    addTearDown(handler.detach);
    pc.clearQueue(keepCurrent: false);
    await Future<void>.delayed(Duration.zero);
    expect(pc.audioRunning, isFalse);
    expect(pc.currentSong, isNull);
    expect(handler.playbackState.value.processingState,
        AudioProcessingState.idle);
    expect(handler.mediaItem.value, isNull);
  });
}
