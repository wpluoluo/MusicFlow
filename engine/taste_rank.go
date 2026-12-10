package musicflow

import (
	"math"
	"sort"
	"strings"
)

// Ranking helpers for the two recommendation surfaces.
//
// Both used to lean on a single number that does not mean what it looks like:
// roam ranked artists by raw play count, which saturates (a favourite from months
// ago outranks what you played this week forever), and discover ranked playlists
// by the platform's own play count, which is not comparable across platforms.
// These helpers replace those with something deliberately modest but honest.

// recentArtistHits counts how often each artist appears in the recent window.
//
// Recency is the only signal available without server-side data, and it is a good
// one: what someone played in the last few sessions says more about the current
// mood than a lifetime total.
func recentArtistHits(recent []PlaylistTrack) map[string]int {
	hits := map[string]int{}
	// Newer entries count more. The window is short, so a linear taper is enough.
	n := len(recent)
	for i, t := range recent {
		// lib.Recent is newest-first (index 0 is the latest play), so the weight
		// has to fall as the index grows. It previously grew, which made the
		// oldest entry count most.
		weight := 1.0
		if n > 1 {
			weight = 1.0 + (1-float64(i)/float64(n-1))*1.5 // newest = 2.5x
		}
		for _, a := range splitArtists(t.Song.Artist) {
			hits[a] += int(math.Round(weight * 10))
		}
	}
	return hits
}

// artistScore blends lifetime plays with recent attention.
//
// log1p on the lifetime count stops an old favourite from dominating, and the
// recent bonus lets today's mood win without erasing history.
func artistScore(count int, recentHit int) float64 {
	// log1p keeps a long-standing favourite from running away with the list;
	// the recent bonus is a tie-breaker here, not a takeover.
	return math.Log1p(float64(count)) + float64(recentHit)/60
}

// discoverScore is the opposite bet: attention that has not turned into plays.
func discoverScore(count int, recentHit int) float64 {
	return float64(recentHit)/10 - float64(count)*0.5
}

// artistOrder returns artist names ordered for one roam mode.
//
//   familiar  - highest blended score (what you already like, lately)
//   discover  - recently heard but rarely played: adjacent, not yet explored
//   mixed     - familiar and discover interleaved
func artistOrder(prof TasteProfile, recent []PlaylistTrack, mode string) []string {
	hits := recentArtistHits(recent)

	type scored struct {
		name  string
		score float64
		count int
		hit   int
	}
	items := make([]scored, 0, len(prof.Artists))
	for name, count := range prof.Artists {
		if count <= 0 || strings.TrimSpace(name) == "" {
			continue
		}
		items = append(items, scored{name, artistScore(count, hits[name]), count, hits[name]})
	}

	familiar := append([]scored(nil), items...)
	sort.Slice(familiar, func(i, j int) bool { return familiar[i].score > familiar[j].score })

	// Discover looks for the opposite shape: attention without accumulated plays.
	discover := append([]scored(nil), items...)
	sort.Slice(discover, func(i, j int) bool {
		return discoverScore(discover[i].count, discover[i].hit) >
			discoverScore(discover[j].count, discover[j].hit)
	})

	pick := familiar
	if mode == "discover" {
		pick = discover
	}
	out := make([]string, 0, len(pick))
	for _, s := range pick {
		out = append(out, s.name)
	}

	if mode == "mixed" {
		// Alternate the two orders so a single long-standing favourite cannot fill
		// the whole queue.
		mixed := make([]string, 0, len(out))
		seen := map[string]bool{}
		for i := 0; i < len(familiar) || i < len(discover); i++ {
			if i < len(familiar) && !seen[familiar[i].name] {
				seen[familiar[i].name] = true
				mixed = append(mixed, familiar[i].name)
			}
			if i < len(discover) && !seen[discover[i].name] {
				seen[discover[i].name] = true
				mixed = append(mixed, discover[i].name)
			}
		}
		return mixed
	}
	return out
}

// normalizeNames is the key used to spot the same playlist on two platforms.
func normalizeNames(s string) string {
	var b strings.Builder
	for _, r := range strings.ToLower(s) {
		if r == ' ' || r == '　' || r == '-' || r == '_' || r == '·' || r == '|' {
			continue
		}
		b.WriteRune(r)
	}
	return b.String()
}

// blendPlaylists turns four per-platform lists into one interleaved list.
//
// Play counts are not comparable between platforms — one reports plays in the
// millions and another in the tens of thousands — so sorting the merged list by
// count quietly promotes whichever platform reports bigger numbers. Instead each
// list is ranked within itself and then taken round-robin, which keeps the
// strongest of every platform near the top and gives the row visual variety.
func blendPlaylists(perSource map[string][]Playlist, order []string) []Playlist {
	seen := map[string]bool{}
	out := make([]Playlist, 0, 128)

	longest := 0
	for _, name := range order {
		if n := len(perSource[name]); n > longest {
			longest = n
		}
	}
	for i := 0; i < longest; i++ {
		for _, name := range order {
			list := perSource[name]
			if i >= len(list) {
				continue
			}
			p := list[i]
			key := normalizeNames(p.Name)
			if key == "" || seen[key] {
				continue
			}
			seen[key] = true
			out = append(out, p)
		}
	}
	return out
}
