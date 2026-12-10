package musicflow

import "testing"

// The old ranking was "most plays wins", which let an artist played heavily months
// ago outrank whatever the listener is actually into now. These cases pin the
// behaviour that replaced it.
func TestArtistScorePrefersRecentAttention(t *testing.T) {
	// Same play count, one of them also heard lately: the recent one should win.
	// Recency is a tie-breaker in familiar ranking, not an override of history.
	if artistScore(5, 30) <= artistScore(5, 0) {
		t.Fatalf("recent bonus did not break the tie: %.2f vs %.2f",
			artistScore(5, 30), artistScore(5, 0))
	}
	// And a long history still beats a barely-played artist with no attention.
	if artistScore(60, 0) <= artistScore(2, 0) {
		t.Fatalf("lifetime plays should dominate when nobody is recent")
	}
}

func TestRecentArtistHitsWeightsNewerMore(t *testing.T) {
	// Recent is newest-first: index 0 is the latest play.
	recent := []PlaylistTrack{
		{Song: Song{Name: "new", Artist: "New"}},
		{Song: Song{Name: "old", Artist: "Old"}},
	}
	hits := recentArtistHits(recent)
	if hits["New"] <= hits["Old"] {
		t.Fatalf("newer entry should weigh more: %v", hits)
	}
}

func TestArtistOrderModes(t *testing.T) {
	prof := TasteProfile{Artists: map[string]int{"Always": 60, "Sometimes": 8, "Rare": 2}}
	recent := []PlaylistTrack{{Song: Song{Artist: "Rare"}}, {Song: Song{Artist: "Rare"}}}

	familiar := artistOrder(prof, recent, "familiar")
	if len(familiar) == 0 || familiar[0] != "Always" {
		t.Fatalf("familiar should lead with the most played, got %v", familiar)
	}

	discover := artistOrder(prof, recent, "discover")
	if len(discover) == 0 || discover[0] != "Rare" {
		t.Fatalf("discover should lead with the recent-but-unexplored artist, got %v", discover)
	}

	mixed := artistOrder(prof, recent, "mixed")
	if len(mixed) != 3 {
		t.Fatalf("mixed must not repeat artists, got %v", mixed)
	}
}

func TestBlendPlaylistsInterleavesAndDedupes(t *testing.T) {
	perSource := map[string][]Playlist{
		"netease": {{Name: "Same", Source: "netease"}, {Name: "NE 2", Source: "netease"}},
		"qq":      {{Name: "same ", Source: "qq"}, {Name: "QQ 2", Source: "qq"}},
	}
	out := blendPlaylists(perSource, []string{"netease", "qq"})

	// One of the two identically named entries is dropped.
	seenSame := 0
	for _, p := range out {
		if normalizeNames(p.Name) == normalizeNames("Same") {
			seenSame++
		}
	}
	if seenSame != 1 {
		t.Fatalf("expected the duplicate to be dropped once, saw %d", seenSame)
	}
	if len(out) < 3 {
		t.Fatalf("expected the remaining entries, got %v", out)
	}
	// A duplicate is dropped, so the first two rows may share a platform; what
	// matters is that the other platform is present right behind it.
	sources := map[string]bool{}
	for i, p := range out {
		if i >= 3 {
			break
		}
		sources[p.Source] = true
	}
	if len(sources) < 2 {
		t.Fatalf("expected both platforms within the first three rows, got %v", out)
	}
}

func TestNormalizeNames(t *testing.T) {
	cases := map[string]string{
		"夜曲":        "夜曲",
		"Top 100":     "top100",
		"top-100":     "top100",
		"  华语 | 精选 ": "华语精选",
	}
	for in, want := range cases {
		if got := normalizeNames(in); got != want {
			t.Errorf("normalizeNames(%q) = %q, want %q", in, got, want)
		}
	}
}