package musicflow

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func testSong(owner, id, name, artist string, dur int) Song {
	return Song{
		ID: id, Name: name, Artist: artist, Duration: dur,
		Source: owner, Owner: owner,
	}
}

func TestMergeSyncCommutativeIdempotentAndTombstones(t *testing.T) {
	s1a := testSong("netease", "1", "晴天", "周杰伦", 269)
	s1b := testSong("qq", "99", "晴天", "周杰伦", 270) // cross-source same recording
	s2 := testSong("kuwo", "7", "稻香", "周杰伦", 223)
	s3 := testSong("netease", "3", "夜曲", "周杰伦", 230)

	localP := []UserPlaylist{
		{ID: "pl-a", Name: "Jay", CreatedAt: 100, UpdatedAt: 100, Tracks: []PlaylistTrack{
			{Song: s1a, AddedAt: 100}, {Song: s3, AddedAt: 130},
		}},
	}
	remoteP := []UserPlaylist{
		{ID: "pl-a", Name: "Jay", CreatedAt: 100, UpdatedAt: 140, Tracks: []PlaylistTrack{
			{Song: s1b, AddedAt: 105}, {Song: s2, AddedAt: 140},
		}},
	}
	// s3 was removed on remote at t=150 (> AddedAt 130): must not resurrect.
	// s2 was liked on local at t=110 and unliked on remote at t=160: stays unliked.
	localL := []PlaylistTrack{{Song: s2, AddedAt: 110}, {Song: s3, AddedAt: 120}}
	remoteL := []PlaylistTrack{{Song: s3, AddedAt: 120}}
	remT := &SyncTombstones{
		Tracks: []SyncTombstoneEntry{{PlID: "pl-a", Group: trackGroupKey(s3), Ref: s3.key(), At: 150}},
		Liked:  []SyncTombstoneEntry{{Group: trackGroupKey(s2), Ref: s2.key(), At: 160}},
	}

	p1, l1, t1 := mergeSyncData(localP, localL, nil, remoteP, remoteL, remT)
	p2, l2, t2 := mergeSyncData(remoteP, remoteL, remT, localP, localL, nil)
	if !reflect.DeepEqual(p1, p2) || !reflect.DeepEqual(l1, l2) || !reflect.DeepEqual(t1, t2) {
		t.Fatalf("merge is not commutative:\n%v\n%v", p1, p2)
	}

	// Idempotency: merging result with itself or either input stays identical.
	p3, l3, t3 := mergeSyncData(p1, l1, t1, remoteP, remoteL, remT)
	if !reflect.DeepEqual(p1, p3) || !reflect.DeepEqual(l1, l3) || !tombstonesEqual(t1, t3) {
		t.Fatalf("merge is not idempotent / convergent on re-merge")
	}
	if len(p1) != 1 || len(p1[0].Tracks) != 2 {
		t.Fatalf("expected 1 playlist with 2 deduped surviving tracks, got %+v", p1)
	}
	for _, tr := range p1[0].Tracks {
		if tr.Song.ID == s3.ID {
			t.Fatalf("removed track s3 resurrected")
		}
	}
	if len(l1) != 1 || l1[0].Song.ID != s3.ID {
		t.Fatalf("expected only s3 liked, got %+v", l1)
	}
}

func TestMergeSameNameFoldAndReAdd(t *testing.T) {
	s1 := testSong("netease", "1", "歌A", "艺人", 200)
	s2 := testSong("qq", "2", "歌B", "艺人", 210)
	localP := []UserPlaylist{{ID: "pl-a", Name: "跑步", CreatedAt: 10, UpdatedAt: 200, Tracks: []PlaylistTrack{{Song: s1, AddedAt: 50}}}}
	remoteP := []UserPlaylist{{ID: "pl-b", Name: "跑步", CreatedAt: 20, UpdatedAt: 100, Tracks: []PlaylistTrack{{Song: s2, AddedAt: 60}}}}

	p, l, tombs := mergeSyncData(localP, nil, nil, remoteP, nil, nil)
	if len(p) != 1 || p[0].ID != "pl-a" || len(p[0].Tracks) != 2 {
		t.Fatalf("same-name fold failed: %+v", p)
	}
	if len(tombs.Playlists) == 0 {
		t.Fatalf("expected fold tombstone for losing playlist id")
	}
	// Re-merging with the un-merged remote (which still holds pl-b) stays folded.
	p2, l2, t2 := mergeSyncData(p, l, tombs, remoteP, nil, nil)
	if !reflect.DeepEqual(p, p2) || !reflect.DeepEqual(l, l2) || !tombstonesEqual(tombs, t2) {
		t.Fatalf("fold did not converge when peer still has loser playlist")
	}

	// Re-add after delete: AddedAt newer than tombstone wins; older tombstone on
	// another device does not block a newer add.
	g := trackGroupKey(s1)
	oldT := &SyncTombstones{Liked: []SyncTombstoneEntry{{Group: g, Ref: s1.key(), At: 1000}}}
	_, ml, _ := mergeSyncData(nil, []PlaylistTrack{{Song: s1, AddedAt: 2000}}, nil, nil, nil, oldT)
	if len(ml) != 1 {
		t.Fatalf("re-added liked song after old deletion should survive")
	}
	_, ml2, _ := mergeSyncData(nil, []PlaylistTrack{{Song: s1, AddedAt: 900}}, nil, nil, nil, oldT)
	if len(ml2) != 0 {
		t.Fatalf("older copy of liked song must not beat newer unlike tombstone")
	}
}

