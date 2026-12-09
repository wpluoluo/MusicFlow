import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

/// Equalizer wrapper.
///
/// Real multi-band EQ comes from the platform audio effect pipeline, which
/// just_audio only exposes on Android, and which must be attached when the
/// player is constructed. On desktop [supported] is false and the UI says so
/// instead of showing sliders that do nothing.
class EqualizerController extends ChangeNotifier {
  EqualizerController(this._eq);

  /// Null on platforms without an Android equalizer.
  final AndroidEqualizer? _eq;

  List<AndroidEqualizerBand> _bands = const [];
  bool _enabled = false;
  String? _error;

  bool get supported => _eq != null;
  bool get enabled => _enabled;
  List<AndroidEqualizerBand> get bands => _bands;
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

  Future<void> init() async {
    if (_eq == null) return;
    try {
      final params = await _eq.parameters;
      _bands = params.bands;
      _error = null;
    } catch (e) {
      _error = '$e';
    }
    notifyListeners();
  }

  Future<void> setEnabled(bool v) async {
    _enabled = v;
    if (_eq == null) {
      notifyListeners();
      return;
    }
    if (v) {
      await init();
      // Gain values are re-applied on activation.
      await applyPreset('平坦');
    }
    notifyListeners();
  }

  Future<void> applyPreset(String name) async {
    final gains = presets[name];
    if (gains == null || _bands.isEmpty) return;
    for (var i = 0; i < _bands.length; i++) {
      final idx = (i * gains.length / _bands.length).floor().clamp(0, gains.length - 1);
      await _bands[i].setGain(gains[idx]);
    }
    notifyListeners();
  }

  Future<void> setBandGain(int index, double gain) async {
    if (index < 0 || index >= _bands.length) return;
    await _bands[index].setGain(gain);
    notifyListeners();
  }
}
