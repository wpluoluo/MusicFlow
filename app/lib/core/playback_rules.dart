import 'play_mode.dart';

/// What to do when the current track is done with, or when the user asks to move.
enum AdvanceAction {
  /// Load and play the given index.
  play,

  /// Replay the current track from the start.
  restart,

  /// Stop at the start of the current track.
  stop,
}

/// The outcome of an advance decision.
class AdvanceDecision {
  const AdvanceDecision(this.action, [this.index = -1]);

  final AdvanceAction action;
  final int index;

  @override
  String toString() => 'AdvanceDecision($action, $index)';
}

/// The single place that decides where playback goes next.
///
/// Both ways of leaving a track -- reaching its end, and the user pressing next --
/// run through this function, so the four modes cannot disagree with themselves.
/// It is pure: no player, no state, no I/O, which also makes it testable.
///
/// [manual] is the only difference between the two callers, and it matters in
/// exactly two modes: pressing next in sequential playback should wrap rather
/// than stop, and pressing next in single-loop should still move to another
/// track instead of restarting.
AdvanceDecision decideAdvance({
  required PlayMode mode,
  required int index,
  required int length,
  required bool manual,
  required int Function(int max) randomBelow,
}) {
  if (length <= 0) return const AdvanceDecision(AdvanceAction.stop);

  // One track in the queue: there is nowhere to go, but going silent looks like a
  // failure, so restart it either way.
  if (length == 1) return AdvanceDecision(AdvanceAction.restart, 0);

  switch (mode) {
    case PlayMode.singleLoop:
      if (!manual) return AdvanceDecision(AdvanceAction.restart, index);
      return AdvanceDecision(AdvanceAction.play, (index + 1) % length);

    case PlayMode.listLoop:
      return AdvanceDecision(AdvanceAction.play, (index + 1) % length);

    case PlayMode.sequential:
      if (index >= length - 1) {
        // Automatic advance stops at the end; a manual tap must still respond.
        return manual
            ? const AdvanceDecision(AdvanceAction.play, 0)
            : const AdvanceDecision(AdvanceAction.stop);
      }
      return AdvanceDecision(AdvanceAction.play, index + 1);

    case PlayMode.shuffle:
      final offset = randomBelow(length - 1) + 1;
      return AdvanceDecision(AdvanceAction.play, (index + offset) % length);
  }
}

/// Where going back lands. With a single track there is nowhere to go, so the
/// caller restarts instead.
int decidePrevious({required int index, required int length}) {
  if (length <= 0) return -1;
  if (length == 1) return 0;
  return (index - 1 + length) % length;
}