func TestLibraryTombstonesNotInManualExport(t *testing.T) {
	tmp := t.TempDir()
	t.Setenv("MUSICFLOW_LIBRARY", filepath.Join(tmp, "library.json"))
	t.Setenv("MUSICFLOW_BACKUP_DIR", filepath.Join(tmp, "backups"))

	p := CreatePlaylist("测试歌单")
	s := testSong("netease", "42", "歌曲", "歌手", 180)
	if !AddToPlaylist(p.ID, s) {
		t.Fatal("AddToPlaylist failed")
	}
	if !ToggleLike(s) {
		t.Fatal("ToggleLike should like")
	}
	if !RemoveFromPlaylist(p.ID, s) {
		t.Fatal("RemoveFromPlaylist failed")
	}
	if ToggleLike(s) {
		t.Fatal("ToggleLike should unlike")
	}
	if !DeletePlaylist(p.ID) {
		t.Fatal("DeletePlaylist failed")
	}

	raw, err := os.ReadFile(filepath.Join(tmp, "library.json"))
	if err != nil {
		t.Fatal(err)
	}
	var persisted Library
	if err := json.Unmarshal(raw, &persisted); err != nil {
		t.Fatal(err)
	}
	if persisted.SyncRemoved == nil || len(persisted.SyncRemoved.Playlists) == 0 ||
		len(persisted.SyncRemoved.Tracks) == 0 || len(persisted.SyncRemoved.Liked) == 0 {
		t.Fatalf("expected tombstones persisted in library.json: %s", raw)
	}

	exported := ExportLibrary()
	if exported.Library.SyncRemoved != nil {
		t.Fatal("manual export must not include sync tombstones")
	}
	exportRaw, _ := json.Marshal(exported)
	if strings.Contains(string(exportRaw), "syncRemoved") {
		t.Fatal("manual export JSON contains syncRemoved")
	}
}

// fakeWebDAV is an in-memory WebDAV server with auth and ETag support.
type fakeWebDAV struct {
	mu              sync.Mutex
	user            string
	pass            string
	digestOnly      bool
	entries         map[string]fakeEntry // path -> entry
	nextEtag        int
	putCount        int
	inFlight        int32
	maxInFlight     int32
	injectConflicts int
	conflictAtOnce  string
	virtualRoot     bool // direct MKCOL/PUT under "/" is forbidden with 405
	denyPut         bool // all PUT requests fail with 405
}

type fakeEntry struct {
	isDir bool
	data  []byte
	etag  string
}

func newFakeWebDAV(user, pass string) *fakeWebDAV {
	return &fakeWebDAV{
		user: user, pass: pass,
		entries: map[string]fakeEntry{"/": {isDir: true, etag: "\"d0\""}},
	}
}

func fakeParent(clean string) string {
	if clean == "/" {
		return ""
	}
	idx := strings.LastIndex(clean, "/")
	if idx <= 0 {
		return "/"
	}
	return clean[:idx]
}

func xmlEsc(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;")
	return r.Replace(s)
}

func (f *fakeWebDAV) authOK(r *http.Request) bool {
	if f.digestOnly {
		h := r.Header.Get("Authorization")
		if !strings.HasPrefix(h, "Digest ") {
			return false
		}
		p := parseAuthParams(strings.TrimPrefix(h, "Digest "))
		uri := r.URL.RequestURI()
		ha1 := hashHex("MD5", f.user+":fnos:"+f.pass)
		ha2 := hashHex("MD5", r.Method+":"+uri)
		want := hashHex("MD5", ha1+":"+p["nonce"]+":"+p["nc"]+":"+p["cnonce"]+":"+p["qop"]+":"+ha2)
		return p["response"] == want && p["username"] == f.user
	}
	u, p, ok := r.BasicAuth()
	return ok && u == f.user && p == f.pass
}

