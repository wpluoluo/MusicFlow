package musicflow

import (
	"fmt"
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
		time.Sleep(delay)
		return []model.Song{{Name: keyword, Cover: "https://img.example/cover.jpg"}}, nil
	}}}
	sources = []source{{"fake", func(string) ([]model.Song, error) { return nil, nil }, nil, nil, ""}}
	return calls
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
