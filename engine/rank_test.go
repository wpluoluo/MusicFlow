package musicflow

import "testing"

func TestSongRelevanceOrdersTitleThenArtistThenAlbum(t *testing.T) {
	const query = "吻别"
	rows := []Song{
		{Name: "吻别", Artist: "张学友", Album: "吻别"},       // exact title
		{Name: "吻别 (Live)", Artist: "张学友", Album: "Live"}, // prefix title
		{Name: "最后一次吻别", Artist: "某人"},                 // contains title
		{Name: "遥远的她", Artist: "吻别乐队"},                  // artist contains
		{Name: "李香兰", Artist: "张学友", Album: "吻别合集"},      // album contains
		{Name: "晴天", Artist: "周杰伦", Album: "叶惠美"},        // no match
	}
	for i := 0; i+1 < len(rows); i++ {
		hi, lo := songRelevance(rows[i], query), songRelevance(rows[i+1], query)
		if hi <= lo {
			t.Errorf("row %q (%d) should outrank %q (%d)", rows[i].Name, hi, rows[i+1].Name, lo)
		}
	}
	if got := songRelevance(rows[len(rows)-1], query); got != 0 {
		t.Errorf("unrelated row scored %d, want 0", got)
	}
}

func TestSongRelevanceArtistSearchSurfacesThatArtist(t *testing.T) {
	const query = "张学友"
	byArtist := Song{Name: "遥远的她", Artist: "张学友"}
	unrelated := Song{Name: "晴天", Artist: "周杰伦", Album: "叶惠美"}
	if songRelevance(byArtist, query) <= songRelevance(unrelated, query) {
		t.Errorf("artist match (%d) must beat unrelated (%d)",
			songRelevance(byArtist, query), songRelevance(unrelated, query))
	}
	// A song literally named after the query still beats a plain artist hit.
	titled := Song{Name: "张学友", Artist: "翻唱歌手"}
	if songRelevance(titled, query) <= songRelevance(byArtist, query) {
		t.Errorf("exact title (%d) should beat artist-only match (%d)",
			songRelevance(titled, query), songRelevance(byArtist, query))
	}
}

func TestSongRelevanceMultiWordQuery(t *testing.T) {
	const query = "张学友 吻别"
	both := Song{Name: "吻别", Artist: "张学友"}
	oneWord := Song{Name: "饿狼传说", Artist: "张学友"}
	none := Song{Name: "晴天", Artist: "周杰伦"}
	if songRelevance(both, query) <= songRelevance(oneWord, query) {
		t.Errorf("row matching both words (%d) must beat one-word match (%d)",
			songRelevance(both, query), songRelevance(oneWord, query))
	}
	if songRelevance(oneWord, query) <= songRelevance(none, query) {
		t.Errorf("row matching one word (%d) must beat no match (%d)",
			songRelevance(oneWord, query), songRelevance(none, query))
	}
}

func TestSongRelevanceIgnoresSpacingAndPunctuation(t *testing.T) {
	a := Song{Name: "Kiss Goodbye", Artist: "王力宏"}
	b := Song{Name: "kissgoodbye", Artist: "王力宏"}
	if songRelevance(a, " kiss  goodbye ") != songRelevance(b, "kissgoodbye") {
		t.Errorf("normalized variants scored differently: %d vs %d",
			songRelevance(a, " kiss  goodbye "), songRelevance(b, "kissgoodbye"))
	}
}

func TestMergeRankingPutsLateExactMatchFirst(t *testing.T) {
	netease := sourceResult{Source: "netease", Songs: []Song{
		{ID: "n1", Name: "晴天", Artist: "周杰伦", Source: "netease"},
		{ID: "n2", Name: "遥远的她", Artist: "张学友", Source: "netease"},
	}}
	// QQ answers last, with the exact title the user typed.
	qq := sourceResult{Source: "qq", Songs: []Song{
		{ID: "q1", Name: "吻别", Artist: "张学友", Source: "qq"},
	}}

	first := mergeSourceResults([]sourceResult{netease}, "吻别", 1)
	if len(first.Songs) != 2 {
		t.Fatalf("first snapshot has %d rows, want 2", len(first.Songs))
	}
	before := []string{first.Songs[0].ID, first.Songs[1].ID}

	final := mergeSourceResults([]sourceResult{netease, qq}, "吻别", 1)
	if len(final.Songs) != 3 {
		t.Fatalf("final snapshot has %d rows, want 3", len(final.Songs))
	}
	if final.Songs[0].ID != "q1" {
		t.Errorf("late exact match should be first, got %q", final.Songs[0].ID)
	}
	// Rows already on screen keep their relative order when a new source
	// lands; only the new exact match is inserted above them.
	var rest []string
	for _, s := range final.Songs[1:] {
		rest = append(rest, s.ID)
	}
	if len(rest) != 2 || rest[0] != before[0] || rest[1] != before[1] {
		t.Errorf("existing rows reordered: before=%v after=%v", before, rest)
	}
}

