import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:media_kit/media_kit.dart';

import 'desktop_equalizer.dart';

/// A single band the UI can render, regardless of which backend provides it.
class EqBand {
  const EqBand({required this.label, required this.gain, required this.onChanged});
  final String label;
  final double gain;
  final ValueChanged<double> onChanged;
}

/// Platform-neutral equalizer facade.
///
/// Android exposes a real multi-band EQ through just_audio's audio-effect
/// pipeline; desktop goes through libmpv's `af` filter chain. Both are genuine
/// signal filters — this class only hides which one is in play so the screen has
/// one implementation.
class EqController extends ChangeNotifier {
  EqController({
    required AudioPlayer player,
    required AndroidEqualizer? androidEq,
  })  : _androidEq = androidEq;

  final AndroidEqualizer? _androidEq;

  DesktopEqualizer? _desktop;
  List<AndroidEqualizerBand> _androidBands = const [];
  bool _enabled = false;
  String? _error;

  static const desktopBands = DesktopEqualizer.bands;
  static const presets = DesktopEqualizer.presets;

  bool get supported => _androidEq != null || _isDesktop;
  bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
  bool get enabled => _enabled;
  String? get error => _error;
  String get backendLabel => _androidEq != null ? 'Android 原生均衡器' : 'libmpv 音频滤镜';

  /// Bands in display order.
  List<EqBand> get bands {
    if (_androidEq != null) {
      return [
        for (var i = 0; i < _androidBands.length; i++)
          EqBand(
            label: _fmtHz(_androidBands[i].centerFrequency),
            gain: _androidBands[i].gain,
            onChanged: (v) => _setAndroidGain(i, v),
          ),
      ];
    }
    final d = _desktop;
    return [
      for (var i = 0; i < desktopBands.length; i++)
        EqBand(
          label: _fmtHz(desktopBands[i]),
          gain: d?.gains[i] ?? 0,
          onChanged: (v) => _setDesktopGain(i, v),
        ),
    ];
  }

  String _fmtHz(double hz) {
    if (hz >= 1000) {
      final k = hz / 1000;
      return '${k.toStringAsFixed(k % 1 == 0 ? 0 : 1)}k';
    }
    return hz.round().toString();
  }

  /// [mpv] is only needed on desktop; it is the player the app routes audio
  /// through there, since media_kit does not expose just_audio's instance.
  Future<void> init({Player? mpv}) async {
    if (_androidEq != null) {
      try {
        final params = await _androidEq.parameters;
        _androidBands = params.bands;
      } catch (e) {
        _error = e.toString();
      }
    } else if (_isDesktop && mpv != null) {
      _desktop = DesktopEqualizer(mpv);
    }
    notifyListeners();
  }

  Future<void> setEnabled(bool v) async {
    _enabled = v;
    if (_androidEq != null) {
      if (v) {
        final params = await _androidEq.parameters;
        _androidBands = params.bands;
      }
    } else {
      await _desktop?.setEnabled(v);
    }
    notifyListeners();
  }

  Future<void> applyPreset(String name) async {
    final gains = presets[name];
    if (gains == null) return;
    if (_androidEq != null) {
      for (var i = 0; i < _androidBands.length; i++) {
        final idx =
            (i * gains.length / _androidBands.length).floor().clamp(0, gains.length - 1);
        await _androidBands[i].setGain(gains[idx]);
      }
    } else {
      await _desktop?.applyPreset(name);
    }
    notifyListeners();
  }

  Future<void> _setAndroidGain(int i, double v) async {
    if (i < 0 || i >= _androidBands.length) return;
    await _androidBands[i].setGain(v);
    notifyListeners();
  }

  Future<void> _setDesktopGain(int i, double v) async {
    await _desktop?.setGain(i, v);
    notifyListeners();
  }

  Future<void> reset() async {
    await applyPreset('平坦');
  }

  @override
  void dispose() {
    _desktop?.dispose();
    super.dispose();
  }
}
