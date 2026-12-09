import 'package:flutter/material.dart';

/// A named palette. Colours are lifted from the theme sets used by established
/// open-source players (Feishin / Catppuccin / Dracula / Nord …) so the app
/// feels familiar rather than inventing a scheme from scratch.
class AppPalette {
  final String id;
  final String name;
  final bool dark;
  final Color background;
  final Color backgroundAlt;
  final Color surface;
  final Color foreground;
  final Color foregroundMuted;
  final Color primary;
  final Color error;
  final Color success;
  final Color warning;

  const AppPalette({
    required this.id,
    required this.name,
    required this.dark,
    required this.background,
    required this.backgroundAlt,
    required this.surface,
    required this.foreground,
    required this.foregroundMuted,
    required this.primary,
    required this.error,
    required this.success,
    required this.warning,
  });

  Color get onSurface => foreground;
  Color get muted => foregroundMuted;
  Color get card => surface;
  Color get divider => foreground.withValues(alpha: 0.08);
}

Color _rgb(int r, int g, int b) => Color.fromARGB(255, r, g, b);
Color _hex(int v) => Color(0xFF000000 | v);

final List<AppPalette> appPalettes = [
  // Default: warm neutral with a soft amber accent. Deliberately not blue —
  // blue reads as a generic system tint and fights album artwork.
  AppPalette(
    id: 'midnight',
    name: 'Midnight（默认）',
    dark: true,
    background: _rgb(18, 17, 22),
    backgroundAlt: _rgb(13, 12, 17),
    surface: _rgb(27, 25, 33),
    foreground: _rgb(238, 234, 243),
    foregroundMuted: _rgb(168, 162, 180),
    primary: _rgb(226, 168, 96),
    error: _rgb(224, 108, 117),
    success: _rgb(152, 195, 121),
    warning: _rgb(229, 192, 123),
  ),
  AppPalette(
    id: 'catppuccin-mocha',
    name: 'Catppuccin Mocha',
    dark: true,
    background: _rgb(24, 24, 37),
    backgroundAlt: _rgb(17, 17, 27),
    surface: _rgb(30, 30, 46),
    foreground: _rgb(205, 214, 244),
    foregroundMuted: _rgb(186, 194, 222),
    primary: _rgb(137, 180, 250),
    error: _rgb(243, 139, 168),
    success: _rgb(166, 227, 161),
    warning: _rgb(250, 179, 135),
  ),
  AppPalette(
    id: 'tokyo-night',
    name: 'Tokyo Night',
    dark: true,
    background: _rgb(26, 27, 38),
    backgroundAlt: _rgb(20, 21, 30),
    surface: _rgb(35, 36, 51),
    foreground: _rgb(192, 202, 245),
    foregroundMuted: _rgb(169, 177, 214),
    primary: _rgb(125, 207, 255),
    error: _rgb(247, 118, 142),
    success: _rgb(158, 206, 106),
    warning: _rgb(255, 158, 100),
  ),
  AppPalette(
    id: 'dracula',
    name: 'Dracula',
    dark: true,
    background: _rgb(40, 42, 54),
    backgroundAlt: _rgb(30, 31, 41),
    surface: _rgb(68, 71, 90),
    foreground: _rgb(248, 248, 242),
    foregroundMuted: _rgb(189, 147, 249),
    primary: _rgb(189, 147, 249),
    error: _rgb(255, 85, 85),
    success: _rgb(80, 250, 123),
    warning: _rgb(255, 184, 108),
  ),
  AppPalette(
    id: 'nord',
    name: 'Nord',
    dark: true,
    background: _rgb(46, 52, 64),
    backgroundAlt: _rgb(37, 41, 54),
    surface: _rgb(59, 66, 82),
    foreground: _rgb(236, 239, 244),
    foregroundMuted: _rgb(216, 222, 233),
    primary: _rgb(136, 192, 208),
    error: _rgb(191, 97, 106),
    success: _rgb(163, 190, 140),
    warning: _rgb(235, 203, 139),
  ),
  AppPalette(
    id: 'gruvbox-dark',
    name: 'Gruvbox',
    dark: true,
    background: _rgb(40, 40, 40),
    backgroundAlt: _rgb(29, 32, 33),
    surface: _rgb(50, 48, 47),
    foreground: _rgb(235, 219, 178),
    foregroundMuted: _rgb(189, 174, 147),
    primary: _rgb(250, 189, 47),
    error: _rgb(251, 73, 52),
    success: _rgb(184, 187, 38),
    warning: _rgb(250, 189, 47),
  ),
  AppPalette(
    id: 'rose-pine',
    name: 'Rosé Pine',
    dark: true,
    background: _hex(0x191724),
    backgroundAlt: _hex(0x191724),
    surface: _hex(0x1f1d2e),
    foreground: _hex(0xe0def4),
    foregroundMuted: _hex(0x6e6a86),
    primary: _hex(0xebbcba),
    error: _hex(0xeb6f92),
    success: _hex(0x31748f),
    warning: _hex(0xf6c177),
  ),
  AppPalette(
    id: 'everforest-dark',
    name: 'Everforest',
    dark: true,
    background: _rgb(35, 42, 46),
    backgroundAlt: _rgb(35, 42, 46),
    surface: _rgb(52, 63, 56),
    foreground: _rgb(211, 198, 170),
    foregroundMuted: _rgb(211, 198, 170),
    primary: _rgb(167, 192, 128),
    error: _rgb(230, 126, 128),
    success: _rgb(167, 192, 128),
    warning: _rgb(219, 188, 127),
  ),
  AppPalette(
    id: 'monokai',
    name: 'Monokai',
    dark: true,
    background: _rgb(39, 40, 34),
    backgroundAlt: _rgb(30, 31, 28),
    surface: _rgb(50, 51, 45),
    foreground: _rgb(248, 248, 242),
    foregroundMuted: _rgb(117, 113, 94),
    primary: _rgb(174, 129, 255),
    error: _rgb(249, 38, 114),
    success: _rgb(166, 226, 46),
    warning: _rgb(253, 151, 31),
  ),
  AppPalette(
    id: 'solarized-dark',
    name: 'Solarized',
    dark: true,
    background: _rgb(0, 43, 54),
    backgroundAlt: _rgb(7, 54, 66),
    surface: _rgb(14, 65, 78),
    foreground: _rgb(131, 148, 150),
    foregroundMuted: _rgb(88, 110, 117),
    primary: _rgb(38, 139, 210),
    error: _rgb(220, 50, 47),
    success: _rgb(133, 153, 0),
    warning: _rgb(181, 137, 0),
  ),
  AppPalette(
    id: 'one-dark',
    name: 'One Dark',
    dark: true,
    background: _rgb(40, 44, 52),
    backgroundAlt: _rgb(30, 33, 40),
    surface: _rgb(55, 59, 70),
    foreground: _rgb(171, 178, 191),
    foregroundMuted: _rgb(152, 161, 178),
    primary: _rgb(97, 175, 239),
    error: _rgb(224, 108, 117),
    success: _rgb(152, 195, 121),
    warning: _rgb(229, 192, 123),
  ),
  AppPalette(
    id: 'catppuccin-latte',
    name: 'Catppuccin Latte',
    dark: false,
    background: _rgb(239, 241, 245),
    backgroundAlt: _rgb(230, 233, 239),
    surface: _rgb(220, 224, 232),
    foreground: _rgb(76, 79, 105),
    foregroundMuted: _rgb(108, 111, 133),
    primary: _rgb(30, 102, 245),
    error: _rgb(210, 15, 57),
    success: _rgb(64, 160, 43),
    warning: _rgb(223, 142, 29),
  ),
];

