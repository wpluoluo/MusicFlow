import 'dart:convert';

import 'package:http/http.dart' as http;

import 'beat_grid.dart';
import 'engine_port.dart';
import 'models.dart';

/// Fetches a precomputed beat grid from the local engine.
///
/// Returns null when the track has not been analysed — which is the normal case
/// for anything not downloaded yet, and for formats the engine cannot decode
/// without cgo. Callers keep their synthetic pulse in that case.
/// Asks the engine to analyse [song] in memory.
///
/// The song is sent rather than a stream URL: the engine looks for a source that
/// serves it in a decodable format, because the platform that plays it may hand
/// out AAC. Fire and forget — the result arrives later through [fetchBeatGrid].
Future<void> requestBeatAnalysis(Song song) async {
  if (song.name.isEmpty) return;
  try {
    final uri = Uri.parse('$engineBase/beats/analyze');
    await http
        .post(uri,
            headers: {'content-type': 'application/json'},
            body: jsonEncode(song.toJson()))
        .timeout(const Duration(seconds: 6));
  } catch (_) {
    // Best effort; the visual keeps its fallback.
  }
}

Future<BeatGrid?> fetchBeatGrid(String songKey) async {
  if (songKey.isEmpty) return null;
  try {
    final uri = Uri.parse('$engineBase/beats')
        .replace(queryParameters: {'key': songKey});
    final r = await http.get(uri).timeout(const Duration(seconds: 5));
    if (r.statusCode != 200) return null;
    final body = jsonDecode(utf8.decode(r.bodyBytes));
    if (body is! Map<String, dynamic>) return null;
    return BeatGrid.fromJson(body);
  } catch (_) {
    return null;
  }
}
