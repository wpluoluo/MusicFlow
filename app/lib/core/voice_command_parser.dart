import 'models.dart';
import 'play_mode.dart';

/// Local, on-device voice command parser.
///
/// Pure Dart: no network, no Flutter bindings, no LLM or online ASR. Handles
/// transport, play modes, volume, likes, playlist actions, library shortcuts
/// and play-by-title/artist queries, plus fuzzy playlist matching and song
/// coverage/edit-distance scoring (artist + edit distance for homophone typos).
enum VoiceCommandType {
  playQuery,
  next,
  previous,
  pause,
  resume,
  playMode,
  volume,
  mute,
  unmute,
  like,
  unlike,
  addToPlaylist,
  createPlaylistAndAdd,
  playLiked,
  playRecent,
  playLocal,
  playPlaylist,
  exitCar,
  closeAssistant,
  goBack,
  unknown,
}

class VoiceCommand {
  const VoiceCommand({
    required this.type,
    this.raw = '',
    this.query = '',
    this.artist,
    this.volumeLevel,
    this.volumeDelta,
    this.mode,
  });

  final VoiceCommandType type;
  final String raw;
  final String query;
  final String? artist;
  final double? volumeLevel;
  final double? volumeDelta;
  final PlayMode? mode;

  @override
  String toString() =>
      'VoiceCommand(${type.name}, q="$query", artist=$artist, vol=$volumeLevel/$volumeDelta, mode=$mode)';
}

/// Normalizes text for command matching: lowercase, keep CJK/letters/digits only.
String normalizeVoiceText(String input) {
  return input
      .toLowerCase()
      .replaceAll(RegExp(r'[^0-9a-z一-鿿]'), '');
}

const _interjectionPattern = r'^(?:嗯+|哎+|唉+|喂+|嘿+|哦+|呃+|哈+|那个+|就是+)+';

String _stripInterjections(String s) {
  var out = s;
  while (true) {
    final next = out.replaceFirst(RegExp(_interjectionPattern), '');
    if (next == out) return out;
    out = next;
  }
}

String _stripModalTail(String s) {
  var out = s;
  while (true) {
    final next = out.replaceFirst(RegExp(r'(?:吧|呀|呢|呗)$'), '');
    if (next == out) return out;
    out = next;
  }
}

String _stripCourtesy(String s) {
  var out = s;
  while (true) {
    final next = out.replaceFirst(
        RegExp(r'^(?:请帮我|麻烦你|请你|麻烦|帮我|给我|请)'), '');
    if (next == out) return out;
    out = next;
  }
}

/// Returns the text following [wakeWord], or null when [raw] does not contain
/// the wake word. Empty string means the user said only the wake word.
String? extractAfterWakeWord(String raw, String wakeWord) {
  final w = normalizeVoiceText(wakeWord);
  if (w.isEmpty) return null;
  var s = normalizeVoiceText(raw);
  s = s.replaceFirst(RegExp(r'^(?:你好|哈喽)+'), '');
  s = _stripInterjections(s);
  final idx = s.indexOf(w);
  if (idx < 0) return null;
  // Only honour a wake word at the very start (after greetings/interjections),
  // so a song lyric containing the name does not trigger accidentally.
  if (idx > 0) return null;
  final rest = s.substring(w.length);
  return _stripInterjections(rest);
}

/// Parses an Arabic or simple Chinese number (0..999). Returns null if invalid.
int? parseChineseNumber(String input) {
  final s = input.trim();
  if (s.isEmpty) return null;
  final arabic = int.tryParse(s);
  if (arabic != null) return arabic;
  const digits = {'零': 0, '一': 1, '二': 2, '两': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9};
  if (s == '十') return 10;
  if (s == '百') return 100;
  var total = 0;
  var current = 0;
  var sawAny = false;
  for (final ch in s.split('')) {
    if (digits.containsKey(ch)) {
      current = digits[ch]!;
      sawAny = true;
    } else if (ch == '十') {
      total += (current == 0 ? 1 : current) * 10;
      current = 0;
      sawAny = true;
    } else if (ch == '百') {
      total += (current == 0 ? 1 : current) * 100;
      current = 0;
      sawAny = true;
    } else {
      return null;
    }
  }
  total += current;
  return sawAny ? total : null;
}

