package musicflow

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestManualSyncQueuesBehindRunningSyncAndRecordsHistory(t *testing.T) {
	fake := newFakeWebDAV("alice", "topsecret")
	inner := fake.handler()
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			time.Sleep(60 * time.Millisecond)
		}
		inner.ServeHTTP(w, r)
	}))
	defer ts.Close()
	setupSyncTestEnv(t, ts)
	davMinInterval = 0

	if r := LoginSync("alice", "topsecret", ts.URL, ""); r["ok"] != true {
		t.Fatalf("login failed: %v", r["error"])
	}
	p := CreatePlaylist("初始歌单")
	s1 := testSong("netease", "1", "晴天", "周杰伦", 269)
	AddToPlaylist(p.ID, s1)

	// Seed remote once.
	if r := runSyncNow(false); r["ok"] != true {
		t.Fatalf("seed sync failed: %v", r["error"])
	}

	// Remote gains a new liked song that local does not have yet.
	remoteLiked := testSong("qq", "88", "稻香", "周杰伦", 223)
	existingRaw, _, err := davGetFile(joinURLFile(ts.URL+"/MusicFlow", syncFileName), "alice", "topsecret")
	if err != nil {
		t.Fatal(err)
	}
	var cur SyncFile
	if err := json.Unmarshal(existingRaw, &cur); err != nil {
		t.Fatal(err)
	}
	cur.UpdatedAt = time.Now().UnixMilli()
	cur.Liked = append(cur.Liked, PlaylistTrack{Song: remoteLiked, AddedAt: time.Now().UnixMilli()})
	b, _ := json.Marshal(cur)
	fake.mu.Lock()
	fake.entries["/MusicFlow/"+syncFileName] = fakeEntry{isDir: false, data: b, etag: `"remote2"`}
	fake.mu.Unlock()

	type resultMsg struct {
		idx int
		res map[string]any
	}
	results := make(chan resultMsg, 3)
	var wg sync.WaitGroup
	for i := 0; i < 3; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			res := runSyncNow(idx == 0)
			results <- resultMsg{idx: idx, res: res}
		}(i)
	}
	wg.Wait()
	close(results)
	for rm := range results {
		if rm.res["ok"] != true {
			t.Fatalf("caller %d got failure: %v", rm.idx, rm.res["error"])
		}
	}

	libAfter := loadLibrary()
	foundRemoteLiked := false
	for _, l := range libAfter.Liked {
		if l.Song.Name == remoteLiked.Name {
			foundRemoteLiked = true
		}
	}
	if !foundRemoteLiked {
		t.Fatal("remote liked song was not merged into local")
	}

	st := syncStatusMap()
	if st["running"] != false {
		t.Fatalf("expected running=false after completion, got %v", st["running"])
	}
	hist, ok := st["history"].([]syncHistoryEntry)
	if !ok || len(hist) < 4 {
		t.Fatalf("expected >=4 sync history entries (seed + 3 runs), got %#v", st["history"])
	}
	anyIncremental := false
	for _, h := range hist {
		if h.AddedLiked > 0 {
			anyIncremental = true
		}
	}
	if !anyIncremental {
		t.Fatalf("expected a history entry with AddedLiked > 0, got %+v", hist)
	}

	// History file must never contain the password.
	raw, err := os.ReadFile(filepath.Join(filepath.Dir(syncConfigPath()), "sync-history.json"))
	if err != nil {
		t.Fatalf("sync-history.json missing: %v", err)
	}
	if strings.Contains(string(raw), "topsecret") {
		t.Fatal("sync history leaked password")
	}

	// /sync/status endpoint works over HTTP and omits password.
	mux := http.NewServeMux()
	registerSyncRoutes(mux)
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/sync/status", nil)
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !json.Valid(rec.Body.Bytes()) {
		t.Fatalf("/sync/status bad response: %d %s", rec.Code, rec.Body.String())
	}
	if strings.Contains(rec.Body.String(), "topsecret") {
		t.Fatal("/sync/status leaked password")
	}
}