func (f *fakeWebDAV) handler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		cur := atomic.AddInt32(&f.inFlight, 1)
		for {
			old := atomic.LoadInt32(&f.maxInFlight)
			if cur <= old || atomic.CompareAndSwapInt32(&f.maxInFlight, old, cur) {
				break
			}
		}
		defer atomic.AddInt32(&f.inFlight, -1)
		time.Sleep(2 * time.Millisecond)

		if !f.authOK(r) {
			if f.digestOnly {
				w.Header().Set("WWW-Authenticate", `Digest realm="fnos", nonce="abc123def", qop="auth", algorithm=MD5`)
			} else {
				w.Header().Set("WWW-Authenticate", `Basic realm="fnos"`)
			}
			w.WriteHeader(http.StatusUnauthorized)
			return
		}

		clean := r.URL.Path
		if clean != "/" {
			clean = strings.TrimRight(clean, "/")
		}
		f.mu.Lock()
		defer f.mu.Unlock()

		switch r.Method {
		case "PROPFIND":
			e, ok := f.entries[clean]
			if !ok {
				w.Header().Set("Content-Type", "application/xml")
				w.WriteHeader(404)
				fmt.Fprint(w, `<?xml version="1.0"?><d:error xmlns:d="DAV:"/>`)
				return
			}
			paths := []string{clean}
			if r.Header.Get("Depth") == "1" && e.isDir {
				for k := range f.entries {
					if k != clean && fakeParent(k) == clean {
						paths = append(paths, k)
					}
				}
			}
			sort.Strings(paths)
			var sb strings.Builder
			sb.WriteString(`<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">`)
			for _, p := range paths {
				pe := f.entries[p]
				resType := ""
				if pe.isDir {
					resType = "<d:collection/>"
				}
				href := p
				if href != "/" {
					href += "/"
				}
				sb.WriteString(fmt.Sprintf(`<d:response><d:href>%s</d:href><d:propstat><d:prop><d:resourcetype>%s</d:resourcetype><d:getetag>%s</d:getetag></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>`, xmlEsc(href), resType, xmlEsc(pe.etag)))
			}
			sb.WriteString(`</d:multistatus>`)
			w.Header().Set("Content-Type", "application/xml")
			w.WriteHeader(207)
			fmt.Fprint(w, sb.String())
		case "MKCOL":
			if _, ok := f.entries[clean]; ok {
				w.WriteHeader(405)
				return
			}
			parent := fakeParent(clean)
			if f.virtualRoot && parent == "/" {
				w.WriteHeader(405)
				return
			}
			if parent != "" {
				if pe, ok := f.entries[parent]; !ok || !pe.isDir {
					w.WriteHeader(http.StatusConflict)
					return
				}
			}
			f.nextEtag++
			f.entries[clean] = fakeEntry{isDir: true, etag: fmt.Sprintf("\"d%d\"", f.nextEtag)}
			w.WriteHeader(201)
		case "GET":
			e, ok := f.entries[clean]
			if !ok || e.isDir {
				w.WriteHeader(404)
				return
			}
			w.Header().Set("ETag", e.etag)
			w.Write(e.data)
		case "DELETE":
			if clean == "/" {
				w.WriteHeader(405)
				return
			}
			if _, ok := f.entries[clean]; !ok {
				w.WriteHeader(404)
				return
			}
			for k := range f.entries {
				if k == clean || strings.HasPrefix(k, clean+"/") {
					delete(f.entries, k)
				}
			}
			w.WriteHeader(204)
		case "PUT":
			f.putCount++
			if f.denyPut || (f.virtualRoot && fakeParent(clean) == "/") {
				w.WriteHeader(405)
				return
			}
			if f.injectConflicts > 0 {
				f.injectConflicts--
				f.nextEtag++
				f.entries[clean] = fakeEntry{isDir: false, data: []byte(f.conflictAtOnce), etag: fmt.Sprintf("\"c%d\"", f.nextEtag)}
			}
			ifMatch := r.Header.Get("If-Match")
			cur, exists := f.entries[clean]
			if ifMatch != "" && (!exists || cur.etag != ifMatch) {
				w.WriteHeader(http.StatusPreconditionFailed)
				return
			}
			b, _ := io.ReadAll(r.Body)
			f.nextEtag++
			et := fmt.Sprintf("\"e%d\"", f.nextEtag)
			f.entries[clean] = fakeEntry{isDir: false, data: b, etag: et}
			w.Header().Set("ETag", et)
			w.WriteHeader(201)
		default:
			w.WriteHeader(405)
		}
	})
}

func setupSyncTestEnv(t *testing.T, ts *httptest.Server) string {
	t.Helper()
	tmp := t.TempDir()
	t.Setenv("MUSICFLOW_LIBRARY", filepath.Join(tmp, "library.json"))
	t.Setenv("MUSICFLOW_BACKUP_DIR", filepath.Join(tmp, "backups"))
	oldClient := syncHTTPClientForTest
	oldInterval := davMinInterval
	syncHTTPClientForTest = ts.Client()
	davMinInterval = 0
	t.Cleanup(func() {
		syncHTTPClientForTest = oldClient
		davMinInterval = oldInterval
	})
	return tmp
}

