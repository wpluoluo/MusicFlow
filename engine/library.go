package musicflow

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// ---- persisted library: playlists + liked songs ----

type PlaylistTrack struct {
	Song     Song  `json:"song"`
	AddedAt  int64 `json:"addedAt"`
}

type UserPlaylist struct {
	ID        string          `json:"id"`
	Name      string          `json:"name"`
	Cover     string          `json:"cover"`
	CreatedAt int64           `json:"createdAt"`
	UpdatedAt int64           `json:"updatedAt"`
	Tracks    []PlaylistTrack `json:"tracks"`
}

type Library struct {
	Playlists []UserPlaylist  `json:"playlists"`
	Liked     []PlaylistTrack `json:"liked"`
	Recent    []PlaylistTrack `json:"recent"`
	Taste     TasteProfile    `json:"taste"`
}

var (
	// libMu guards the file itself (used by loadLibrary/saveLibrary).
	libMu sync.Mutex
	// mutateMu serialises whole read-modify-write cycles. Without it two
	// concurrent mutations each read the old snapshot and the second save
	// silently discards the first one's change.
	mutateMu sync.Mutex
	libPath  string
)

func libraryPath() string {
	// Env first, every time: caching it made the value depend on which code ran
	// first, which broke tests that point the library at a temp file.
	if v := strings.TrimSpace(os.Getenv("MUSICFLOW_LIBRARY")); v != "" {
		return v
	}
	if libPath != "" {
		return libPath
	}
	if v := strings.TrimSpace(os.Getenv("MUSICFLOW_LIBRARY")); v != "" {
		libPath = v
		return libPath
	}
	// Prefer the user's home so data survives reinstalls, but fall back to the
	// executable's own directory: os.UserHomeDir can fail in service contexts,
	// and silently writing to a relative path loses every playlist.
	base := ""
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		base = filepath.Join(home, ".musicflow")
	} else if exe, err := os.Executable(); err == nil {
		base = filepath.Join(filepath.Dir(exe), "musicflow-data")
	} else {
		base = "musicflow-data"
	}
	if err := os.MkdirAll(base, 0o755); err != nil {
		// Last resort: current directory, but still an absolute path.
		if abs, aerr := filepath.Abs("musicflow-data"); aerr == nil {
			base = abs
			_ = os.MkdirAll(base, 0o755)
		}
	}
	libPath = filepath.Join(base, "library.json")
	return libPath
}

// loadLibrary reads the library under the file lock.
func loadLibrary() Library {
	libMu.Lock()
	defer libMu.Unlock()
	return loadLibraryLocked()
}

// saveLibrary writes the library under the file lock.
func saveLibrary(lib Library) error {
	libMu.Lock()
	defer libMu.Unlock()
	return saveLibraryLocked(lib)
}

// loadLibraryLocked reads the library. Callers must hold libMu.
// migratePlaylistCovers clears covers that were auto-assigned from songs.
//
// Local playlists have no user-selectable cover, so any stored value was written
// by the old inheritance bug and shows an unrelated album. Clearing it lets the
// client fall back to the vinyl placeholder.
func migratePlaylistCovers(lib *Library) bool {
	changed := false
	for i := range lib.Playlists {
		if lib.Playlists[i].Cover != "" {
			lib.Playlists[i].Cover = ""
			changed = true
		}
	}
	return changed
}

func loadLibraryLocked() Library {
	var lib Library
	raw, err := os.ReadFile(libraryPath())
	if err != nil {
		return Library{Playlists: []UserPlaylist{}, Liked: []PlaylistTrack{}, Recent: []PlaylistTrack{}}
	}
	if err := json.Unmarshal(raw, &lib); err != nil {
		return Library{Playlists: []UserPlaylist{}, Liked: []PlaylistTrack{}, Recent: []PlaylistTrack{}}
	}
	if lib.Playlists == nil {
		lib.Playlists = []UserPlaylist{}
	}
	if lib.Taste.Artists == nil {
		lib.Taste.Artists = map[string]int{}
	}
	if lib.Taste.Sources == nil {
		lib.Taste.Sources = map[string]int{}
	}
	if migratePlaylistCovers(&lib) {
		_ = saveLibraryLocked(lib)
	}
	return lib
}

