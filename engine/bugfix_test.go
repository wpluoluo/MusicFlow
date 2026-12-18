package musicflow

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

// pruneJobs used to take jobsMu itself, but its only caller already held it:
// every download goroutine deadlocked on the first job, leaving the job stuck
// at "running" forever.
func TestPruneJobsDoesNotDeadlockWhenLockHeld(t *testing.T) {
	done := make(chan struct{})
	go func() {
		jobsMu.Lock()
		defer jobsMu.Unlock()
		pruneJobsLocked()
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("pruneJobsLocked deadlocked while jobsMu was held")
	}
}

// The public wrapper still takes the lock, so callers without it keep working.
func TestPruneJobsLocksWhenCalledStandalone(t *testing.T) {
	done := make(chan struct{})
	go func() {
		pruneJobs()
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("pruneJobs did not return")
	}
}

// A merged row's identity must not depend on which platform answered first:
// the client uses this key to tell whether the track is the one now playing.
func TestMergeOwnerIsStableAcrossCompletionOrder(t *testing.T) {
	a := Song{ID: "N1", Name: "凄美地", Artist: "郭顶", Source: "netease"}
	b := Song{ID: "K1", Name: "凄美地", Artist: "郭顶", Source: "kugou"}

	first := mergeDuplicates([]Song{a, b})[0]
	second := mergeDuplicates([]Song{b, a})[0]

	if first.Owner != second.Owner || first.ID != second.ID {
		t.Errorf("row identity depends on arrival order: %s/%s vs %s/%s",
			first.Owner, first.ID, second.Owner, second.ID)
	}
	if first.Owner != "netease" {
		t.Errorf("expected the higher-priority platform to own the id, got %q", first.Owner)
	}
	// The merged source list still lists every platform that has the track.
	if first.Source != "kugou,netease" {
		t.Errorf("expected both sources to be listed, got %q", first.Source)
	}
}

// The engine and the app must agree on a track's key: /beats and playlist
// membership are looked up by it from the client side.
func TestSongKeyUsesOwnerLikeTheClient(t *testing.T) {
	s := Song{ID: "436346833", Name: "凄美地", Artist: "郭顶",
		Source: "kugou,migu,netease", Owner: "netease"}
	const clientKey = "netease|436346833|凄美地"
	if s.key() != clientKey {
		t.Errorf("engine key %q != client key %q", s.key(), clientKey)
	}

	// Rows saved before Owner existed still resolve to their first source.
	old := Song{ID: "436346833", Name: "凄美地", Artist: "郭顶",
		Source: "netease,kugou"}
	if old.key() != clientKey {
		t.Errorf("legacy row key %q != %q", old.key(), clientKey)
	}
}

// DeleteLocal used a bare prefix test, so a sibling directory whose name starts
// with the download folder's name slipped through and files were removed.
func TestDeleteLocalRejectsSiblingDirectory(t *testing.T) {
	root := t.TempDir()
	dir := filepath.Join(root, "downloads")
	sibling := filepath.Join(root, "downloads-evil")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(sibling, 0o755); err != nil {
		t.Fatal(err)
	}
	victim := filepath.Join(sibling, "keep.mp3")
	if err := os.WriteFile(victim, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Setenv("MUSICFLOW_DOWNLOAD_DIR", dir)

	if DeleteLocal(victim) {
		t.Fatal("DeleteLocal removed a file outside the download directory")
	}
	if _, err := os.Stat(victim); err != nil {
		t.Fatalf("the file should have been left alone: %v", err)
	}
}

// Inside the download directory still works.
func TestDeleteLocalRemovesInsideDownloadDir(t *testing.T) {
	root := t.TempDir()
	dir := filepath.Join(root, "downloads")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(dir, "song.mp3")
	if err := os.WriteFile(file, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Setenv("MUSICFLOW_DOWNLOAD_DIR", dir)

	if !DeleteLocal(file) {
		t.Fatal("DeleteLocal refused a file inside the download directory")
	}
	if _, err := os.Stat(file); err == nil {
		t.Fatal("the file was not removed")
	}
}

// Deleting a playlist and creating another within the same second used to
// mint an id an existing playlist still owned, so every later edit (add,
// rename, delete) landed on whichever row matched first.
func TestCreatePlaylistNeverReusesALiveID(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("MUSICFLOW_LIBRARY", filepath.Join(dir, "library.json"))

	first := CreatePlaylist("第一")
	second := CreatePlaylist("第二")
	if first.ID == second.ID {
		t.Fatalf("two playlists share id %q", first.ID)
	}
	if !DeletePlaylist(first.ID) {
		t.Fatal("delete of the first playlist failed")
	}
	third := CreatePlaylist("第三")
	if third.ID == second.ID {
		t.Fatalf("new playlist reused live id %q", third.ID)
	}
	if !AddToPlaylist(second.ID, Song{ID: "1", Name: "歌", Artist: "人", Source: "netease"}) {
		t.Fatal("add to the surviving playlist failed")
	}
	lib := loadLibrary()
	for _, p := range lib.Playlists {
		if p.ID == second.ID {
			if len(p.Tracks) != 1 {
				t.Errorf("second playlist has %d tracks, want 1", len(p.Tracks))
			}
		}
		if p.ID == third.ID && len(p.Tracks) != 0 {
			t.Errorf("third playlist was modified instead: %d tracks", len(p.Tracks))
		}
	}
}

// Two backups saved in the same second overwrote each other.
func TestSaveBackupKeepsBothFiles(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("MUSICFLOW_BACKUP_DIR", dir)

	p1, err := SaveBackupFile([]byte(`{"a":1}`))
	if err != nil {
		t.Fatal(err)
	}
	p2, err := SaveBackupFile([]byte(`{"a":2}`))
	if err != nil {
		t.Fatal(err)
	}
	if p1 == p2 {
		t.Fatalf("second backup reused path %q", p1)
	}
	raw1, err := ReadBackup(p1)
	if err != nil || string(raw1) != `{"a":1}` {
		t.Fatalf("first backup lost: %q %v", raw1, err)
	}
	raw2, err := ReadBackup(p2)
	if err != nil || string(raw2) != `{"a":2}` {
		t.Fatalf("second backup wrong: %q %v", raw2, err)
	}
}
