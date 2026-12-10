/// Precomputed rhythm for one track, as returned by the engine.
///
/// The engine analyses a downloaded file once and stores the beat positions, so
/// the interface never runs an FFT: mapping the playhead to a beat is a modulo.
class BeatGrid {
  const BeatGrid({
    required this.bpm,
    required this.stepMs,
    required this.beatMs,
    required this.confidence,
  });

  final double bpm;
  final int stepMs;

  /// Beat positions in milliseconds from the start of the analysed window.
  final List<int> beatMs;

  /// How clear the rhythm is, 0..1. Below the threshold the pulse keeps the
  /// metering fallback: a ballad with no beat should not jitter on a guess.
  final double confidence;

  /// A grid is usable whenever it has beats at all.
  ///
  /// Confidence used to gate this, which meant a ballad with a soft or implied
  /// beat showed no pulse whatsoever — on Android there is no metering to fall
  /// back on, so "no grid" really is "nothing moves".
  bool get usable => stepMs > 0 && beatMs.length > 2;

  /// How hard to draw it, 0.4 to 1.0.
  ///
  /// Uncertain rhythms stay visibly alive but clearly gentler than a drum track,
  /// which is a better answer than a binary on/off.
  double get intensity => 0.4 + 0.6 * confidence.clamp(0.0, 1.0);

  static BeatGrid? fromJson(Map<String, dynamic>? j) {
    if (j == null) return null;
    final step = (j['step'] as num?)?.toInt() ?? 0;
    final raw = j['beats'];
    if (step <= 0 || raw is! List) return null;
    final beats = <int>[];
    for (final b in raw) {
      if (b is num) beats.add(b.toInt());
    }
    if (beats.isEmpty) return null;
    return BeatGrid(
      bpm: (j['bpm'] as num?)?.toDouble() ?? 0,
      stepMs: step,
      beatMs: beats,
      confidence: (j['confidence'] as num?)?.toDouble() ?? 0,
    );
  }

  /// How hard the pulse should hit at [positionMs], in 0..1.
  ///
  /// Sharp attack, quick fall-off: the value is 1 on the beat and decays to 0 by
  /// the next one. Squaring the remainder makes the drop feel percussive rather
  /// than like a slow fade.
  double punchAt(int positionMs) {
    final first = beatMs.first;
    if (positionMs < first) return 0;
    final into = (positionMs - first) % stepMs;
    final remain = 1 - into / stepMs;
    return remain * remain;
  }
}
