package musicflow

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
)

// DownloadRequest asks the engine to save one track to disk.
type DownloadRequest struct {
	Song    Song   `json:"song"`
	Dir     string `json:"dir"`
	Embed   bool   `json:"embed"`
	Quality string `json:"quality"`
}

type DownloadResult struct {
	OK       bool   `json:"ok"`
	Path     string `json:"path"`
	Filename string `json:"filename"`
	Bytes    int64  `json:"bytes"`
	Skipped  bool   `json:"skipped"`
	Error    string `json:"error,omitempty"`
}

// job state so the UI can poll progress instead of blocking on one long call.
type DownloadJob struct {
	ID       string `json:"id"`
	Song     Song   `json:"song"`
	State    string `json:"state"` // queued | running | done | error
	Bytes    int64  `json:"bytes"`
	Total    int64  `json:"total"`
	Path     string `json:"path"`
	Error    string `json:"error,omitempty"`
	Started  int64  `json:"startedAt"`
	Finished int64  `json:"finishedAt"`
}

var (
	jobsMu sync.Mutex
	jobs   = map[string]*DownloadJob{}
	jobSeq int
)

var unsafeFilename = regexp.MustCompile(`[\\/:*?"<>|\x00-\x1f]`)

func sanitizeFilename(s string) string {
	s = unsafeFilename.ReplaceAllString(s, "_")
	s = strings.TrimSpace(s)
	// Truncate by runes, not bytes: cutting a UTF-8 sequence in half produces
	// mojibake in file names.
	if r := []rune(s); len(r) > 120 {
		s = string(r[:120])
	}
	if s == "" {
		s = "unknown"
	}
	return s
}

// extFromURL guesses a file extension from the URL path.
func extFromURL(u string) string {
	base := u
	if i := strings.IndexAny(base, "?#"); i >= 0 {
		base = base[:i]
	}
	ext := strings.ToLower(filepath.Ext(base))
	switch ext {
	case ".mp3", ".flac", ".m4a", ".aac", ".ogg", ".wav", ".wma":
		return ext
	}
	return ".mp3"
}

func userAgentFor(source string) string {
	if source == "migu" {
		return "Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15"
	}
	return "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0 Safari/537.36"
}

func refererFor(source string) string {
	switch source {
	case "netease":
		return "https://music.163.com/"
	case "qq":
		return "http://y.qq.com"
	case "migu":
		return "https://music.migu.cn/"
	case "bilibili":
		return "https://www.bilibili.com/"
	}
	return ""
}

