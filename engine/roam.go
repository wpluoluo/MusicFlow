package musicflow

import (
	"math/rand"
	"sort"
	"strings"
	"sync"
	"time"
)

// Listening-profile based roaming.
//
// The engine keeps a small local profile of what the listener actually plays:
// per-artist and per-source play counts plus the recent window. Roaming then
// builds a queue from those signals instead of picking blindly, so "roam"
// surfaces more of what is already enjoyed and less of what is skipped.
//
// Everything here is local state persisted in the library file; nothing is
// sent anywhere.

// TasteProfile is the aggregate of playback habits.
type TasteProfile struct {
	Artists map[string]int `json:"artists"` // artist -> play count
	Sources map[string]int `json:"sources"` // platform -> play count
	Total   int            `json:"total"`   // total plays recorded
	Updated int64          `json:"updated"`
}

var (
	profileMu sync.Mutex
)

func emptyProfile() TasteProfile {
	return TasteProfile{
		Artists: map[string]int{},
		Sources: map[string]int{},
	}
}

// RecordTaste updates the profile when a track actually starts playing.
// RecordTaste updates the taste profile, taking the locks itself.
func RecordTaste(song Song) {
	mutateMu.Lock()
	defer mutateMu.Unlock()
	libMu.Lock()
	defer libMu.Unlock()

	lib := loadLibraryLocked()
	applyTaste(&lib, song)
	_ = saveLibraryLocked(lib)
}

// applyTaste mutates the profile in place. Callers must already hold the locks;
// RecordPlay uses this to avoid re-locking, which would deadlock because Go
// mutexes are not re-entrant.
func applyTaste(lib *Library, song Song) {
	prof := lib.Taste
	if prof.Artists == nil {
		prof.Artists = map[string]int{}
	}
	if prof.Sources == nil {
		prof.Sources = map[string]int{}
	}

	for _, artist := range splitArtists(song.Artist) {
		prof.Artists[artist]++
	}
	if s := strings.TrimSpace(song.Source); s != "" {
		prof.Sources[s]++
	}
	prof.Total++
	prof.Updated = time.Now().UnixMilli()

	lib.Taste = prof
}

// splitArtists breaks collaborative credits into individual names.
func splitArtists(raw string) []string {
	fields := strings.FieldsFunc(raw, func(r rune) bool {
		switch r {
		case '/', ',', '、', '&', ';', '，':
			return true
		}
		return false
	})
	out := make([]string, 0, len(fields))
	for _, f := range fields {
		f = strings.TrimSpace(f)
		if f != "" {
			out = append(out, f)
		}
	}
	return out
}

// take returns at most n items.
func take(in []string, n int) []string {
	if len(in) <= n {
		return in
	}
	return in[:n]
}

// topArtists returns the most-played artists, capped for query volume.
func topArtists(prof TasteProfile, limit int) []string {
	type kv struct {
		k string
		v int
	}
	items := make([]kv, 0, len(prof.Artists))
	for k, v := range prof.Artists {
		if v > 0 {
			items = append(items, kv{k, v})
		}
	}
	sort.Slice(items, func(i, j int) bool { return items[i].v > items[j].v })
	out := make([]string, 0, limit)
	for i := 0; i < len(items) && i < limit; i++ {
		out = append(out, items[i].k)
	}
	return out
}

// Roam builds a listening queue from the local profile.
//
// mode selects the strategy:
//   "familiar" - artists already played often (comfort listening)
//   "discover" - artists adjacent to taste but not yet played much
//   "recent"   - continue from the recent window
//   "mixed"    - a blend of all three
func Roam(mode string, limit int) []Song {
	if limit <= 0 || limit > 200 {
		limit = 40
	}
	lib := loadLibrary()
	prof := lib.Taste
	if prof.Artists == nil {
		prof.Artists = map[string]int{}
	}

	seen := map[string]bool{}
	out := make([]Song, 0, limit)
	// Cap how many tracks one artist may contribute; without it a single
	// long-standing favourite filled most of the queue.
	perArtist := limit / 4
	if perArtist < 3 {
		perArtist = 3
	}
	byArtist := map[string]int{}
	add := func(s Song) {
		if seen[s.key()] || len(out) >= limit {
			return
		}
		for _, a := range splitArtists(s.Artist) {
			if byArtist[a] >= perArtist {
				return
			}
		}
		for _, a := range splitArtists(s.Artist) {
			byArtist[a]++
		}
		seen[s.key()] = true
		out = append(out, s)
	}

	switch mode {
	case "recent":
		for _, t := range lib.Recent {
			add(t.Song)
		}
	case "familiar":
		for _, artist := range take(artistOrder(prof, lib.Recent, "familiar"), 4) {
			for _, s := range searchForRoam(artist, 12) {
				add(s)
			}
		}
	case "discover":
		// Sample from mid-tier artists: known enough to match taste, rare
		// enough to still be fresh.
		// "Adjacent but unexplored": recently heard, rarely played.
		for _, artist := range take(artistOrder(prof, lib.Recent, "discover"), 6) {
			for _, s := range searchForRoam(artist, 8) {
				add(s)
			}
		}
	default: // mixed
		for _, t := range lib.Recent {
			if len(out) >= limit/3 {
				break
			}
			add(t.Song)
		}
		for _, artist := range take(artistOrder(prof, lib.Recent, "mixed"), 6) {
			for _, s := range searchForRoam(artist, 10) {
				add(s)
			}
		}
	}

	// Not enough signal yet (new install): fall back to the hot chart so the
	// button still does something useful.
	if len(out) < 8 {
		for _, s := range HotSongs("netease", 30) {
			add(s)
		}
	}
	if len(out) < 8 {
		for _, s := range HotSongs("kugou", 30) {
			add(s)
		}
	}

	// Shuffle so repeated presses give a different order.
	r := rand.New(rand.NewSource(time.Now().UnixNano()))
	r.Shuffle(len(out), func(i, j int) { out[i], out[j] = out[j], out[i] })
	return out
}

// searchForRoam queries a few platforms for one artist and merges results.
func searchForRoam(artist string, perSource int) []Song {
	if strings.TrimSpace(artist) == "" {
		return nil
	}
	res := SearchAll(artist, 3*time.Second)
	out := make([]Song, 0, perSource)
	for _, s := range res.Songs {
		if len(out) >= perSource {
			break
		}
		out = append(out, s)
	}
	return out
}