package musicflow

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// syncConfigFile persists NAS credentials on the device only (0600), beside
// library.json. It is never returned verbatim over HTTP and never uploaded.
type syncConfigFile struct {
	URL        string `json:"url"`
	Folder     string `json:"folder"`
	Username   string `json:"username"`
	Password   string `json:"password"`
	AutoSync   bool   `json:"autoSync"`
	DeviceID   string `json:"deviceId"`
	LastSyncAt int64  `json:"lastSyncAt"`
	LastStatus string `json:"lastStatus,omitempty"`
	LastError  string `json:"lastError,omitempty"`
}

var (
	syncCfgMu      sync.Mutex
	syncRunning    atomic.Bool
	syncAutoOnce   sync.Once
	lastRunEndUnix atomic.Int64
)

func syncConfigPath() string {
	return filepath.Join(filepath.Dir(libraryPath()), "sync-config.json")
}

func defaultSyncConfig() syncConfigFile {
	return syncConfigFile{
		URL:      DefaultSyncURL,
		Folder:   DefaultSyncFolder,
		AutoSync: true,
	}
}

func newDeviceID() string {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		return hex.EncodeToString([]byte(time.Now().Format(time.RFC3339Nano)))
	}
	return hex.EncodeToString(b)
}

func loadSyncConfig() syncConfigFile {
	syncCfgMu.Lock()
	defer syncCfgMu.Unlock()
	return loadSyncConfigLocked()
}

func loadSyncConfigLocked() syncConfigFile {
	cfg := defaultSyncConfig()
	raw, err := os.ReadFile(syncConfigPath())
	if err == nil {
		_ = json.Unmarshal(raw, &cfg)
	}
	if strings.TrimSpace(cfg.URL) == "" {
		cfg.URL = DefaultSyncURL
	}
	if strings.TrimSpace(cfg.Folder) == "" {
		cfg.Folder = DefaultSyncFolder
	}
	if cfg.DeviceID == "" {
		cfg.DeviceID = newDeviceID()
		_ = saveSyncConfigLocked(cfg)
	}
	return cfg
}

func saveSyncConfig(cfg syncConfigFile) error {
	syncCfgMu.Lock()
	defer syncCfgMu.Unlock()
	return saveSyncConfigLocked(cfg)
}

func saveSyncConfigLocked(cfg syncConfigFile) error {
	raw, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}
	path := syncConfigPath()
	if dir := filepath.Dir(path); dir != "" && dir != "." {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return err
		}
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, raw, 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		return err
	}
	// Tighten permissions even if an old file or umask left them wider.
	_ = os.Chmod(path, 0o600)
	return nil
}

func syncLoggedIn(cfg syncConfigFile) bool {
	return strings.TrimSpace(cfg.Username) != "" && cfg.Password != ""
}

// syncPublicMap strips the password; only non-secret status fields go over HTTP.
func syncPublicMap(cfg syncConfigFile) map[string]any {
	return map[string]any{
		"ok":            true,
		"loggedIn":      syncLoggedIn(cfg),
		"username":      cfg.Username,
		"hasPassword":   cfg.Password != "",
		"url":           cfg.URL,
		"defaultUrl":    DefaultSyncURL,
		"folder":        cfg.Folder,
		"defaultFolder": DefaultSyncFolder,
		"autoSync":      cfg.AutoSync,
		"lastSyncAt":    cfg.LastSyncAt,
		"lastStatus":    cfg.LastStatus,
		"lastError":     cfg.LastError,
		"syncing":       syncRunning.Load(),
		"running":       syncRunning.Load(),
		"stage":         currentSyncStage(),
	}
}

func syncErrorResult(msg string) map[string]any {
	out := syncPublicMap(loadSyncConfig())
	out["ok"] = false
	out["error"] = msg
	return out
}

// probeSyncTarget checks auth, folder existence (creating it when missing),
// read access to the sync document and real write permission. The tiny probe
// file is deleted best-effort and is never the user's sync document.
func probeSyncTarget(folderURL, user, pass string) error {
	if err := ensureSyncFolder(folderURL, user, pass); err != nil {
		return err
	}
	if _, _, err := davGetFile(joinURLFile(folderURL, syncFileName), user, pass); err != nil {
		return err
	}
	probeURL := joinURLFile(folderURL, "musicflow-probe.tmp")
	if _, err := davPutFile(probeURL, []byte("{}"), "", user, pass); err != nil {
		return err
	}
	_, _, _, _ = davDo("DELETE", probeURL, nil, nil, user, pass)
	return nil
}

