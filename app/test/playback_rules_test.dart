import 'package:flutter_test/flutter_test.dart';

import 'package:musicflow_app/core/play_mode.dart';
import 'package:musicflow_app/core/playback_rules.dart';

/// Every way of leaving a track goes through decideAdvance, so these cases are
/// the whole behaviour of the four play modes. Keep them exhaustive: a wrong
/// answer here is what makes playback look like it drifts after a few songs.
void main() {
  AdvanceDecision decide({
    required PlayMode mode,
    required int index,
    required int length,
    required bool manual,
    int randomValue = 0,
  }) =>
      decideAdvance(
        mode: mode,
        index: index,
        length: length,
        manual: manual,
        randomBelow: (max) => randomValue.clamp(0, max - 1),
      );

  group('顺序播放', () {
    test('播完中间一首，前进一首', () {
      final d = decide(mode: PlayMode.sequential, index: 1, length: 4, manual: false);
      expect(d.action, AdvanceAction.play);
      expect(d.index, 2);
    });

    test('自动播到最后一首后停止', () {
      final d = decide(mode: PlayMode.sequential, index: 3, length: 4, manual: false);
      expect(d.action, AdvanceAction.stop);
    });

    test('手动点下一首到末尾时回到第一首', () {
      final d = decide(mode: PlayMode.sequential, index: 3, length: 4, manual: true);
      expect(d.action, AdvanceAction.play);
      expect(d.index, 0);
    });
  });

  group('列表循环', () {
    test('最后一首之后回到第一首', () {
      final d = decide(mode: PlayMode.listLoop, index: 3, length: 4, manual: false);
      expect(d.action, AdvanceAction.play);
      expect(d.index, 0);
    });

    test('手动与自动结果一致', () {
      final auto = decide(mode: PlayMode.listLoop, index: 1, length: 4, manual: false);
      final hand = decide(mode: PlayMode.listLoop, index: 1, length: 4, manual: true);
      expect(hand.index, auto.index);
    });
  });

  group('单曲循环', () {
    test('自动播完重播当前曲', () {
      final d = decide(mode: PlayMode.singleLoop, index: 2, length: 4, manual: false);
      expect(d.action, AdvanceAction.restart);
      expect(d.index, 2);
    });

    test('手动点下一首仍然换歌', () {
      final d = decide(mode: PlayMode.singleLoop, index: 2, length: 4, manual: true);
      expect(d.action, AdvanceAction.play);
      expect(d.index, 3);
    });
  });

  group('随机播放', () {
    test('不会停在当前这首', () {
      for (var r = 0; r < 5; r++) {
        final d = decide(
            mode: PlayMode.shuffle, index: 1, length: 4, manual: false, randomValue: r);
        expect(d.action, AdvanceAction.play);
        expect(d.index, isNot(1));
        expect(d.index, inInclusiveRange(0, 3));
      }
    });

    test('末尾也能绕回前面', () {
      final d = decide(
          mode: PlayMode.shuffle, index: 3, length: 4, manual: false, randomValue: 0);
      expect(d.index, inInclusiveRange(0, 3));
      expect(d.index, isNot(3));
    });
  });

  group('边界', () {
    test('队列只有一首时，任何模式都重播而不是停住', () {
      for (final m in PlayMode.values) {
        for (final manual in [true, false]) {
          final d = decide(mode: m, index: 0, length: 1, manual: manual);
          expect(d.action, AdvanceAction.restart, reason: '$m manual=$manual');
        }
      }
    });

    test('空队列什么都不做', () {
      final d = decide(mode: PlayMode.listLoop, index: -1, length: 0, manual: true);
      expect(d.action, AdvanceAction.stop);
    });
  });

  group('上一首', () {
    test('从第一首回到最后一首', () {
      expect(decidePrevious(index: 0, length: 4), 3);
    });

    test('单曲队列返回自身，由调用方重播', () {
      expect(decidePrevious(index: 0, length: 1), 0);
    });

    test('空队列返回 -1', () {
      expect(decidePrevious(index: 0, length: 0), -1);
    });
  });
}