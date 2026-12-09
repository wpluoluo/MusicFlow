/// One timed lyric line.
class LyricLine {
  final Duration time;
  final String text;
  const LyricLine(this.time, this.text);
}

final _tag = RegExp(r'\[(\d{1,2}):(\d{1,2})(?:[.:](\d{1,3}))?\]');

/// Parses standard LRC.
///
/// Sources disagree about what several timestamps on one line mean, and the
/// two readings are visually different, so they have to be distinguished:
///
///   `[00:10][01:20]chorus`  all tags sit together at the start, so the line
///                           really is sung twice; expand it.
///   `[00:17]对[00:17]焦[00:19]她`  tags are woven between characters: that is
///                           word-by-word timing for ONE line. Expanding it
///                           used to repeat the whole sentence once per
///                           word, which filled the view with duplicates.
///
/// Lines without any timestamp are kept in order at zero so plain-text lyrics
/// still display.
List<LyricLine> parseLrc(String raw) {
  if (raw.trim().isEmpty) return const [];
  final out = <LyricLine>[];
  for (final line in raw.split('\n')) {
    final matches = _tag.allMatches(line).toList();
    final text = line.replaceAll(_tag, '').trim();
    if (matches.isEmpty) {
      if (text.isNotEmpty) out.add(LyricLine(Duration.zero, text));
      continue;
    }
    // Word-by-word timing: something other than whitespace sits between the
    // tags, so this is a single line carrying per-character offsets.
    final woven = _hasTextBetweenTags(line, matches);
    if (woven) {
      if (text.isNotEmpty) {
        out.add(LyricLine(_timeOf(matches.first), text));
      }
      continue;
    }
    for (final m in matches) {
      if (text.isNotEmpty) out.add(LyricLine(_timeOf(m), text));
    }
  }
  out.sort((a, b) => a.time.compareTo(b.time));
  return _dedupe(out);
}

/// True when non-whitespace text appears between two tags.
bool _hasTextBetweenTags(String line, List<RegExpMatch> tags) {
  for (var i = 0; i + 1 < tags.length; i++) {
    final gap = line
        .substring(tags[i].end, tags[i + 1].start)
        .replaceAll(_tag, '')
        .trim();
    if (gap.isNotEmpty) return true;
  }
  return false;
}

Duration _timeOf(RegExpMatch m) {
  final min = int.parse(m.group(1)!);
  final sec = int.parse(m.group(2)!);
  final fracRaw = m.group(3) ?? '0';
  final ms = switch (fracRaw.length) {
    1 => int.parse(fracRaw) * 100,
    2 => int.parse(fracRaw) * 10,
    _ => int.parse(fracRaw),
  };
  return Duration(minutes: min, seconds: sec, milliseconds: ms);
}

/// Drops entries identical in both time and text.
///
/// A defensive sweep: even correctly parsed sources occasionally repeat a line,
/// and two identical rows in the karaoke view look like a rendering bug.
List<LyricLine> _dedupe(List<LyricLine> lines) {
  if (lines.isEmpty) return lines;
  final out = <LyricLine>[lines.first];
  for (final l in lines.skip(1)) {
    final prev = out.last;
    if (prev.time == l.time && prev.text == l.text) continue;
    out.add(l);
  }
  return out;
}

/// Index of the line that should be highlighted at [pos], or -1 before the
/// first timestamp.
int activeLyricIndex(List<LyricLine> lines, Duration pos) {
  if (lines.isEmpty) return -1;
  var lo = 0, hi = lines.length - 1, ans = -1;
  while (lo <= hi) {
    final mid = (lo + hi) ~/ 2;
    if (lines[mid].time <= pos) {
      ans = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return ans;
}