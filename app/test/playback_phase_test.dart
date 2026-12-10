import 'package:flutter_test/flutter_test.dart';

import 'package:musicflow_app/core/playback_phase.dart';

/// The phase is derived, so its precedence is the whole contract. If two of
/// these were right and one wrong, the UI could show impossible combinations.
void main() {
  PlaybackPhase phase({
    bool hasTrack = true,
    bool resolving = false,
    bool hasError = false,
    bool playing = false,
    bool completed = false,
  }) =>
      derivePhase(
        hasTrack: hasTrack,
        resolving: resolving,
        hasError: hasError,
        playing: playing,
        completed: completed,
      );

  test('没有音源时是空闲', () {
    expect(phase(hasTrack: false), PlaybackPhase.idle);
  });

  test('解析音源时是加载中', () {
    expect(phase(resolving: true), PlaybackPhase.loading);
  });

  test('正在出声时是播放中', () {
    expect(phase(playing: true), PlaybackPhase.playing);
  });

  test('装载了但没在播是暂停', () {
    expect(phase(), PlaybackPhase.paused);
  });

  test('播到末尾且已停下是已结束，不是暂停', () {
    expect(phase(completed: true), PlaybackPhase.ended);
  });

  test('出错优先于其它一切', () {
    expect(phase(hasError: true, resolving: true, playing: true),
        PlaybackPhase.error);
    expect(phase(hasError: true, hasTrack: false), PlaybackPhase.error);
  });

  test('加载优先于播放：换歌时上一首可能还在响', () {
    expect(phase(resolving: true, playing: true), PlaybackPhase.loading);
  });

  test('没有音源优先于播放状态', () {
    expect(phase(hasTrack: false, playing: true), PlaybackPhase.idle);
  });

  test('只有暂停与结束允许直接恢复', () {
    expect(PlaybackPhase.paused.canResume, isTrue);
    expect(PlaybackPhase.ended.canResume, isTrue);
    expect(PlaybackPhase.playing.canResume, isFalse);
    expect(PlaybackPhase.loading.canResume, isFalse);
    expect(PlaybackPhase.error.canResume, isFalse);
  });
}