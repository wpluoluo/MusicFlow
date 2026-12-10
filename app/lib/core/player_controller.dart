import 'dart:math' as math;
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:media_kit/media_kit.dart';

import 'desktop_audio.dart';
import 'audio_meter.dart';
import 'engine_client.dart';
import 'play_mode.dart';
import 'models.dart';

/// Owns playback. Resolving a track goes through the engine, which will fall
/// back to other platforms when the current source is dead.
class PlayerController extends ChangeNotifier {
  PlayerController(this._engine) {
    // Creating the mpv player is best-effort: it throws if media_kit was not
    // initialised, and a failure here must not take down the whole controller.
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      try {
        _mpv = createDesktopMpv();
        // Meter the desktop player so the visualiser can follow the music.
        final m = AudioMeter(_mpv!);
        _meter = m;
        m.start();
        m.addListener(() => energy.value = m.level);
      } catch (e) {
        debugPrint('[player] desktop mpv unavailable: $e');
        _mpv = null;
      }
    }
    // Advance when a track finishes. Without this the player simply stopped at
    // the end of every song, which made the queue and loop modes meaningless.
    _playerSubs.add(_player.playerStateStream.listen((state) {
      // playing flips without any call from us (focus loss, headset button, track
      // end), so the UI has to follow the player rather than our own calls.
      if (state.playing != _lastPlaying) {
        _lastPlaying = state.playing;
        notifyListeners();
      }
    }));
    _playerSubs.add(_player.processingStateStream.listen((state) {
      if (state != ProcessingState.completed) return;
      if (_advancing) return;
      // "completed" is a state, not an event: the stream keeps reporting it until
      // a new source is loaded. Handling it twice skipped a track each time, which
      // is what made the queue drift out of order after playing for a while.
      final key = _current?.url;
      if (key == null || key.isEmpty) return;
      if (key == _completedFor) return;
      _completedFor = key;
      _advancing = true;
      Future<void>.microtask(() async {
        try {
          await _onTrackCompleted();
        } finally {
          _advancing = false;
        }
      });
    }));
  }

  final math.Random _random = math.Random();

  bool _advancing = false;

  /// URL of the source whose completion has already been handled.
  String? _completedFor;

  final List<StreamSubscription<dynamic>> _playerSubs = [];

  /// When false, a finished track stops instead of advancing.
  bool autoNext = true;

  /// When true, played tracks are saved locally so they work offline.
  bool cacheOnPlay = true;

  /// Called once per track, when the audio reaches its end.
  ///
  /// This is the only place that decides what happens next: the player is never
  /// told to loop, so all four modes are expressed here and nowhere else.
  Future<void> _onTrackCompleted() async {
    if (_queue.isEmpty) return;

    // Rewind when stopping, otherwise pressing play afterwards resumes at the
    // very end and completes again immediately, which looks like a dead button.
    Future<void> stopAtStart() async {
      await _player.pause();
      await _player.seek(Duration.zero);
      _completedFor = null;
      notifyListeners();
    }

    if (!autoNext) {
      await stopAtStart();
      return;
    }

    switch (_mode) {
      case PlayMode.singleLoop:
        await _player.seek(Duration.zero);
        // Cleared so this track's next completion is handled again.
        _completedFor = null;
        unawaited(_player.play());
        notifyListeners();
        return;
      case PlayMode.sequential:
        if (_index >= _queue.length - 1) {
          await stopAtStart();
          return;
        }
        _index++;
      case PlayMode.listLoop:
        _index = (_index + 1) % _queue.length;
      case PlayMode.shuffle:
        if (_queue.length == 1) {
          await _player.seek(Duration.zero);
          _completedFor = null;
          unawaited(_player.play());
          notifyListeners();
          return;
        }
        _index = _pickDifferentIndex();
    }
    await _loadCurrent(autoPlay: true);
  }

  /// A random index other than the current one.
  ///
  /// Replaces a "mod microseconds until different" loop: it could spin an
  /// unbounded number of times and favoured low indexes.
  int _pickDifferentIndex() {
    if (_queue.length <= 1) return _index;
    final offset = _random.nextInt(_queue.length - 1) + 1;
    return (_index + offset) % _queue.length;
  }

  final EngineClient _engine;

  /// The equalizer has to be attached when the player is constructed; there is
  /// no API to add an audio effect afterwards.
  AndroidEqualizer? _equalizer;

  /// Desktop equalizers need the mpv player instance, which just_audio keeps
  /// private, so the app holds one of its own for filter control.
  Player? _mpv;
  Player? get mpv => _mpv;

  /// Real audio energy, when the platform can measure it.
  AudioMeter? _meter;
  AudioMeter? get meter => _meter;
  final ValueNotifier<double> energy = ValueNotifier<double>(0);

  bool get isDesktopAudio =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
  late final AudioPlayer _player = AudioPlayer(
    audioPipeline: AudioPipeline(androidAudioEffects: _androidEffects),
  );

  List<AndroidAudioEffect> get _androidEffects =>
      defaultTargetPlatform == TargetPlatform.android ? [_androidEqualizer] : const [];

  AndroidEqualizer get _androidEqualizer =>
      _equalizer ??= AndroidEqualizer();

  AndroidEqualizer? get equalizer =>
      defaultTargetPlatform == TargetPlatform.android ? _androidEqualizer : null;

  List<Song> _queue = [];
  int _index = -1;
  Resolved? _current;
  bool _loading = false;
  bool _lastPlaying = false;
  String? _error;
  PlayMode _mode = PlayMode.sequential;

  AudioPlayer get player => _player;
  Song? get currentSong => (_index >= 0 && _index < _queue.length) ? _queue[_index] : null;
  Resolved? get current => _current;
  List<Song> get queue => List.unmodifiable(_queue);
  bool get loading => _loading;
  String? get error => _error;
  PlayMode get mode => _mode;
  bool get shuffle => _mode == PlayMode.shuffle;
  bool get playing => _player.playing;

  Future<void> playQueue(List<Song> songs, int startIndex) async {
    if (songs.isEmpty) return;
    _queue = List.of(songs);
    _index = startIndex.clamp(0, songs.length - 1);
    await _loadCurrent(autoPlay: true);
  }

  /// Plays [song] immediately. When [context] is given the surrounding list
  /// becomes the queue so next/previous walk the list the user tapped in.
  Future<void> playSong(Song song, {List<Song>? context}) async {
    if (context != null && context.isNotEmpty) {
      var i = context.indexWhere((s) => s.key == song.key);
      if (i < 0) i = 0;
      await playQueue(context, i);
      return;
    }
    _queue = [song];
    _index = 0;
    await _loadCurrent(autoPlay: true);
  }

  Future<void> _loadCurrent({bool autoPlay = false}) async {
    final song = currentSong;
    if (song == null) return;
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final resolved = await _engine.resolveWithRetry(song);
      _error = null;
      _current = resolved;
      await _player.setUrl(resolved.url);
      // New source: allow its completion to be handled once.
      _completedFor = null;
      if (autoPlay) unawaited(_player.play());
      unawaited(_engine.recordPlay(song));
      // Cache-on-play: keep a local copy so the track works offline later.
      if (cacheOnPlay) {
        unawaited(_engine.startDownload(song).catchError((_) => ''));
      }
    } on EngineException catch (e) {
      // Do not auto-advance past a track that could not be resolved: silently
      // skipping is what made playback look like it ignored the song.
      _error = '这首歌暂时无法播放：${e.message}';
    } catch (e) {
      _error = '播放失败: $e';
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> toggle() async {
    if (_player.playing) {
      await _player.pause();
    } else if (_current == null) {
      await _loadCurrent(autoPlay: true);
    } else {
      // Deliberately not awaited: this future resolves when playback finishes, so
      // awaiting it would hold the rebuild until the track ended.
      unawaited(_player.play());
    }
    notifyListeners();
  }

  /// Guards against overlapping transitions.
  ///
  /// Resolving a track is a network round trip. Without this, a second tap lands
  /// while the first is still resolving, two loads interleave and the index ends
  /// up ahead of whatever actually plays.
  Future<void> next() async {
    if (_queue.isEmpty || _advancing) return;
    if (_queue.length == 1) {
      // Nothing to advance to. Restart rather than going silent: pausing here made
      // the button look broken on a one-song queue.
      await _player.seek(Duration.zero);
      if (!_player.playing) unawaited(_player.play());
      notifyListeners();
      return;
    }
    _advancing = true;
    try {
      switch (_mode) {
        case PlayMode.shuffle:
          _index = _pickDifferentIndex();
        case PlayMode.sequential:
          // Sequential wraps at the end: pressing next has to do something
          // visible, or it reads as a dead button.
          _index = (_index + 1) % _queue.length;
        case PlayMode.listLoop:
        case PlayMode.singleLoop:
          _index = (_index + 1) % _queue.length;
      }
      await _loadCurrent(autoPlay: true);
    } finally {
      _advancing = false;
    }
  }

  Future<void> previous() async {
    if (_queue.isEmpty || _advancing) return;
    if (_queue.length == 1) {
      await _player.seek(Duration.zero);
      if (!_player.playing) unawaited(_player.play());
      notifyListeners();
      return;
    }
    _advancing = true;
    try {
      _index = (_index - 1 + _queue.length) % _queue.length;
      await _loadCurrent(autoPlay: true);
    } finally {
      _advancing = false;
    }
  }

  /// Retries the current track, used by the error strip in the player bar.
  Future<void> retryCurrent() async {
    if (_index < 0 || _index >= _queue.length) return;
    _error = null;
    notifyListeners();
    await _loadCurrent(autoPlay: true);
  }

  /// Inserts [song] right after the current track.
  void playNext(Song song) {
    if (_queue.isEmpty) {
      _queue = [song];
      _index = 0;
      _loadCurrent(autoPlay: true);
      return;
    }
    _queue.insert(_index + 1, song);
    notifyListeners();
  }

  /// Appends [song] to the end of the queue.
  void appendToQueue(Song song) {
    if (_queue.isEmpty) {
      _queue = [song];
      _index = 0;
      _loadCurrent(autoPlay: true);
      return;
    }
    _queue.add(song);
    notifyListeners();
  }

  /// Removes the track at [index], keeping the current track playing.
  void removeFromQueue(int index) {
    if (index < 0 || index >= _queue.length) return;
    final removingCurrent = index == _index;
    _queue.removeAt(index);
    if (_queue.isEmpty) {
      _index = -1;
      _current = null;
      _player.stop();
      notifyListeners();
      return;
    }
    if (index < _index) {
      _index--;
    } else if (removingCurrent) {
      // Keep the same position, which now holds the next track.
      _index = _index.clamp(0, _queue.length - 1);
      _loadCurrent(autoPlay: _player.playing);
      return;
    }
    notifyListeners();
  }

  Future<void> seek(Duration d) => _player.seek(d);

  Future<void> setSpeed(double v) => _player.setSpeed(v);

  Future<void> setVolume(double v) async {
    await _player.setVolume(v);
    notifyListeners();
  }

  /// Cycles sequential -> list loop -> single loop -> shuffle -> sequential.
  void cycleMode() {
    _mode = switch (_mode) {
      PlayMode.sequential => PlayMode.listLoop,
      PlayMode.listLoop => PlayMode.singleLoop,
      PlayMode.singleLoop => PlayMode.shuffle,
      PlayMode.shuffle => PlayMode.sequential,
    };
    _applyMode();
    notifyListeners();
  }

  void setMode(PlayMode mode) {
    _mode = mode;
    _applyMode();
    notifyListeners();
  }

  void toggleShuffle() {
    setMode(_mode == PlayMode.shuffle ? PlayMode.sequential : PlayMode.shuffle);
  }

  /// Kept for call sites that just want to advance the mode.
  void cycleLoop() => cycleMode();

  /// The player is always told not to loop.
  ///
  /// Our queue is one source at a time, so LoopMode.all degenerates into
  /// LoopMode.one: the player replays the current track while the completion
  /// handler advances the index. Two mechanisms deciding the same thing is what
  /// made playback drift after a few tracks. Looping is handled below, in one
  /// place, for all four modes.
  void _applyMode() {
    _player.setLoopMode(LoopMode.off);
  }

  /// Exposes live position so the UI (and diagnostics) can confirm audio is
  /// really decoding rather than just buffering.
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  void dispose() {
    for (final sub in _playerSubs) {
      unawaited(sub.cancel());
    }
    _playerSubs.clear();
    _player.dispose();
    super.dispose();
  }
}