func TestMergeRankingIsIndependentOfArrivalOrder(t *testing.T) {
	netease := sourceResult{Source: "netease", Songs: []Song{
		{ID: "n1", Name: "吻别", Artist: "张学友", Source: "netease"},
		{ID: "n2", Name: "晴天", Artist: "周杰伦", Source: "netease"},
	}}
	qq := sourceResult{Source: "qq", Songs: []Song{
		{ID: "q1", Name: "吻别", Artist: "张学友", Source: "qq"},
		{ID: "q2", Name: "遥远的她", Artist: "张学友", Source: "qq"},
	}}
	kugou := sourceResult{Source: "kugou", Songs: []Song{
		{ID: "k1", Name: "最后一次吻别", Artist: "某人", Source: "kugou"},
	}}

	a := mergeSourceResults([]sourceResult{netease, qq, kugou}, "吻别", 1)
	b := mergeSourceResults([]sourceResult{kugou, qq, netease}, "吻别", 1)
	c := mergeSourceResults([]sourceResult{qq, kugou, netease}, "吻别", 1)

	if len(a.Songs) != len(b.Songs) || len(a.Songs) != len(c.Songs) {
		t.Fatalf("row counts differ: %d %d %d", len(a.Songs), len(b.Songs), len(c.Songs))
	}
	for i := range a.Songs {
		if a.Songs[i].ID != b.Songs[i].ID || a.Songs[i].ID != c.Songs[i].ID {
			t.Fatalf("order depends on arrival order at %d: %q / %q / %q",
				i, a.Songs[i].ID, b.Songs[i].ID, c.Songs[i].ID)
		}
	}
}

func TestMergeRankingUsesPlatformPositionAsPopularity(t *testing.T) {
	// Two exact title matches, one higher up kugou's answer than the other is
	// on netease's, so kugou's should win.
	netease := sourceResult{Source: "netease", Songs: []Song{
		{ID: "n0", Name: "晴天", Artist: "周杰伦", Source: "netease"},
		{ID: "n1", Name: "翻唱版", Artist: "甲", Source: "netease"},
		{ID: "n2", Name: "吻别", Artist: "cover", Source: "netease"},
	}}
	kugou := sourceResult{Source: "kugou", Songs: []Song{
		{ID: "k1", Name: "吻别", Artist: "张学友", Source: "kugou"},
	}}
	out := mergeSourceResults([]sourceResult{netease, kugou}, "吻别", 1)
	if out.Songs[0].ID != "k1" {
		t.Errorf("expected kugou's #1 honor for 吻别, got %q", out.Songs[0].ID)
	}

	// A duplicate found earlier on another platform inherits that better
	// position even though the row's owner stays the higher-priority platform.
	neteaseDup := sourceResult{Source: "netease", Songs: []Song{
		{ID: "n0", Name: "晴天", Artist: "周杰伦", Source: "netease"},
		{ID: "n1", Name: "吻别", Artist: "张学友", Source: "netease"},
	}}
	qqDup := sourceResult{Source: "qq", Songs: []Song{
		{ID: "q1", Name: "吻别", Artist: "张学友", Source: "qq"},
	}}
	ranked := mergeSourceResults([]sourceResult{neteaseDup, qqDup}, "吻别", 1)
	if len(ranked.Songs) != 2 {
		t.Fatalf("expected the duplicate collapsed, got %d rows", len(ranked.Songs))
	}
	if ranked.Songs[0].ID != "n1" || ranked.Songs[0].Owner != "netease" {
		t.Errorf("expected netease-owned 吻别 first, got %q owned by %q",
			ranked.Songs[0].ID, ranked.Songs[0].Owner)
	}
}

