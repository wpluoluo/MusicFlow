/// The playback state, as one value rather than a scatter of booleans.
///
/// Before this, "is it playing", "is it loading" and "is there an error" were
/// separate fields that the UI combined by hand. Any combination could be shown,
/// including impossible ones like loading while already playing. The phase is
/// derived in one place, so the interface can only ever see a state that exists.
enum PlaybackPhase {
  /// Nothing loaded yet.
  idle,

  /// Resolving a track, or waiting for the audio to become playable.
  loading,

  /// Audio is running.
  playing,

  /// A track is loaded and stopped, mid-way.
  paused,

  /// The track ran to its end and nothing has replaced it.
  ended,

  /// The last attempt failed; [PlaybackPhase] carries no message, the controller
  /// exposes that separately.
  error,
}

extension PlaybackPhaseInfo on PlaybackPhase {
  bool get isPlaying => this == PlaybackPhase.playing;
  bool get isBusy => this == PlaybackPhase.loading;

  /// True when a play press should resume rather than start something new.
  bool get canResume =>
      this == PlaybackPhase.paused || this == PlaybackPhase.ended;

  String get label => switch (this) {
        PlaybackPhase.idle => '空闲',
        PlaybackPhase.loading => '加载中',
        PlaybackPhase.playing => '播放中',
        PlaybackPhase.paused => '已暂停',
        PlaybackPhase.ended => '已结束',
        PlaybackPhase.error => '出错',
      };
}

/// Derives the phase from what each source actually reports.
///
/// Order matters and is the point of having this in one place:
/// 1. an error outranks everything, because it explains why nothing else works
/// 2. resolving outranks playback, because the previous track may still be
///    playing while the next one loads
/// 3. no track means idle regardless of what the player says
/// 4. a completed track that is not playing is ended, not paused
PlaybackPhase derivePhase({
  required bool hasTrack,
  required bool resolving,
  required bool hasError,
  required bool playing,
  required bool completed,
}) {
  if (hasError) return PlaybackPhase.error;
  if (resolving) return PlaybackPhase.loading;
  if (!hasTrack) return PlaybackPhase.idle;
  if (completed && !playing) return PlaybackPhase.ended;
  if (playing) return PlaybackPhase.playing;
  return PlaybackPhase.paused;
}
