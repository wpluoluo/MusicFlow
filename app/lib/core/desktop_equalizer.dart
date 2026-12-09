import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

/// Equalizer for desktop, implemented with libmpv's audio filter chain.
///
/// mpv supports a built-in `equalizer` filter; we build an `af` chain from the
/// user's band gains and push it through setProperty. This is a genuine
/// filter: it changes the decoded signal, not just the volume.
class DesktopEqualizer extends ChangeNotifier {
  DesktopEqualizer(this._player);

  final Player _player;

  static const bands = <double>[60, 230, 910, 3600, 14000];

  bool _enabled = false;
  final List<double> _gains = List.filled(bands.length, 0);
  String? _error;

  bool get enabled => _enabled;
  List<double> get gains => List.unmodifiable(_gains);
  String? get error => _error;

  static const presets = <String, List<double>>{
    '平坦': [0, 0, 0, 0, 0],
    '流行': [-1, 2, 4, 2, -1],
    '摇滚': [4, 2, -1, 2, 4],
    '爵士': [3, 1, 1, 2, 3],
    '人声': [-2, 1, 5, 2, -1],
    '低音': [6, 4, 1, 0, 0],
    '高音': [0, 0, 1, 4, 6],
  };

  Future<void> setEnabled(bool v) async {
    _enabled = v;
    await _apply();
    notifyListeners();
  }

  Future<void> applyPreset(String name) async {
    final p = presets[name];
    if (p == null) return;
    for (var i = 0; i < _gains.length && i < p.length; i++) {
      _gains[i] = p[i];
    }
    await _apply();
    notifyListeners();
  }

  Future<void> setGain(int i, double v) async {
    if (i < 0 || i >= _gains.length) return;
    _gains[i] = v.clamp(-12.0, 12.0);
    await _apply();
    notifyListeners();
  }

  /// Builds an mpv audio-filter chain: one equalizer instance per band,
  /// chained so the filters apply in sequence.
  Future<void> _apply() async {
    if (!(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) return;
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      if (!_enabled) {
        await platform.setProperty('af', '');
        _error = null;
        return;
      }
      final parts = <String>[];
      for (var i = 0; i < _gains.length; i++) {
        final g = _gains[i];
        if (g.abs() < 0.05) continue;
        final freq = bands[i].toInt();
        final gain = g.toStringAsFixed(1);
        parts.add('equalizer=f=' + freq.toString() + ':t=q:w=1.2:g=' + gain);
      }
      await platform.setProperty('af', parts.join(','));
      _error = null;
    } catch (e) {
      _error = e.toString();
    }
  }
}
