/// Coerces a decoded JSON value into a list, treating null as empty.
List<dynamic> _list(dynamic v) => v is List ? v : const [];

class Song {
  final String id;
  final String name;
  final String artist;
  final String album;
  final int duration;
  final String source;
  final String cover;
  final int bitrate;
  final bool isVip;

  /// The one platform [id] actually belongs to.
  ///
  /// [source] becomes a comma-joined list after the engine merges identical
  /// tracks, and the id means nothing on the other platforms — passing
  /// netease's id to kuwo's download endpoint returned a different song.
  final String owner;

  Song({
    required this.id,
    required this.name,
    required this.artist,
    required this.album,
    required this.duration,
    required this.source,
    required this.cover,
    required this.bitrate,
    required this.isVip,
    this.owner = '',
  });

  factory Song.fromJson(Map<String, dynamic> j) => Song(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        artist: (j['artist'] ?? '').toString(),
        album: (j['album'] ?? '').toString(),
        duration: (j['duration'] ?? 0) as int,
        source: (j['source'] ?? '').toString(),
        cover: (j['cover'] ?? '').toString(),
        bitrate: (j['bitrate'] ?? 0) as int,
        isVip: j['isVip'] == true,
        owner: (j['owner'] ?? '').toString(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'artist': artist,
        'album': album,
        'duration': duration,
        'source': source,
        'cover': cover,
        'bitrate': bitrate,
        'isVip': isVip,
        if (owner.isNotEmpty) 'owner': owner,
      };

  List<String> get sources =>
      source.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  /// First credited platform, or empty when [source] carries none.
  ///
  /// Widgets size artwork and pick headers from this. A row restored from an
  /// old library or an edited backup can have an empty source; `sources.first`
  /// threw a StateError there and took the whole page down with it.
  String get primarySource {
    final list = sources;
    return list.isEmpty ? '' : list.first;
  }

  String get durationText {
    if (duration <= 0) return '--:--';
    final m = duration ~/ 60;
    final s = duration % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  /// Stable identity for "is this the track now playing" checks.
  ///
  /// The platform that owns [id] participates, not the whole source list: that
  /// list changes depending on which platforms answered this time, so using it
  /// made the same track look like a different one between searches. [owner] is
  /// fixed once the row is built, and falls back to the first source for rows
  /// saved before it existed.
  String get key {
    final primary = owner.isNotEmpty
        ? owner
        : (sources.isEmpty ? source : sources.first);
    return '$primary|$id|$name';
  }

  /// Cross-source identity matching the engine's trackGroupKey: normalized
  /// title plus first credited artist. Unlike [key], it does not depend on
  /// which platform happened to supply the id (legacy saved rows often have an
  /// empty [owner] and an alphabetical [source] list that names the wrong
  /// platform first).
  String get groupKey {
    if (name.trim().isEmpty) return key;
    final n = _normalizeTrackKey(name);
    if (n.isEmpty) return key;
    return '$n|${_firstArtistKey(artist)}';
  }

  /// Whether two rows are the same library item (same rule the engine and cloud
  /// sync use for adding, unliking and merging).
  bool sameTrack(Song other) => groupKey == other.groupKey;

  /// Whether this row represents an offline file on this device rather than a
  /// cloud catalogue entry.
  bool get isLocal => source == 'local' || owner == 'local';
}

String _normalizeTrackKey(String s) {
  var v = s.trim().toLowerCase();
  for (final ch in const [' ', '　', '(', ')', '（', '）', '-', '_']) {
    v = v.replaceAll(ch, '');
  }
  return v;
}

String _firstArtistKey(String s) {
  var t = s.trim();
  if (t.isEmpty) return '';
  for (final sep in const ['、', ' / ', '/', '&', 'feat.', 'ft.']) {
    final i = t.indexOf(sep);
    if (i > 0) t = t.substring(0, i);
  }
  return _normalizeTrackKey(t);
}

class SearchResult {
  final String query;
  final int elapsedMs;
  final List<Song> songs;
  final List<String> failedSources;
  final List<String> timedOutSources;

  /// 1-based page this response covers, and whether the engine has more.
  final int page;
  final bool hasMore;

  /// Whether this is the last snapshot of a streamed search. A plain
  /// (non-streamed) response is complete on arrival, so it is not used there.
  final bool finalSnapshot;

  SearchResult({
    required this.query,
    required this.elapsedMs,
    required this.songs,
    required this.failedSources,
    required this.timedOutSources,
    this.page = 1,
    this.hasMore = false,
    this.finalSnapshot = false,
  });

  factory SearchResult.fromJson(Map<String, dynamic> j) => SearchResult(
        query: (j['query'] ?? '').toString(),
        elapsedMs: (j['elapsedMs'] ?? 0) as int,
        songs: _list(j['songs'])
            .map((e) => Song.fromJson(e as Map<String, dynamic>))
            .toList(),
        failedSources: _list(j['failedSources']).map((e) => e.toString()).toList(),
        timedOutSources: _list(j['timedOutSources']).map((e) => e.toString()).toList(),
        page: (j['page'] ?? 1) as int,
        hasMore: j['hasMore'] == true,
        finalSnapshot: j['final'] == true,
      );
}

class Playlist {
  final String id;
  final String name;
  final String cover;
  final int trackCount;
  final int playCount;
  final String creator;
  final String desc;
  final String source;

  Playlist({
    required this.id,
    required this.name,
    required this.cover,
    required this.trackCount,
    required this.playCount,
    required this.creator,
    required this.desc,
    required this.source,
  });

  factory Playlist.fromJson(Map<String, dynamic> j) => Playlist(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        cover: (j['cover'] ?? '').toString(),
        trackCount: (j['trackCount'] ?? 0) as int,
        playCount: (j['playCount'] ?? 0) as int,
        creator: (j['creator'] ?? '').toString(),
        desc: (j['desc'] ?? '').toString(),
        source: (j['source'] ?? '').toString(),
      );

  String get playCountText {
    if (playCount <= 0) return '';
    if (playCount >= 100000000) return '${(playCount / 100000000).toStringAsFixed(1)}亿';
    if (playCount >= 10000) return '${(playCount / 10000).toStringAsFixed(1)}万';
    return playCount.toString();
  }
}

/// One platform's handle for an artist, so the client can fall back to another
/// platform when the primary one has no catalogue for them.
class ArtistRef {
  final String source;
  final String id;

  ArtistRef({required this.source, required this.id});

  factory ArtistRef.fromJson(Map<String, dynamic> j) => ArtistRef(
        source: (j['source'] ?? '').toString(),
        id: (j['id'] ?? '').toString(),
      );
}

class Artist {
  final String id;
  final String name;
  final String cover;
  final int songCount;
  final int albumCount;
  final String alias;
  final String desc;
  final String source;
  final List<ArtistRef> platforms;

  Artist({
    required this.id,
    required this.name,
    required this.cover,
    required this.songCount,
    required this.albumCount,
    required this.alias,
    required this.desc,
    required this.source,
    required this.platforms,
  });

  factory Artist.fromJson(Map<String, dynamic> j) => Artist(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        cover: (j['cover'] ?? '').toString(),
        songCount: (j['songCount'] ?? 0) as int,
        albumCount: (j['albumCount'] ?? 0) as int,
        alias: (j['alias'] ?? '').toString(),
        desc: (j['desc'] ?? '').toString(),
        source: (j['source'] ?? '').toString(),
        platforms: _list(j['platforms'])
            .map((e) => ArtistRef.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  /// Every platform this artist is known on, primary first.
  List<ArtistRef> get allRefs {
    final out = <ArtistRef>[];
    if (source.isNotEmpty && id.isNotEmpty) {
      out.add(ArtistRef(source: source, id: id));
    }
    for (final r in platforms) {
      final dup = out.any((e) => e.source == r.source && e.id == r.id);
      if (!dup && r.source.isNotEmpty && r.id.isNotEmpty) out.add(r);
    }
    return out;
  }
}

class TopList {
  final String id;
  final String name;
  final String cover;
  final String desc;
  final String updateFreq;
  final String source;

  TopList({
    required this.id,
    required this.name,
    required this.cover,
    required this.desc,
    required this.updateFreq,
    required this.source,
  });

  factory TopList.fromJson(Map<String, dynamic> j) => TopList(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        cover: (j['cover'] ?? '').toString(),
        desc: (j['desc'] ?? '').toString(),
        updateFreq: (j['updateFreq'] ?? '').toString(),
        source: (j['source'] ?? '').toString(),
      );
}

class Resolved {
  final String url;
  final String lyric;
  final String source;
  final String cover;
  final int bitrate;

  Resolved({
    required this.url,
    required this.lyric,
    required this.source,
    required this.cover,
    required this.bitrate,
  });

  factory Resolved.fromJson(Map<String, dynamic> j) => Resolved(
        url: (j['url'] ?? '').toString(),
        lyric: (j['lyric'] ?? '').toString(),
        source: (j['source'] ?? '').toString(),
        cover: (j['cover'] ?? '').toString(),
        bitrate: (j['bitrate'] ?? 0) as int,
      );
}

class UserPlaylist {
  final String id;
  final String name;
  final String cover;
  final int count;
  final int updatedAt;

  UserPlaylist({
    required this.id,
    required this.name,
    required this.cover,
    required this.count,
    required this.updatedAt,
  });

  factory UserPlaylist.fromJson(Map<String, dynamic> j) => UserPlaylist(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        cover: (j['cover'] ?? '').toString(),
        count: (j['count'] ?? (j['tracks'] is List ? (j['tracks'] as List).length : 0)) as int,
        updatedAt: (j['updatedAt'] ?? 0) as int,
      );
}

class DownloadResult {
  final bool ok;
  final String path;
  final String filename;
  final int bytes;
  final bool skipped;
  final String error;

  DownloadResult({
    required this.ok,
    required this.path,
    required this.filename,
    required this.bytes,
    required this.skipped,
    required this.error,
  });

  factory DownloadResult.fromJson(Map<String, dynamic> j) => DownloadResult(
        ok: j['ok'] == true,
        path: (j['path'] ?? '').toString(),
        filename: (j['filename'] ?? '').toString(),
        bytes: (j['bytes'] ?? 0) as int,
        skipped: j['skipped'] == true,
        error: (j['error'] ?? '').toString(),
      );

  String get sizeText {
    if (bytes <= 0) return '';
    if (bytes >= 1048576) return '${(bytes / 1048576).toStringAsFixed(1)} MB';
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }
}

class DownloadJob {
  final String id;
  final Song song;
  final String state;
  final int bytes;
  final String path;
  final String error;

  DownloadJob({
    required this.id,
    required this.song,
    required this.state,
    required this.bytes,
    required this.path,
    required this.error,
  });

  factory DownloadJob.fromJson(Map<String, dynamic> j) => DownloadJob(
        id: (j['id'] ?? '').toString(),
        song: Song.fromJson((j['song'] ?? {}) as Map<String, dynamic>),
        state: (j['state'] ?? '').toString(),
        bytes: (j['bytes'] ?? 0) as int,
        path: (j['path'] ?? '').toString(),
        error: (j['error'] ?? '').toString(),
      );
}

class LocalTrack {
  final String path;
  final String filename;
  final int size;
  final int modTime;

  LocalTrack({
    required this.path,
    required this.filename,
    required this.size,
    required this.modTime,
  });

  factory LocalTrack.fromJson(Map<String, dynamic> j) => LocalTrack(
        path: (j['path'] ?? '').toString(),
        filename: (j['filename'] ?? '').toString(),
        size: (j['size'] ?? 0) as int,
        modTime: (j['modTime'] ?? 0) as int,
      );

  String get sizeText {
    if (size >= 1048576) return '${(size / 1048576).toStringAsFixed(1)} MB';
    return '${(size / 1024).toStringAsFixed(0)} KB';
  }

  /// Converts a downloaded file into a playable local Song.
  ///
  /// Download names follow `artist - title.ext`; other names fall back to the
  /// bare filename as title. [id] is the absolute file path, which the player
  /// passes straight to the engine's loopback streaming endpoint.
  Song toSong() {
    final dot = filename.lastIndexOf('.');
    var base = dot > 0 ? filename.substring(0, dot) : filename;
    base = base.trim();
    var artist = '';
    var title = base;
    final sep = base.indexOf(' - ');
    if (sep > 0) {
      artist = base.substring(0, sep).trim();
      title = base.substring(sep + 3).trim();
    }
    if (title.isEmpty) title = base;
    return Song(
      id: path,
      name: title,
      artist: artist,
      album: '本地下载',
      duration: 0,
      source: 'local',
      cover: '',
      bitrate: 0,
      isVip: false,
      owner: 'local',
    );
  }
}
