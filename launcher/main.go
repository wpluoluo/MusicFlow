// Command launcher builds a single-file portable MusicFlow.
//
// A Flutter desktop app cannot run from inside an archive: the OS loader needs
// flutter_windows.dll and libmpv-2.dll as real files on disk, and the Dart
// snapshot has to be readable by path. So this stub embeds the runtime as a zip,
// unpacks it once into a per-version cache folder, then hands over to the real
// executable. Only the program files are cached; user data stays beside the
// launcher so the whole thing remains portable.
package main

import (
	"archive/zip"
	"bytes"
	_ "embed"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

//go:embed payload.zip
var payload []byte

// version is the release version of this build, injected with -ldflags
// "-X main.version=1.2.0" when publishing. The Flutter side reads it from
// MUSICFLOW_APP_VERSION to compare against GitHub Releases.
var version = "1.0.10"

// payloadHash names the cache folder, so an updated build unpacks fresh instead
// of reusing files from an older version.
var payloadHash = func() string {
	sum := sha256.Sum256(payload)
	return hex.EncodeToString(sum[:8])
}()

func main() {
	// Update helper mode: wait for the running launcher to exit, swap this
	// downloaded build into place, then start it again.
	if len(os.Args) >= 3 && os.Args[1] == "--apply-update" {
		if err := applyUpdate(os.Args[2]); err != nil {
			fatal("更新失败", err)
		}
		return
	}
	exe, err := os.Executable()
	if err != nil {
		fatal("无法定位程序位置", err)
	}
	exeDir := filepath.Dir(exe)

	runtimeDir, err := runtimePath()
	if err != nil {
		fatal("无法准备运行目录", err)
	}

	// The packaged binary is renamed to MusicFlow.exe during packaging; the
	// upstream Flutter name (musicflow_app.exe) is not present in the payload.
	appExe := filepath.Join(runtimeDir, "MusicFlow.exe")
	if _, serr := os.Stat(appExe); serr != nil {
		if eerr := extract(runtimeDir); eerr != nil {
			fatal("解压运行文件失败", eerr)
		}
	}

	// Keep playlists, downloads and backups next to the launcher rather than
	// in the cache, so copying the single exe to a USB stick carries the data.
	data := filepath.Join(exeDir, "musicflow-data")
	_ = os.MkdirAll(data, 0o755)
	_ = os.MkdirAll(filepath.Join(data, "downloads"), 0o755)
	_ = os.MkdirAll(filepath.Join(data, "backups"), 0o755)
	adoptLegacyData(data)

	// Start the engine before the UI, and wait until it answers.
	//
	// Letting the Flutter side do this meant a failed start surfaced only as a
	// generic connection error with no hint about the cause.
	engineExe := filepath.Join(runtimeDir, "musicflow-engine.exe")
	// The port is chosen once here and passed to both sides: an engine left by
	// an older build has to be replaced, and if some unrelated application owns
	// the default port the app moves instead of fighting over it.
	port := prepareEnginePort(engineExe)
	engineEnv := append(os.Environ(),
		"MUSICFLOW_LIBRARY="+filepath.Join(data, "library.json"),
		"MUSICFLOW_DOWNLOAD_DIR="+filepath.Join(data, "downloads"),
		"MUSICFLOW_BACKUP_DIR="+filepath.Join(data, "backups"),
		"MUSICFLOW_PORT="+strconv.Itoa(port),
	)
	if _, statErr := os.Stat(engineExe); statErr == nil {
		if err := startEngine(engineExe, runtimeDir, engineEnv, port); err != nil {
			fatal("引擎启动失败", err)
		}
	}

	cmd := exec.Command(appExe)
	cmd.Dir = runtimeDir
	cmd.Env = append(engineEnv,
		"MUSICFLOW_LAUNCHER="+exe,
		"MUSICFLOW_APP_VERSION="+version,
	)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	if rerr := cmd.Run(); rerr != nil {
		if exitErr, ok := rerr.(*exec.ExitError); ok {
			os.Exit(exitErr.ExitCode())
		}
		fatal("启动失败", rerr)
	}
}

// applyUpdate replaces the launcher at target with this downloaded build.
//
// Windows keeps a running executable locked, so it polls until the old
// launcher exits, moves it aside, copies itself in, and restarts it. The
// user's musicflow-data folder beside the launcher is never touched.
func applyUpdate(target string) error {
	self, err := os.Executable()
	if err != nil {
		return err
	}
	absSelf, serr := filepath.Abs(self)
	absTarget, terr := filepath.Abs(target)
	if serr == nil && terr == nil && strings.EqualFold(absSelf, absTarget) {
		return nil
	}
	old := target + ".old"
	_ = os.Remove(old)
	renamed := false
	for i := 0; i < 150; i++ {
		if rerr := os.Rename(target, old); rerr == nil {
			renamed = true
			break
		}
		time.Sleep(200 * time.Millisecond)
	}
	if !renamed {
		return fmt.Errorf("无法替换正在运行的旧版本")
	}
	tmp := target + ".new"
	_ = os.Remove(tmp)
	if cerr := copyFile(self, tmp); cerr != nil {
		_ = os.Rename(old, target)
		return cerr
	}
	if rerr := os.Rename(tmp, target); rerr != nil {
		_ = os.Remove(tmp)
		_ = os.Rename(old, target)
		return rerr
	}
	_ = os.Remove(old)
	cmd := exec.Command(target)
	cmd.Dir = filepath.Dir(target)
	return cmd.Start()
}

func copyFile(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.Create(dst)
	if err != nil {
		return err
	}
	if _, cerr := io.Copy(out, in); cerr != nil {
		out.Close()
		return cerr
	}
	return out.Close()
}

// adoptLegacyData copies a library written by an earlier build that stored data
// in the user profile.
//
// The portable folder and the home-directory layout are both valid, but a user
// who switches between them would otherwise see an empty app and assume their
// playlists were lost. Runs only when the local copy is still missing.
func adoptLegacyData(data string) {
	dest := filepath.Join(data, "library.json")
	if _, err := os.Stat(dest); err == nil {
		return
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return
	}
	legacy := filepath.Join(home, ".musicflow", "library.json")
	raw, rerr := os.ReadFile(legacy)
	if rerr != nil {
		return
	}
	_ = os.WriteFile(dest, raw, 0o644)
}

// runtimePath picks the unpack location.
//
// %LOCALAPPDATA% keeps program files off the user-visible folder: only
// musicflow-data appears next to the launcher.
func runtimePath() (string, error) {
	base := os.Getenv("LOCALAPPDATA")
	if strings.TrimSpace(base) == "" {
		if dir, err := os.UserCacheDir(); err == nil {
			base = dir
		}
	}
	if strings.TrimSpace(base) == "" {
		exe, err := os.Executable()
		if err != nil {
			return "", err
		}
		base = filepath.Dir(exe)
	}
	dir := filepath.Join(base, "MusicFlow", "runtime", payloadHash)
	return dir, os.MkdirAll(dir, 0o755)
}

// extract unpacks the embedded runtime into dir.
func extract(dir string) error {
	reader, err := zip.NewReader(bytes.NewReader(payload), int64(len(payload)))
	if err != nil {
		return err
	}
	for _, f := range reader.File {
		target := filepath.Join(dir, filepath.FromSlash(f.Name))
		// Refuse entries that would escape the target directory.
		if !strings.HasPrefix(filepath.Clean(target), filepath.Clean(dir)+string(os.PathSeparator)) {
			continue
		}
		if f.FileInfo().IsDir() {
			if merr := os.MkdirAll(target, 0o755); merr != nil {
				return merr
			}
			continue
		}
		if merr := os.MkdirAll(filepath.Dir(target), 0o755); merr != nil {
			return merr
		}
		rc, oerr := f.Open()
		if oerr != nil {
			return oerr
		}
		out, cerr := os.Create(target)
		if cerr != nil {
			rc.Close()
			return cerr
		}
		if _, aerr := io.Copy(out, rc); aerr != nil {
			out.Close()
			rc.Close()
			return aerr
		}
		out.Close()
		rc.Close()
	}
	return nil
}

// fatal reports through a message box: a bare error would vanish because the
// launcher is built as a GUI subsystem binary.
func fatal(msg string, err error) {
	text := msg
	if err != nil {
		text += "\n\n" + err.Error()
	}
	user32 := syscall.NewLazyDLL("user32.dll")
	box := user32.NewProc("MessageBoxW")
	title, _ := syscall.UTF16PtrFromString("MusicFlow")
	body, _ := syscall.UTF16PtrFromString(text)
	const mbIconError = 0x00000010
	box.Call(0, uintptr(unsafe.Pointer(body)), uintptr(unsafe.Pointer(title)), mbIconError)
	os.Exit(1)
	_ = fmt.Sprint
}