bool _hasAny(String s, List<String> needles) {
  for (final n in needles) {
    if (s.contains(n)) return true;
  }
  return false;
}

bool _isAny(String s, List<String> exacts) => exacts.contains(s);

/// Parses [raw] into a structured [VoiceCommand].
///
/// - [stripWakePrefix]: remove leading wake word if present (useful for
///   direct utterances like "小乐小乐播放晴天").
/// - [allowBareQuery]: when true (right after wake beep or inside the 8s
///   follow-up window), a bare song/artist name without a "播放" verb is still
///   treated as a play query. When false, gibberish maps to `unknown`.
VoiceCommand parseVoiceCommand(
  String raw, {
  String wakeWord = '小乐小乐',
  bool stripWakePrefix = true,
  bool allowBareQuery = false,
  Iterable<String> playlistNames = const [],
}) {
  var s = normalizeVoiceText(raw);
  if (stripWakePrefix) {
    final after = extractAfterWakeWord(s, wakeWord);
    if (after != null) s = after;
  }
  s = _stripModalTail(_stripCourtesy(_stripInterjections(s)));

  VoiceCommand done(VoiceCommandType type,
          {String query = '',
          String? artist,
          double? volumeLevel,
          double? volumeDelta,
          PlayMode? mode}) =>
      VoiceCommand(
        type: type,
        raw: raw,
        query: query,
        artist: artist,
        volumeLevel: volumeLevel,
        volumeDelta: volumeDelta,
        mode: mode,
      );

  if (s.isEmpty) return done(VoiceCommandType.unknown);

  // 1. Close assistant / exit car / back (explicit, highest priority).
  if (_hasAny(s, const [
        '关闭语音助手',
        '退出语音助手',
        '关掉语音助手',
        '关闭语音',
        '退出语音'
      ]) ||
      _isAny(s, const ['别听了', '退下吧', '退下'])) {
    return done(VoiceCommandType.closeAssistant);
  }
  if (_hasAny(s, const ['退出车载', '退出车机模式', '退出驾驶模式', '关闭车载模式'])) {
    return done(VoiceCommandType.exitCar);
  }
  if (_isAny(s, const ['返回', '返回上一页', '回去', '退回去', '返回上页'])) {
    return done(VoiceCommandType.goBack);
  }

  // 2. Transport: next / previous / pause / resume.
  if (_hasAny(s, const ['下一首', '下首歌', '换一首', '换首歌', '切下一首', '下一个']) ||
      _isAny(s, const ['下首', '切歌', '换一个', '跳过'])) {
    return done(VoiceCommandType.next);
  }
  if (_hasAny(s, const ['上一首', '上首歌', '切上一首', '上一个']) ||
      _isAny(s, const ['上首', '上一曲'])) {
    return done(VoiceCommandType.previous);
  }
  if (_isAny(s, const [
    '暂停',
    '暂停播放',
    '暂停一下',
    '先暂停',
    '先停一下',
    '停一下',
    '停止播放',
    '别放了',
    '停下'
  ])) {
    return done(VoiceCommandType.pause);
  }
  if (_isAny(s, const [
    '继续',
    '继续播放',
    '继续听歌',
    '接着播放',
    '接着放',
    '恢复播放',
    '接着听'
  ])) {
    return done(VoiceCommandType.resume);
  }

  // 3. Play modes.
  if (_hasAny(s, const ['单曲循环', '单曲重复', '循环这一首', '循环当前这首'])) {
    return done(VoiceCommandType.playMode, mode: PlayMode.singleLoop);
  }
  if (_hasAny(s, const ['列表循环', '全部循环', '循环播放', '循环模式'])) {
    return done(VoiceCommandType.playMode, mode: PlayMode.listLoop);
  }
  if (_hasAny(s, const ['随机播放', '随机模式', '打乱顺序']) || _isAny(s, const ['随机'])) {
    return done(VoiceCommandType.playMode, mode: PlayMode.shuffle);
  }
  if (_hasAny(s, const ['顺序播放', '按顺序播放', '顺序模式'])) {
    return done(VoiceCommandType.playMode, mode: PlayMode.sequential);
  }

  // 4. Volume (offline-safe local commands).
  if (_hasAny(s, const ['取消静音', '恢复声音', '打开声音', '解除静音'])) {
    return done(VoiceCommandType.unmute);
  }
  if (_isAny(s, const ['静音', '关掉声音', '关闭声音', '别出声'])) {
    return done(VoiceCommandType.mute);
  }
  if (_hasAny(s, const ['最大音量', '音量最大', '开到最大', '调到最大', '声音最大'])) {
    return done(VoiceCommandType.volume, volumeLevel: 1.0);
  }
  if (_hasAny(s, const ['最小音量', '音量最小', '调到最小', '声音最小'])) {
    return done(VoiceCommandType.volume, volumeLevel: 0.0);
  }
  // Explicit percentage: 音量百分之六十 / 调到50% / 音量调到五十
  final pctMatch = RegExp(r'百分之([0-9一二三四五六七八九十百两]+)').firstMatch(s);
  if (pctMatch != null && (s.contains('音量') || s.contains('声音') || s.startsWith('百分之'))) {
    final n = parseChineseNumber(pctMatch.group(1)!);
    if (n != null) {
      return done(VoiceCommandType.volume,
          volumeLevel: (n / 100.0).clamp(0.0, 1.0));
    }
  }
  final numMatch = RegExp(r'([0-9]{1,3})%').firstMatch(s);
  if (numMatch != null && (s.contains('音量') || s.contains('声音'))) {
    final n = int.tryParse(numMatch.group(1)!);
    if (n != null) {
      return done(VoiceCommandType.volume,
          volumeLevel: (n / 100.0).clamp(0.0, 1.0));
    }
  }
  if (s.contains('音量') || s.contains('声音') || s.startsWith('调到')) {
    final digitOnly = s.replaceAll(RegExp(r'[^0-9]'), '');
    final tailCn = RegExp(r'(?:调到|调至|调成)([一二三四五六七八九十百两零]+)$').firstMatch(s);
    int? n;
    if (tailCn != null) {
      n = parseChineseNumber(tailCn.group(1)!);
    } else if (digitOnly.isNotEmpty && s.length - digitOnly.length <= 6) {
      n = int.tryParse(digitOnly);
    }
    if (n != null) {
      final scale = n > 1 ? n / 100.0 : n.toDouble();
      return done(VoiceCommandType.volume,
          volumeLevel: scale.clamp(0.0, 1.0));
    }
  }
  if (_hasAny(s, const ['音量大', '音量调大', '大点声', '大声点', '大声一', '调大音量', '增大音量', '声音大']) ||
      s == '大点声') {
    if (!s.contains('最大')) {
      return done(VoiceCommandType.volume, volumeDelta: 0.15);
    }
  }
  if (_hasAny(s, const ['音量小', '音量调小', '小点声', '小声点', '小声一', '调小音量', '降低音量', '声音小'])) {
    if (!s.contains('最小')) {
      return done(VoiceCommandType.volume, volumeDelta: -0.15);
    }
  }

  // 5. Like / unlike current track (idempotent handling in executor).
  if (_hasAny(s, const ['取消喜欢', '取消红心', '不喜欢这首', '取消收藏', '去掉红心'])) {
    return done(VoiceCommandType.unlike);
  }
  if (_hasAny(s, const [
        '喜欢这首',
        '我喜欢这首',
        '喜欢这首歌',
        '把这首喜欢',
        '收藏这首',
        '收藏这首歌',
        '加个红心',
        '点喜欢'
      ]) ||
      _isAny(s, const ['喜欢', '收藏', '红心', '我喜欢'])) {
    return done(VoiceCommandType.like);
  }

  // 6. Create playlist (and add current song) — no keyboard.
  if (_hasAny(s, const ['新建歌单', '创建歌单', '建一个歌单', '新建一个歌单', '建个歌单'])) {
    var rest = s;
    for (final p in const ['新建一个歌单', '新建歌单', '创建歌单', '建一个歌单', '建个歌单']) {
      final idx = rest.indexOf(p);
      if (idx >= 0) {
        rest = rest.substring(idx + p.length);
        break;
      }
    }
    rest = rest.replaceFirst(RegExp(r'^(?:叫|名为|名字叫)'), '');
    // Strip trailing instructions to add current song.
    final leadTail = RegExp(
        r'^(?:并|并且)?(?:把|将)?(?:加|放|添加)?(?:到|进|入)?(?:这首歌|当前歌曲|这首歌|歌曲)?(?:进去|里面|里|去)?$');
    if (leadTail.hasMatch(rest)) {
      rest = '';
    } else {
      rest = rest.replaceAll(
          RegExp(r'(?:并|并且)?(?:把|将)?(?:这首歌|当前歌曲|这首歌|歌曲)?(?:加|放)(?:到|进|入)?(?:这首歌|当前歌曲)?(?:里面|里|去|进去)?$'),
          '');
      if (rest.endsWith('歌单') && rest.length > 2) {
        rest = rest.substring(0, rest.length - 2);
      }
    }
    return done(VoiceCommandType.createPlaylistAndAdd, query: rest.trim());
  }

  // 7. Add current song to a named playlist (fuzzy matched).
  if (_hasAny(s, const ['加到', '加入', '放进', '添加到', '加进']) &&
      s.contains('歌单')) {
    var rest = s;
    for (final p in const ['添加到', '加到', '加入', '放进', '加进']) {
      final idx = rest.indexOf(p);
      if (idx >= 0) {
        rest = rest.substring(idx + p.length);
        break;
      }
    }
    if (rest.startsWith('歌单') && rest.length > 2) {
      rest = rest.substring(2);
    }
    rest = rest.replaceAll(RegExp(r'(?:里面|里头|里去|里面去|里|去)$'), '');
    if (rest.endsWith('歌单') && rest.length > 2) {
      rest = rest.substring(0, rest.length - 2);
    } else if (rest == '歌单' || rest == '里' || rest.isEmpty) {
      rest = '';
    }
    return done(VoiceCommandType.addToPlaylist, query: rest);
  }

  // 8. Library shortcut playback (liked / recent / local / named playlist).
  if (_hasAny(s, const [
        '播放我喜欢',
        '播放我的喜欢',
        '放我喜欢的歌',
        '放我喜欢的',
        '听我喜欢的歌',
        '来一首我喜欢的',
        '播放喜欢的歌'
      ]) ||
      _isAny(s, const ['播放喜欢'])) {
    return done(VoiceCommandType.playLiked);
  }
  if (_hasAny(s, const [
        '播放最近播放',
        '播放最近的歌',
        '最近播放',
        '最近听的歌',
        '播放历史',
        '放最近的歌'
      ]) ||
      _isAny(s, const ['最近播放的歌曲'])) {
    return done(VoiceCommandType.playRecent);
  }
  if (_hasAny(s, const ['播放本地音乐', '播放本地下载', '播放本地歌曲', '播放离线歌曲']) ||
      _isAny(s, const ['本地音乐', '本地下载', '本地歌曲'])) {
    return done(VoiceCommandType.playLocal);
  }

  final names = playlistNames.toList(growable: false);
  if (s.contains('歌单') &&
      _hasAny(s, const ['播放', '来一首', '来首', '听一下', '我想听'])) {
    var rest = s;
    for (final p in const ['我想听', '播放', '来一首', '来首', '听一下']) {
      final idx = rest.indexOf(p);
      if (idx >= 0) {
        rest = rest.substring(idx + p.length);
        break;
      }
    }
    rest = rest.replaceFirst(RegExp(r'^我的'), '');
    if (rest.endsWith('歌单')) rest = rest.substring(0, rest.length - 2);
    if (rest.isNotEmpty) {
      return done(VoiceCommandType.playPlaylist, query: rest);
    }
  }
  // Bare "<歌单名>歌单" inside a follow-up window.
  if (allowBareQuery && s.endsWith('歌单') && s.length > 2) {
    final q = s.substring(0, s.length - 2);
    if (bestFuzzyPlaylistMatch(q, names) != null) {
      return done(VoiceCommandType.playPlaylist, query: q);
    }
  }

  // 9. Explicit play query: 播放/来一首/我想听 + 歌名或歌手.
  const playPrefixes = [
    '我想听一首',
    '我想听',
    '我要听一首',
    '我要听',
    '我想点一首',
    '给我来一首',
    '来一首',
    '来首歌',
    '来首',
    '放一首歌',
    '放一首',
    '播放一首',
    '播放一下',
    '播放',
    '点一首歌',
    '点一首',
    '点首',
    '唱一首',
    '唱首',
    '放歌'
  ];
  for (final p in playPrefixes) {
    if (s.startsWith(p)) {
      var rest = s.substring(p.length);
      rest = rest.replaceFirst(RegExp(r'^的'), '');
      if (rest.endsWith('这首歌') && rest.length > 3) {
        // e.g. 播放周杰伦的这首歌 -> keep meaningful prefix only when query stays non-empty
        final candidate = rest.substring(0, rest.length - 3);
        if (candidate.isNotEmpty) rest = candidate;
      }
      if (rest.isEmpty) return done(VoiceCommandType.unknown);
      final split = _splitArtistAndTitle(rest);
      return done(VoiceCommandType.playQuery,
          query: split.$1, artist: split.$2);
    }
  }

  // 10. Bare song / artist name in follow-up window (or right after beep).
  if (allowBareQuery &&
      s.length <= 24 &&
      !_isAny(s, const ['嗯', '啊', '哦', '呃', '唉', '好', '好的', '没有', '没事'])) {
    final split = _splitArtistAndTitle(s);
    return done(VoiceCommandType.playQuery,
        query: split.$1, artist: split.$2);
  }

  // A playlist name spoken directly when candidates strongly match is allowed
  // only with playlist intent, so unknown speech never triggers playback.
  if (names.isNotEmpty && s.contains('歌单')) {
    return done(VoiceCommandType.unknown);
  }
  return done(VoiceCommandType.unknown);
}

