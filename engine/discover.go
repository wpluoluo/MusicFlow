package musicflow

import (
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/guohuiyuan/music-lib/kugou"
	"github.com/guohuiyuan/music-lib/kuwo"
	"github.com/guohuiyuan/music-lib/migu"
	"github.com/guohuiyuan/music-lib/model"
	"github.com/guohuiyuan/music-lib/netease"
	"github.com/guohuiyuan/music-lib/qq"
)

// Playlist is the flat DTO for a playlist or album tile.
type Playlist struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Cover      string `json:"cover"`
	TrackCount int    `json:"trackCount"`
	PlayCount  int64  `json:"playCount"`
	Creator    string `json:"creator"`
	Desc       string `json:"desc"`
	Source     string `json:"source"`
}

// TopList is the flat DTO for a chart.
type TopList struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Cover      string `json:"cover"`
	Desc       string `json:"desc"`
	UpdateFreq string `json:"updateFreq"`
	Source     string `json:"source"`
}

type recommendProvider struct {
	name string
	fn   func() ([]model.Playlist, error)
}

var recommendProviders = []recommendProvider{
	{"netease", netease.GetRecommendedPlaylists},
	{"qq", qq.GetRecommendedPlaylists},
	{"kugou", kugou.GetRecommendedPlaylists},
	{"kuwo", kuwo.GetRecommendedPlaylists},
}

type topListProvider struct {
	name string
	fn   func() ([]model.TopList, error)
}

var topListProviders = []topListProvider{
	{"netease", netease.GetTopLists},
	{"qq", qq.GetTopLists},
	{"kugou", kugou.GetTopLists},
	{"kuwo", kuwo.GetTopLists},
	{"migu", migu.GetTopLists},
}

type hotProvider struct {
	name string
	fn   func(int) ([]model.Song, error)
}

var hotProviders = []hotProvider{
	{"netease", netease.GetHotSongs},
	{"qq", qq.GetHotSongs},
	{"kugou", kugou.GetHotSongs},
	{"kuwo", kuwo.GetHotSongs},
	{"migu", migu.GetHotSongs},
}

func playlistDTO(p model.Playlist, source string) Playlist {
	return Playlist{
		ID: p.ID, Name: p.Name, Cover: p.Cover, TrackCount: p.TrackCount,
		PlayCount: int64(p.PlayCount), Creator: p.Creator, Desc: p.Description, Source: source,
	}
}

// DiscoverPlaylists aggregates recommended playlists from every platform.
// Sources answer in parallel; a platform that is slow or down is skipped so the
// home screen still fills in.
func DiscoverPlaylists(timeout time.Duration) []Playlist {
	var wg sync.WaitGroup
	var mu sync.Mutex
	out := make([]Playlist, 0, 120)

	for _, p := range recommendProviders {
		wg.Add(1)
		go func(p recommendProvider) {
			defer wg.Done()
			type res struct {
				list []model.Playlist
				err  error
			}
			done := make(chan res, 1)
			go func() {
				l, e := p.fn()
				done <- res{l, e}
			}()
			select {
			case r := <-done:
				if r.err != nil {
					return
				}
				mu.Lock()
				for _, it := range r.list {
					out = append(out, playlistDTO(it, p.name))
				}
				mu.Unlock()
			case <-time.After(timeout):
			}
		}(p)
	}
	wg.Wait()

	sort.SliceStable(out, func(i, j int) bool { return out[i].PlayCount > out[j].PlayCount })
	return out
}

// AllTopLists aggregates charts from every platform.
func AllTopLists(timeout time.Duration) []TopList {
	var wg sync.WaitGroup
	var mu sync.Mutex
	out := make([]TopList, 0, 80)

	for _, p := range topListProviders {
		wg.Add(1)
		go func(p topListProvider) {
			defer wg.Done()
			type res struct {
				list []model.TopList
				err  error
			}
			done := make(chan res, 1)
			go func() {
				l, e := p.fn()
				done <- res{l, e}
			}()
			select {
			case r := <-done:
				if r.err != nil {
					return
				}
				mu.Lock()
				for _, it := range r.list {
					out = append(out, TopList{
						ID: it.ID, Name: it.Name, Cover: it.Cover, Desc: it.Description,
						UpdateFreq: it.UpdateFrequency, Source: p.name,
					})
				}
				mu.Unlock()
			case <-time.After(timeout):
			}
		}(p)
	}
	wg.Wait()
	return out
}

// orderSources puts the platforms the listener actually plays first, so the row
// starts with what they are most likely to tap. Platforms with no history keep a
// stable fallback order.
func orderSources(perSource map[string][]Playlist, prof TasteProfile) []string {
	names := make([]string, 0, len(perSource))
	for name := range perSource {
		names = append(names, name)
	}
	sort.SliceStable(names, func(i, j int) bool {
		ci, cj := prof.Sources[names[i]], prof.Sources[names[j]]
		if ci != cj {
			return ci > cj
		}
		return names[i] < names[j]
	})
	return names
}

// HotSongs pulls the current hot chart from one platform.
func HotSongs(source string, limit int) []Song {
	if limit <= 0 || limit > 100 {
		limit = 30
	}
	for _, p := range hotProviders {
		if p.name != source {
			continue
		}
		list, err := p.fn(limit)
		if err != nil {
			return nil
		}
		out := make([]Song, 0, len(list))
		for _, it := range list {
			out = append(out, Song{
				ID: it.ID, Name: it.Name, Artist: it.Artist, Album: it.Album,
				Duration: it.Duration, Source: source, Cover: it.Cover,
				Bitrate: it.Bitrate, IsVIP: it.IsVIP,
			})
		}
		// Fill covers the chart response left blank (kuwo sends none).
		return FillCovers(out, 2500*time.Millisecond)
	}
	return nil
}

