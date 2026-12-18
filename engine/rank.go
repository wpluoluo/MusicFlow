package musicflow

import (
	"sort"
	"strings"
)

// Search ranking.
//
// Merged results come from five platforms that answer at different times and
// each rank their own hits. Sorting the merged rows alphabetically, or keeping
// arrival order, put a platform's thirtieth hit above another platform's exact
// match and made the whole list reshuffle whenever a late source landed.
//
// The functions here score how well a row answers the query, so a late
// arrival is inserted at its real position, and tie-break only on data that
// does not depend on arrival order (a platform's own result index, platform
// priority, then name/id). Two identical searches therefore return the same
// sequence no matter which source answered first.

// fieldTier reports how strongly one normalized field matches the query:
// 3 exact, 2 prefix, 1 contains, 0 no match.
func fieldTier(field, q string) int {
	if field == "" || q == "" {
		return 0
	}
	switch {
	case field == q:
		return 3
	case strings.HasPrefix(field, q):
		return 2
	case strings.Contains(field, q):
		return 1
	}
	return 0
}

// tierScore scales the score of an exact hit down for looser matches: prefix
// is worth 80%, contains 60%.
func tierScore(tier, exact int) int {
	switch tier {
	case 3:
		return exact
	case 2:
		return exact * 8 / 10
	case 1:
		return exact * 6 / 10
	}
	return 0
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}

// queryTokens splits a query into normalized words. "张学友 吻别" has two; a
// single-word query has one.
func queryTokens(query string) []string {
	fields := strings.Fields(strings.ToLower(strings.TrimSpace(query)))
	out := make([]string, 0, len(fields))
	for _, f := range fields {
		if t := normalizeKey(f); t != "" {
			out = append(out, t)
		}
	}
	return out
}

// tokenScore ranks a multi-word query ("张学友 吻别", "hello world"). No single
// field contains such a query as a whole string, so a row that answers every
// word must still outrank a row that only shares one of them.
func tokenScore(fields []string, primary string, tokens []string) int {
	if len(tokens) < 2 {
		return 0
	}
	matched, inPrimary := 0, 0
	for _, t := range tokens {
		hit := false
		for _, f := range fields {
			if strings.Contains(f, t) {
				hit = true
				break
			}
		}
		if hit {
			matched++
		}
		if strings.Contains(primary, t) {
			inPrimary++
		}
	}
	switch {
	case matched == len(tokens) && inPrimary == len(tokens):
		return 650
	case matched == len(tokens):
		return 550
	case matched > 0:
		return 100 * matched
	}
	return 0
}

// songRelevance scores one track against the query.
//
// Title match dominates: someone who typed a song name wants that song, not a
// track that happens to share a word. An artist match comes next, because
// searching a singer is the other common intent, then album. The exact scores
// are spaced so every tier beats the next field's best: a title that merely
// contains the query (600) still outranks an artist that equals it (500).
func songRelevance(s Song, query string) int {
	q := normalizeKey(query)
	if q == "" {
		return 0
	}
	name := normalizeKey(s.Name)
	artist := normalizeKey(s.Artist)
	album := normalizeKey(s.Album)
	score := maxInt(tierScore(fieldTier(name, q), 1000), tierScore(fieldTier(artist, q), 500))
	score = maxInt(score, tierScore(fieldTier(album, q), 300))
	return maxInt(score, tokenScore([]string{name, artist, album}, name, queryTokens(query)))
}

// artistIntent reports whether this result set reads as an artist search.
//
// Searching 周杰伦 must surface his songs, not the many user-uploaded tracks
// literally titled 周杰伦 (netease returns a screenful of those). But a song
// query like 晴天 also has a few rows by someone called 晴天, so a plain count
// is not enough: artist rows have to be numerous and not swamped by exact
// title matches.
func artistIntent(songs []Song, query string) bool {
	q := normalizeKey(query)
	if q == "" {
		return false
	}
	artistHits, titleHits := 0, 0
	for _, s := range songs {
		if normalizeKey(s.Artist) == q {
			artistHits++
		}
		if normalizeKey(s.Name) == q {
			titleHits++
		}
	}
	return artistHits >= 3 && artistHits*2 >= titleHits
}