(String, String?) _splitArtistAndTitle(String s) {
  final idx = s.indexOf('的');
  if (idx > 0 && idx < s.length - 1 && idx <= 12) {
    final artist = s.substring(0, idx);
    final title = s.substring(idx + 1);
    if (title.isNotEmpty) return (title, artist);
  }
  return (s, null);
}

/// Fuzzy match [query] against existing playlist names; returns the best
/// original name or null when nothing is close enough.
String? bestFuzzyPlaylistMatch(String query, Iterable<String> names) {
  var q = normalizeVoiceText(query);
  if (q.endsWith('歌单') && q.length > 2) {
    q = q.substring(0, q.length - 2);
  }
  if (q.isEmpty) return null;

  String? best;
  var bestScore = 0.0;
  for (final name in names) {
    var n = normalizeVoiceText(name);
    var nBare = n.endsWith('歌单') && n.length > 2
        ? n.substring(0, n.length - 2)
        : n;
    final s1 = _stringScore(q, nBare);
    final s2 = _stringScore(q, n);
    final score = s1 > s2 ? s1 : s2;
    if (score > bestScore) {
      bestScore = score;
      best = name;
    }
  }
  return bestScore >= 0.55 ? best : null;
}

String _stripBrackets(String s) {
  return s
      .replaceAll(RegExp(r'[（(【\[][^）)】\]]*[）)】\]]'), '')
      .trim();
}