// resolveSyncTargetFolder verifies (and when needed creates) the sync folder.
// For a single-segment folder (default "MusicFlow") that cannot be created under
// the WebDAV root (e.g. fnOS's virtual root returning 405), it tries the visible
// child shares instead — preferring a personal share named after the user — and
// returns the relative folder path that actually worked.
func resolveSyncTargetFolder(baseURL, folder, user, pass string, writeProbe bool) (resolvedFolder, folderURL string, err error) {
	folder = cleanSyncFolderName(folder)
	tryRel := func(rel string) (string, error) {
		fu, uerr := syncFolderURL(baseURL, rel)
		if uerr != nil {
			return "", uerr
		}
		if writeProbe {
			uerr = probeSyncTarget(fu, user, pass)
		} else {
			uerr = ensureSyncFolder(fu, user, pass)
		}
		if uerr != nil {
			return "", uerr
		}
		return fu, nil
	}

	fu, err := tryRel(folder)
	if err == nil {
		return folder, fu, nil
	}

	var de *davError
	deniedAtRoot := errors.As(err, &de) && (de.code == "method_not_allowed" || de.code == "permission")
	if !deniedAtRoot || strings.Contains(folder, "/") {
		return "", "", err
	}

	children, lerr := listChildCollections(baseURL, user, pass)
	if lerr != nil {
		return "", "", err
	}
	if len(children) == 0 {
		return "", "", &davError{code: de.code, msg: "当前账户看不到任何可访问的共享文件夹，且服务器根目录不允许直接写入。请联系管理员在「系统设置 → 文件共享协议 → WebDAV」的可见文件夹范围（共享文件夹）中勾选至少一个共享文件夹，并确认「" + user + "」对该共享文件夹有读写权限后重试"}
	}

	// Prefer a personal folder matching the username, then the rest in order.
	sort.SliceStable(children, func(i, j int) bool {
		rank := func(s string) int {
			if s == user {
				return 0
			}
			if strings.EqualFold(s, user) {
				return 1
			}
			return 2
		}
		ri, rj := rank(children[i]), rank(children[j])
		if ri != rj {
			return ri < rj
		}
		return children[i] < children[j]
	})

	const maxCandidates = 8
	for i, child := range children {
		if i >= maxCandidates {
			break
		}
		rel := cleanSyncFolderName(child + "/" + folder)
		if childURL, e2 := tryRel(rel); e2 == nil {
			return rel, childURL, nil
		}
	}
	return "", "", err
}

func cleanSyncFolderName(folder string) string {
	f := strings.Trim(strings.TrimSpace(folder), "/")
	parts := strings.Split(f, "/")
	kept := make([]string, 0, len(parts))
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p == "" || p == "." || p == ".." {
			continue
		}
		kept = append(kept, p)
	}
	if len(kept) == 0 {
		return DefaultSyncFolder
	}
	return strings.Join(kept, "/")
}

func cleanSyncBaseURL(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		raw = DefaultSyncURL
	}
	if _, err := syncFolderURL(raw, DefaultSyncFolder); err != nil {
		return "", err
	}
	return strings.TrimRight(raw, "/"), nil
}

// LoginSync validates credentials against the NAS and persists them on success.
func LoginSync(username, password, rawURL, folder string) map[string]any {
	username = strings.TrimSpace(username)
	if username == "" || strings.TrimSpace(password) == "" {
		return syncErrorResult("请输入账户和密码")
	}
	cur := loadSyncConfig()
	if strings.TrimSpace(rawURL) == "" {
		rawURL = cur.URL
	}
	u, err := cleanSyncBaseURL(rawURL)
	if err != nil {
		return syncErrorResult(err.Error())
	}
	if strings.TrimSpace(folder) == "" {
		folder = cur.Folder
	}
	folder = cleanSyncFolderName(folder)

	davRunMu.Lock()
	defer davRunMu.Unlock()
	syncRunning.Store(true)
	defer syncRunning.Store(false)

	resolvedFolder, _, err := resolveSyncTargetFolder(u, folder, username, password, true)
	if err != nil {
		// Do not overwrite working saved credentials with failing ones.
		return map[string]any{"ok": false, "error": err.Error()}
	}

	latest := loadSyncConfig()
	latest.URL = u
	latest.Folder = resolvedFolder
	latest.Username = username
	latest.Password = password
	if err := saveSyncConfig(latest); err != nil {
		return syncErrorResult("保存同步登录信息失败：" + err.Error())
	}
	out := syncPublicMap(loadSyncConfig())
	out["message"] = "登录成功"
	return out
}

