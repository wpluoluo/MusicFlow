package musicflow

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
)

// syncHistoryEntry is one finished sync run's summary. It never stores account
// credentials or cookies.
type syncHistoryEntry struct {
	At             int64  `json:"at"`
	Ok             bool   `json:"ok"`
	Message        string `json:"message"`
	Error          string `json:"error,omitempty"`
	Uploaded       bool   `json:"uploaded"`
	AddedPlaylists int    `json:"addedPlaylists"`
	AddedLiked     int    `json:"addedLiked"`
	AddedTracks    int    `json:"addedTracks"`
	UploadedLiked  int    `json:"uploadedLiked"`
	UploadedTracks int    `json:"uploadedTracks"`
	DurationMs     int64  `json:"durationMs"`
	Manual         bool   `json:"manual"`
}

const syncHistoryKeep = 20

var syncHistoryMu sync.Mutex

func syncHistoryPath() string {
	return filepath.Join(filepath.Dir(libraryPath()), "sync-history.json")
}

func loadSyncHistory(limit int) []syncHistoryEntry {
	syncHistoryMu.Lock()
	defer syncHistoryMu.Unlock()
	return loadSyncHistoryLocked(limit)
}

func loadSyncHistoryLocked(limit int) []syncHistoryEntry {
	out := []syncHistoryEntry{}
	raw, err := os.ReadFile(syncHistoryPath())
	if err != nil || len(raw) == 0 {
		return out
	}
	if json.Unmarshal(raw, &out) != nil || out == nil {
		return []syncHistoryEntry{}
	}
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	return out
}

func appendSyncHistory(entry syncHistoryEntry) {
	syncHistoryMu.Lock()
	defer syncHistoryMu.Unlock()
	items := loadSyncHistoryLocked(0)
	items = append([]syncHistoryEntry{entry}, items...)
	if len(items) > syncHistoryKeep {
		items = items[:syncHistoryKeep]
	}
	raw, err := json.MarshalIndent(items, "", "  ")
	if err != nil {
		return
	}
	path := syncHistoryPath()
	if dir := filepath.Dir(path); dir != "" && dir != "." {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return
		}
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, raw, 0o600); err != nil {
		return
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
	}
}
