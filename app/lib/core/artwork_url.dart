import 'dart:io';

import 'package:flutter/foundation.dart';

import 'engine_port.dart';

/// Builds the URL the UI should load for artwork.
///
/// Remote covers frequently 403 when fetched directly (the CDNs check Referer
/// and UA), so requests go through the local engine's /cover endpoint, which
/// re-sends them with the headers the origin expects.
String artworkUrl(String raw, {String source = ''}) {
  final url = raw.trim();
  if (url.isEmpty) return '';
  if (url.startsWith('http://127.0.0.1') || url.startsWith('http://localhost')) {
    return url;
  }
  if (kIsWeb || (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS && !Platform.isAndroid)) {
    return url;
  }
  return '$engineBase/cover?src=${Uri.encodeComponent(source)}&u=${Uri.encodeComponent(url)}';
}
