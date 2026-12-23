package musicflow

import (
	"fmt"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/guohuiyuan/music-lib/model"
)

// setupCoverFake swaps the source tables for one fake platform whose search
// answers with a cover after [delay], and clears the cover caches for the
// duration of the test. The returned counter counts lookups.
func setupCoverFake(t *testing.T, delay time.Duration) *atomic.Int64 {
	t.Helper()
	return setupCoverSearch(t, func(keyword string) []model.Song {
		// LookupCover searches by "name artist"; return the plain title and
		// artist like platform search rows do.
		return []model.Song{{
			Name: strings.TrimSuffix(keyword, " 歌手"), Artist: "歌手",
			Cover: "https://img.example/cover.jpg",
		}}
	}, delay)
}

func setupCoverSearch(t *testing.T, rows func(string) []model.Song, delay time.Duration) *atomic.Int64 {
	t.Helper()
	oldSources, oldWide := sources, wideSearchers
	coverMu.Lock()
	oldCache, oldMiss, oldOrder := coverCache, coverMiss, coverOrder
	coverCache, coverMiss, coverOrder = map[coverKey]string{}, map[coverKey]time.Time{}, nil
	coverMu.Unlock()
	t.Cleanup(func() {
		sources, wideSearchers = oldSources, oldWide
		coverMu.Lock()
		coverCache, coverMiss, coverOrder = oldCache, oldMiss, oldOrder
		coverMu.Unlock()
	})

	calls := &atomic.Int64{}
	type entry = struct {
		name string
		fn   func(string, int) ([]model.Song, error)
	}
	wideSearchers = []entry{{"fake", func(keyword string, page int) ([]model.Song, error) {
		calls.Add(1)
		if delay > 0 {
			time.Sleep(delay)
		}
		return rows(keyword), nil
	}}}
	sources = []source{{"fake", func(string) ([]model.Song, error) { return nil, nil }, nil, nil, ""}}
	return calls
}

// Artwork is only taken from a row that matches title and artist: an unrelated
// first result or another singer's same-titled song must never supply it.
func TestLookupCoverOnlyTakesMatchingArtwork(t *testing.T) {
	setupCoverSearch(t, func(keyword string) []model.Song {
		switch {
		case strings.HasPrefix(keyword, "晴天 "):
			return []model.Song{
				{Name: "晴天", Artist: "别人", Cover: "https://img.example/wrong-artist.jpg"},
				{Name: "晴天", Artist: "周杰伦", Cover: "https://img.example/right.jpg"},
			}
		case strings.HasPrefix(keyword, "冷门歌 "):
			return []model.Song{
				{Name: "完全无关的歌", Artist: "周杰伦", Cover: "https://img.example/unrelated.jpg"},
			}
		case strings.HasPrefix(keyword, "同名不同人 "):
			return []model.Song{
				{Name: "同名不同人", Artist: "别人", Cover: "https://img.example/other-singer.jpg"},
			}
		}
		return nil
	}, 0)

	if got := LookupCover("晴天", "周杰伦", time.Second); got != "https://img.example/right.jpg" {
		t.Fatalf("got %q, want the matching artist's cover", got)
	}
	if got := LookupCover("冷门歌", "周杰伦", time.Second); got != "" {
		t.Fatalf("got unrelated cover %q, want none", got)
	}
	if got := LookupCover("同名不同人", "周杰伦", time.Second); got != "" {
		t.Fatalf("got another artist's cover %q, want none", got)
	}
}

// Artwork that is already there stays, missing artwork is filled, and rows
// never swap places because they are resolved out of order.
func TestFillCoversFillsMissingArtwork(t *testing.T) {
	calls := setupCoverFake(t, 0)

	songs := make([]Song, 40)
	for i := range songs {
		songs[i] = Song{Name: fmt.Sprintf("曲目%d", i), Artist: "歌手"}
	}
	songs[7].Cover = "https://img.example/kept.jpg"

	out := FillCovers(songs, 2*time.Second)
	if out[7].Cover != "https://img.example/kept.jpg" {
		t.Errorf("existing cover replaced: %q", out[7].Cover)
	}
	for i, s := range out {
		if s.Name != fmt.Sprintf("曲目%d", i) {
			t.Fatalf("row %d is %q, order changed", i, s.Name)
		}
		if i != 7 && s.Cover == "" {
			t.Errorf("row %d left without artwork", i)
		}
	}
	if calls.Load() != 39 {
		t.Errorf("made %d lookups, want 39", calls.Load())
	}
}

// A batch has to come back within its budget even when lookups are slow: the
// kuwo top list holds 300 cover-less tracks and filling them one by one took
// 20–40 s, well past the client's 25 s read timeout.
func TestFillCoversStopsAtTheBatchBudget(t *testing.T) {
	calls := setupCoverFake(t, 50*time.Millisecond)

	songs := make([]Song, 120)
	for i := range songs {
		songs[i] = Song{Name: fmt.Sprintf("慢歌%d", i), Artist: "歌手"}
	}
	start := time.Now()
	out := FillCovers(songs, 400*time.Millisecond)
	elapsed := time.Since(start)

	filled := 0
	for _, s := range out {
		if s.Cover != "" {
			filled++
		}
	}
	if filled == 0 || filled == len(songs) {
		t.Fatalf("filled %d of %d covers, want a partial fill", filled, len(songs))
	}
	if got := calls.Load(); got != int64(filled) {
		t.Errorf("made %d lookups for %d filled covers", got, filled)
	}
	if elapsed > 2*time.Second {
		t.Fatalf("FillCovers took %v for a 400ms budget", elapsed)
	}
}