func TestSyncLoginConfigPermissionsAndEndToEnd(t *testing.T) {
	fake := newFakeWebDAV("alice", "s3cret-pw")
	ts := httptest.NewServer(fake.handler())
	defer ts.Close()
	tmp := setupSyncTestEnv(t, ts)

	// Wrong password must fail and must not persist.
	bad := LoginSync("alice", "wrong-pw", ts.URL, "MusicFlow")
	if bad["ok"] == true {
		t.Fatal("login with wrong password succeeded")
	}
	if _, err := os.Stat(syncConfigPath()); err == nil {
		if b, _ := os.ReadFile(syncConfigPath()); strings.Contains(string(b), "wrong-pw") {
			t.Fatal("wrong password was persisted")
		}
	}

	// Pre-save the NAS address once (settings-side), so the login dialog only
	// ever needs to send username and password.
	pre := SaveSyncConfig([]byte(`{"url":"` + ts.URL + `"}`))
	if pre["ok"] != true {
		t.Fatalf("pre-save url failed: %v", pre["error"])
	}
	// Login dialog sends only username and password (no URL).
	ok := LoginSync("alice", "s3cret-pw", "", "")
	if ok["ok"] != true {
		t.Fatalf("login failed: %v", ok["error"])
	}
	cfgRaw, err := os.ReadFile(syncConfigPath())
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(cfgRaw), "s3cret-pw") {
		t.Fatal("saved config should hold password locally")
	}
	info, _ := os.Stat(syncConfigPath())
	if runtime.GOOS != "windows" && info.Mode().Perm() != 0o600 {
		t.Fatalf("config perm = %o, want 600", info.Mode().Perm())
	}

	// HTTP GET /sync/config must never leak password.
	mux := http.NewServeMux()
	registerSyncRoutes(mux)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/sync/config", nil))
	if strings.Contains(rec.Body.String(), "s3cret-pw") {
		t.Fatal("/sync/config leaked password")
	}

	// Build local library with history/taste that must not be synced away.
	p := CreatePlaylist("我的歌单")
	sLocal := testSong("netease", "10", "本地歌", "歌手甲", 200)
	AddToPlaylist(p.ID, sLocal)
	ToggleLike(sLocal)
	RecordPlay(sLocal)

	res := RunSyncNow()
	if res["ok"] != true {
		t.Fatalf("first sync failed: %v", res["error"])
	}
	fake.mu.Lock()
	remoteData, hasRemote := fake.entries["/MusicFlow/"+syncFileName]
	putsAfterFirst := fake.putCount
	fake.mu.Unlock()
	if !hasRemote || !strings.Contains(string(remoteData.data), "我的歌单") {
		t.Fatal("remote sync file was not uploaded with playlist")
	}

	// No-op sync should not PUT again.
	res2 := RunSyncNow()
	if res2["ok"] != true || res2["uploaded"] != false {
		t.Fatalf("no-op sync should skip upload: %v", res2)
	}
	fake.mu.Lock()
	putsAfterSecond := fake.putCount
	fake.mu.Unlock()
	if putsAfterSecond != putsAfterFirst {
		t.Fatalf("no-op sync performed extra PUTs: %d -> %d", putsAfterFirst, putsAfterSecond)
	}

	// Simulate another device adding a different-source version of sLocal plus a new playlist remotely.
	otherPayload := SyncFile{
		Version:   syncFileVersion,
		UpdatedAt: time.Now().UnixMilli(),
		Playlists: []UserPlaylist{
			{ID: "pl-remote-1", Name: "电脑歌单", CreatedAt: 100, UpdatedAt: 100, Tracks: []PlaylistTrack{
				{Song: testSong("qq", "888", "本地歌", "歌手甲", 201), AddedAt: 1700000000000},
			}},
		},
		Liked: []PlaylistTrack{},
	}
	b, _ := json.Marshal(otherPayload)
	fake.mu.Lock()
	fake.nextEtag++
	fake.entries["/MusicFlow/"+syncFileName] = fakeEntry{isDir: false, data: b, etag: fmt.Sprintf("\"ext%d\"", fake.nextEtag)}
	fake.mu.Unlock()

	res3 := RunSyncNow()
	if res3["ok"] != true {
		t.Fatalf("merge sync failed: %v", res3["error"])
	}
	libAfter := loadLibrary()
	if len(libAfter.Playlists) != 2 {
		t.Fatalf("expected 2 merged playlists, got %d", len(libAfter.Playlists))
	}
	// Cross-source dedup: local playlist had netease 本地歌, remote brought qq 本地歌 — merged separately or grouped without loss.
	if len(libAfter.Recent) != 1 || libAfter.Recent[0].Song.ID != sLocal.ID {
		t.Fatalf("sync modified Recent history: %+v", libAfter.Recent)
	}
	// A backup must have been written before local merge changed library.
	backups, _ := filepath.Glob(filepath.Join(tmp, "backups", "musicflow-backup-*.json"))
	if len(backups) == 0 {
		t.Fatal("expected automatic backup before applying remote changes")
	}

	// Logout clears credentials and keeps folder/url.
	lo := LogoutSync()
	if lo["loggedIn"] != false {
		t.Fatal("logout did not clear loggedIn")
	}
	cfgAfter, _ := os.ReadFile(syncConfigPath())
	if strings.Contains(string(cfgAfter), "s3cret-pw") {
		t.Fatal("logout did not remove password from disk")
	}
	if r := RunSyncNow(); r["ok"] == true {
		t.Fatal("sync after logout should fail")
	}
}