// Download resolves the track to a direct URL and streams it to Dir.
func Download(req DownloadRequest) DownloadResult {
	song := req.Song
	if strings.TrimSpace(song.Name) == "" {
		return DownloadResult{Error: "missing song name"}
	}
	dir := strings.TrimSpace(req.Dir)
	if dir == "" {
		dir = defaultDownloadDir()
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return DownloadResult{Error: "创建目录失败: " + err.Error()}
	}

	resolved, err := Resolve(song)
	if err != nil {
		return DownloadResult{Error: "无法解析音频: " + err.Error()}
	}

	ext := strings.TrimSpace(resolved.Ext)
	if ext == "" {
		ext = extFromURL(resolved.URL)
	}
	if ext != "" && !strings.HasPrefix(ext, ".") {
		ext = "." + ext
	}
	filename := sanitizeFilename(song.Artist + " - " + song.Name) + ext
	full := filepath.Join(dir, filename)

	// Already there and non-trivial: treat as done.
	if st, statErr := os.Stat(full); statErr == nil && st.Size() > 1024 {
		return DownloadResult{OK: true, Path: full, Filename: filename, Bytes: st.Size(), Skipped: true}
	}

	httpReq, err := http.NewRequest("GET", resolved.URL, nil)
	if err != nil {
		return DownloadResult{Error: err.Error()}
	}
	httpReq.Header.Set("User-Agent", userAgentFor(resolved.Source))
	if ref := refererFor(resolved.Source); ref != "" {
		httpReq.Header.Set("Referer", ref)
	}

	client := newHTTPClient(10 * time.Minute)
	resp, err := client.Do(httpReq)
	if err != nil {
		return DownloadResult{Error: "下载失败: " + err.Error()}
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 && resp.StatusCode != 206 {
		return DownloadResult{Error: fmt.Sprintf("源返回 HTTP %d", resp.StatusCode)}
	}

	tmp := full + ".part"
	f, err := os.Create(tmp)
	if err != nil {
		return DownloadResult{Error: err.Error()}
	}
	n, copyErr := io.Copy(f, resp.Body)
	closeErr := f.Close()
	if copyErr != nil {
		os.Remove(tmp)
		return DownloadResult{Error: "写入失败: " + copyErr.Error()}
	}
	if closeErr != nil {
		os.Remove(tmp)
		return DownloadResult{Error: "写入失败: " + closeErr.Error()}
	}
	if n < 1024 {
		os.Remove(tmp)
		return DownloadResult{Error: "音频数据异常（过小）"}
	}
	if err := os.Rename(tmp, full); err != nil {
		os.Remove(tmp)
		return DownloadResult{Error: err.Error()}
	}

	// Write the lyric next to the audio only when the caller asked for it; the
	// Embed flag used to be accepted and silently ignored.
	if req.Embed && strings.TrimSpace(resolved.Lyric) != "" {
		lrc := strings.TrimSuffix(full, filepath.Ext(full)) + ".lrc"
		_ = os.WriteFile(lrc, []byte(resolved.Lyric), 0o644)
	}

	return DownloadResult{OK: true, Path: full, Filename: filename, Bytes: n}
}

func defaultDownloadDir() string {
	if v := os.Getenv("MUSICFLOW_DOWNLOAD_DIR"); strings.TrimSpace(v) != "" {
		return v
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		return filepath.Join(home, "Music", "MusicFlow")
	}
	// Mirror the library fallback so downloads and playlists stay together.
	if exe, err := os.Executable(); err == nil {
		return filepath.Join(filepath.Dir(exe), "musicflow-data", "downloads")
	}
	abs, _ := filepath.Abs("musicflow-data/downloads")
	return abs
}

// StartDownload runs a download in the background and returns the job id.
func StartDownload(req DownloadRequest) string {
	jobsMu.Lock()
	jobSeq++
	id := fmt.Sprintf("job-%d", jobSeq)
	job := &DownloadJob{
		ID: id, Song: req.Song, State: "queued",
		Started: time.Now().UnixMilli(),
	}
	jobs[id] = job
	jobsMu.Unlock()

	go func() {
		jobsMu.Lock()
		job.State = "running"
		jobsMu.Unlock()

		res := Download(req)

		if res.OK {
			// Rhythm analysis runs on its own worker: the enqueue cannot block
			// and a full queue simply leaves the track with the fallback pulse.
			EnqueueBeatAnalysis(req.Song.key(), res.Path)
		}

		jobsMu.Lock()
		defer jobsMu.Unlock()
		if res.OK {
			job.State = "done"
			job.Path = res.Path
			job.Bytes = res.Bytes
		} else {
			job.State = "error"
			job.Error = res.Error
		}
		job.Finished = time.Now().UnixMilli()
		// pruneJobsLocked, not pruneJobs: this goroutine already holds jobsMu,
		// and Go mutexes are not re-entrant, so the locking wrapper deadlocked
		// here and the job never left "running".
		pruneJobsLocked()
	}()
	return id
}

// maxJobs bounds the in-memory job history so a long session cannot grow it
// without limit. Only finished jobs are pruned.
const maxJobs = 200

func pruneJobs() {
	jobsMu.Lock()
	defer jobsMu.Unlock()
	pruneJobsLocked()
}

// pruneJobsLocked drops finished jobs past the cap. Callers must hold jobsMu.
func pruneJobsLocked() {
	if len(jobs) <= maxJobs {
		return
	}
	// Collect finished jobs oldest-first and drop the excess.
	type entry struct {
		id   string
		done int64
	}
	finished := make([]entry, 0, len(jobs))
	for id, j := range jobs {
		if j.State == "done" || j.State == "error" {
			finished = append(finished, entry{id, j.Finished})
		}
	}
	sort.Slice(finished, func(i, j int) bool { return finished[i].done < finished[j].done })
	excess := len(jobs) - maxJobs
	for i := 0; i < len(finished) && i < excess; i++ {
		delete(jobs, finished[i].id)
	}
}

func snapshotJobs() []DownloadJob {
	jobsMu.Lock()
	defer jobsMu.Unlock()
	out := make([]DownloadJob, 0, len(jobs))
	for _, j := range jobs {
		out = append(out, *j)
	}
	return out
}

// DownloadJSON is the HTTP-facing wrapper.
func DownloadJSON(raw []byte) ([]byte, int) {
	var req DownloadRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return []byte(`{"error":"bad request"}`), 400
	}
	res := Download(req)
	body, _ := json.Marshal(res)
	return body, 200
}
