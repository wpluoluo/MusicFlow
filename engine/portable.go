package musicflow

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"time"
)

// ExportBundle is the portable form of a user's data.
//
// It carries a version so a future format change can be migrated instead of
// silently failing on an old file.
type ExportBundle struct {
	Version  int     `json:"version"`
	Exported int64   `json:"exportedAt"`
	Library  Library `json:"library"`
}

// exportVersion is the newest bundle format the engine understands.
//
// v1: { version, exportedAt, library }
// v2: adds { preferences } written by the client; the engine ignores that block
//
//	and only merges the library, but must not reject the file.
const exportVersion = 2

// ExportLibrary snapshots everything the user owns.
func ExportLibrary() ExportBundle {
	lib := loadLibrary()
	// NAS sync tombstones belong to sync peers, not manual backup files.
	lib.SyncRemoved = nil
	return ExportBundle{
		Version:  exportVersion,
		Exported: time.Now().UnixMilli(),
		Library:  lib,
	}
}

// ExportToFile writes the bundle next to the downloads and returns the path.
func ExportToFile() (string, error) {
	b := ExportLibrary()
	raw, err := json.MarshalIndent(b, "", "  ")
	if err != nil {
		return "", err
	}
	dir := defaultDownloadDir()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	name := fmt.Sprintf("musicflow-backup-%s.json",
		time.Now().Format("20060102-150405"))
	path := filepath.Join(dir, name)
	if err := os.WriteFile(path, raw, 0o644); err != nil {
		return "", err
	}
	return path, nil
}

// ImportResult reports what an import actually changed.
type ImportResult struct {
	OK        bool   `json:"ok"`
	Playlists int    `json:"playlistsAdded"`
	Liked     int    `json:"likedAdded"`
	Recent    int    `json:"recentAdded"`
	Error     string `json:"error,omitempty"`
}

// ImportLibrary merges a bundle into the current library.
//
// Merge, not replace: importing on a second device must not wipe the data it
// already has. Playlists match by name, tracks by their stable key.
func ImportLibrary(raw []byte) ImportResult {
	// Sniff the shape first. Decoding a bare Library into ExportBundle would
	// succeed with every field zero, which previously imported nothing and still
	// reported success.
	var probe map[string]json.RawMessage
	if err := json.Unmarshal(raw, &probe); err != nil {
		return ImportResult{Error: "无法解析备份文件"}
	}

	var incoming Library
	if _, ok := probe["library"]; ok {
		var b ExportBundle
		if err := json.Unmarshal(raw, &b); err != nil {
			return ImportResult{Error: "无法解析备份文件"}
		}
		if b.Version > exportVersion {
			return ImportResult{Error: "备份文件版本过新"}
		}
		incoming = b.Library
	} else {
		if err := json.Unmarshal(raw, &incoming); err != nil {
			return ImportResult{Error: "无法解析备份文件"}
		}
	}

	mutateMu.Lock()
	defer mutateMu.Unlock()
	libMu.Lock()
	defer libMu.Unlock()
	lib := loadLibraryLocked()
	res := ImportResult{OK: true}

	// Playlists: reuse by name, otherwise append with a fresh id.
	for _, src := range incoming.Playlists {
		idx := -1
		for i := range lib.Playlists {
			if lib.Playlists[i].Name == src.Name {
				idx = i
				break
			}
		}
		now := time.Now().UnixMilli()
		if idx < 0 {
			src.ID = fmt.Sprintf("pl-import-%d-%d", now, len(lib.Playlists))
			if src.CreatedAt == 0 {
				src.CreatedAt = now
			}
			if src.UpdatedAt == 0 {
				src.UpdatedAt = now
			}
			seen := map[string]bool{}
			tracks := make([]PlaylistTrack, 0, len(src.Tracks))
			for _, t := range src.Tracks {
				k := trackIdentityKey(t.Song)
				if seen[k] {
					continue
				}
				seen[k] = true
				tracks = append(tracks, t)
			}
			src.Tracks = tracks
			lib.Playlists = append(lib.Playlists, src)
			res.Playlists++
			continue
		}
		// Existing playlist: add only the tracks it does not have, using the
		// same cross-source identity as AddToPlaylist and cloud sync.
		have := map[string]bool{}
		for _, t := range lib.Playlists[idx].Tracks {
			have[trackIdentityKey(t.Song)] = true
		}
		addedAny := false
		for _, t := range src.Tracks {
			k := trackIdentityKey(t.Song)
			if have[k] {
				continue
			}
			have[k] = true
			lib.Playlists[idx].Tracks = append(lib.Playlists[idx].Tracks, t)
			if lib.SyncRemoved != nil {
				lib.SyncRemoved.Tracks = removeTrackTombstonesForSong(lib.SyncRemoved.Tracks, lib.Playlists[idx].ID, t.Song)
			}
			res.Playlists++
			addedAny = true
		}
		if addedAny {
			lib.Playlists[idx].UpdatedAt = now
		}
	}

	// Liked.
	haveLiked := map[string]bool{}
	for _, t := range lib.Liked {
		haveLiked[trackIdentityKey(t.Song)] = true
	}
	for _, t := range incoming.Liked {
		k := trackIdentityKey(t.Song)
		if haveLiked[k] {
			continue
		}
		haveLiked[k] = true
		lib.Liked = append(lib.Liked, t)
		if lib.SyncRemoved != nil {
			lib.SyncRemoved.Liked = removeLikedTombstonesForSong(lib.SyncRemoved.Liked, t.Song)
		}
		res.Liked++
	}

	// Recent, newest first and capped like the normal history.
	haveRecent := map[string]bool{}
	for _, t := range lib.Recent {
		haveRecent[trackIdentityKey(t.Song)] = true
	}
	for _, t := range incoming.Recent {
		if haveRecent[trackIdentityKey(t.Song)] {
			continue
		}
		haveRecent[trackIdentityKey(t.Song)] = true
		lib.Recent = append(lib.Recent, t)
		res.Recent++
		if len(lib.Recent) >= 100 {
			break
		}
	}

	// Taste accumulates so recommendations keep improving on the new device.
	if lib.Taste.Artists == nil {
		lib.Taste.Artists = map[string]int{}
	}
	for a, n := range incoming.Taste.Artists {
		lib.Taste.Artists[a] += n
	}
	if lib.Taste.Sources == nil {
		lib.Taste.Sources = map[string]int{}
	}
	for s, n := range incoming.Taste.Sources {
		lib.Taste.Sources[s] += n
	}
	lib.Taste.Total += incoming.Taste.Total
	lib.Taste.Updated = time.Now().UnixMilli()

	if err := saveLibraryLocked(lib); err != nil {
		return ImportResult{Error: err.Error()}
	}
	return res
}