func TestArtistIntentSeparatesArtistQueriesFromSongQueries(t *testing.T) {
	// Artist query: many songs by 周杰伦 plus a few uploads titled 周杰伦.
	artistRows := []Song{
		{Name: "晴天", Artist: "周杰伦"}, {Name: "发如雪", Artist: "周杰伦"},
		{Name: "七里香", Artist: "周杰伦"}, {Name: "夜曲", Artist: "周杰伦"},
		{Name: "周杰伦", Artist: "上传者甲"}, {Name: "周杰伦", Artist: "上传者乙"},
	}
	if !artistIntent(artistRows, "周杰伦") {
		t.Error("a set dominated by 周杰伦's own songs should read as an artist search")
	}

	// Song query: many 晴天 tracks plus a few by an artist called 晴天.
	songRows := []Song{
		{Name: "晴天", Artist: "周杰伦"}, {Name: "晴天", Artist: "张学友"},
		{Name: "晴天", Artist: "陈奕迅"}, {Name: "晴天", Artist: "刘德华"},
		{Name: "晴天", Artist: "王菲"}, {Name: "晴天", Artist: "黎明"},
		{Name: "作品一", Artist: "晴天"}, {Name: "作品二", Artist: "晴天"},
	}
	if artistIntent(songRows, "晴天") {
		t.Error("a set dominated by exact-title matches should stay a song search")
	}
}

func TestMergeRankingArtistSearchBeatsTitleSpam(t *testing.T) {
	netease := sourceResult{Source: "netease", Songs: []Song{
		{ID: "spam1", Name: "周杰伦", Artist: "上传者甲", Source: "netease"},
		{ID: "spam2", Name: "周杰伦", Artist: "上传者乙", Source: "netease"},
		{ID: "real1", Name: "晴天", Artist: "周杰伦", Source: "netease"},
		{ID: "real2", Name: "发如雪", Artist: "周杰伦", Source: "netease"},
		{ID: "real3", Name: "七里香", Artist: "周杰伦", Source: "netease"},
	}}
	out := mergeSourceResults([]sourceResult{netease}, "周杰伦", 1)
	want := []string{"real1", "real2", "real3", "spam1", "spam2"}
	for i, id := range want {
		if out.Songs[i].ID != id {
			t.Fatalf("row %d = %q, want %q (order: %v)", i, out.Songs[i].ID, id, ids(out.Songs))
		}
	}
}

func ids(songs []Song) []string {
	out := make([]string, len(songs))
	for i, s := range songs {
		out[i] = s.ID
	}
	return out
}

func TestArtistRelevanceAndCollectionRanking(t *testing.T) {
	exact := Artist{ID: "1", Name: "张学友", SongCount: 10, Source: "qq"}
	prefix := Artist{ID: "2", Name: "张学友乐队", SongCount: 99, Source: "netease"}
	other := Artist{ID: "3", Name: "谭咏麟", SongCount: 500, Source: "netease"}
	rows := []Artist{other, prefix, exact}
	if artistRelevance(exact, "张学友") <= artistRelevance(prefix, "张学友") {
		t.Fatal("exact artist name must outrank a prefix match even with fewer songs")
	}
	if artistRelevance(prefix, "张学友") <= artistRelevance(other, "张学友") {
		t.Fatal("prefix match must outrank unrelated artist")
	}
	sorted := sortCollection(rows, func(a Artist) collectionOrder {
		return collectionOrder{
			score: artistRelevance(a, "张学友"),
			play:  int64(a.SongCount),
			src:   sourceRank(a.Source),
			name:  a.Name,
			id:    a.ID,
		}
	})
	if sorted[0].ID != "1" || sorted[1].ID != "2" || sorted[2].ID != "3" {
		t.Errorf("unexpected artist order: %s %s %s", sorted[0].Name, sorted[1].Name, sorted[2].Name)
	}

	alb := collectionRelevance("吻别", "张学友", "吻别")
	albOther := collectionRelevance("叶惠美", "周杰伦", "吻别")
	if alb <= albOther {
		t.Errorf("exact album (%d) must beat unrelated (%d)", alb, albOther)
	}
	if collectionRelevance("叶惠美", "周杰伦", "周杰伦") == 0 {
		t.Error("creator match should score above zero")
	}
}
