import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

/// Real audio level metering for the desktop player.
///
/// mpv can run the `astats` audio filter, which measures the actual decoded
/// signal and publishes per-channel RMS/peak values. Observing those properties
/// gives genuine audio-reactive data instead of the synthetic waves used
/// elsewhere, so the visualiser moves with the music rather than on a clock.
class AudioMeter extends ChangeNotifier {
  AudioMeter(this._player);

  final Player _player;

  /// Smoothed overall level in 0..1.
  double _level = 0;
  double get level => _level;

  /// Rolling history of levels, newest last. Used to shape the spectrum.
  final List<double> _history = List.filled(32, 0);
  List<double> get history => List.unmodifiable(_history);

  Timer? _poll;
  bool _started = false;
  bool get available => _available;
  bool _available = false;

  /// Attaches the metering filter and starts polling.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    if (!(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) return;
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      // astats measures the decoded stream; -inf..0 dB, and it keeps the
      // window small so the values track the music rather than the whole
      // track average.
      await platform.setProperty(
          'af', 'astats=metadata=1:reset=1:length=0.05');
      _available = true;
    } catch (_) {
      _available = false;
      return;
    }
    _poll = Timer.periodic(const Duration(milliseconds: 60), (_) => _sample());
  }

  Future<void> _sample() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      final raw = await platform.getProperty(
          'af-metadata/astats/Overall/Peak_level');
      final db = double.tryParse(raw.trim());
      if (db == null) return;
      // dBFS: 0 is full scale, -60 is silence. Map to 0..1.
      final lin = ((db + 60) / 60).clamp(0.0, 1.0);
      // Attack fast, release slow, so peaks pop and the fall is smooth.
      _level = lin > _level ? lin : _level * 0.82 + lin * 0.18;
      _history.removeAt(0);
      _history.add(_level);
      notifyListeners();
    } catch (_) {
      // Property unavailable on this build; stay silent.
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }
}