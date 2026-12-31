package musicflow

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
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

// ---------- DTOs ----------

type Song struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Artist   string `json:"artist"`
	Album    string `json:"album"`
	Duration int    `json:"duration"`
	Source   string `json:"source"`
	Cover    string `json:"cover"`
	Bitrate  int    `json:"bitrate"`
	IsVIP    bool   `json:"isVip"`
	// Owner is the one platform [ID] actually belongs to. [Source] becomes a
	// comma-joined list after merging, and the id means nothing on the other
	// platforms: handing netease's id to kuwo's download endpoint returned a
	// completely different track.
	Owner string `json:"owner,omitempty"`
}

type SearchResult struct {
	Query   string   `json:"query"`
	Elapsed int      `json:"elapsedMs"`
	Songs   []Song   `json:"songs"`
	Failed  []string `json:"failedSources"`
	Missed  []string `json:"timedOutSources"`
	// Page is the 1-based page this response covers, and HasMore says the
	// client should come back for the next one. Results arrive a page at a
	// time so the list can stay instant while scrolling reaches further.
	Page    int  `json:"page"`
	HasMore bool `json:"hasMore"`
	// Final marks the last snapshot of a streamed search. Plain responses
	// leave it false and are complete anyway, so the client only uses it to
	// decide whether to keep waiting.
	Final bool `json:"final,omitempty"`
}

// ---------- source registry ----------

type source struct {
	name   string
	search func(string) ([]model.Song, error)
	dl     func(*model.Song) (string, error)
	lyric  func(*model.Song) (string, error)
	ref    string
}

var sources = []source{
	{"netease", netease.Search, netease.GetDownloadURL, netease.GetLyrics, "https://music.163.com/"},
	{"qq", qq.Search, qq.GetDownloadURL, qq.GetLyrics, "http://y.qq.com"},
	{"kugou", kugou.Search, kugou.GetDownloadURL, kugou.GetLyrics, ""},
	{"kuwo", kuwo.Search, kuwo.GetDownloadURL, kuwo.GetLyrics, ""},
	{"migu", migu.Search, migu.GetDownloadURL, migu.GetLyrics, "https://music.migu.cn/"},
}

func findSource(name string) *source {
	for i := range sources {
		if sources[i].name == name {
			return &sources[i]
		}
	}
	return nil
}

// ---------- search ----------

// SearchAllSources restricts the fan-out to the requested sources; an empty
// list means all. The filter is applied before querying rather than to the
// merged result: merged rows carry a comma-joined source list in sorted order,
// so filtering afterwards dropped rows whose first source was not on the list.
func SearchAllSources(query string, timeout time.Duration, only []string) SearchResult {
	return SearchPage(query, 1, timeout, only)
}

// SearchPage fetches one 1-based page of results from every source.
//
// Paging is how the list stays instant while still reaching an artist's whole
// catalogue: page 1 costs the same single request per platform as before, and
// later pages are only fetched when the client scrolls to them.
func SearchPage(query string, page int, timeout time.Duration, only []string) SearchResult {
	if page < 1 {
		page = 1
	}
	if page > MaxSearchPages {
		return SearchResult{Query: query, Songs: []Song{}, Failed: []string{}, Missed: []string{}, Page: page}
	}
	var allowed map[string]bool
	if len(only) > 0 {
		allowed = make(map[string]bool, len(only))
		for _, s := range only {
			allowed[s] = true
		}
	}
	return searchAll(query, page, timeout, allowed)
}

// searchAll queries every source concurrently for the first page. A slow or
// broken source is dropped at the deadline instead of holding up the whole
// response, which is what makes "search everything" fast enough to be the
// default.
func SearchAll(query string, timeout time.Duration) SearchResult {
	return searchAll(query, 1, timeout, nil)
}

// sourceResult is one platform's answer to one search, as it arrives.
//
// Sources are streamed rather than gathered: four of the five answer in under
// half a second while QQ can take five, and waiting for the last one meant the
// user stared at nothing for the whole deadline even though almost everything
// was already in.
type sourceResult struct {
	Source string
	Songs  []Song
	Err    bool
	// TimedOut is set when the deadline passed before this source answered.
	TimedOut bool
	// HasMore is this source's own verdict: it filled its page.
	HasMore bool
}