// SaveSyncConfig edits persisted settings. Empty password keeps the saved one;
// connection settings are verified against the NAS before being committed.
func SaveSyncConfig(body []byte) map[string]any {
	var m map[string]json.RawMessage
	if err := json.Unmarshal(body, &m); err != nil {
		return syncErrorResult("请求参数格式错误")
	}
	strField := func(key string) (string, bool) {
		v, ok := m[key]
		if !ok {
			return "", false
		}
		var s string
		if json.Unmarshal(v, &s) != nil {
			return "", false
		}
		return s, true
	}

	old := loadSyncConfig()
	next := old
	connChanged := false

	if s, ok := strField("url"); ok {
		u, err := cleanSyncBaseURL(s)
		if err != nil {
			return syncErrorResult(err.Error())
		}
		if u != old.URL {
			connChanged = true
			next.URL = u
		}
	}
	if s, ok := strField("folder"); ok {
		f := cleanSyncFolderName(s)
		if f != old.Folder {
			connChanged = true
			next.Folder = f
		}
	}
	usernameChanged := false
	if s, ok := strField("username"); ok {
		name := strings.TrimSpace(s)
		if name != old.Username {
			connChanged = true
			usernameChanged = true
			next.Username = name
		}
	}
	passwordProvided := false
	if s, ok := strField("password"); ok && s != "" {
		passwordProvided = true
		if s != old.Password {
			connChanged = true
		}
		next.Password = s
	}
	if v, ok := m["autoSync"]; ok {
		var b bool
		if json.Unmarshal(v, &b) == nil {
			next.AutoSync = b
		}
	}

	if usernameChanged && next.Username != "" && !passwordProvided {
		return syncErrorResult("更换账户后请同时输入新密码")
	}
	if connChanged && strings.TrimSpace(next.Username) != "" {
		if strings.TrimSpace(next.Password) == "" {
			return syncErrorResult("账户和密码不能为空")
		}
		davRunMu.Lock()
		syncRunning.Store(true)
		resolvedFolder, _, err := resolveSyncTargetFolder(next.URL, next.Folder, next.Username, next.Password, true)
		syncRunning.Store(false)
		davRunMu.Unlock()
		if err != nil {
			return syncErrorResult(err.Error())
		}
		next.Folder = resolvedFolder
		next.LastError = ""
		next.LastStatus = ""
	}

	if err := saveSyncConfig(next); err != nil {
		return syncErrorResult("保存同步设置失败：" + err.Error())
	}
	return syncPublicMap(loadSyncConfig())
}

// LogoutSync removes stored credentials while keeping URL/folder for next time.
func LogoutSync() map[string]any {
	cfg := loadSyncConfig()
	cfg.Username = ""
	cfg.Password = ""
	cfg.LastError = ""
	cfg.LastStatus = ""
	if err := saveSyncConfig(cfg); err != nil {
		return syncErrorResult("退出登录失败：" + err.Error())
	}
	out := syncPublicMap(loadSyncConfig())
	out["message"] = "已退出云同步"
	return out
}

func recordSyncResult(success bool, errMsg string) {
	cfg := loadSyncConfig()
	if !syncLoggedIn(cfg) {
		return
	}
	if success {
		cfg.LastSyncAt = time.Now().UnixMilli()
		cfg.LastStatus = "ok"
		cfg.LastError = ""
	} else {
		cfg.LastStatus = "error"
		cfg.LastError = errMsg
	}
	_ = saveSyncConfig(cfg)
}

func cleanTombstones(t *SyncTombstones) *SyncTombstones {
	if t == nil || (len(t.Playlists) == 0 && len(t.Tracks) == 0 && len(t.Liked) == 0) {
		return nil
	}
	return t
}

func nonNilPlaylists(p []UserPlaylist) []UserPlaylist {
	if p == nil {
		return []UserPlaylist{}
	}
	return p
}

func nonNilTracks(t []PlaylistTrack) []PlaylistTrack {
	if t == nil {
		return []PlaylistTrack{}
	}
	return t
}