func TestSyncETagConflictRetriesAndConverges(t *testing.T) {
	fake := newFakeWebDAV("bob", "pw123")
	ts := httptest.NewServer(fake.handler())
	defer ts.Close()
	setupSyncTestEnv(t, ts)

	if r := LoginSync("bob", "pw123", ts.URL, ""); r["ok"] != true {
		t.Fatalf("login failed: %v", r["error"])
	}
	p := CreatePlaylist("本地")
	s1 := testSong("netease", "1", "甲", "A", 200)
	AddToPlaylist(p.ID, s1)
	if r := RunSyncNow(); r["ok"] != true {
		t.Fatalf("initial sync failed: %v", r["error"])
	}

	// Next RunSyncNow's first PUT will hit a simulated concurrent writer.
	p2 := CreatePlaylist("第二")
	s2 := testSong("netease", "2", "乙", "B", 210)
	AddToPlaylist(p2.ID, s2)

	concurrentRemote := SyncFile{
		Version: syncFileVersion,
		Playlists: []UserPlaylist{
			{ID: "pl-other", Name: "并发新增", CreatedAt: 10, UpdatedAt: 10, Tracks: []PlaylistTrack{
				{Song: testSong("qq", "3", "丙", "C", 220), AddedAt: 10},
			}},
		},
	}
	craw, _ := json.Marshal(concurrentRemote)
	fake.mu.Lock()
	fake.injectConflicts = 1
	fake.conflictAtOnce = string(craw)
	fake.mu.Unlock()

	res := RunSyncNow()
	if res["ok"] != true {
		t.Fatalf("sync with ETag conflict did not converge: %v", res["error"])
	}
	lib := loadLibrary()
	names := map[string]bool{}
	for _, pl := range lib.Playlists {
		names[pl.Name] = true
	}
	for _, want := range []string{"本地", "第二", "并发新增"} {
		if !names[want] {
			t.Fatalf("missing playlist %q after conflict merge: %v", want, names)
		}
	}
}

func TestDigestAuthAndGatewayErrorClassification(t *testing.T) {
	fake := newFakeWebDAV("duser", "dpass")
	fake.digestOnly = true
	ts := httptest.NewServer(fake.handler())
	defer ts.Close()
	setupSyncTestEnv(t, ts)

	res := LoginSync("duser", "dpass", ts.URL, "子目录/歌单")
	if res["ok"] != true {
		t.Fatalf("digest login failed: %v", res["error"])
	}
	r := RunSyncNow()
	if r["ok"] != true {
		t.Fatalf("digest sync failed: %v", r["error"])
	}

	gw := classifyDAVStatus(403, []byte(`<html><head><title>FN Connect 访问提示</title></head><body><p class="text">FN Connect 暂无权限访问该服务</p></body></html>`), "connect")
	var de *davError
	if !errors.As(gw, &de) || de.code != "gateway" || !strings.Contains(de.msg, "允许通过 FN Connect 远程访问 WebDAV 服务") {
		t.Fatalf("unexpected gateway classification: %v", gw)
	}
	gw2 := classifyDAVStatus(404, []byte("404 page not found\n"), "connect")
	if !errors.As(gw2, &de) || de.code != "gateway" {
		t.Fatalf("plain router 404 should classify as gateway: %v", gw2)
	}

	// 207 multistatus carrying only a 404 propstat also means "missing folder".
	p207 := parsePropfindResponse([]byte(`<?xml version="1.0"?><d:multistatus xmlns:d="DAV:"><d:response><d:propstat><d:prop/><d:status>HTTP/1.1 404 Not Found</d:status></d:propstat></d:response></d:multistatus>`))
	if p207.Found {
		t.Fatal("404 propstat must not be treated as found")
	}

	// Nested parent creation via 409 MKCOL fallback (base URL includes sub path).
	u1, uerr := syncFolderURL(ts.URL+"/webdav", "音乐同步/手机")
	if uerr != nil {
		t.Fatal(uerr)
	}
	if err := ensureSyncFolder(u1, "duser", "dpass"); err != nil {
		t.Fatalf("nested ensureSyncFolder failed: %v", err)
	}
}