double _stringScore(String a, String b) {
  final an = normalizeVoiceText(a);
  final bn = normalizeVoiceText(b);
  final c = charCoverageScore(an, bn);
  final e = normalizedEditSimilarity(an, bn);
  return c > e ? c : e;
}

/// Character coverage score (LCS + multiset) in 0..1, robust to word order
/// and extra words in candidate titles.
double charCoverageScore(String needle, String candidate) {
  final a = normalizeVoiceText(needle);
  final b = normalizeVoiceText(candidate);
  if (a.isEmpty || b.isEmpty) return 0;
  if (a == b) return 1.0;
  if (b.contains(a)) {
    final ratio = a.length / b.length;
    return (0.82 + 0.18 * ratio).clamp(0.0, 0.99);
  }
  final lcs = _lcsLength(a, b);
  final lcsRatio = lcs / a.length;
  final multiset = _multisetOverlap(a, b) / a.length;
  return (0.6 * lcsRatio + 0.4 * multiset).clamp(0.0, 1.0);
}

/// Levenshtein edit similarity in 0..1.
double normalizedEditSimilarity(String a, String b) {
  final an = normalizeVoiceText(a);
  final bn = normalizeVoiceText(b);
  if (an == bn) return 1.0;
  final maxLen = an.length > bn.length ? an.length : bn.length;
  if (maxLen == 0) return 1.0;
  final dist = _levenshtein(an, bn);
  return (1.0 - dist / maxLen).clamp(0.0, 1.0);
}

