package musicflow

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// BackupFile describes one backup on disk.
type BackupFile struct {
	Path  string `json:"path"`
	Name  string `json:"name"`
	Bytes int64  `json:"bytes"`
	At    int64  `json:"at"`
}

// backupDir is where backups are written and discovered.
//
// Kept next to the downloads so a user finds it beside the music they saved,
// and overridable for tests.
func backupDir() string {
	if v := strings.TrimSpace(os.Getenv("MUSICFLOW_BACKUP_DIR")); v != "" {
		return v
	}
	return filepath.Join(filepath.Dir(defaultDownloadDir()), "backups")
}

// SaveBackupFile writes a backup payload into the backup folder.
//
// The client owns the bundle contents (library plus its local preferences), so
// it sends the JSON and the engine only decides where it lands: placing a file
// is the one thing a phone cannot do without a file picker.
func SaveBackupFile(raw []byte) (string, error) {
	dir := backupDir()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	// The name has one-second resolution; two saves inside the same second
	// used to write to the same file and the first backup was silently lost.
	stamp := time.Now().Format("20060102-150405")
	path := filepath.Join(dir, fmt.Sprintf("musicflow-backup-%s.json", stamp))
	for n := 2; ; n++ {
		if _, err := os.Stat(path); os.IsNotExist(err) {
			break
		}
		path = filepath.Join(dir, fmt.Sprintf("musicflow-backup-%s-%d.json", stamp, n))
	}
	if err := os.WriteFile(path, raw, 0o644); err != nil {
		return "", err
	}
	return path, nil
}

// ListBackups returns the backups on disk, newest first.
func ListBackups() []BackupFile {
	dir := backupDir()
	entries, err := os.ReadDir(dir)
	if err != nil {
		return []BackupFile{}
	}
	out := make([]BackupFile, 0, len(entries))
	for _, e := range entries {
		name := e.Name()
		if e.IsDir() || !strings.HasPrefix(name, "musicflow-backup-") ||
			!strings.HasSuffix(name, ".json") {
			continue
		}
		info, ierr := e.Info()
		if ierr != nil {
			continue
		}
		out = append(out, BackupFile{
			Path:  filepath.Join(dir, name),
			Name:  name,
			Bytes: info.Size(),
			At:    info.ModTime().UnixMilli(),
		})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].At > out[j].At })
	return out
}

// ReadBackup returns the raw contents of a listed backup.
//
// The path arrives over HTTP, so it is confined to the backup folder; otherwise
// the endpoint could be used to read arbitrary files on the machine.
func ReadBackup(path string) ([]byte, error) {
	dir, derr := filepath.Abs(backupDir())
	if derr != nil {
		return nil, derr
	}
	clean, cerr := filepath.Abs(path)
	if cerr != nil {
		return nil, cerr
	}
	if !strings.HasPrefix(clean, dir+string(os.PathSeparator)) {
		return nil, fmt.Errorf("路径不在备份目录内")
	}
	return os.ReadFile(clean)
}