func TestSyncVirtualRoot405AndWriteProbe(t *testing.T) {
	t.Run("virtual root without shares fails honestly without saving", func(t *testing.T) {
		fake := newFakeWebDAV("yinyue", "pw-ok")
		fake.virtualRoot = true
		ts := httptest.NewServer(fake.handler())
		defer ts.Close()
		setupSyncTestEnv(t, ts)

		res := LoginSync("yinyue", "pw-ok", ts.URL, "")
		if res["ok"] == true {
			t.Fatalf("login must not succeed when root MKCOL 405 and no shares exist: %v", res)
		}
		msg, _ := res["error"].(string)
		if !strings.Contains(msg, "可见文件夹范围") || !strings.Contains(msg, "读写权限") {
			t.Fatalf("expected actionable WebDAV share scope message, got %q", msg)
		}
		if strings.Contains(msg, "飞牛") || strings.Contains(msg, ts.URL) {
			t.Fatalf("login error must not expose brand name or server address: %q", msg)
		}
		if _, err := os.Stat(syncConfigPath()); err == nil {
			if b, _ := os.ReadFile(syncConfigPath()); strings.Contains(string(b), "pw-ok") {
				t.Fatal("failed login persisted password")
			}
		}
		fake.mu.Lock()
		_, created := fake.entries["/MusicFlow"]
		fake.mu.Unlock()
		if created {
			t.Fatal("/MusicFlow must not exist remotely when MKCOL was rejected")
		}
	})

	t.Run("mkcol 405 verifies real existence", func(t *testing.T) {
		fake := newFakeWebDAV("u", "p")
		fake.virtualRoot = true
		fake.entries["/existing"] = fakeEntry{isDir: true, etag: "\"d9\""}
		ts := httptest.NewServer(fake.handler())
		defer ts.Close()
		setupSyncTestEnv(t, ts)

		if err := mkcol(ts.URL+"/existing", "u", "p"); err != nil {
			t.Fatalf("MKCOL 405 on existing collection should succeed: %v", err)
		}
		if err := mkcol(ts.URL+"/missing", "u", "p"); err == nil {
			t.Fatal("MKCOL 405 on non-existent folder must fail")
		}
	})

	t.Run("falls back to preferred child share and syncs", func(t *testing.T) {
		fake := newFakeWebDAV("alice", "pw1")
		fake.virtualRoot = true
		// Pre-provisioned visible shares; "alice" matches username and must beat "0-share".
		fake.entries["/0-share"] = fakeEntry{isDir: true, etag: "\"d1\""}
		fake.entries["/alice"] = fakeEntry{isDir: true, etag: "\"d2\""}
		fake.entries["/音乐库"] = fakeEntry{isDir: true, etag: "\"d3\""}
		ts := httptest.NewServer(fake.handler())
		defer ts.Close()
		setupSyncTestEnv(t, ts)

		res := LoginSync("alice", "pw1", ts.URL, "")
		if res["ok"] != true {
			t.Fatalf("fallback login failed: %v", res["error"])
		}
		if got := res["folder"]; got != "alice/MusicFlow" {
			t.Fatalf("expected folder alice/MusicFlow, got %v", got)
		}
		fake.mu.Lock()
		_, probeLeft := fake.entries["/alice/MusicFlow/musicflow-probe.tmp"]
		fake.mu.Unlock()
		if probeLeft {
			t.Fatal("probe temp file was not cleaned up")
		}

		p := CreatePlaylist("跨端歌单")
		AddToPlaylist(p.ID, testSong("netease", "11", "歌", "手", 200))
		if r := RunSyncNow(); r["ok"] != true {
			t.Fatalf("sync after fallback login failed: %v", r["error"])
		}
		fake.mu.Lock()
		_, hasSync := fake.entries["/alice/MusicFlow/"+syncFileName]
		fake.mu.Unlock()
		if !hasSync {
			t.Fatal("remote sync file missing under resolved child share")
		}
	})

	t.Run("non-ASCII share fallback escapes URL properly", func(t *testing.T) {
		// SabreDAV-style uppercase tags and percent-encoded hrefs.
		sabreXML := `<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">` +
			`<D:response><D:href>/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>` +
			`<D:response><D:href>/%E9%9F%B3%E4%B9%90%E5%BA%93/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>` +
			`<D:response><D:href>/note.txt</D:href><D:propstat><D:prop><D:resourcetype/></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>` +
			`</D:multistatus>`
		sabre := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method == "PROPFIND" {
				w.WriteHeader(207)
				_, _ = w.Write([]byte(sabreXML))
				return
			}
			w.WriteHeader(404)
		}))
		defer sabre.Close()
		oldClient := syncHTTPClientForTest
		oldInterval := davMinInterval
		syncHTTPClientForTest = sabre.Client()
		davMinInterval = 0
		defer func() {
			syncHTTPClientForTest = oldClient
			davMinInterval = oldInterval
		}()
		kids, lerr := listChildCollections(sabre.URL, "bob", "pw2")
		if lerr != nil || !reflect.DeepEqual(kids, []string{"音乐库"}) {
			t.Fatalf("listChildCollections got %v, err %v", kids, lerr)
		}
		if u, uerr := syncFolderURL("https://example.test:443", "音乐库/MusicFlow"); uerr != nil || u != "https://example.test:443/%E9%9F%B3%E4%B9%90%E5%BA%93/MusicFlow" {
			t.Fatalf("syncFolderURL escaped incorrectly: %q err=%v", u, uerr)
		}

		fake := newFakeWebDAV("bob", "pw2")
		fake.virtualRoot = true
		fake.entries["/音乐库"] = fakeEntry{isDir: true, etag: "\"d3\""}
		ts := httptest.NewServer(fake.handler())
		defer ts.Close()
		setupSyncTestEnv(t, ts)

		res := LoginSync("bob", "pw2", ts.URL, "")
		if res["ok"] != true || res["folder"] != "音乐库/MusicFlow" {
			t.Fatalf("expected fallback into 音乐库/MusicFlow, got %v", res)
		}
		if r := RunSyncNow(); r["ok"] != true {
			t.Fatalf("sync into non-ASCII share failed: %v", r["error"])
		}
	})

	t.Run("write-denied folder cannot pass login probe", func(t *testing.T) {
		fake := newFakeWebDAV("carol", "pw3")
		fake.denyPut = true
		ts := httptest.NewServer(fake.handler())
		defer ts.Close()
		setupSyncTestEnv(t, ts)

		res := LoginSync("carol", "pw3", ts.URL, "MusicFlow")
		if res["ok"] == true {
			t.Fatal("login succeeded even though PUT was denied")
		}
		if _, err := os.Stat(syncConfigPath()); err == nil {
			if b, _ := os.ReadFile(syncConfigPath()); strings.Contains(string(b), "pw3") {
				t.Fatal("write-denied login persisted password")
			}
		}
	})
}

