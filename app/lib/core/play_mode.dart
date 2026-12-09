/// Playback ordering mode.
///
/// Four modes rather than just loop on/off: people expect list repeat, single
/// repeat, shuffle, and plain sequential playback (stop at the end) to be
/// distinct, and the icon should say which one is active.
enum PlayMode {
  /// Play the queue in order, stop after the last track.
  sequential,
  /// Repeat the whole queue.
  listLoop,
  /// Repeat the current track.
  singleLoop,
  /// Random order within the queue.
  shuffle,
}

extension PlayModeInfo on PlayMode {
  String get label => switch (this) {
        PlayMode.sequential => '顺序播放',
        PlayMode.listLoop => '列表循环',
        PlayMode.singleLoop => '单曲循环',
        PlayMode.shuffle => '随机播放',
      };
}