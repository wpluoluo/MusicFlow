import 'dart:io';

/// Runtime override of the loopback port.
///
/// Desktop's launcher picks the port up front and passes it in MUSICFLOW_PORT.
/// Android has no launcher process: if an engine left by an older install
/// cannot be stopped, the app moves to a free port and records it here so every
/// client (HTTP, artwork, beats) follows.
int? _portOverride;

/// Moves all engine clients to [port] for the rest of this launch.
void overrideEnginePort(int? port) {
  _portOverride = port;
}

/// The loopback port the engine is serving on.
///
/// The launcher picks the port before starting anything: an engine left by an
/// older build has to be replaced, and if an unrelated application already owns
/// the default port the app moves rather than fight over it. The choice is
/// passed down in MUSICFLOW_PORT, so every client reads the port from here
/// instead of assuming 7788.
int get enginePort {
  final override = _portOverride;
  if (override != null) return override;
  final raw = Platform.environment['MUSICFLOW_PORT'];
  final parsed = raw == null ? null : int.tryParse(raw.trim());
  return parsed != null && parsed > 0 && parsed < 65536 ? parsed : 7788;
}

/// Base URL for the engine's HTTP API.
String get engineBase => 'http://127.0.0.1:$enginePort';