func TestSyncSerialRequests(t *testing.T) {
	fake := newFakeWebDAV("u", "p")
	ts := httptest.NewServer(fake.handler())
	defer ts.Close()
	setupSyncTestEnv(t, ts)

	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			_, _, _, err := davDo("PROPFIND", ts.URL+"/", []byte(propfindBody), map[string]string{"Depth": "0"}, "u", "p")
			if err != nil {
				t.Errorf("davDo error: %v", err)
			}
		}(i)
	}
	wg.Wait()
	if got := atomic.LoadInt32(&fake.maxInFlight); got != 1 {
		t.Fatalf("expected strictly serial WebDAV requests, max concurrent = %d", got)
	}
}

func TestLocalLibraryTrackIdentityMatchesSyncGrouping(t *testing.T) {
	tmp := t.TempDir()
	t.Setenv("MUSICFLOW_LIBRARY", filepath.Join(tmp, "library.json"))

	// Saved before Owner existed: Source is alphabetical so kuwo comes first,
	// even though the id belongs to migu.
	legacy := Song{ID: "600929|E|SQ", Name: "信仰", Artist: "张信哲", Source: "kuwo,migu", Duration: 252}
	fresh := Song{ID: "600929|E|SQ", Name: "信仰", Artist: "张信哲", Source: "migu,kuwo", Owner: "migu", Duration: 252}
	if legacy.key() == fresh.key() {
		t.Fatal("test fixture should have different legacy platform keys")
	}

	p := CreatePlaylist("我的歌单")
	AddToPlaylist(p.ID, legacy)
	AddToPlaylist(p.ID, fresh)
	lib := loadLibrary()
	if len(lib.Playlists[0].Tracks) != 1 {
		t.Fatalf("same song from two source keys duplicated locally: got %d tracks", len(lib.Playlists[0].Tracks))
	}

	if !ToggleLike(legacy) {
		t.Fatal("first like should return true")
	}
	if !IsLiked(fresh) {
		t.Fatal("liked song must report liked from a differently sourced row")
	}
	if ToggleLike(fresh) {
		t.Fatal("toggling from another source should unlike, not add a second like")
	}
	if IsLiked(legacy) || len(loadLibrary().Liked) != 0 {
		t.Fatal("unlike left liked rows behind")
	}

	// Editions with different normalized titles must stay separate, while
	// multi-artist separators normalize to the same first artist.
	dj := Song{ID: "d1", Name: "不谓侠 (DJ版)", Artist: "小阿七、DJ Wave", Source: "kugou", Duration: 382}
	orig := Song{ID: "o1", Name: "不谓侠", Artist: "小阿七", Source: "qq", Owner: "qq", Duration: 230}
	AddToPlaylist(p.ID, dj)
	AddToPlaylist(p.ID, orig)
	lib = loadLibrary()
	if len(lib.Playlists[0].Tracks) != 3 {
		t.Fatalf("distinct editions were wrongly merged: got %d", len(lib.Playlists[0].Tracks))
	}
	origAlt := Song{ID: "o2", Name: "不谓侠", Artist: "小阿七 / 其他", Source: "kuwo", Owner: "kuwo", Duration: 230}
	AddToPlaylist(p.ID, origAlt)
	if got := len(loadLibrary().Playlists[0].Tracks); got != 3 {
		t.Fatalf("first-artist separator variants duplicated: got %d tracks, want 3", got)
	}
}

