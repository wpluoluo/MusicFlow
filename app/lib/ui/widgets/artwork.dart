import 'dart:convert';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../core/artwork_url.dart';
import '../../core/engine_port.dart';
import 'vinyl_disc.dart';

/// Album artwork with a guaranteed visual result.
///
/// Order of attempts: the supplied URL (through the engine's cover proxy, which
/// adds the Referer/UA the CDN expects) -> a cross-platform lookup by title and
/// artist -> a deterministic gradient tile derived from the track name. A row
/// therefore never renders a broken image, which is what media scrapers do when
/// every metadata source misses.
class Artwork extends StatefulWidget {
  const Artwork({
    super.key,
    required this.url,
    required this.size,
    this.radius = 10,
    this.seed = '',
    this.icon = Icons.music_note_rounded,
    this.iconScale = 0.42,
    this.artist = '',
    this.source = '',
    this.playing = false,
    this.lookup = true,
  });

  final String url;
  final double size;
  final double radius;
  final String seed;
  final IconData icon;
  final double iconScale;
  final String artist;
  final String source;

  /// Drives the vinyl rotation on the placeholder.
  final bool playing;

  /// Whether to search other platforms for a missing cover. Disable for items
  /// that have no real artwork (a user playlist, for example) so an unrelated
  /// album is never shown in their place.
  final bool lookup;

  @override
  State<Artwork> createState() => _ArtworkState();
}

/// Generic "no artwork" images the platforms serve. They are valid URLs, so
/// without this they would render as if they were real album art instead of
/// falling back to the vinyl.
const _placeholderMarkers = <String>[
  'default_cover',
  'default-cover',
  'no_cover',
  'nocover',
  'placeholder',
  'avatar',
  'default.png',
  'default.jpg',
  'artist_default',
  'album_default',
  'user_default',
  'music_default',
];

bool _isPlaceholder(String raw) {
  final s = raw.trim().toLowerCase();
  if (s.isEmpty) return true;
  return _placeholderMarkers.any(s.contains);
}

class _ArtworkState extends State<Artwork> {
  String? _resolved;
  bool _looked = false;

  @override
  void initState() {
    super.initState();
    _resolved = _isPlaceholder(widget.url) ? null : widget.url;
  }

  @override
  void didUpdateWidget(covariant Artwork old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      _resolved = _isPlaceholder(widget.url) ? null : widget.url;
      _looked = false;
    }
  }

  /// Asks the engine to find the artwork on other platforms.
  Future<void> _lookup() async {
    if (_looked || !widget.lookup) return;
    _looked = true;
    final name = widget.seed.trim();
    if (name.isEmpty) return;
    try {
      final uri = Uri.parse('$engineBase/cover/lookup').replace(
        queryParameters: {'name': name, 'artist': widget.artist},
      );
      final r = await http.get(uri).timeout(const Duration(seconds: 8));
      if (r.statusCode != 200) return;
      final cover = (jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>)['cover'];
      if (!mounted || cover is! String || _isPlaceholder(cover)) return;
      setState(() => _resolved = cover);
    } catch (_) {
      // fall through to the gradient placeholder
    }
  }

  @override
  Widget build(BuildContext context) {
    final raw = _resolved;
    // With no artwork the placeholder is a round record, so it must not be
    // clipped to the tile's rounded square: that was what turned the vinyl into
    // a box.
    if (raw == null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: _placeholder(context),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        // raw is non-null here: the placeholder path returned above.
        child: CachedNetworkImage(
                imageUrl: artworkUrl(raw, source: widget.source),
                fit: BoxFit.cover,
                fadeInDuration: const Duration(milliseconds: 160),
                placeholder: (_, __) => _placeholder(context, dim: true),
                errorWidget: (_, __, ___) {
                  // First failure: try other platforms, then settle on the
                  // gradient tile so the row still looks intentional.
                  WidgetsBinding.instance.addPostFrameCallback((_) => _lookup());
                  return _placeholder(context);
                },
              ),
      ),
    );
  }

  Widget _placeholder(BuildContext context, {bool dim = false}) {
    // A spinning record reads as deliberate artwork. No background box is drawn:
    // the disc fills the tile and its round shape is the whole point.
    return Center(
      child: Opacity(
        opacity: dim ? 0.55 : 1,
        child: VinylDisc(
          size: widget.size,
          seed: widget.seed,
          playing: widget.playing,
        ),
      ),
    );
  }
}
