import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:media_kit/media_kit.dart';

/// Wires the desktop audio backend.
///
/// just_audio ships no Windows/Linux implementation of its own; media_kit
/// (libmpv) supplies one. Registration has to happen before any AudioPlayer is
/// constructed, otherwise just_audio falls back to a method channel that does
/// not exist on desktop and playback silently fails.
bool _initialised = false;

void initDesktopAudio() {
  if (_initialised) return;
  if (kIsWeb) return;
  if (!(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) return;

  JustAudioMediaKit.title = 'MusicFlow';
  JustAudioMediaKit.prefetchPlaylist = false;
  // Streaming URLs need a little headroom; mpv defaults are too small for
  // flac/long tracks and produce "Failed to create file cache" noise.
  JustAudioMediaKit.bufferSize = 64 * 1024 * 1024;

  JustAudioMediaKit.ensureInitialized(
    windows: Platform.isWindows,
    linux: Platform.isLinux,
    macOS: Platform.isMacOS,
    android: false,
    iOS: false,
  );
  _initialised = true;
}

/// Creates the mpv player used for the desktop equalizer.
///
/// Kept separate from just_audio's internal instance because media_kit does not
/// expose it; the EQ applies filters to its own player, and the app routes
/// audio through that player on desktop.
Player createDesktopMpv() => Player();
