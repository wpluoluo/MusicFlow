package musicflow

import (
	"mime"
	"net/http"
	"os"
	"path/filepath"
	"strings"
)

var audioContentTypes = map[string]string{
	".mp3":  "audio/mpeg",
	".flac": "audio/flac",
	".m4a":  "audio/mp4",
	".aac":  "audio/aac",
	".ogg":  "audio/ogg",
	".wav":  "audio/wav",
	".wma":  "audio/x-ms-wma",
	".opus": "audio/opus",
}

func isAudioFileExt(ext string) bool {
	_, ok := audioContentTypes[strings.ToLower(ext)]
	return ok
}

// resolveLocalAudioPath validates that [raw] points to an audio file inside the
// download directory (following symlinks on both sides when they exist).
func resolveLocalAudioPath(raw string) (string, os.FileInfo, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return "", nil, &os.PathError{Op: "open", Path: raw, Err: os.ErrInvalid}
	}
	absDir, err := filepath.Abs(defaultDownloadDir())
	if err != nil {
		return "", nil, err
	}
	if resolved, rerr := filepath.EvalSymlinks(absDir); rerr == nil {
		absDir = resolved
	}
	absPath, err := filepath.Abs(raw)
	if err != nil {
		return "", nil, err
	}
	if resolved, rerr := filepath.EvalSymlinks(absPath); rerr == nil {
		absPath = resolved
	}
	cleanDir := filepath.Clean(absDir)
	cleanPath := filepath.Clean(absPath)
	if !strings.HasPrefix(cleanPath, cleanDir+string(os.PathSeparator)) {
		return "", nil, os.ErrPermission
	}
	if !isAudioFileExt(filepath.Ext(cleanPath)) {
		return "", nil, os.ErrPermission
	}
	f, err := os.Open(cleanPath)
	if err != nil {
		return "", nil, err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || !st.Mode().IsRegular() {
		return "", nil, os.ErrNotExist
	}
	return cleanPath, st, nil
}

// handleLocalStream serves a downloaded audio file over loopback with full
// HTTP Range support so just_audio / media_kit can seek immediately.
func handleLocalStream(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	path, _, err := resolveLocalAudioPath(r.URL.Query().Get("path"))
	if err != nil {
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	f, err := os.Open(path)
	if err != nil {
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	ctype := audioContentTypes[strings.ToLower(filepath.Ext(path))]
	if ctype == "" {
		ctype = mime.TypeByExtension(filepath.Ext(path))
	}
	if ctype == "" {
		ctype = "application/octet-stream"
	}
	w.Header().Set("Content-Type", ctype)
	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("Cache-Control", "private, max-age=3600")
	http.ServeContent(w, r, filepath.Base(path), st.ModTime(), f)
}

// handleLocalLyric reads the sidecar .lrc saved next to a downloaded track.
func handleLocalLyric(w http.ResponseWriter, r *http.Request) {
	path, _, err := resolveLocalAudioPath(r.URL.Query().Get("path"))
	if err != nil {
		writeJSON(w, map[string]any{"ok": false, "lyric": ""})
		return
	}
	ext := filepath.Ext(path)
	lrcPath := strings.TrimSuffix(path, ext) + ".lrc"
	raw, err := os.ReadFile(lrcPath)
	if err != nil {
		writeJSON(w, map[string]any{"ok": true, "lyric": ""})
		return
	}
	writeJSON(w, map[string]any{"ok": true, "lyric": string(raw)})
}

func registerLocalStreamRoutes(mux *http.ServeMux) {
	mux.HandleFunc("/local/stream", handleLocalStream)
	mux.HandleFunc("/local/lyric", handleLocalLyric)
}

func dirSizeBytes(dir string) int64 {
	var total int64
	_ = filepath.Walk(dir, func(_ string, info os.FileInfo, err error) error {
		if err == nil && info != nil && info.Mode().IsRegular() {
			total += info.Size()
		}
		return nil
	})
	return total
}

func engineCacheDir() string {
	return filepath.Join(os.TempDir(), "musicflow-cache")
}

func engineCacheSize() int64 {
	return dirSizeBytes(engineCacheDir())
}

func clearEngineCaches() map[string]any {
	clearLookupCaches()
	freed := engineCacheSize()
	if freed > 0 {
		_ = os.RemoveAll(engineCacheDir())
	}
	return map[string]any{"ok": true, "freedBytes": freed, "bytes": engineCacheSize()}
}