// applyMergedToLocal merges into the freshest on-disk library inside the same
// critical sections used by normal playlist edits, backing up before writing.
// Returns the state to publish to the NAS.
func applyMergedToLocal(remote SyncFile) (playlists []UserPlaylist, liked []PlaylistTrack, tombs *SyncTombstones, err error) {
	mutateMu.Lock()
	defer mutateMu.Unlock()
	libMu.Lock()
	defer libMu.Unlock()

	cur := loadLibraryLocked()
	mp, ml, mt := mergeSyncData(cur.Playlists, cur.Liked, cur.SyncRemoved,
		nonNilPlaylists(remote.Playlists), nonNilTracks(remote.Liked), remote.SyncRemoved)
	mt = cleanTombstones(mt)

	localChanged := !reflect.DeepEqual(nonNilPlaylists(cur.Playlists), mp) ||
		!reflect.DeepEqual(nonNilTracks(cur.Liked), ml) ||
		!tombstonesEqual(cur.SyncRemoved, mt)
	if localChanged {
		backupRaw, berr := json.MarshalIndent(cur, "", "  ")
		if berr != nil {
			return nil, nil, nil, berr
		}
		if _, berr := SaveBackupFile(backupRaw); berr != nil {
			return nil, nil, nil, errors.New("同步前自动备份失败，已取消写入：" + berr.Error())
		}
		next := cur
		next.Playlists = mp
		next.Liked = ml
		next.SyncRemoved = mt
		if err := saveLibraryLocked(next); err != nil {
			return nil, nil, nil, errors.New("保存本地歌单失败：" + err.Error())
		}
	}
	return mp, ml, mt, nil
}

func registerSyncRoutes(mux *http.ServeMux) {
	requirePost := func(w http.ResponseWriter, r *http.Request) bool {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return false
		}
		return true
	}

	mux.HandleFunc("/sync/config", func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodGet:
			out := syncPublicMap(loadSyncConfig())
			out["history"] = loadSyncHistory(10)
			writeJSON(w, out)
		case http.MethodPost:
			body, err := io.ReadAll(r.Body)
			if err != nil {
				writeJSON(w, syncErrorResult("读取请求失败"))
				return
			}
			writeJSON(w, SaveSyncConfig(body))
		default:
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		}
	})

	mux.HandleFunc("/sync/login", func(w http.ResponseWriter, r *http.Request) {
		if !requirePost(w, r) {
			return
		}
		body, err := io.ReadAll(r.Body)
		if err != nil {
			writeJSON(w, map[string]any{"ok": false, "error": "读取请求失败"})
			return
		}
		var req struct {
			Username string `json:"username"`
			Password string `json:"password"`
			URL      string `json:"url"`
			Folder   string `json:"folder"`
		}
		if err := json.Unmarshal(body, &req); err != nil {
			writeJSON(w, map[string]any{"ok": false, "error": "请求格式错误"})
			return
		}
		writeJSON(w, LoginSync(req.Username, req.Password, req.URL, req.Folder))
	})

	mux.HandleFunc("/sync/run", func(w http.ResponseWriter, r *http.Request) {
		if !requirePost(w, r) {
			return
		}
		writeJSON(w, runSyncNow(true))
	})

	mux.HandleFunc("/sync/status", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		writeJSON(w, syncStatusMap())
	})

	mux.HandleFunc("/sync/history", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		writeJSON(w, map[string]any{"ok": true, "history": loadSyncHistory(10)})
	})

	mux.HandleFunc("/sync/logout", func(w http.ResponseWriter, r *http.Request) {
		if !requirePost(w, r) {
			return
		}
		writeJSON(w, LogoutSync())
	})

	startSyncBackground()
}

func startSyncBackground() {
	syncAutoOnce.Do(func() {
		go func() {
			timer := time.NewTimer(45 * time.Second)
			defer timer.Stop()
			for range timer.C {
				cfg := loadSyncConfig()
				if cfg.AutoSync && syncLoggedIn(cfg) {
					lastRun := lastRunEndUnix.Load()
					// Do not run right after a manual or settings-triggered sync.
					if lastRun == 0 || time.Since(time.UnixMilli(lastRun)) >= 2*time.Minute {
						runSyncNow(false)
					}
				}
				timer.Reset(3 * time.Minute)
			}
		}()
	})
}
