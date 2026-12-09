import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ui/themes.dart';

/// Holds the active palette and the optional "accent follows artwork" colour.
class ThemeStore extends ChangeNotifier {
  ThemeStore() {
    _load();
  }

  String paletteId = 'midnight';
  bool dynamicAccent = false;
  Color? _accent;

  AppPalette get palette => paletteById(paletteId);

  /// The palette with the artwork-derived accent substituted in, if enabled.
  AppPalette get active {
    final base = palette;
    final a = _accent;
    if (!dynamicAccent || a == null) return base;
    return AppPalette(
      id: base.id,
      name: base.name,
      dark: base.dark,
      background: base.background,
      backgroundAlt: base.backgroundAlt,
      surface: base.surface,
      foreground: base.foreground,
      foregroundMuted: base.foregroundMuted,
      primary: a,
      error: base.error,
      success: base.success,
      warning: base.warning,
    );
  }

  ThemeData get theme => buildThemeFromPalette(active);

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    paletteId = p.getString('paletteId') ?? 'midnight';
    dynamicAccent = p.getBool('dynamicAccent') ?? false;
    notifyListeners();
  }

  Future<void> setPalette(String id) async {
    paletteId = id;
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setString('paletteId', id);
  }

  Future<void> setDynamicAccent(bool v) async {
    dynamicAccent = v;
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setBool('dynamicAccent', v);
  }

  /// Called when a new track starts; derives a usable accent from its artwork.
  void setAccentFromColor(Color? c) {
    if (!dynamicAccent) return;
    if (c == null) {
      if (_accent != null) {
        _accent = null;
        notifyListeners();
      }
      return;
    }
    final fixed = _readableAccent(c, palette.dark);
    if (_accent?.toARGB32() != fixed.toARGB32()) {
      _accent = fixed;
      notifyListeners();
    }
  }

  /// Blends the artwork colour toward the palette accent.
  ///
  /// Artwork alone would repaint the whole UI in whatever hue the cover happens
  /// to be, which overrides the theme the user chose. Mixing keeps the palette
  /// recognisable while still letting the cover influence the tint.
  Color _readableAccent(Color c, bool dark) {
    final base = palette.primary;
    final blended = Color.lerp(base, c, 0.35) ?? base;
    final hsl = HSLColor.fromColor(blended);
    final s = hsl.saturation.clamp(0.4, 0.8);
    final l = dark ? hsl.lightness.clamp(0.55, 0.72) : hsl.lightness.clamp(0.36, 0.5);
    return hsl.withSaturation(s).withLightness(l).toColor();
  }
}
