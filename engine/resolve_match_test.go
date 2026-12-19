package musicflow

import (
	"errors"
	"testing"

	"github.com/guohuiyuan/music-lib/model"
)

// The DJ version of 虞兮叹 is a paid release on kugou and its exact title only
// exists there: kugou writes "虞兮叹 (DJ沈念版)", netease and kuwo write
// "虞兮叹 (DJ沈念)", QQ keeps the bare "虞兮叹". Comparing normalized titles
// literally rejected every other platform and the track was unplayable even
// though netease streams the same recording.
func TestPlausibleMatchAcceptsEditionSpellingDifferences(t *testing.T) {
	want := Song{Name: "虞兮叹 (DJ沈念版)", Artist: "闻人听書_", Duration: 201}
	cases := []struct {
		label string
		cand  model.Song
		ok    bool
	}{
		{"exact row", model.Song{ID: "1", Name: "虞兮叹 (DJ沈念版)", Artist: "闻人听書_", Duration: 201}, true},
		{"trailing 版 dropped", model.Song{ID: "1", Name: "虞兮叹 (DJ沈念)", Artist: "闻人听書_", Duration: 201}, true},
		{"trailing 版 dropped, duration unknown", model.Song{ID: "1", Name: "虞兮叹 (DJ沈念)", Artist: "闻人听書_", Duration: 0}, true},
		{"full-width brackets", model.Song{ID: "1", Name: "虞兮叹（DJ沈念版）", Artist: "闻人听書_", Duration: 201}, true},
		{"bare title, same length", model.Song{ID: "1", Name: "虞兮叹", Artist: "闻人听書_", Duration: 201}, true},
		{"bare title, original length", model.Song{ID: "1", Name: "虞兮叹", Artist: "闻人听書_", Duration: 210}, false},
		{"bare title, length unknown", model.Song{ID: "1", Name: "虞兮叹", Artist: "闻人听書_", Duration: 0}, false},
		{"bare title, another artist", model.Song{ID: "1", Name: "虞兮叹", Artist: "苏冰心", Duration: 201}, false},
		{"different remix", model.Song{ID: "1", Name: "虞兮叹 (DJ沐泽版)", Artist: "闻人听書_", Duration: 201}, false},
		{"same title, remixer credited", model.Song{ID: "1", Name: "虞兮叹 (DJ沈念)", Artist: "DJ沈念", Duration: 201}, false},
		{"instrumental", model.Song{ID: "1", Name: "虞兮叹 (伴奏)", Artist: "闻人听書_", Duration: 201}, false},
		{"empty id", model.Song{ID: "", Name: "虞兮叹 (DJ沈念版)", Artist: "闻人听書_", Duration: 201}, false},
	}
	for _, c := range cases {
		if got := plausibleMatch(c.cand, want); got != c.ok {
			t.Errorf("%s: plausibleMatch = %v, want %v", c.label, got, c.ok)
		}
	}
}

// A bare-title request must not be answered with the remix of the same song.
func TestPlausibleMatchDoesNotPromoteAnotherEdition(t *testing.T) {
	want := Song{Name: "虞兮叹", Artist: "闻人听書_", Duration: 210}
	remix := model.Song{ID: "1", Name: "虞兮叹 (DJ沈念版)", Artist: "闻人听書_", Duration: 201}
	if plausibleMatch(remix, want) {
		t.Fatal("a bare-title request matched the DJ edition")
	}
}

// The first row a platform returns is often a soundalike or a cover. pickBest
// has to prefer the plausible row further down the page over those.
func TestPickBestPrefersAPlausibleRowOverSoundalikes(t *testing.T) {
	want := Song{Name: "虞兮叹 (DJ沈念版)", Artist: "闻人听書_", Duration: 201}
	list := []model.Song{
		{ID: "a", Name: "虞兮叹", Artist: "纯音乐", Duration: 223},
		{ID: "b", Name: "虞兮叹 (伴奏)", Artist: "闻人听書_", Duration: 210},
		{ID: "c", Name: "虞兮叹 (DJ沈念版)", Artist: "吴进玺", Duration: 200},
		{ID: "d", Name: "虞兮叹 (DJ沈念)", Artist: "闻人听書_", Duration: 201},
	}
	if got := pickBest(list, want); got.ID != "d" {
		t.Fatalf("pickBest chose %q (%s), want d", got.ID, got.Name)
	}
}

// Fallback lookup must go through the engine's wide searchers. music-lib's
// wrappers call endpoints the platforms dropped (QQ answers 2001 to every
// musicu search), so using them here lost a whole platform for every track
// whose owner could not stream it.
func TestSearchPlatformUsesWideSearcher(t *testing.T) {
	old := wideSearchers
	t.Cleanup(func() { wideSearchers = old })
	type entry = struct {
		name string
		fn   func(string, int) ([]model.Song, error)
	}
	var gotKeyword string
	var gotPage int
	wideSearchers = []entry{{"qq", func(keyword string, page int) ([]model.Song, error) {
		gotKeyword, gotPage = keyword, page
		return []model.Song{{ID: "001", Name: "晴天"}}, nil
	}}}

	list, err := searchPlatform("qq", "晴天 周杰伦")
	if err != nil || len(list) != 1 || list[0].ID != "001" {
		t.Fatalf("searchPlatform = %v, %v", list, err)
	}
	if gotKeyword != "晴天 周杰伦" || gotPage != 1 {
		t.Fatalf("wide searcher called with %q page %d", gotKeyword, gotPage)
	}
	if _, err := searchPlatform("nope", "x"); err == nil {
		t.Fatal("unknown platform must return an error")
	}
}

// A song no platform carries is not a platform fault: answering "not found"
// cleanly must leave source health alone, otherwise retrying one unplayable
// track demoted every platform for minutes.
func TestResolveOnlyPenalisesFaultsNotMisses(t *testing.T) {
	oldSources, oldWide := sources, wideSearchers
	t.Cleanup(func() {
		sources, wideSearchers = oldSources, oldWide
		health.mu.Lock()
		delete(health.failures, "alpha")
		delete(health.failures, "beta")
		delete(health.lastFail, "alpha")
		delete(health.lastFail, "beta")
		health.mu.Unlock()
	})
	noopDL := func(*model.Song) (string, error) { return "", nil }
	noopLyric := func(*model.Song) (string, error) { return "", nil }
	sources = []source{
		{"alpha", func(string) ([]model.Song, error) { return nil, nil }, noopDL, noopLyric, ""},
		{"beta", func(string) ([]model.Song, error) { return nil, errors.New("boom") }, noopDL, noopLyric, ""},
	}
	wideSearchers = nil

	if _, err := Resolve(Song{Name: "不存在", Artist: "无人", Duration: 180}); !errors.Is(err, ErrNoSource) {
		t.Fatalf("Resolve error = %v, want ErrNoSource", err)
	}
	health.mu.Lock()
	defer health.mu.Unlock()
	if n := health.failures["alpha"]; n != 0 {
		t.Errorf("clean miss counted as fault: failures[alpha] = %d", n)
	}
	if n := health.failures["beta"]; n != 1 {
		t.Errorf("search error not counted once: failures[beta] = %d", n)
	}
}
