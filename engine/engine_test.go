package musicflow

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

// normalizeKey makes the same track from two platforms collide on one key.
func TestNormalizeKey(t *testing.T) {
	cases := [][2]string{
		{"  Hello World  ", "helloworld"},
		{"ABC", "abc"},
		{"", ""},
	}
	for _, c := range cases {
		if got := normalizeKey(c[0]); got != c[1] {
			t.Errorf("normalizeKey(%q) = %q, want %q", c[0], got, c[1])
		}
	}
}

// sortedUnique backs the source badge: each platform listed once, stable order.
func TestSortedUnique(t *testing.T) {
	got := sortedUnique([]string{"qq", "netease", "qq", "", "kugou"})
	want := []string{"kugou", "netease", "qq"}
	if len(got) != len(want) {
		t.Fatalf("got %v, want %v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("got %v, want %v", got, want)
		}
	}
}

// mergeDuplicates keeps one entry per key and unions the sources.
func TestMergeDuplicates(t *testing.T) {
	in := []Song{
		{ID: "1", Name: "Song", Artist: "A", Source: "netease", Duration: 100},
		{ID: "2", Name: "Song", Artist: "A", Source: "qq", Duration: 101},
		{ID: "3", Name: "Other", Artist: "B", Source: "qq"},
	}
	out := mergeDuplicates(in)
	if len(out) != 2 {
		t.Fatalf("expected 2 songs, got %d: %+v", len(out), out)
	}
	var merged *Song
	for i := range out {
		if out[i].Name == "Song" {
			merged = &out[i]
		}
	}
	if merged == nil {
		t.Fatal("merged song missing")
	}
	// Sources are stored comma-joined and sorted, so the client's stable key does
	// not depend on which platform answered first.
	if merged.Source != "netease,qq" {
		t.Errorf("expected sources %q, got %q", "netease,qq", merged.Source)
	}
}

// The cover-inheritance bug wrote a song cover onto the playlist.
func TestMigratePlaylistCovers(t *testing.T) {
	lib := Library{Playlists: []UserPlaylist{
		{ID: "a", Name: "A", Cover: "http://img/album.jpg"},
		{ID: "b", Name: "B", Cover: ""},
	}}
	if !migratePlaylistCovers(&lib) {
		t.Fatal("expected a change")
	}
	for _, p := range lib.Playlists {
		if p.Cover != "" {
			t.Errorf("playlist %s still carries cover %q", p.Name, p.Cover)
		}
	}
	if migratePlaylistCovers(&lib) {
		t.Error("second migration reported a change")
	}
}

const sampleSong = `{"id":"1","name":"Song","artist":"A","album":"","duration":100,"source":"netease","cover":"","bitrate":0,"isVip":false}`

// Import accepts a full bundle and a bare library.
func TestImportLibraryAcceptsBothShapes(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("MUSICFLOW_LIBRARY", filepath.Join(dir, "library.json"))

	bare := `{"playlists":[{"id":"p1","name":"Bare","cover":"","tracks":[` + sampleSong + `]}],"liked":[],"recent":[],"taste":{}}`
	res := ImportLibrary([]byte(bare))
	if !res.OK || res.Playlists != 1 {
		t.Fatalf("bare import failed: %+v", res)
	}

	bundle := `{"version":2,"exportedAt":1,"library":{"playlists":[{"id":"p2","name":"Bundle","cover":"","tracks":[` + sampleSong + `]}],"liked":[],"recent":[],"taste":{}},"preferences":{"theme":"midnight"}}`
	res = ImportLibrary([]byte(bundle))
	if !res.OK || res.Playlists != 1 {
		t.Fatalf("bundle import failed: %+v", res)
	}
}

// Importing twice must not duplicate anything.
func TestImportLibraryIsIdempotent(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("MUSICFLOW_LIBRARY", filepath.Join(dir, "library.json"))
	song := Song{ID: "1", Name: "S", Artist: "A", Source: "netease"}
	body, _ := json.Marshal(map[string]any{
		"version": 2,
		"library": Library{
			Playlists: []UserPlaylist{{ID: "p", Name: "P", Tracks: []PlaylistTrack{{Song: song}}}},
			Liked:     []PlaylistTrack{{Song: song}},
		},
	})
	first := ImportLibrary(body)
	second := ImportLibrary(body)
	if first.Playlists == 0 && first.Liked == 0 {
		t.Fatalf("first import added nothing: %+v", first)
	}
	if second.Playlists != 0 || second.Liked != 0 || second.Recent != 0 {
		t.Errorf("second import added duplicates: %+v", second)
	}
}

// A future format must be refused rather than half-applied.
func TestImportRejectsNewerVersion(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("MUSICFLOW_LIBRARY", filepath.Join(dir, "library.json"))
	if res := ImportLibrary([]byte(`{"version":999,"library":{}}`)); res.OK {
		t.Error("expected a version rejection")
	}
}

// The backup reader is reachable over HTTP, so paths outside the folder must fail.
func TestReadBackupRejectsTraversal(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("MUSICFLOW_BACKUP_DIR", dir)
	outside := filepath.Join(dir, "..", "secret.txt")
	_ = os.WriteFile(outside, []byte("secret"), 0o644)
	if _, err := ReadBackup(outside); err == nil {
		t.Error("traversal outside the backup folder was allowed")
	}
	inside := filepath.Join(dir, "musicflow-backup-x.json")
	_ = os.WriteFile(inside, []byte("{}"), 0o644)
	if _, err := ReadBackup(inside); err != nil {
		t.Errorf("legitimate backup refused: %v", err)
	}
}

// /cover proxies remote images, so private ranges must be blocked (SSRF).
func TestIsPrivateHost(t *testing.T) {
	for _, h := range []string{"127.0.0.1", "localhost", "10.0.0.5", "192.168.1.1", "169.254.1.1", "::1"} {
		if !isPrivateHost(h) {
			t.Errorf("%s should be treated as private", h)
		}
	}
	for _, h := range []string{"music.163.com", "8.8.8.8", "1.1.1.1"} {
		if isPrivateHost(h) {
			t.Errorf("%s should be reachable", h)
		}
	}
}