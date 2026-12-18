import 'dart:math' as math;
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:media_kit/media_kit.dart';

import 'desktop_audio.dart';
import 'audio_meter.dart';
import 'beat_client.dart';
import 'beat_grid.dart';
import 'engine_client.dart';
import 'play_mode.dart';
import 'playback_phase.dart';
import 'playback_rules.dart';
import 'models.dart';

/// Owns playback. Resolving a track goes through the engine, which will fall
/// back to other platforms when the current source is dead.
class PlayerController extends ChangeNotifier {
  PlayerController(this._engine, {AudioPlayer? player}) : _injected = player {
    // Creating the mpv player is best-effort: it throws if media_kit was not
    // initialised, and a failure here must not take down the whole controller.
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      try {
        _mpv = createDesktopMpv();
        // Meter the desktop player so the visualiser can follow the music.
        final m = AudioMeter(_mpv!);
        _meter = m;
        m.start();
        m.addListener(() {
          energy.value = m.level;
          if (_beatGrid == null) pulse.value = m.level;
        });
      } catch (e) {
        debugPrint('[player] desktop mpv unavailable: $e');
        _mpv = null;
      }
    }
    // Advance when a track finishes. Without this the player simply stopped at
    // the end of every song, which made the queue and loop modes meaningless.
    // The player is a state source, not a set of independent flags. Both streams
    // only ever feed the phase, and the phase decides what the UI sees.
    _playerSubs.add(_player.playerStateStream.listen((_) => _syncPhase()));
    _playerSubs.add(_player.processingStateStream.listen((state) {
      _syncPhase();
      if (state != ProcessingState.completed) return;
      if (_advancing) return;
      // "completed" is a state, not an event: the stream keeps reporting it until
      // a new source is loaded. Handling it twice skipped a track each time, which
      // is what made the queue drift out of order after playing for a while.
      final key = _current?.url;
      if (key == null || key.isEmpty) return;
      if (key == _completedFor) return;
      _completedFor = key;
      // No in-flight flag here: _advance() takes it. Setting it before calling in
      // made the guard in _advance() reject the very call it was protecting.
      Future<void>.microtask(_onTrackCompleted);
    }));
  }

  final math.Random _random = math.Random();

  /// Notifies only when the derived phase actually changes, so the UI rebuilds on
  /// real transitions rather than on every internal assignment.
  void _syncPhase() {
    final now = phase;
    if (now == _lastPhase) return;
    _lastPhase = now;
    notifyListeners();
  }

  /// Notifies and records the phase that was just published.
  void _notify() {
    _lastPhase = phase;
    notifyListeners();
  }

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
  /// Routes through [decideAdvance] like every other way of leaving a track, so
  /// the automatic and manual paths cannot drift apart.
  Future<void> _onTrackCompleted() async {
    if (_queue.isEmpty) return;
    if (!autoNext) {
      await _stopAtStart();
      return;
    }
    await _advance(manual: false);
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

  /// What the pulse visualiser should draw, 0..1.
  ///
  /// Beat grid when the track has been analysed, live metering otherwise. One
  /// value so the widgets never have to know which source is in play.
  final ValueNotifier<double> pulse = ValueNotifier<double>(0);

  bool _disposed = false;
  BeatGrid? _beatGrid;
  BeatGrid? get beatGrid => _beatGrid;
  StreamSubscription<Duration>? _beatSub;

  bool get isDesktopAudio =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  /// Overridden by tests: a fake player keeps the state machine testable
  /// without a platform audio backend. Production always leaves this null.
  final AudioPlayer? _injected;
  late final AudioPlayer _player = _injected ??
      AudioPlayer(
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
  /// True while a track is being resolved. Part of the phase, not a state of its
  /// own: the interface only ever asks for the phase.
  bool _resolving = false;
  PlaybackPhase _lastPhase = PlaybackPhase.idle;
  String? _error;
  PlayMode _mode = PlayMode.sequential;

  AudioPlayer get player => _player;
  Song? get currentSong => (_index >= 0 && _index < _queue.length) ? _queue[_index] : null;
  Resolved? get current => _current;
  List<Song> get queue => List.unmodifiable(_queue);
  /// The single source of truth for what the player is doing.
  PlaybackPhase get phase => derivePhase(
        hasTrack: currentSong != null,
        resolving: _resolving,
        hasError: _error != null,
        playing: _player.playing,
        completed: _player.processingState == ProcessingState.completed,
      );

  /// Derived, kept so existing call sites read naturally.
  bool get loading => phase == PlaybackPhase.loading;
  bool get playing => phase == PlaybackPhase.playing;

  /// Whether audio is actually running right now.
  ///
  /// [phase] is the displayed state, and during a slow resolve it reads "loading"
  /// while the previous track is still audible. Controls have to follow the audio,
  /// not the label, or the pause button disappears exactly when the user needs it.
  bool get audioRunning => _player.playing;
  String? get error => _error;
  PlayMode get mode => _mode;
  bool get shuffle => _mode == PlayMode.shuffle;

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

  /// Increments per load so a slow resolve of an earlier track cannot land
  /// after a newer one and replace the audio (and the published state) of the
  /// song the user actually picked.
  int _loadSeq = 0;

  Future<void> _loadCurrent({bool autoPlay = false}) async {
    final song = currentSong;
    if (song == null) return;
    final seq = ++_loadSeq;
    _resolving = true;
    _error = null;
    // Drop the previous track's resolution immediately: it belongs to a
    // different song, and keeping it made the bar show one track's state while
    // the queue had already moved on.
    _current = null;
    _notify();
    try {
      final resolved = await _engine.resolveWithRetry(song);
      // Another load started while this one was resolving: its track is the
      // one the user wants, so this answer is discarded before it touches the
      // player. Without the check a slow first tap could stop or replace the
      // second one after it had already started playing.
      if (_disposed || seq != _loadSeq) return;
      await _player.setUrl(resolved.url);
      if (_disposed || seq != _loadSeq) return;
      _error = null;
      // Only publish the resolved track once the audio is actually loaded:
      // assigning before setUrl left _current pointing at a URL the player
      // never received, so a later play press replayed the previous track.
      _current = resolved;
      unawaited(_loadBeats(song));
      // New source: allow its completion to be handled once.
      _completedFor = null;
      if (autoPlay) unawaited(_player.play());
      unawaited(_engine.recordPlay(song));
      // Cache-on-play: keep a local copy so the track works offline later.
      if (cacheOnPlay) {
        unawaited(_engine.startDownload(song).catchError((_) => ''));
      }
    } on EngineException catch (e) {
      if (_disposed || seq != _loadSeq) return;
      // Do not auto-advance past a track that could not be resolved: silently
      // skipping is what made playback look like it ignored the song.
      _error = '这首歌暂时无法播放：${e.message}';
      await _releaseAudio();
    } catch (e) {
      if (_disposed || seq != _loadSeq) return;
      _error = '播放失败: $e';
      await _releaseAudio();
    } finally {
      if (seq == _loadSeq) {
        _resolving = false;
        _notify();
      }
    }
  }

  /// Stops the audio when a track cannot be loaded.
  ///
  /// Without this the previous track kept playing under the new track's title,
  /// so the bar said one thing and the speakers did another.
  Future<void> _releaseAudio() async {
    _current = null;
    _completedFor = null;
    try {
      await _player.stop();
    } catch (_) {
      // Stopping a player that never loaded anything is not an error.
    }
    await _beatSub?.cancel();
    _beatSub = null;
    _beatGrid = null;
    pulse.value = 0;
  }

  /// Attaches the precomputed rhythm for [song], if the engine has it.
  ///
  /// Fire-and-forget: the track is already playing by the time this resolves, and
  /// a miss just leaves the metering fallback in place.
  Future<void> _loadBeats(Song song) async {
    final key = song.key;

    var grid = await fetchBeatGrid(key);
    if (grid == null) {
      // Not analysed yet: start an in-memory pass and wait briefly for it. Four
      // polls at 1.2 s covers a typical decode of the first forty seconds.
      unawaited(requestBeatAnalysis(song));
      for (var i = 0; i < 4 && grid == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        if (_disposed || currentSong?.key != key) return;
        grid = await fetchBeatGrid(key);
      }
    }
    if (_disposed) return;
    if (currentSong?.key != key) return; // track changed while we waited

    await _beatSub?.cancel();
    _beatSub = null;
    _beatGrid = (grid != null && grid.usable) ? grid : null;
    if (_beatGrid == null) {
      pulse.value = energy.value;
      return;
    }
    _beatSub = _player.positionStream.listen((pos) {
      final grid = _beatGrid;
      if (grid == null) return;
      // Scaled, not switched: an uncertain rhythm still moves, just less.
      pulse.value = grid.punchAt(pos.inMilliseconds) * grid.intensity;
    });
  }

  Future<void> toggle() async {
    if (_player.playing) {
      await _player.pause();
    } else if (_current == null) {
      // A resolve is already in flight for this track; a second one would race
      // it and leave two loads interleaved.
      if (_resolving) return;
      await _loadCurrent(autoPlay: true);
    } else {
      // Deliberately not awaited: this future resolves when playback finishes, so
      // awaiting it would hold the rebuild until the track ended.
      unawaited(_player.play());
    }
    _notify();
  }

  /// Guards against overlapping transitions.
  ///
  /// Resolving a track is a network round trip. Without this, a second tap lands
  /// while the first is still resolving, two loads interleave and the index ends
  /// up ahead of whatever actually plays.
  /// Manual skip. The destination comes from the same rule function the automatic
  /// advance uses, so the two can never disagree.
  Future<void> next() async => _advance(manual: true);

  Future<void> previous() async {
    if (_queue.isEmpty || _advancing) return;
    _advancing = true;
    try {
      final target = decidePrevious(index: _index, length: _queue.length);
      if (target < 0) return;
      if (target == _index) {
        await _replayCurrent();
        return;
      }
      _index = target;
      await _loadCurrent(autoPlay: true);
    } finally {
      _advancing = false;
    }
  }

  /// Applies an advance decision. Guarded so a second tap cannot interleave with a
  /// resolve that is still in flight.
  Future<void> _advance({required bool manual}) async {
    if (_queue.isEmpty || _advancing) return;
    _advancing = true;
    try {
      final decision = decideAdvance(
        mode: _mode,
        index: _index,
        length: _queue.length,
        manual: manual,
        randomBelow: _random.nextInt,
      );
      switch (decision.action) {
        case AdvanceAction.stop:
          await _stopAtStart();
        case AdvanceAction.restart:
          await _replayCurrent();
        case AdvanceAction.play:
          _index = decision.index;
          await _loadCurrent(autoPlay: true);
      }
    } finally {
      _advancing = false;
    }
  }

  /// Rewinds and keeps playing. Used when there is nowhere else to go.
  Future<void> _replayCurrent() async {
    await _player.seek(Duration.zero);
    _completedFor = null;
    if (!_player.playing) unawaited(_player.play());
    _notify();
  }

  /// Rewinds and pauses. Leaving the position at the end made a later play press
  /// complete instantly, which read as a broken button.
  Future<void> _stopAtStart() async {
    await _player.pause();
    await _player.seek(Duration.zero);
    _completedFor = null;
    _notify();
  }

  /// Retries the current track, used by the error strip in the player bar.
  Future<void> retryCurrent() async {
    if (_index < 0 || _index >= _queue.length) return;
    _error = null;
    _notify();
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
    _notify();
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
    _notify();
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
      _notify();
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
    _notify();
  }

  Future<void> seek(Duration d) => _player.seek(d);

  Future<void> setSpeed(double v) => _player.setSpeed(v);

  Future<void> setVolume(double v) async {
    await _player.setVolume(v);
    _notify();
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
    _notify();
  }

  void setMode(PlayMode mode) {
    _mode = mode;
    _applyMode();
    _notify();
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
    _disposed = true;
    unawaited(_beatSub?.cancel() ?? Future<void>.value());
    pulse.dispose();
    for (final sub in _playerSubs) {
      unawaited(sub.cancel());
    }
    _playerSubs.clear();
    _player.dispose();
    super.dispose();
  }
}