// songRelevanceFor is songRelevance plus the artist-search override: when the
// set reads as an artist search, songs by that artist outrank even a track
// that merely shares the artist's name as its title.
func songRelevanceFor(s Song, query string, artistSearch bool) int {
	score := songRelevance(s, query)
	if artistSearch && normalizeKey(s.Artist) == normalizeKey(query) {
		score = maxInt(score, 1200)
	}
	return score
}

// artistRelevance scores an artist row; alias is a secondary name, so it
// scores like an artist-match fallback rather than the primary name.
func artistRelevance(a Artist, query string) int {
	q := normalizeKey(query)
	if q == "" {
		return 0
	}
	name := normalizeKey(a.Name)
	alias := normalizeKey(a.Alias)
	score := maxInt(tierScore(fieldTier(name, q), 1000), tierScore(fieldTier(alias, q), 600))
	return maxInt(score, tokenScore([]string{name, alias}, name, queryTokens(query)))
}

// collectionRelevance scores an album, playlist or other named collection.
// The creator is a weak secondary signal: searching "张学友" should surface
// his albums, but below the album actually called 张学友.
func collectionRelevance(name, creator, query string) int {
	q := normalizeKey(query)
	if q == "" {
		return 0
	}
	n := normalizeKey(name)
	c := normalizeKey(creator)
	score := maxInt(tierScore(fieldTier(n, q), 1000), tierScore(fieldTier(c, q), 400))
	return maxInt(score, tokenScore([]string{n, c}, n, queryTokens(query)))
}

// songKey identifies the same track across platforms. It must match the key
// mergeDuplicates groups by.
func songKey(s Song) string {
	return normalizeKey(s.Name) + "|" + normalizeKey(s.Artist)
}

// songRank is the sort key of one merged track.
type songRank struct {
	song  Song
	score int
	// pos is the best (smallest) index the track reached in any platform's
	// own answer: platforms list their matches by relevance/popularity, so
	// this is a popularity signal that does not depend on arrival order.
	pos int
	// src is the owner platform's priority; it only decides between rows
	// that tied on score and pos.
	src int
}

func lessSongRank(a, b songRank) bool {
	if a.score != b.score {
		return a.score > b.score
	}
	if a.pos != b.pos {
		return a.pos < b.pos
	}
	if a.src != b.src {
		return a.src < b.src
	}
	if a.song.Name != b.song.Name {
		return a.song.Name < b.song.Name
	}
	if a.song.Artist != b.song.Artist {
		return a.song.Artist < b.song.Artist
	}
	return a.song.ID < b.song.ID
}

// collectionOrder is the sort key of an artist, album or playlist row.
type collectionOrder struct {
	score int
	play  int64
	extra int
	src   int
	name  string
	id    string
}

func lessCollection(a, b collectionOrder) bool {
	if a.score != b.score {
		return a.score > b.score
	}
	if a.play != b.play {
		return a.play > b.play
	}
	if a.extra != b.extra {
		return a.extra > b.extra
	}
	if a.src != b.src {
		return a.src < b.src
	}
	if a.name != b.name {
		return a.name < b.name
	}
	return a.id < b.id
}

// sortCollection returns items ordered by their collectionOrder key. The key
// function runs once per item.
func sortCollection[T any](items []T, key func(T) collectionOrder) []T {
	orders := make([]collectionOrder, len(items))
	idx := make([]int, len(items))
	for i, it := range items {
		orders[i] = key(it)
		idx[i] = i
	}
	sort.SliceStable(idx, func(a, b int) bool {
		return lessCollection(orders[idx[a]], orders[idx[b]])
	})
	out := make([]T, len(items))
	for i, k := range idx {
		out[i] = items[k]
	}
	return out
}
