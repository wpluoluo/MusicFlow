package musicflow

import (
	"strings"

	"github.com/guohuiyuan/music-lib/model"
)

// Finding a stream the analyser can actually decode.
//
// Measured behaviour of the sources: netease serves MP3, migu serves FLAC, kuwo
// serves AAC. Resolve() takes whichever answers first, so a kuwo result made the
// analysis impossible even though the same track exists as MP3 elsewhere.
//
// Rather than adding a native AAC decoder, this walks the candidate sources and
// returns the first stream in a format the pure-Go decoders handle. It is the same
// track, just fetched from a source that ships it in a decodable container.

// looksDecodable reports whether the analyser can read this URL.
func looksDecodable(rawURL string) bool {
	if rawURL == "" {
		return false
	}
	u := rawURL
	if i := strings.IndexAny(u, "?#"); i >= 0 {
		u = u[:i]
	}
	lower := strings.ToLower(u)
	return strings.HasSuffix(lower, ".mp3") || strings.HasSuffix(lower, ".flac")
}

// resolveDecodable tries each candidate source in turn and returns the first
// stream in a decodable format.
//
// Returns false when no source offers one, in which case the caller keeps the
// normal playback URL and the track simply has no pulse.
func resolveDecodable(s Song) (string, bool) {
	keyword := strings.TrimSpace(s.Name + " " + s.Artist)

	for _, name := range orderedCandidates(s) {
		sr := findSource(name)
		if sr == nil {
			continue
		}
		mc := model.Song{
			ID: s.ID, Name: s.Name, Artist: s.Artist,
			Album: s.Album, Duration: s.Duration, Source: name,
		}
		if name != ownerOf(s) || mc.ID == "" {
			// Different platform: the id means nothing there, so look it up.
			// Compared against the owner, not Source: Source is a comma-joined
			// list on merged rows, so this was always true and every candidate
			// searched again.
			list, err := searchPlatform(name, keyword)
			if err != nil || len(list) == 0 {
				continue
			}
			best := pickBest(list, s)
			if !plausibleMatch(best, s) {
				continue
			}
			mc = best
			mc.Source = name
		}
		u, err := sr.dl(&mc)
		if err != nil || !looksDecodable(u) {
			continue
		}
		return u, true
	}
	return "", false
}