// saveLibraryLocked writes the library. Callers must hold libMu.
func saveLibraryLocked(lib Library) error {
	raw, err := json.MarshalIndent(lib, "", "  ")
	if err != nil {
		return err
	}
	path := libraryPath()
	// Ensure the parent exists: a missing directory used to make every save
	// fail silently, so playlists vanished on restart.
	if dir := filepath.Dir(path); dir != "" && dir != "." {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			lastSaveErr.Store(err.Error())
			return err
		}
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, raw, 0o644); err != nil {
		lastSaveErr.Store(err.Error())
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		lastSaveErr.Store(err.Error())
		return err
	}
	lastSaveErr.Store("")
	return nil
}

// lastSaveErr records the most recent persistence failure so the API can report
// it instead of pretending the write succeeded.
var lastSaveErr atomic.Value

func CreatePlaylist(name string) UserPlaylist {
	mutateMu.Lock()
	defer mutateMu.Unlock()
	libMu.Lock()
	defer libMu.Unlock()
	lib := loadLibraryLocked()
	now := time.Now().UnixMilli()
	// The id is timestamp plus a counter, and the first matching id is the one
	// every later call edits. Deleting a playlist shrank the counter, so
	// create/delete/create inside one second minted an id another playlist
	// still held and edits went to the wrong one. Skip ids that are taken.
	used := make(map[string]bool, len(lib.Playlists))
	for _, existing := range lib.Playlists {
		used[existing.ID] = true
	}
	prefix := "pl-" + time.Now().Format("20060102150405") + "-"
	id := ""
	for n := len(lib.Playlists) + 1; ; n++ {
		if id = prefix + itoa(n); !used[id] {
			break
		}
	}
	p := UserPlaylist{
		ID:        id,
		Name:      strings.TrimSpace(name),
		CreatedAt: now, UpdatedAt: now,
		Tracks: []PlaylistTrack{},
	}
	if p.Name == "" {
		p.Name = "新建歌单"
	}
	lib.Playlists = append(lib.Playlists, p)
	_ = saveLibraryLocked(lib)
	return p
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var b []byte
	for n > 0 {
		b = append([]byte{byte('0' + n%10)}, b...)
		n /= 10
	}
	return string(b)
}

func RenamePlaylist(id, name string) bool {
	mutateMu.Lock()
	defer mutateMu.Unlock()
	libMu.Lock()
	defer libMu.Unlock()
	lib := loadLibraryLocked()
	for i := range lib.Playlists {
		if lib.Playlists[i].ID == id {
			lib.Playlists[i].Name = strings.TrimSpace(name)
			lib.Playlists[i].UpdatedAt = time.Now().UnixMilli()
			_ = saveLibraryLocked(lib)
			return true
		}
	}
	return false
}

func DeletePlaylist(id string) bool {
	mutateMu.Lock()
	defer mutateMu.Unlock()
	libMu.Lock()
	defer libMu.Unlock()
	lib := loadLibraryLocked()
	out := lib.Playlists[:0]
	found := false
	for _, p := range lib.Playlists {
		if p.ID == id {
			found = true
			continue
		}
		out = append(out, p)
	}
	if !found {
		return false
	}
	lib.Playlists = out
	_ = saveLibraryLocked(lib)
	return true
}

func AddToPlaylist(id string, song Song) bool {
	mutateMu.Lock()
	defer mutateMu.Unlock()
	libMu.Lock()
	defer libMu.Unlock()
	lib := loadLibraryLocked()
	for i := range lib.Playlists {
		if lib.Playlists[i].ID != id {
			continue
		}
		for _, t := range lib.Playlists[i].Tracks {
			if t.Song.key() == song.key() {
				return true // already present
			}
		}
		lib.Playlists[i].Tracks = append(lib.Playlists[i].Tracks, PlaylistTrack{
			Song: song, AddedAt: time.Now().UnixMilli(),
		})
		lib.Playlists[i].UpdatedAt = time.Now().UnixMilli()
		// Deliberately no cover inheritance: a user playlist has no artwork of
		// its own, and copying the first song's cover made it look like that
		// album had been chosen. An empty cover renders as a vinyl record.
		_ = saveLibraryLocked(lib)
		return true
	}
	return false
}

