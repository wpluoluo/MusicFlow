import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:palette_generator/palette_generator.dart';

import 'artwork_url.dart';

/// Pulls a usable accent colour out of album artwork.
///
/// Loads the image through the engine's cover proxy (the origin CDNs reject
/// direct requests without Referer/UA) and swallows every failure: a missing
/// cover must never surface as a Flutter error box over the whole screen.
Future<Color?> extractAccent(String imageUrl, {String source = ''}) async {
  if (imageUrl.trim().isEmpty) return null;
  final proxied = artworkUrl(imageUrl, source: source);
  if (proxied.isEmpty) return null;

  try {
    final provider = NetworkImage(proxied);
    // Resolve manually so a 403 surfaces here as a catchable error instead of
    // being reported to FlutterError.onError by the image pipeline.
    final stream = provider.resolve(ImageConfiguration.empty);
    final completer = Completer<ui.Image>();
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        if (!completer.isCompleted) completer.complete(info.image);
        stream.removeListener(listener);
      },
      onError: (e, _) {
        if (!completer.isCompleted) completer.completeError(e);
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);

    final image = await completer.future.timeout(
      const Duration(seconds: 6),
      onTimeout: () => throw TimeoutException('cover timeout'),
    );

    final palette = await PaletteGenerator.fromImage(
      image,
      maximumColorCount: 20,
    );
    for (final c in <PaletteColor?>[
      palette.vibrantColor,
      palette.darkVibrantColor,
      palette.mutedColor,
      palette.dominantColor,
    ]) {
      if (c != null) return c.color;
    }
    return null;
  } catch (e) {
    debugPrint('[accent] skipped: $e');
    return null;
  }
}

/// Reads the average colour of an already-decoded image.
Future<Color?> averageColorOf(ui.Image image) async {
  try {
    final palette =
        await PaletteGenerator.fromImage(image, maximumColorCount: 16);
    return (palette.vibrantColor ?? palette.dominantColor)?.color;
  } catch (_) {
    return null;
  }
}