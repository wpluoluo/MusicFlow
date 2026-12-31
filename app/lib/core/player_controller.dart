import 'dart:math' as math;
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
    _playerSubs.add(_player.playerStateStream.listen((st) {
      _syncPhase();
      if (!st.playing) _schedulePersist();
    }));
    _volumeSub = _player.volumeStream.listen((v) {
      _volume = v;
      if (v >= 0.15) _volumeBeforeMute = v;
    });
    _playerSubs.add(_volumeSub!);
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
    unawaited(_initAudioSession());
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
        // Focus and interruptions are handled here: just_audio's defaults keep
        // requesting focus without ever releasing it and restart playback when
        // focus comes back, which made MusicFlow talk over other apps.
        handleInterruptions: false,
        handleAudioSessionActivation: false,
      );

  AudioSession? _session;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSub;
  StreamSubscription<void>? _noisySub;

  bool get _supportsAudioSession =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);

  /// Configures the audio session once and listens for system interruptions.
  ///
  /// Focus is requested only while audio is actually running and abandoned the
  /// moment playback pauses, so a stopped MusicFlow never keeps other apps
  /// (short videos, another player, car radio) interrupted or resumes by itself.
  Future<void> _initAudioSession() async {
    if (!_supportsAudioSession) return;
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      if (_disposed) return;
      _session = session;
      _interruptionSub =
          session.interruptionEventStream.listen(_onInterruptionEvent);
      _noisySub = session.becomingNoisyEventStream.listen((_) {
        unawaited(pause());
      });
    } catch (_) {
      // No audio session on this build/platform: play without focus handling.
    }
  }

  void _onInterruptionEvent(AudioInterruptionEvent event) {
    // Only losing focus pauses us. Regaining it never restarts playback by
    // itself: auto-resuming is what made MusicFlow start singing over whatever
    // the user switched to once that app released focus.
    if (!event.begin) return;
    if (event.type == AudioInterruptionType.duck) return;
    unawaited(_pauseForInterruption());
  }

  Future<void> _pauseForInterruption() async {
    if (_disposed) return;
    try {
      if (_player.playing) await _player.pause();
    } catch (_) {}
    await _releaseAudioFocus();
    if (!_disposed) _notify();
  }

  Future<void> _releaseAudioFocus() async {
    final session = _session;
    if (session == null) return;
    try {
      await session.setActive(false);
    } catch (_) {}
  }

  /// Requests focus, then starts the platform player. Without a session
  /// (desktop, tests) playback starts synchronously so state stays predictable.
  void _startPlayback() {
    if (_disposed) return;
    final session = _session;
    if (session == null) {
      unawaited(_player.play());
      return;
    }
    unawaited(() async {
      var ok = true;
      try {
        ok = await session.setActive(true);
      } catch (_) {
        ok = true;
      }
      if (_disposed || !ok) return;
      unawaited(_player.play());
    }());
  }

  List<AndroidAudioEffect> get _androidEffects =>
      defaultTargetPlatform == TargetPlatform.android ? [_androidEqualizer] : const [];

  AndroidEqualizer get _androidEqualizer =>
      _equalizer ??= AndroidEqualizer();

  AndroidEqualizer? get equalizer =>
      defaultTargetPlatform == TargetPlatform.android ? _androidEqualizer : null;

  List<Song> _queue = [];
  int _index = -1;
  int _priorityCount = 0;

  /// Persistent queue fields. Disabled by default so tests never touch disk
  /// or schedule background timers unless explicitly enabled.
  static const _kQueueKey = 'playerQueueJson';
  static const _kIndexKey = 'playerQueueIndex';
  static const _kPosKey = 'playerQueuePositionMs';
  static const _kModeKey = 'playerQueueMode';
  bool persistenceEnabled = false;
  bool _hasRestoredQueue = false;
  Duration? _pendingResumePosition;
  Timer? _persistDebounce;
  Timer? _positionPersistTimer;
  StreamSubscription<double>? _volumeSub;

  double _volume = 1.0;
  bool _muted = false;
  double _volumeBeforeMute = 1.0;
  bool _ducking = false;
  double _volumeBeforeDuck = 1.0;
  bool _userOverrodeDuck = false;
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

  /// Number of priority ("play next") tracks sitting right after [_index].
  int get priorityCount => _priorityCount;
  int get currentIndex => _index;

  List<Song> get priorityTracks {
    if (_priorityCount <= 0 || _index + 1 >= _queue.length) return const [];
    final end = (_index + 1 + _priorityCount).clamp(0, _queue.length);
    return List.unmodifiable(_queue.sublist(_index + 1, end));
  }

  double get volume => _volume;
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
    if (songs.isEmpty) {
      _clearToEmptyQueue();
      return;
    }
    _clearDuckOnNewTrack();
    _priorityCount = 0;
    _pendingResumePosition = null;
    _queue = List.of(songs);
    _index = startIndex.clamp(0, songs.length - 1);
    _advancing = true;
    final seq = ++_loadSeq;
    _schedulePersist();
    try {
      await _loadCurrent(autoPlay: true, seq: seq);
    } finally {
      if (seq == _loadSeq) _advancing = false;
    }
  }

  /// Plays the track at [index] of the current queue (e.g. tapping a queue row).
  Future<void> playAt(int index) async {
    if (index < 0 || index >= _queue.length || _disposed) return;
    final seq = ++_loadSeq;
    _advancing = true;
    try {
      _clearDuckOnNewTrack();
      _pendingResumePosition = null;
      _reorderPriorityAround(index);
      await _loadCurrent(autoPlay: true, seq: seq);
    } finally {
      if (seq == _loadSeq) _advancing = false;
    }
  }

  /// Plays [song] immediately. When [context] is given the surrounding list
  /// becomes the queue so next/previous walk the list the user tapped in.
  Future<void> playSong(Song song, {List<Song>? context}) async {
    if (context != null && context.isNotEmpty) {
      var i = context.indexWhere((s) => s.key == song.key);
      if (i < 0) i = context.indexWhere((s) => s.sameTrack(song));
      if (i < 0) i = 0;
      await playQueue(context, i);
      return;
    }
    _clearDuckOnNewTrack();
    _queue = [song];
    _index = 0;
    _priorityCount = 0;
    _pendingResumePosition = null;
    _advancing = true;
    final seq = ++_loadSeq;
    try {
      await _loadCurrent(autoPlay: true, seq: seq);
    } finally {
      if (seq == _loadSeq) _advancing = false;
    }
  }

  /// Increments per load so a slow resolve of an earlier track cannot land
  /// after a newer one and replace the audio (and the published state) of the
  /// song the user actually picked.
  int _loadSeq = 0;

  Future<void> _loadCurrent({bool autoPlay = false, int? seq}) async {
    if (_disposed) return;
    final song = currentSong;
    if (song == null) return;
    final mySeq = seq ?? ++_loadSeq;
    if (mySeq > _loadSeq) _loadSeq = mySeq;
    _resolving = true;
    _error = null;
    // Drop the previous track's resolution immediately: it belongs to a
    // different song, and keeping it made the bar show one track's state while
    // the queue had already moved on.
    _current = null;
    _notify();
    try {
      final Resolved resolved;
      if (song.isLocal) {
        final lyric = await _engine.localLyric(song.id).catchError((_) => '');
        resolved = Resolved(
          url: _engine.localStreamUrl(song.id),
          lyric: lyric,
          source: 'local',
          cover: song.cover,
          bitrate: song.bitrate,
        );
      } else {
        resolved = await _engine.resolveWithRetry(song);
      }
      // Another load started while this one was resolving: its track is the
      // one the user wants, so this answer is discarded before it touches the
      // player. Without the check a slow first tap could stop or replace the
      // second one after it had already started playing.
      if (_disposed || mySeq != _loadSeq) return;
      await _player.setUrl(resolved.url);
      if (_disposed || mySeq != _loadSeq) return;
      _error = null;
      // Only publish the resolved track once the audio is actually loaded:
      // assigning before setUrl left _current pointing at a URL the player
      // never received, so a later play press replayed the previous track.
      final pendingPos = _pendingResumePosition;
      if (pendingPos != null) {
        _pendingResumePosition = null;
        try {
          await _player.seek(pendingPos);
        } catch (_) {}
      }
      if (_disposed || mySeq != _loadSeq) return;
      _current = resolved;
      // New source: allow its completion to be handled once.
      _completedFor = null;
      if (autoPlay) _startPlayback();
      _schedulePersist();
      if (!song.isLocal) {
        unawaited(_loadBeats(song));
        unawaited(_engine.recordPlay(song).catchError((_) {}));
        // Cache-on-play: keep a local copy so the track works offline later.
        if (cacheOnPlay) {
          unawaited(_engine.startDownload(song).catchError((_) => ''));
        }
      } else {
        unawaited(_beatSub?.cancel());
        _beatSub = null;
        _beatGrid = null;
        pulse.value = 0;
      }
    } on EngineException catch (e) {
      if (_disposed || mySeq != _loadSeq) return;
      // Do not auto-advance past a track that could not be resolved: silently
      // skipping is what made playback look like it ignored the song.
      _error = '这首歌暂时无法播放：${e.message}';
      await _releaseAudio();
    } catch (e) {
      if (_disposed || mySeq != _loadSeq) return;
      _error = '播放失败: $e';
      await _releaseAudio();
    } finally {
      if (mySeq == _loadSeq) {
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
    await _releaseAudioFocus();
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

  /// Starts or resumes playback. Idempotent: media buttons from a car or
  /// headset must not toggle playback, so "play" while already playing is a
  /// no-op and "play" with nothing queued does not invent a track.
  Future<void> play() async {
    if (_disposed) return;
    if (_player.playing) return;
    if (_current == null) {
      // A resolve is already in flight for this track; a second one would race
      // it and leave two loads interleaved.
      if (_resolving) return;
      if (currentSong == null) return;
      await _loadCurrent(autoPlay: true);
      return;
    }
    _startPlayback();
    _notify();
  }

  /// Pauses playback and gives up audio focus so other apps are unaffected.
  Future<void> pause() async {
    if (_disposed) return;
    if (_player.playing) {
      try {
        await _player.pause();
      } catch (_) {}
    }
    await _releaseAudioFocus();
    if (!_disposed) _notify();
  }

  Future<void> toggle() async {
    if (_player.playing) {
      await pause();
      return;
    }
    await play();
  }

  /// Guards against overlapping transitions.
  ///
  /// Resolving a track is a network round trip. Without this, a second tap lands
  /// while the first is still resolving, two loads interleave and the index ends
  /// up ahead of whatever actually plays.
  /// Manual skip. The destination comes from the same rule function the automatic
  /// advance uses, so the two can never disagree.
  Future<void> next({bool manual = true}) async =>
      _advance(manual: manual);

  Future<void> previous() async {
    if (_queue.isEmpty || _advancing || _disposed) return;
    _advancing = true;
    final seq = ++_loadSeq;
    try {
      _clearDuckOnNewTrack();
      final target = decidePrevious(index: _index, length: _queue.length);
      if (target < 0) return;
      if (target == _index) {
        await _replayCurrent();
        return;
      }
      if (_priorityCount > 0) {
        _reorderPriorityAround(target);
      } else {
        _index = target;
        _priorityCount = 0;
      }
      await _loadCurrent(autoPlay: true, seq: seq);
    } finally {
      if (seq == _loadSeq) _advancing = false;
    }
  }

  /// Applies an advance decision. Guarded so a second tap cannot interleave with a
  /// resolve that is still in flight.
  Future<void> _advance({required bool manual}) async {
    if (_queue.isEmpty || _advancing || _disposed) return;
    _advancing = true;
    final seq = ++_loadSeq;
    try {
      if (manual) _clearDuckOnNewTrack();
      // Priority "play next" inserts always come first, even in single-loop or
      // shuffle mode, and finish in the exact order they were requested.
      if (_priorityCount > 0 && _index + 1 < _queue.length) {
        _priorityCount--;
        _index++;
        await _loadCurrent(autoPlay: true, seq: seq);
        return;
      }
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
          await _loadCurrent(autoPlay: true, seq: seq);
      }
    } finally {
      if (seq == _loadSeq) _advancing = false;
    }
  }

  /// Rewinds and keeps playing. Used when there is nowhere else to go.
  Future<void> _replayCurrent() async {
    await _player.seek(Duration.zero);
    _completedFor = null;
    if (!_player.playing) _startPlayback();
    _notify();
  }

  /// Rewinds and pauses. Leaving the position at the end made a later play press
  /// complete instantly, which read as a broken button.
  Future<void> _stopAtStart() async {
    await _player.pause();
    await _releaseAudioFocus();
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

  /// Queues [song] to play next (FIFO).
  ///
  /// Tapping A then B queues A before B; further "play next" taps go behind
  /// earlier priority requests, all ahead of the normal queue. [_priorityCount]
  /// marks how many items immediately after [_index] are priority inserts, so
  /// [_advance] consumes them before applying single-loop or shuffle rules.
  void playNext(Song song) => playNextList([song]);

  /// Queues a whole list (e.g. a playlist's tracks) to play right after any
  /// already-queued priority inserts, preserving the list's internal order.
  void playNextList(List<Song> songs) {
    if (songs.isEmpty) return;
    if (_queue.isEmpty || _index < 0 || currentSong == null) {
      _clearDuckOnNewTrack();
      _queue = List.of(songs);
      _index = 0;
      _priorityCount = 0;
      unawaited(_loadCurrent(autoPlay: true));
      _notify();
      return;
    }
    final pos = (_index + 1 + _priorityCount).clamp(0, _queue.length);
    _queue.insertAll(pos, songs);
    _priorityCount += songs.length;
    _schedulePersist();
    _notify();
  }

  List<bool> _priorityFlags() {
    final flags = List<bool>.filled(_queue.length, false, growable: true);
    final end = (_index + _priorityCount).clamp(0, _queue.length - 1);
    for (var i = _index + 1; i <= end; i++) {
      flags[i] = true;
    }
    return flags;
  }

  /// Rebuilds the queue so [flags] items (other than the current track) sit in
  /// their original FIFO order immediately after [_index].
  void _normalizePriorityFlags(List<bool> flags) {
    if (_queue.isEmpty) {
      _index = -1;
      _priorityCount = 0;
      return;
    }
    _index = _index.clamp(0, _queue.length - 1);
    final prio = <Song>[];
    final rest = <Song>[];
    var headCount = 0;
    for (var i = 0; i < _queue.length; i++) {
      if (i != _index && flags[i]) {
        prio.add(_queue[i]);
      } else {
        rest.add(_queue[i]);
        if (i < _index) headCount++;
      }
    }
    rest.insertAll(headCount + 1, prio);
    _queue = rest;
    _index = headCount;
    _priorityCount = prio.length;
  }

  /// Jumps to [targetOldIndex] while keeping still-unplayed priority inserts
  /// adjacent to the new current track in their original FIFO order.
  void _reorderPriorityAround(int targetOldIndex) {
    if (_queue.isEmpty) {
      _index = -1;
      _priorityCount = 0;
      return;
    }
    if (targetOldIndex < 0 || targetOldIndex >= _queue.length) {
      _index = targetOldIndex.clamp(0, _queue.length - 1);
      _normalizePriorityFlags(_priorityFlags());
      return;
    }
    final flags = _priorityFlags();
    flags[targetOldIndex] = false;
    final targetSong = _queue[targetOldIndex];
    final prio = <Song>[];
    final rest = <Song>[];
    var beforeCount = 0;
    for (var i = 0; i < _queue.length; i++) {
      if (i == targetOldIndex) continue;
      if (flags[i]) {
        prio.add(_queue[i]);
      } else {
        rest.add(_queue[i]);
        if (i < targetOldIndex) beforeCount++;
      }
    }
    _queue = [
      ...rest.sublist(0, beforeCount),
      targetSong,
      ...prio,
      ...rest.sublist(beforeCount),
    ];
    _index = beforeCount;
    _priorityCount = prio.length;
  }

  /// Moves a queue row from [oldIndex] to [newIndex] (user drag-reorder).
  void moveQueueItem(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _queue.length) return;
    if (newIndex < 0 || newIndex >= _queue.length || newIndex == oldIndex) return;
    final flags = _priorityFlags();
    final item = _queue.removeAt(oldIndex);
    final itemFlag = flags.removeAt(oldIndex);
    _queue.insert(newIndex, item);
    flags.insert(newIndex, itemFlag);
    if (_index == oldIndex) {
      _index = newIndex;
    } else if (oldIndex < _index && newIndex >= _index) {
      _index--;
    } else if (oldIndex > _index && newIndex <= _index) {
      _index++;
    }
    _normalizePriorityFlags(flags);
    _schedulePersist();
    _notify();
  }

  /// Clears the queue. By default keeps the current song playing and drops all
  /// upcoming tracks; with [keepCurrent] false stops and clears everything.
  void clearQueue({bool keepCurrent = true}) {
    final cur = currentSong;
    if (!keepCurrent || cur == null) {
      _clearToEmptyQueue();
    } else {
      _queue = [cur];
      _index = 0;
      _priorityCount = 0;
      _schedulePersist();
      _notify();
    }
  }

  void _clearToEmptyQueue() {
    ++_loadSeq;
    _queue = [];
    _index = -1;
    _current = null;
    _completedFor = null;
    _priorityCount = 0;
    _resolving = false;
    _advancing = false;
    _pendingResumePosition = null;
    _error = null;
    _persistDebounce?.cancel();
    _persistDebounce = null;
    unawaited(_beatSub?.cancel());
    _beatSub = null;
    _beatGrid = null;
    pulse.value = 0;
    unawaited(_player.stop());
    unawaited(_releaseAudioFocus());
    _schedulePersist();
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
    final wasPlaying = _player.playing;
    final flags = _priorityFlags();
    _queue.removeAt(index);
    flags.removeAt(index);
    if (_queue.isEmpty) {
      _clearToEmptyQueue();
      return;
    }
    if (index < _index) {
      _index--;
    } else if (removingCurrent) {
      // Keep the same position, which now holds the next track.
      _index = _index.clamp(0, _queue.length - 1);
    }
    _normalizePriorityFlags(flags);
    _schedulePersist();
    _notify();
    if (removingCurrent) {
      unawaited(_loadCurrent(autoPlay: wasPlaying));
    }
  }

  Future<void> seek(Duration d) async {
    await _player.seek(d);
    _schedulePersist();
  }

  Future<void> setSpeed(double v) => _player.setSpeed(v);

  Future<void> _applyVolume(double nv) async {
    _volume = nv;
    await _player.setVolume(nv);
    _notify();
  }

  Future<void> setVolume(double v) async {
    final nv = v.clamp(0.0, 1.0);
    _muted = nv <= 0.001;
    _volume = nv;
    if (nv > 0.001) _volumeBeforeMute = nv;
    if (_ducking) {
      // User explicitly adjusted volume during ducking: keep their choice when
      // the voice session ends instead of restoring the pre-duck volume.
      _userOverrodeDuck = true;
    }
    await _player.setVolume(nv);
    _notify();
  }

  /// Music volume ignoring temporary voice ducking (10% voice overlay).
  double get unduckedVolume {
    if (_muted) return 0.0;
    if (_ducking) return _userOverrodeDuck ? _volume : _volumeBeforeDuck;
    return _volume;
  }

  /// Mutes to 0 and restores the exact pre-mute volume on next toggle.
  Future<void> toggleMute() => setMuted(!_muted && unduckedVolume > 0.001);

  /// Explicit mute/unmute that stays correct even while voice has ducked music.
  Future<void> setMuted(bool muted) async {
    if (muted) {
      final cur = _muted ? _volumeBeforeMute : unduckedVolume;
      if (cur > 0.001) _volumeBeforeMute = cur;
      _muted = true;
      await _applyVolume(0);
    } else {
      _muted = false;
      final target = _volumeBeforeMute > 0.01 ? _volumeBeforeMute : 0.8;
      if (_ducking) {
        _volumeBeforeDuck = target;
        _userOverrodeDuck = false;
      }
      await _applyVolume(target);
    }
  }

  /// Temporarily lowers music volume for voice listening/TTS (default 10%).
  /// Keeps [_volumeBeforeMute] intact and remembers the prior volume.
  Future<void> duckVolume([double level = 0.1]) async {
    if (!_ducking) {
      _volumeBeforeDuck = _volume > 0.001 ? _volume : _volumeBeforeMute;
      _ducking = true;
      _userOverrodeDuck = false;
    }
    _volume = _muted ? 0.0 : level.clamp(0.0, 1.0);
    await _player.setVolume(_volume);
    _notify();
  }

  /// Restores pre-duck volume unless the user manually set a new volume.
  /// Safe to call repeatedly; user mute always survives duck release.
  Future<void> restoreDuckVolume() async {
    if (!_ducking) return;
    final prevOverride = _userOverrodeDuck;
    _ducking = false;
    _userOverrodeDuck = false;
    if (_muted) {
      await _applyVolume(0);
      return;
    }
    final target = prevOverride ? _volume : _volumeBeforeDuck;
    await _applyVolume(target.clamp(0.0, 1.0));
  }

  bool get isDucking => _ducking;

  void _clearDuckOnNewTrack() {
    if (!_ducking) return;
    _ducking = false;
    _userOverrodeDuck = false;
    _volume = _muted ? 0.0 : _volumeBeforeDuck.clamp(0.05, 1.0);
    unawaited(_player.setVolume(_volume));
  }

  // ---- queue persistence ----

  /// Enables disk persistence and restores a saved queue (paused at saved
  /// position) if nothing has been played yet. Only called by the app shell.
  Future<void> enablePersistence({bool autoRestore = true}) async {
    persistenceEnabled = true;
    if (autoRestore) await restoreSavedQueue();
  }

  /// Starts a lightweight periodic position save (every 5s while playing).
  /// Started by app State, never in constructor; cancelled in [dispose].
  void startPositionPersistence({
    Duration interval = const Duration(seconds: 5),
  }) {
    if (!persistenceEnabled || _disposed) return;
    _positionPersistTimer?.cancel();
    _positionPersistTimer = Timer.periodic(interval, (_) {
      if (_player.playing) unawaited(persistNow());
    });
  }

  void stopPositionPersistence() {
    _positionPersistTimer?.cancel();
    _positionPersistTimer = null;
  }

  void _schedulePersist() {
    if (!persistenceEnabled || _disposed) return;
    _persistDebounce?.cancel();
    _persistDebounce = Timer(const Duration(milliseconds: 600), () {
      unawaited(persistNow());
    });
  }

  Future<void> persistNow() async {
    if (!persistenceEnabled || _disposed) return;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
          _kQueueKey, jsonEncode(_queue.map((s) => s.toJson()).toList()));
      await p.setInt(_kIndexKey, _index);
      // While a new track is resolving, _player still holds the previous song's
      // progress: persisting that would resume the new song at a wrong offset.
      final ms = _resolving ? 0 : _player.position.inMilliseconds;
      await p.setInt(_kPosKey, ms < 0 ? 0 : ms);
      await p.setString(_kModeKey, _mode.name);
    } catch (_) {}
  }

  /// Restores the saved queue paused at its saved progress. Never auto-plays.
  Future<bool> restoreSavedQueue() async {
    if (!persistenceEnabled || _disposed || _hasRestoredQueue) return false;
    _hasRestoredQueue = true;
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_kQueueKey);
      if (raw == null || raw.isEmpty) return false;
      final decoded = jsonDecode(raw);
      if (decoded is! List || decoded.isEmpty) return false;
      if (_queue.isNotEmpty) return false; // user already started playback
      final songs = <Song>[];
      for (final e in decoded) {
        if (e is Map) songs.add(Song.fromJson(e.cast<String, dynamic>()));
      }
      if (songs.isEmpty) return false;
      final idx = (p.getInt(_kIndexKey) ?? 0).clamp(0, songs.length - 1);
      final posMs = (p.getInt(_kPosKey) ?? 0).clamp(0, 24 * 3600 * 1000);
      final modeName = p.getString(_kModeKey) ?? '';
      _mode = PlayMode.values.firstWhere((m) => m.name == modeName,
          orElse: () => PlayMode.sequential);
      _applyMode();
      _queue = List<Song>.of(songs, growable: true);
      _index = idx;
      _priorityCount = 0;
      _pendingResumePosition = Duration(milliseconds: posMs);
      await _loadCurrent(autoPlay: false);
      _notify();
      return currentSong != null;
    } catch (e) {
      debugPrint('[player] restore queue failed: $e');
      return false;
    }
  }

  /// Resumes the restored queue from its saved position.
  Future<void> resumeSaved() async {
    if (currentSong == null) {
      await restoreSavedQueue();
      if (currentSong == null) return;
    }
    _clearDuckOnNewTrack();
    if (_current == null) {
      if (_pendingResumePosition != null) {
        await _loadCurrent(autoPlay: true);
        return;
      }
      await _loadCurrent(autoPlay: true);
    } else if (!_player.playing) {
      _startPlayback();
    }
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
    _persistDebounce?.cancel();
    _positionPersistTimer?.cancel();
    unawaited(_interruptionSub?.cancel() ?? Future<void>.value());
    unawaited(_noisySub?.cancel() ?? Future<void>.value());
    unawaited(_releaseAudioFocus());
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