func RemoveFromPlaylist(id string, song Song) bool {
	mutateMu.Lock()
	defer mutateMu.Unlock()
	libMu.Lock()
	defer libMu.Unlock()
	lib := loadLibraryLocked()
	for i := range lib.Playlists {
		if lib.Playlists[i].ID != id {
			continue
		}
		out := lib.Playlists[i].Tracks[:0]
		removed := false
		for _, t := range lib.Playlists[i].Tracks {
			if t.Song.key() == song.key() {
				removed = true
				continue
			}
			out = append(out, t)
		}
		if !removed {
			return false
		}
		lib.Playlists[i].Tracks = out
		lib.Playlists[i].UpdatedAt = time.Now().UnixMilli()
		_ = saveLibraryLocked(lib)
		return true
	}
	return false
}

func ToggleLike(song Song) bool {
	mutateMu.Lock()
	defer mutateMu.Unlock()
	libMu.Lock()
	defer libMu.Unlock()
	lib := loadLibraryLocked()
	for i, t := range lib.Liked {
		if t.Song.key() == song.key() {
			lib.Liked = append(lib.Liked[:i], lib.Liked[i+1:]...)
			_ = saveLibraryLocked(lib)
			return false
		}
	}
	lib.Liked = append([]PlaylistTrack{{Song: song, AddedAt: time.Now().UnixMilli()}}, lib.Liked...)
	_ = saveLibraryLocked(lib)
	return true
}

func IsLiked(song Song) bool {
	lib := loadLibrary()
	for _, t := range lib.Liked {
		if t.Song.key() == song.key() {
			return true
		}
	}
	return false
}

// RecordPlay keeps a bounded most-recent list.
func RecordPlay(song Song) {
	mutateMu.Lock()
	defer mutateMu.Unlock()
	libMu.Lock()
	defer libMu.Unlock()
	lib := loadLibraryLocked()
	out := []PlaylistTrack{{Song: song, AddedAt: time.Now().UnixMilli()}}
	for _, t := range lib.Recent {
		if t.Song.key() == song.key() {
			continue
		}
		out = append(out, t)
		if len(out) >= 100 {
			break
		}
	}
	lib.Recent = out
	// Update the profile in the same critical section instead of calling
	// RecordTaste, which would try to take the locks again and deadlock.
	applyTaste(&lib, song)
	_ = saveLibraryLocked(lib)
}

// key gives a stable identity for a track across the library.
func (s Song) key() string {
	// Owner, not the joined source list: the list is sorted and varies with
	// which platforms answered, so using it made the same track look different
	// between searches and let duplicates into playlists. It also has to match
	// the client's key, which uses owner — /beats and playlist membership are
	// looked up by it from the other side.
	primary := strings.TrimSpace(s.Owner)
	if primary == "" {
		primary = s.Source
		if i := strings.Index(primary, ","); i > 0 {
			primary = primary[:i]
		}
	}
	return primary + "|" + s.ID + "|" + s.Name
}

// LocalTrack describes a file already on disk.
type LocalTrack struct {
	Path     string `json:"path"`
	Filename string `json:"filename"`
	Size     int64  `json:"size"`
	ModTime  int64  `json:"modTime"`
}

func ScanLocal(dir string) []LocalTrack {
	if strings.TrimSpace(dir) == "" {
		dir = defaultDownloadDir()
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return []LocalTrack{}
	}
	out := make([]LocalTrack, 0, len(entries))
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		name := e.Name()
		ext := strings.ToLower(filepath.Ext(name))
		switch ext {
		case ".mp3", ".flac", ".m4a", ".aac", ".ogg", ".wav", ".wma":
		default:
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		out = append(out, LocalTrack{
			Path: filepath.Join(dir, name), Filename: name,
			Size: info.Size(), ModTime: info.ModTime().UnixMilli(),
		})
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].ModTime > out[j].ModTime })
	return out
}

func DeleteLocal(path string) bool {
	dir := defaultDownloadDir()
	// Refuse to delete outside the download directory. The separator matters:
	// a plain prefix test let "/music/downloads-evil/x.mp3" pass for
	// "/music/downloads" and deleted files outside the folder.
	absDir, err1 := filepath.Abs(dir)
	absPath, err2 := filepath.Abs(path)
	if err1 != nil || err2 != nil {
		return false
	}
	if absPath != absDir && !strings.HasPrefix(absPath, absDir+string(os.PathSeparator)) {
		return false
	}
	if err := os.Remove(absPath); err != nil {
		return false
	}
	return true
}
