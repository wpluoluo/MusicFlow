import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/playback_phase.dart';
import 'package:musicflow_app/core/player_controller.dart';

/// Minimal stand-in for the platform audio backend (see player_load_race_test).
class _FakePlayer extends AudioPlayer {
  bool _playing = false;
  ProcessingState _state = ProcessingState.idle;
  Duration? _duration;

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
  Future<void> dispose() async {
    await _stateCtrl.close();
    await _posCtrl.close();
  }
}

class _FailingEngine extends EngineClient {
  _FailingEngine() : super(port: 1);

  @override
  Future<Resolved> resolve(Song song) =>
      Future.error(EngineException('没有找到可播放的音源'));

  @override
  Future<void> recordPlay(Song song) async {}

  @override
  Future<String> startDownload(Song song, {String? dir}) async => '';
}

Song _song() => Song(
      id: '73C2FB363EEB46FDCE274FDA1F7A74BA',
      name: '虞兮叹 (DJ沈念版)',
      artist: '闻人听書_',
      album: '虞兮叹',
      duration: 201,
      source: 'kugou',
      cover: '',
      bitrate: 128,
      isVip: false,
    );

/// Serves `/resolve` with the given status and body.
Future<HttpServer> _serveResolve(int status, String body) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    req.response.statusCode = status;
    req.response.headers.contentType =
        ContentType('text', 'plain', charset: 'utf-8');
    req.response.write(body);
    await req.response.close();
  });
  return server;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The test binding installs an HttpOverrides that answers every request with
  // an empty 400. These tests talk to a loopback server on purpose, so the
  // real client has to be restored while they run.
  HttpOverrides? savedOverrides;
  setUp(() {
    savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });
  tearDown(() {
    HttpOverrides.global = savedOverrides;
  });

  test('引擎的 no playable source 翻译成可读提示，不再出现「无法播放: 无法播放:」', () async {
    final server = await _serveResolve(404, 'no playable source\n');
    addTearDown(server.close);
    final client = EngineClient(port: server.port);

    Object? error;
    try {
      await client.resolve(_song());
    } catch (e) {
      error = e;
    }
    expect(error, isA<EngineException>());
    expect((error as EngineException).message, '没有找到可播放的音源');
    expect(error.message, isNot(contains('无法播放')));
    expect(error.message, isNot(contains('no playable source')));
  });

  test('引擎返回的其他错误原样透传，不重复加前缀', () async {
    final server = await _serveResolve(404, 'bad body\n');
    addTearDown(server.close);
    final client = EngineClient(port: server.port);

    Object? error;
    try {
      await client.resolve(_song());
    } catch (e) {
      error = e;
    }
    expect((error as EngineException).message, 'bad body');
  });

  test('播放失败时错误条只出现一次「无法播放」意思的文案', () async {
    final pc = PlayerController(_FailingEngine(), player: _FakePlayer());
    addTearDown(pc.dispose);

    await pc.playSong(_song());

    expect(pc.phase, PlaybackPhase.error);
    expect(pc.error, '这首歌暂时无法播放：没有找到可播放的音源');
    expect(pc.error, isNot(contains('无法播放: ')));
  });
}