// searchStream runs the same fan-out as searchAll but delivers each platform's
// rows the moment they arrive. The channel is closed when every source has
// answered or the deadline has passed.
//
// Ordering across sources is arrival order on purpose: the caller renders what
// it has instead of blocking on the slowest platform.
func searchStream(query string, page int, timeout time.Duration, allowed map[string]bool) <-chan sourceResult {
	out := make(chan sourceResult, len(wideSearchers))
	var wg sync.WaitGroup

	for _, s := range wideSearchers {
		if allowed != nil && !allowed[s.name] {
			continue
		}
		wg.Add(1)
		go func(s struct {
			name string
			fn   func(string, int) ([]model.Song, error)
		}) {
			defer wg.Done()
			type res struct {
				list []model.Song
				err  error
			}
			done := make(chan res, 1)
			go func() {
				l, e := s.fn(query, page)
				done <- res{l, e}
			}()
			select {
			case r := <-done:
				if r.err != nil {
					out <- sourceResult{Source: s.name, Err: true}
					return
				}
				songs := make([]Song, 0, len(r.list))
				for _, it := range r.list {
					songs = append(songs, Song{
						ID: it.ID, Name: it.Name, Artist: it.Artist, Album: it.Album,
						Duration: it.Duration, Source: s.name, Cover: it.Cover,
						Bitrate: it.Bitrate, IsVIP: it.IsVIP,
					})
				}
				out <- sourceResult{
					Source:  s.name,
					Songs:   songs,
					HasMore: len(r.list) >= pageSizeFor(s.name),
				}
			case <-time.After(timeout):
				out <- sourceResult{Source: s.name, TimedOut: true}
			}
		}(s)
	}

	go func() {
		wg.Wait()
		close(out)
	}()
	return out
}

// mergeSourceResults folds the streamed answers into one response.
//
// The same merge searchAll applied, run on whatever has arrived so far, so a
// track two platforms both returned collapses into one row the moment the
// second copy lands. Source priority still decides which platform's id wins,
// so the result does not depend on arrival order — and neither does the row
// order: rows are ranked by how well they answer [query], with each platform's
// own result index as the popularity tie-break, so a late source's exact match
// lands at the top instead of at the bottom.
func mergeSourceResults(results []sourceResult, query string, page int) SearchResult {
	songs := make([]Song, 0, 64)
	failed := make([]string, 0, 4)
	missed := make([]string, 0, 4)
	hasMore := false
	// Best (smallest) index each track reached in any platform's own answer.
	pos := make(map[string]int, 64)
	for _, r := range results {
		switch {
		case r.Err:
			failed = append(failed, r.Source)
		case r.TimedOut:
			missed = append(missed, r.Source)
		default:
			if r.HasMore {
				hasMore = true
			}
			for i, s := range r.Songs {
				k := songKey(s)
				if prev, ok := pos[k]; !ok || i < prev {
					pos[k] = i
				}
				songs = append(songs, s)
			}
		}
	}
	songs = mergeDuplicates(songs)
	artistSearch := artistIntent(songs, query)
	ranked := make([]songRank, 0, len(songs))
	for _, s := range songs {
		p, ok := pos[songKey(s)]
		if !ok {
			p = len(songs)
		}
		ranked = append(ranked, songRank{
			song: s, score: songRelevanceFor(s, query, artistSearch), pos: p, src: sourceRank(s.Owner),
		})
	}
	sort.SliceStable(ranked, func(i, j int) bool { return lessSongRank(ranked[i], ranked[j]) })
	out := make([]Song, 0, len(ranked))
	for _, r := range ranked {
		out = append(out, r.song)
	}
	return SearchResult{
		Songs: out, Failed: failed, Missed: missed,
		Page: page, HasMore: hasMore,
	}
}

// searchAll is the whole-response form of searchStream: it waits for every
// source and merges once. Kept for callers that cannot stream (tests, and the
// non-streaming /search).
func searchAll(query string, page int, timeout time.Duration, allowed map[string]bool) SearchResult {
	started := time.Now()
	results := make([]sourceResult, 0, len(wideSearchers))
	for r := range searchStream(query, page, timeout, allowed) {
		results = append(results, r)
	}
	out := mergeSourceResults(results, query, page)
	out.Query = query
	out.Elapsed = int(time.Since(started).Milliseconds())
	return out
}

// pageSizeFor reports how many rows a platform returns for a full page, so a
// short page can be read as "no more results" rather than a failure.
func pageSizeFor(source string) int {
	switch source {
	case "netease":
		return neteaseSearchPageSize
	case "migu":
		return 20 // migu caps a page server-side
	}
	return SongSearchPageSize
}