// PlaylistSongs loads the tracks of a playlist or album tile.
func PlaylistSongs(source, id string) []Song {
	return collectionSongs(source, id, false)
}

// TopListSongs loads a chart. Charts and playlists are separate endpoints on
// every platform, so a chart id queried through the playlist API returns
// nothing — this is what previously left chart pages empty.
func TopListSongs(source, id string) []Song {
	return collectionSongs(source, id, true)
}

func collectionSongs(source, id string, isChart bool) []Song {
	var list []model.Song
	var err error

	topFn := func(fn func(string) ([]model.Song, error)) {
		if fn != nil {
			list, err = fn(id)
		}
	}
	plFn := func(fn func(string) ([]model.Song, error)) {
		if fn != nil {
			list, err = fn(id)
		}
	}

	switch source {
	case "netease":
		if isChart {
			topFn(netease.GetTopListSongs)
		} else {
			plFn(netease.GetPlaylistSongs)
		}
	case "qq":
		if isChart {
			topFn(qq.GetTopListSongs)
		} else {
			plFn(qq.GetPlaylistSongs)
		}
	case "kugou":
		if isChart {
			topFn(kugou.GetTopListSongs)
		} else {
			plFn(kugou.GetPlaylistSongs)
		}
	case "kuwo":
		if isChart {
			topFn(kuwo.GetTopListSongs)
		} else {
			plFn(kuwo.GetPlaylistSongs)
		}
	case "migu":
		if isChart {
			topFn(migu.GetTopListSongs)
		} else {
			plFn(migu.GetPlaylistSongs)
		}
	default:
		return []Song{}
	}
	if err != nil || len(list) == 0 {
		// Fall back to the other endpoint: some platforms expose a chart id that
		// only the playlist API understands, and vice versa.
		var alt []model.Song
		var altErr error
		switch source {
		case "netease":
			if isChart {
				alt, altErr = netease.GetPlaylistSongs(id)
			} else {
				alt, altErr = netease.GetTopListSongs(id)
			}
		case "qq":
			if isChart {
				alt, altErr = qq.GetPlaylistSongs(id)
			} else {
				alt, altErr = qq.GetTopListSongs(id)
			}
		case "kugou":
			if isChart {
				alt, altErr = kugou.GetPlaylistSongs(id)
			} else {
				alt, altErr = kugou.GetTopListSongs(id)
			}
		case "kuwo":
			if isChart {
				alt, altErr = kuwo.GetPlaylistSongs(id)
			} else {
				alt, altErr = kuwo.GetTopListSongs(id)
			}
		case "migu":
			if isChart {
				alt, altErr = migu.GetPlaylistSongs(id)
			} else {
				alt, altErr = migu.GetTopListSongs(id)
			}
		}
		if altErr == nil && len(alt) > 0 {
			list = alt
		}
	}

	out := make([]Song, 0, len(list))
	for _, it := range list {
		out = append(out, Song{
			ID: it.ID, Name: it.Name, Artist: it.Artist, Album: it.Album,
			Duration: it.Duration, Source: source, Cover: it.Cover,
			Bitrate: it.Bitrate, IsVIP: it.IsVIP,
		})
	}
	return FillCovers(out, 2500*time.Millisecond)
}

// SearchPlaylists searches playlists across platforms.
func SearchPlaylists(keyword string, timeout time.Duration) []Playlist {
	type provider struct {
		name string
		fn   func(string) ([]model.Playlist, error)
	}
	provs := []provider{
		{"netease", netease.SearchPlaylist},
		{"qq", qq.SearchPlaylist},
		{"kugou", kugou.SearchPlaylist},
		{"kuwo", kuwo.SearchPlaylist},
		{"migu", migu.SearchPlaylist},
	}
	var wg sync.WaitGroup
	var mu sync.Mutex
	out := make([]Playlist, 0, 60)
	for _, p := range provs {
		wg.Add(1)
		go func(p provider) {
			defer wg.Done()
			type res struct {
				list []model.Playlist
				err  error
			}
			done := make(chan res, 1)
			go func() {
				l, e := p.fn(keyword)
				done <- res{l, e}
			}()
			select {
			case r := <-done:
				if r.err != nil {
					return
				}
				mu.Lock()
				for _, it := range r.list {
					out = append(out, playlistDTO(it, p.name))
				}
				mu.Unlock()
			case <-time.After(timeout):
			}
		}(p)
	}
	wg.Wait()
	// Relevance first, hits as the tie-break, then platform/name/id so two
	// identical searches return the same order regardless of which platform
	// answered first.
	return sortCollection(out, func(p Playlist) collectionOrder {
		return collectionOrder{
			score: collectionRelevance(p.Name, p.Creator, keyword),
			play:  p.PlayCount,
			extra: p.TrackCount,
			src:   sourceRank(p.Source),
			name:  p.Name,
			id:    p.ID,
		}
	})
}

// HotKeywords returns a rotating set of search suggestions derived from the
// hot charts, so the search screen has something to show on first open.
func HotKeywords() []string {
	seen := make(map[string]bool)
	out := make([]string, 0, 20)
	for _, src := range []string{"netease", "kugou", "kuwo"} {
		for _, s := range HotSongs(src, 12) {
			name := strings.TrimSpace(s.Name)
			if name == "" || seen[name] {
				continue
			}
			seen[name] = true
			out = append(out, name)
			if len(out) >= 18 {
				return out
			}
		}
	}
	return out
}