AppPalette paletteById(String id) =>
    appPalettes.firstWhere((p) => p.id == id, orElse: () => appPalettes.first);

ThemeData buildThemeFromPalette(AppPalette p) {
  final scheme = ColorScheme(
    brightness: p.dark ? Brightness.dark : Brightness.light,
    primary: p.primary,
    onPrimary: p.dark ? Colors.black : Colors.white,
    secondary: p.primary,
    onSecondary: p.dark ? Colors.black : Colors.white,
    error: p.error,
    onError: Colors.white,
    surface: p.background,
    onSurface: p.foreground,
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    // One typeface everywhere; mixing system fonts is what made Chinese text
    // look inconsistent across platforms.
    fontFamily: 'NotoSansSC',
    scaffoldBackgroundColor: p.background,
    canvasColor: p.background,
    splashFactory: InkSparkle.splashFactory,
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: p.foreground,
        fontSize: 18,
        fontWeight: FontWeight.w700,
      ),
      iconTheme: IconThemeData(color: p.foreground),
    ),
    textTheme: Typography.material2021().white
        .apply(
          bodyColor: p.foreground,
          displayColor: p.foreground,
          fontFamily: 'NotoSansSC',
        )
        // Strip the default blue link styling; it leaks into plain Text widgets
        // and made labels render underlined and coloured.
        .copyWith(
          bodyLarge: TextStyle(color: p.foreground, decoration: TextDecoration.none),
          bodyMedium: TextStyle(color: p.foreground, decoration: TextDecoration.none),
          bodySmall: TextStyle(color: p.foreground, decoration: TextDecoration.none),
          titleLarge: TextStyle(
              color: p.foreground, decoration: TextDecoration.none, fontWeight: FontWeight.w700),
          titleMedium: TextStyle(
              color: p.foreground, decoration: TextDecoration.none, fontWeight: FontWeight.w600),
          labelLarge: TextStyle(
              color: p.foreground,
              decoration: TextDecoration.none,
              fontSize: 14,
              fontWeight: FontWeight.w500),
          labelMedium: TextStyle(
              color: p.foreground,
              decoration: TextDecoration.none,
              fontWeight: FontWeight.w500),
          labelSmall: TextStyle(
              color: p.foreground,
              decoration: TextDecoration.none,
              fontWeight: FontWeight.w400),
        ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: p.backgroundAlt,
      surfaceTintColor: Colors.transparent,
      indicatorColor: p.primary.withValues(alpha: 0.18),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontSize: 11,
          fontWeight: states.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
          color: states.contains(WidgetState.selected)
              ? p.primary
              : p.foreground.withValues(alpha: 0.5),
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 23,
          color: states.contains(WidgetState.selected)
              ? p.primary
              : p.foreground.withValues(alpha: 0.5),
        ),
      ),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: p.primary,
      inactiveTrackColor: p.foreground.withValues(alpha: 0.14),
      thumbColor: p.primary,
      overlayColor: p.primary.withValues(alpha: 0.16),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: p.surface,
      contentTextStyle: TextStyle(color: p.foreground, fontSize: 13),
      behavior: SnackBarBehavior.floating,
      // Keep clear of the transport bar docked at the bottom of the window.
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? p.primary : p.foregroundMuted),
      trackColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.selected)
              ? p.primary.withValues(alpha: 0.35)
              : p.foreground.withValues(alpha: 0.12)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.primary,
        foregroundColor: p.dark ? Colors.black : Colors.white,
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: p.primary),
  );
}