func normalizeKey(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	r := strings.NewReplacer(" ", "", "　", "", "(", "", ")", "", "（", "", "）", "", "-", "", "_", "")
	return r.Replace(s)
}

// sourceRank orders platforms for merge decisions. The first platform in
// wideSearchers wins, so a merged row's id and owner do not depend on which
// goroutine happened to finish first — that made the same track look like a
// different one between two identical searches.
func sourceRank(name string) int {
	for i, s := range wideSearchers {
		if s.name == name {
			return i
		}
	}
	return len(wideSearchers)
}

// mergeDuplicates keeps one occurrence of a (name, artist) pair and remembers
// every source that can serve it.
func mergeDuplicates(in []Song) []Song {
	type group struct {
		song    Song
		owner   string
		sources []string
	}
	seen := make(map[string]*group, len(in))
	order := make([]string, 0, len(in))
	for _, s := range in {
		k := normalizeKey(s.Name) + "|" + normalizeKey(s.Artist)
		if g, ok := seen[k]; ok {
			g.sources = append(g.sources, s.Source)
			// Keep the higher-priority platform's id and metadata so the row
			// is the same no matter which source answered first.
			if sourceRank(s.Source) < sourceRank(g.owner) {
				g.song = s
				g.owner = s.Source
			}
			continue
		}
		cp := s
		seen[k] = &group{song: cp, owner: s.Source, sources: []string{s.Source}}
		order = append(order, k)
	}
	out := make([]Song, 0, len(order))
	for _, k := range order {
		g := seen[k]
		// The id belongs to the platform this row came from, recorded before
		// Source is widened into a joined list. Every other source in that list
		// has its own id for the same track, so Resolve must look them up
		// rather than reuse this one: handing netease's id to kuwo returned a
		// completely different song.
		g.song.Owner = g.owner
		g.song.Source = strings.Join(sortedUnique(g.sources), ",")
		out = append(out, g.song)
	}
	return out
}

// sortedUnique returns the input sorted and with duplicates removed.
func sortedUnique(in []string) []string {
	if len(in) == 0 {
		return nil
	}
	cp := make([]string, 0, len(in))
	seen := make(map[string]struct{}, len(in))
	for _, s := range in {
		s = strings.TrimSpace(s)
		if s == "" {
			continue
		}
		if _, ok := seen[s]; ok {
			continue
		}
		seen[s] = struct{}{}
		cp = append(cp, s)
	}
	sort.Strings(cp)
	return cp
}

// ---------- resolve ----------

type Resolved struct {
	URL     string `json:"url"`
	Lyric   string `json:"lyric"`
	Source  string `json:"source"`
	Bitrate int    `json:"bitrate"`
	Ext     string `json:"ext"`
	Cover   string `json:"cover"`
}

var ErrNoSource = fmt.Errorf("no playable source")

// engineApp identifies this process in /health. The launcher uses it to tell a
// MusicFlow engine apart from an unrelated program that happens to own the
// port, and to refuse to adopt an engine left by an earlier build.
const engineApp = "musicflow-engine"

// ---------- HTTP server ----------