int _levenshtein(String a, String b) {
  final prev = List<int>.generate(b.length + 1, (i) => i);
  final cur = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    cur[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      var v = prev[j] + 1;
      final del = cur[j - 1] + 1;
      final sub = prev[j - 1] + cost;
      if (del < v) v = del;
      if (sub < v) v = sub;
      cur[j] = v;
    }
    for (var j = 0; j <= b.length; j++) {
      prev[j] = cur[j];
    }
  }
  return prev[b.length];
}

int _lcsLength(String a, String b) {
  final prev = List<int>.filled(b.length + 1, 0);
  final cur = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    for (var j = 1; j <= b.length; j++) {
      cur[j] = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1)
          ? prev[j - 1] + 1
          : (prev[j] > cur[j - 1] ? prev[j] : cur[j - 1]);
    }
    for (var j = 0; j <= b.length; j++) {
      prev[j] = cur[j];
    }
  }
  return prev[b.length];
}

int _multisetOverlap(String a, String b) {
  final counts = <int, int>{};
  for (final ch in b.codeUnits) {
    counts[ch] = (counts[ch] ?? 0) + 1;
  }
  var used = 0;
  for (final ch in a.codeUnits) {
    final c = counts[ch] ?? 0;
    if (c > 0) {
      used++;
      counts[ch] = c - 1;
    }
  }
  return used;
}