func TestRelikeAndReAddClearTombstonesForNextSync(t *testing.T) {
	tmp := t.TempDir()
	t.Setenv("MUSICFLOW_LIBRARY", filepath.Join(tmp, "library.json"))
	t.Setenv("MUSICFLOW_BACKUP_DIR", filepath.Join(tmp, "backups"))

	p := CreatePlaylist("歌单")
	sA := testSong("netease", "10", "歌", "手", 200)
	sB := testSong("migu", "m10", "歌", "手", 201)
	AddToPlaylist(p.ID, sA)
	ToggleLike(sA)

	// Remove via another platform's representation of the same song.
	if !RemoveFromPlaylist(p.ID, sB) {
		t.Fatal("cross-source RemoveFromPlaylist failed to match")
	}
	if ToggleLike(sB) {
		t.Fatal("cross-source ToggleLike should have unliked")
	}
	if len(loadLibrary().Playlists[0].Tracks) != 0 || len(loadLibrary().Liked) != 0 {
		t.Fatal("entries still present after cross-source removal")
	}

	// Explicitly add back / re-like: local tombstones for the group must clear,
	// otherwise the next sync's merge would delete the fresh like/add again.
	AddToPlaylist(p.ID, sB)
	if !ToggleLike(sB) {
		t.Fatal("re-like failed")
	}
	lib := loadLibrary()
	if lib.SyncRemoved != nil {
		if len(lib.SyncRemoved.Tracks) != 0 || len(lib.SyncRemoved.Liked) != 0 {
			t.Fatalf("re-adding left tombstones behind: %+v", lib.SyncRemoved)
		}
	}
	mp, ml, _, err := applyMergedToLocal(SyncFile{Version: syncFileVersion})
	if err != nil {
		t.Fatal(err)
	}
	if len(mp) != 1 || len(mp[0].Tracks) != 1 {
		t.Fatalf("re-added track was deleted by merge: %+v", mp)
	}
	if len(ml) != 1 {
		t.Fatalf("re-liked song was deleted by merge: %+v", ml)
	}
}

func TestImportLibraryClearsBlockingTombstones(t *testing.T) {
	tmp := t.TempDir()
	t.Setenv("MUSICFLOW_LIBRARY", filepath.Join(tmp, "library.json"))

	p := CreatePlaylist("导入恢复")
	s := testSong("netease", "88", "老歌", "歌手", 210)
	AddToPlaylist(p.ID, s)
	ToggleLike(s)
	RemoveFromPlaylist(p.ID, s)
	ToggleLike(s)

	// Simulate an older backup whose AddedAt predates the removal tombstones.
	raw, _ := json.Marshal(Library{
		Playlists: []UserPlaylist{{
			ID: "old-id", Name: "导入恢复", CreatedAt: 1, UpdatedAt: 1,
			Tracks: []PlaylistTrack{{Song: s, AddedAt: 10}},
		}},
		Liked: []PlaylistTrack{{Song: s, AddedAt: 10}},
	})
	res := ImportLibrary(raw)
	if !res.OK || res.Liked != 1 {
		t.Fatalf("import failed to restore liked/track: %+v", res)
	}
	mp, ml, _, err := applyMergedToLocal(SyncFile{Version: syncFileVersion})
	if err != nil {
		t.Fatal(err)
	}
	if len(mp) != 1 || len(mp[0].Tracks) != 1 || len(ml) != 1 {
		t.Fatalf("stale tombstones wiped out imported items on sync: playlists=%+v liked=%d", mp, len(ml))
	}
}