func RunServer(port int) error {
	mux := http.NewServeMux()

	mux.HandleFunc("/diag", func(w http.ResponseWriter, r *http.Request) {
		ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
		defer cancel()

		out := map[string]any{"ok": true}

		// 1. DNS: can the process resolve at all?
		addrs, dnsErr := lookupHost(ctx, "music.163.com")
		if dnsErr != nil {
			out["dns"] = false
			out["dnsError"] = dnsErr.Error()
		} else {
			out["dns"] = true
			out["dnsHosts"] = len(addrs)
		}

		// 2. Outbound HTTPS through the engine's own client.
		client := newHTTPClient(12 * time.Second)
		req, _ := http.NewRequestWithContext(ctx, http.MethodGet, "https://music.163.com/", nil)
		start := time.Now()
		if resp, err := client.Do(req); err != nil {
			out["http"] = false
			out["httpError"] = err.Error()
		} else {
			_ = resp.Body.Close()
			out["http"] = resp.StatusCode < 500
			out["httpStatus"] = resp.StatusCode
			out["httpMs"] = time.Since(start).Milliseconds()
		}

		// 3. What the data directory looks like.
		out["libraryPath"] = libraryPath()
		out["downloadDir"] = defaultDownloadDir()
		out["backupDir"] = backupDir()
		if _, err := os.Stat(libraryPath()); err == nil {
			out["libraryExists"] = true
		} else {
			out["libraryExists"] = false
		}

		writeJSON(w, out)
	})
	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		// The launcher has to tell this engine apart from whatever else may be
		// listening on the port, and an engine left by an earlier build from
		// the one it just unpacked. Without that it reused the leftover and the
		// new UI called routes that build did not have.
		out := map[string]any{
			"ok":      true,
			"sources": len(sources),
			"app":     engineApp,
			"pid":     os.Getpid(),
		}
		if exe, err := os.Executable(); err == nil {
			out["exe"] = exe
		}
		writeJSON(w, out)
	})

	mux.HandleFunc("/search", func(w http.ResponseWriter, r *http.Request) {
		q := strings.TrimSpace(r.URL.Query().Get("q"))
		if q == "" {
			http.Error(w, "missing q", 400)
			return
		}
		to := 3 * time.Second
		if v := r.URL.Query().Get("timeout"); v != "" {
			if d, err := time.ParseDuration(v); err == nil {
				to = d
			}
		}
		// Optional source filter so the UI's "search all sources" toggle has
		// meaning: when off, only the fast, reliable platforms are queried.
		var only []string
		if v := r.URL.Query().Get("sources"); v != "" {
			for _, p := range strings.Split(v, ",") {
				if p = strings.TrimSpace(p); p != "" {
					only = append(only, p)
				}
			}
		}
		// page= lets the client pull further results while the user scrolls,
		// so the first page stays as fast as it was.
		page := 1
		if v := r.URL.Query().Get("page"); v != "" {
			fmt.Sscanf(v, "%d", &page)
		}
		writeJSON(w, SearchPage(q, page, to, only))
	})

	// /search/stream is the same search, delivered as the sources answer.
	//
	// NDJSON, one object per line, flushed as it is produced: a snapshot of the
	// merged rows each time another platform lands, then a final object with
	// `final:true`. The UI draws the first snapshot instead of waiting for the
	// slowest platform — QQ takes five seconds to fail, and blocking on it left
	// the screen empty while four platforms had already answered in under half
	// a second.
	mux.HandleFunc("/search/stream", func(w http.ResponseWriter, r *http.Request) {
		q := strings.TrimSpace(r.URL.Query().Get("q"))
		if q == "" {
			http.Error(w, "missing q", 400)
			return
		}
		to := 3 * time.Second
		if v := r.URL.Query().Get("timeout"); v != "" {
			if d, err := time.ParseDuration(v); err == nil {
				to = d
			}
		}
		var only []string
		if v := r.URL.Query().Get("sources"); v != "" {
			for _, p := range strings.Split(v, ",") {
				if p = strings.TrimSpace(p); p != "" {
					only = append(only, p)
				}
			}
		}
		page := 1
		if v := r.URL.Query().Get("page"); v != "" {
			fmt.Sscanf(v, "%d", &page)
		}
		flusher, ok := w.(http.Flusher)
		if !ok {
			writeJSON(w, SearchPage(q, page, to, only))
			return
		}
		w.Header().Set("Content-Type", "application/x-ndjson; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		w.WriteHeader(200)
		flusher.Flush()

		started := time.Now()
		var allowed map[string]bool
		if len(only) > 0 {
			allowed = make(map[string]bool, len(only))
			for _, s := range only {
				allowed[s] = true
			}
		}

		// A source may not be asked to search past the last page.
		if page < 1 {
			page = 1
		}
		if page > MaxSearchPages {
			writeLine(w, flusher, map[string]any{
				"query": q, "songs": []Song{}, "page": page, "final": true,
				"elapsedMs": 0,
			})
			return
		}

		results := make([]sourceResult, 0, len(wideSearchers))
		enc := json.NewEncoder(w)
		for r := range searchStream(q, page, to, allowed) {
			results = append(results, r)
			merged := mergeSourceResults(results, q, page)
			merged.Query = q
			merged.Elapsed = int(time.Since(started).Milliseconds())
			merged.Final = false
			if err := enc.Encode(merged); err == nil {
				flusher.Flush()
			} else {
				// The client went away mid-stream; nothing left to send.
				return
			}
		}

		merged := mergeSourceResults(results, q, page)
		merged.Query = q
		merged.Elapsed = int(time.Since(started).Milliseconds())
		merged.Final = true
		if err := enc.Encode(merged); err != nil {
			return
		}
		flusher.Flush()
	})

	mux.HandleFunc("/discover", func(w http.ResponseWriter, r *http.Request) {
		if v := DiscoverPlaylists(4 * time.Second); v != nil {
			writeJSON(w, v)
		} else {
			writeJSON(w, []Playlist{})
		}
	})

	mux.HandleFunc("/toplists", func(w http.ResponseWriter, r *http.Request) {
		if v := AllTopLists(4 * time.Second); v != nil {
			writeJSON(w, v)
		} else {
			writeJSON(w, []TopList{})
		}
	})

	mux.HandleFunc("/hot", func(w http.ResponseWriter, r *http.Request) {
		src := r.URL.Query().Get("source")
		if src == "" {
			src = "netease"
		}
		limit := 30
		if v := r.URL.Query().Get("limit"); v != "" {
			fmt.Sscanf(v, "%d", &limit)
		}
		writeJSON(w, HotSongs(src, limit))
	})

	mux.HandleFunc("/keywords", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, HotKeywords())
	})

	mux.HandleFunc("/playlists/search", func(w http.ResponseWriter, r *http.Request) {
		q := strings.TrimSpace(r.URL.Query().Get("q"))
		if q == "" {
			http.Error(w, "missing q", 400)
			return
		}
		writeJSON(w, SearchPlaylists(q, 4*time.Second))
	})

	mux.HandleFunc("/artists/search", func(w http.ResponseWriter, r *http.Request) {
		q := strings.TrimSpace(r.URL.Query().Get("q"))
		if q == "" {
			http.Error(w, "missing q", 400)
			return
		}
		writeJSON(w, SearchArtists(q, 4*time.Second))
	})

	mux.HandleFunc("/artist/songs", func(w http.ResponseWriter, r *http.Request) {
		src := r.URL.Query().Get("source")
		id := r.URL.Query().Get("id")
		name := r.URL.Query().Get("name")
		if src == "" || (id == "" && name == "") {
			http.Error(w, "missing source or id", 400)
			return
		}
		writeJSON(w, ArtistSongs(src, id, name))
	})

	mux.HandleFunc("/albums/search", func(w http.ResponseWriter, r *http.Request) {
		q := strings.TrimSpace(r.URL.Query().Get("q"))
		if q == "" {
			http.Error(w, "missing q", 400)
			return
		}
		writeJSON(w, SearchAlbums(q, 4*time.Second))
	})

	mux.HandleFunc("/playlist/songs", func(w http.ResponseWriter, r *http.Request) {
		src := r.URL.Query().Get("source")
		id := r.URL.Query().Get("id")
		if src == "" || id == "" {
			http.Error(w, "missing source or id", 400)
			return
		}
		// kind=chart routes to the chart endpoint; charts and playlists are
		// distinct APIs on every platform. kind=album uses the album endpoint,
		// which also takes a different id shape on QQ (album mid).
		var songs []Song
		switch r.URL.Query().Get("kind") {
		case "chart":
			songs = TopListSongs(src, id)
		case "album":
			songs = AlbumSongs(src, id)
		default:
			songs = PlaylistSongs(src, id)
		}
		if songs == nil {
			songs = []Song{}
		}
		writeJSON(w, songs)
	})

	// ---- library: playlists, likes, history ----

	mux.HandleFunc("/library", func(w http.ResponseWriter, r *http.Request) {
		lib := loadLibrary()
		type plDTO struct {
			ID        string `json:"id"`
			Name      string `json:"name"`
			Cover     string `json:"cover"`
			Count     int    `json:"count"`
			UpdatedAt int64  `json:"updatedAt"`
		}
		out := make([]plDTO, 0, len(lib.Playlists))
		for _, p := range lib.Playlists {
			out = append(out, plDTO{p.ID, p.Name, p.Cover, len(p.Tracks), p.UpdatedAt})
		}
		writeJSON(w, map[string]any{
			"playlists": out,
			"liked":     lib.Liked,
			"recent":    lib.Recent,
		})
	})

	mux.HandleFunc("/playlist/create", func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Name string `json:"name"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			http.Error(w, "bad body", 400)
			return
		}
		writeJSON(w, CreatePlaylist(body.Name))
	})

	mux.HandleFunc("/playlist/rename", func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			ID   string `json:"id"`
			Name string `json:"name"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil || body.ID == "" {
			http.Error(w, "bad body", 400)
			return
		}
		writeJSON(w, map[string]bool{"ok": RenamePlaylist(body.ID, body.Name)})
	})

	mux.HandleFunc("/playlist/delete", func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			ID string `json:"id"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil || body.ID == "" {
			http.Error(w, "bad body", 400)
			return
		}
		writeJSON(w, map[string]bool{"ok": DeletePlaylist(body.ID)})
	})

	mux.HandleFunc("/playlist/add", func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			ID   string `json:"id"`
			Song Song   `json:"song"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil ||
			body.ID == "" || body.Song.Name == "" {
			http.Error(w, "bad body", 400)
			return
		}
		writeJSON(w, map[string]bool{"ok": AddToPlaylist(body.ID, body.Song)})
	})

	mux.HandleFunc("/playlist/remove", func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			ID   string `json:"id"`
			Song Song   `json:"song"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil || body.ID == "" {
			http.Error(w, "bad body", 400)
			return
		}
		writeJSON(w, map[string]bool{"ok": RemoveFromPlaylist(body.ID, body.Song)})
	})

	mux.HandleFunc("/playlist/tracks", func(w http.ResponseWriter, r *http.Request) {
		id := r.URL.Query().Get("id")
		lib := loadLibrary()
		for _, p := range lib.Playlists {
			if p.ID == id {
				writeJSON(w, map[string]any{"playlist": p, "tracks": p.Tracks})
				return
			}
		}
		http.Error(w, "not found", 404)
	})

	mux.HandleFunc("/like", func(w http.ResponseWriter, r *http.Request) {
		var s Song
		if err := json.NewDecoder(r.Body).Decode(&s); err != nil || s.Name == "" {
			http.Error(w, "bad body", 400)
			return
		}
		writeJSON(w, map[string]bool{"liked": ToggleLike(s)})
	})

	mux.HandleFunc("/like/check", func(w http.ResponseWriter, r *http.Request) {
		var s Song
		if err := json.NewDecoder(r.Body).Decode(&s); err != nil {
			http.Error(w, "bad body", 400)
			return
		}
		writeJSON(w, map[string]bool{"liked": IsLiked(s)})
	})

	mux.HandleFunc("/history", func(w http.ResponseWriter, r *http.Request) {
		var s Song
		if err := json.NewDecoder(r.Body).Decode(&s); err != nil || s.Name == "" {
			http.Error(w, "bad body", 400)
			return
		}
		RecordPlay(s)
		writeJSON(w, map[string]bool{"ok": true})
	})

	// ---- downloads ----

	mux.HandleFunc("/download", func(w http.ResponseWriter, r *http.Request) {
		raw, _ := io.ReadAll(r.Body)
		body, code := DownloadJSON(raw)
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.WriteHeader(code)
		_, _ = w.Write(body)
	})

	mux.HandleFunc("/download/async", func(w http.ResponseWriter, r *http.Request) {
		var req DownloadRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, "bad body", 400)
			return
		}
		writeJSON(w, map[string]string{"id": StartDownload(req)})
	})

	mux.HandleFunc("/download/jobs", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, snapshotJobs())
	})

	mux.HandleFunc("/local", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, ScanLocal(r.URL.Query().Get("dir")))
	})

	mux.HandleFunc("/local/delete", func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Path string `json:"path"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil || body.Path == "" {
			http.Error(w, "bad body", 400)
			return
		}
		writeJSON(w, map[string]bool{"ok": DeleteLocal(body.Path)})
	})

	mux.HandleFunc("/library/export", func(w http.ResponseWriter, r *http.Request) {
		// ?file=1 writes a backup next to the downloads and returns its path,
		// which is what the user needs to move data between devices.
		if r.URL.Query().Get("file") == "1" {
			path, err := ExportToFile()
			if err != nil {
				writeJSON(w, map[string]any{"ok": false, "error": err.Error()})
				return
			}
			writeJSON(w, map[string]any{"ok": true, "path": path})
			return
		}
		writeJSON(w, ExportLibrary())
	})

	mux.HandleFunc("/library/backups", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, ListBackups())
	})

	mux.HandleFunc("/library/save-backup", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", 405)
			return
		}
		body, err := io.ReadAll(r.Body)
		if err != nil || len(body) == 0 {
			http.Error(w, "bad body", 400)
			return
		}
		path, serr := SaveBackupFile(body)
		if serr != nil {
			writeJSON(w, map[string]any{"ok": false, "error": serr.Error()})
			return
		}
		writeJSON(w, map[string]any{"ok": true, "path": path})
	})

	mux.HandleFunc("/library/read-backup", func(w http.ResponseWriter, r *http.Request) {
		raw, err := ReadBackup(r.URL.Query().Get("path"))
		if err != nil {
			writeJSON(w, map[string]any{"ok": false, "error": err.Error()})
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write(raw)
	})
	mux.HandleFunc("/library/import", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", 405)
			return
		}
		body, err := io.ReadAll(r.Body)
		if err != nil || len(body) == 0 {
			http.Error(w, "bad body", 400)
			return
		}
		writeJSON(w, ImportLibrary(body))
	})

	mux.HandleFunc("/cache/clear", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", 405)
			return
		}
		// In-memory lookup caches plus any engine-owned disk cache folder.
		writeJSON(w, clearEngineCaches())
	})

	mux.HandleFunc("/cache/stats", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, map[string]any{"ok": true, "bytes": engineCacheSize()})
	})

	mux.HandleFunc("/settings", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, map[string]any{
			"downloadDir": defaultDownloadDir(),
			"libraryPath": libraryPath(),
			"libraryError": func() string {
				if v, ok := lastSaveErr.Load().(string); ok {
					return v
				}
				return ""
			}(),
		})
	})

	// ---- artwork ----

	// /cover streams remote artwork through the engine, adding the Referer/UA the
	// origin expects. Without this a lot of CDNs return 403 and the UI shows a
	// broken tile.
	mux.HandleFunc("/cover", func(w http.ResponseWriter, r *http.Request) {
		raw := r.URL.Query().Get("u")
		src := r.URL.Query().Get("src")
		if raw == "" {
			http.Error(w, "missing u", 400)
			return
		}
		// Only proxy public http(s) images. Without this check the endpoint
		// would fetch file:// or internal hosts on behalf of any caller.
		parsed, perr := url.Parse(raw)
		if perr != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") {
			http.Error(w, "unsupported url", 400)
			return
		}
		if isPrivateHost(parsed.Hostname()) {
			http.Error(w, "host not allowed", 403)
			return
		}
		req, err := http.NewRequest("GET", raw, nil)
		if err != nil {
			http.Error(w, "bad url", 400)
			return
		}
		req.Header.Set("User-Agent", userAgentFor(src))
		if ref := refererFor(src); ref != "" {
			req.Header.Set("Referer", ref)
		}
		client := newHTTPClient(12 * time.Second)
		resp, err := client.Do(req)
		if err != nil {
			http.Error(w, "upstream error", 502)
			return
		}
		defer resp.Body.Close()
		if resp.StatusCode != 200 {
			http.Error(w, "upstream status", 502)
			return
		}
		if ct := resp.Header.Get("Content-Type"); ct != "" {
			w.Header().Set("Content-Type", ct)
		}
		w.Header().Set("Cache-Control", "public, max-age=604800")
		_, _ = io.Copy(w, resp.Body)
	})

	// /cover/lookup finds artwork for a track the current source could not
	// provide, by searching the other platforms.
	mux.HandleFunc("/cover/lookup", func(w http.ResponseWriter, r *http.Request) {
		name := r.URL.Query().Get("name")
		artist := r.URL.Query().Get("artist")
		if name == "" {
			http.Error(w, "missing name", 400)
			return
		}
		writeJSON(w, map[string]string{"cover": LookupCover(name, artist, 3*time.Second)})
	})

	// ---- roaming ----

	// /roam builds a queue from the local listening profile.
	// Analyse what is already on disk once, in the background.
	SweepDownloadsForBeats(defaultDownloadDir())

	mux.HandleFunc("/beats/analyze", func(w http.ResponseWriter, r *http.Request) {
		// Fire and forget: the caller is playing audio and should not wait.
		var s Song
		if err := json.NewDecoder(r.Body).Decode(&s); err != nil {
			http.Error(w, "bad body", http.StatusBadRequest)
			return
		}
		if s.Name == "" {
			http.Error(w, "missing name", http.StatusBadRequest)
			return
		}
		key := s.key()
		go func() {
			// Prefer a source that ships a decodable format; a kuwo AAC stream is
			// unreadable even though the same track exists as MP3 elsewhere.
			if url, ok := resolveDecodable(s); ok {
				EnqueueBeatFromURL(key, url)
			}
		}()
		w.WriteHeader(http.StatusAccepted)
	})

	// Platform decoders deliver raw PCM here; see beats_ingest.go.
	mux.HandleFunc("/beats/ingest", handleBeatsIngest)

	mux.HandleFunc("/beats/stats", func(w http.ResponseWriter, r *http.Request) {
		total, analysed, confident := BeatStats()
		writeJSON(w, map[string]any{
			"entries": total, "analysed": analysed, "confident": confident,
		})
	})

	mux.HandleFunc("/beats", func(w http.ResponseWriter, r *http.Request) {
		grid, ok := BeatGridFor(r.URL.Query().Get("key"))
		if !ok {
			// Not analysed yet is normal, not an error worth a stack trace.
			http.Error(w, "not analysed", http.StatusNotFound)
			return
		}
		writeJSON(w, grid)
	})

	mux.HandleFunc("/roam", func(w http.ResponseWriter, r *http.Request) {
		mode := r.URL.Query().Get("mode")
		if mode == "" {
			mode = "mixed"
		}
		limit := 40
		if v := r.URL.Query().Get("limit"); v != "" {
			fmt.Sscanf(v, "%d", &limit)
		}
		songs := Roam(mode, limit)
		if songs == nil {
			songs = []Song{}
		}
		writeJSON(w, songs)
	})

	// /taste exposes the aggregate profile so the UI can show what it learned.
	mux.HandleFunc("/taste", func(w http.ResponseWriter, r *http.Request) {
		lib := loadLibrary()
		prof := lib.Taste
		if prof.Artists == nil {
			prof.Artists = map[string]int{}
		}
		if prof.Sources == nil {
			prof.Sources = map[string]int{}
		}
		type artistCount struct {
			Name  string `json:"name"`
			Count int    `json:"count"`
		}
		top := make([]artistCount, 0, 8)
		for _, a := range topArtists(prof, 8) {
			top = append(top, artistCount{a, prof.Artists[a]})
		}
		writeJSON(w, map[string]any{
			"totalPlays": prof.Total,
			"artists":    top,
			"sources":    prof.Sources,
		})
	})

	mux.HandleFunc("/resolve", func(w http.ResponseWriter, r *http.Request) {
		var s Song
		if err := json.NewDecoder(r.Body).Decode(&s); err != nil {
			http.Error(w, "bad body", 400)
			return
		}
		out, err := Resolve(s)
		if err != nil {
			http.Error(w, err.Error(), 404)
			return
		}
		writeJSON(w, out)
	})

	registerSyncRoutes(mux)
	registerLocalStreamRoutes(mux)

	addr := fmt.Sprintf("127.0.0.1:%d", port)
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return err
	}
	log.Printf("musicflow engine listening on %s", addr)
	// Bounded body size and timeouts: the engine only ever receives small JSON
	// payloads, and an unbounded read could exhaust memory.
	srv := &http.Server{
		Handler:           limitBody(mux),
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       120 * time.Second,
	}
	return srv.Serve(ln)
}