double _artistMatchScore(String target, String songArtist) {
  final tokens = songArtist
      .split(RegExp(r'[/、,，;；\s]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  if (tokens.isEmpty) tokens.add(songArtist);
  var best = 0.0;
  for (final t in tokens) {
    final s = _stringScore(target, t);
    if (s > best) best = s;
  }
  final whole = _stringScore(target, songArtist);
  return whole > best ? whole : best;
}

/// Scores a song candidate for voice query [query] and optional [artist].
double scoreSongForVoice(Song song, String query, {String? artist}) {
  final q = normalizeVoiceText(query);
  if (q.isEmpty) return 0;
  final fullTitle = normalizeVoiceText(song.name);
  final baseTitle = normalizeVoiceText(_stripBrackets(song.name));
  final t1 = _stringScore(q, baseTitle);
  final t2 = _stringScore(q, fullTitle);
  final titleScore = t1 > t2 ? t1 : t2;

  final hasArtist = artist != null && normalizeVoiceText(artist).isNotEmpty;
  if (hasArtist) {
    final artistScore = _artistMatchScore(normalizeVoiceText(artist), song.artist);
    if (artistScore < 0.45) return 0.0;
    // Artist is right and title is close: this is the homophone fallback path
    // (e.g. 周杰伦的清天 -> 周杰伦《晴天》).
    return 0.45 * artistScore + 0.55 * titleScore;
  }
  return titleScore;
}

/// Picks the single best song for a voice query, or null when nothing clears
/// the confidence threshold (never play a random unrelated track).
Song? pickBestSongForVoice(List<Song> songs, String query, {String? artist}) {
  if (songs.isEmpty) return null;
  final hasArtist = artist != null && normalizeVoiceText(artist).isNotEmpty;
  final threshold = hasArtist ? 0.60 : 0.58;

  Song? best;
  var bestScore = 0.0;
  for (final s in songs) {
    final score = scoreSongForVoice(s, query, artist: artist);
    if (score < bestScore || (best != null && score == bestScore)) continue;
    bestScore = score;
    best = s;
  }
  if (best == null || bestScore < threshold) return null;
  return best;
}
