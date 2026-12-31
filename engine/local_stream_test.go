package musicflow

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"testing"
)

func TestLocalStreamRangeAndPathSafety(t *testing.T) {
	tmp := t.TempDir()
	dir := filepath.Join(tmp, "downloads")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("MUSICFLOW_DOWNLOAD_DIR", dir)
	payload := bytes.Repeat([]byte("0123456789abcdef"), 256) // 4096 bytes
	audioPath := filepath.Join(dir, "artist - song.mp3")
	if err := os.WriteFile(audioPath, payload, 0o644); err != nil {
		t.Fatal(err)
	}
	outside := filepath.Join(tmp, "secret.mp3")
	_ = os.WriteFile(outside, []byte("secret-bytes"), 0o644)
	nonAudio := filepath.Join(dir, "notes.txt")
	_ = os.WriteFile(nonAudio, []byte("not audio"), 0o644)

	mux := http.NewServeMux()
	registerLocalStreamRoutes(mux)

	// Full GET
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/local/stream?path="+url.QueryEscape(audioPath), nil))
	if rec.Code != 200 || !bytes.Equal(rec.Body.Bytes(), payload) {
		t.Fatalf("full GET failed: code=%d len=%d", rec.Code, rec.Body.Len())
	}
	if ct := rec.Header().Get("Content-Type"); ct != "audio/mpeg" {
		t.Fatalf("unexpected content-type %q", ct)
	}

	// Range GET
	req := httptest.NewRequest(http.MethodGet, "/local/stream?path="+url.QueryEscape(audioPath), nil)
	req.Header.Set("Range", "bytes=10-29")
	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusPartialContent || !bytes.Equal(rec.Body.Bytes(), payload[10:30]) {
		t.Fatalf("range GET failed: code=%d body=%q", rec.Code, rec.Body.Bytes())
	}

	// Traversal outside download dir is rejected.
	for _, bad := range []string{outside, "../secret.mp3", nonAudio, ""} {
		rec = httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/local/stream?path="+url.QueryEscape(bad), nil))
		if rec.Code != http.StatusNotFound {
			t.Fatalf("expected 404 for %q, got %d", bad, rec.Code)
		}
	}
}