// limitBody caps request bodies at 1 MiB.
func limitBody(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
		next.ServeHTTP(w, r)
	})
}

// isPrivateHost reports loopback/link-local/private addresses so the cover
// proxy cannot be used to reach the local network.
func isPrivateHost(host string) bool {
	if host == "" {
		return true
	}
	if host == "localhost" {
		return true
	}
	ip := net.ParseIP(host)
	if ip == nil {
		return false // a hostname; DNS-level blocking is out of scope here
	}
	return ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast()
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	_ = json.NewEncoder(w).Encode(v)
}

// writeLine emits one NDJSON line and pushes it to the client.
func writeLine(w http.ResponseWriter, f http.Flusher, v any) {
	if err := json.NewEncoder(w).Encode(v); err == nil {
		f.Flush()
	}
}

// Main is the entry point used by the desktop/Android binary.
func Main() {
	// Must precede every request: the music library builds clients with no
	// Transport, so they silently inherit this one. Without it they skip the
	// embedded CA bundle and the explicit resolver, which on Android means
	// every upstream call fails while /diag still reports healthy.
	InstallGlobalTransport()
	warmTrustPool()

	port := 7788
	if v := os.Getenv("MUSICFLOW_PORT"); v != "" {
		fmt.Sscanf(v, "%d", &port)
	}
	if err := RunServer(port); err != nil {
		log.Fatal(err)
	}
}
