package musicflow

import (
	"encoding/json"
	"errors"
	"sync"
	"sync/atomic"
	"time"
)

var (
	syncStage     atomic.Value // string
	syncStartedAt atomic.Int64
	syncDoneSeq   atomic.Int64

	syncLastResultMu sync.Mutex
	syncLastResult   map[string]any
)

func setSyncStage(stage string) {
	syncStage.Store(stage)
}

func currentSyncStage() string {
	v := syncStage.Load()
	if s, ok := v.(string); ok {
		return s
	}
	return ""
}

func publishSyncResult(out map[string]any) {
	copied := make(map[string]any, len(out))
	for k, v := range out {
		copied[k] = v
	}
	syncLastResultMu.Lock()
	syncLastResult = copied
	syncLastResultMu.Unlock()
	syncDoneSeq.Add(1)
}

func lastSyncResultCopy() map[string]any {
	syncLastResultMu.Lock()
	defer syncLastResultMu.Unlock()
	if syncLastResult == nil {
		return nil
	}
	out := make(map[string]any, len(syncLastResult))
	for k, v := range syncLastResult {
		out[k] = v
	}
	return out
}

func syncStatusMap() map[string]any {
	out := syncPublicMap(loadSyncConfig())
	out["running"] = syncRunning.Load()
	out["stage"] = currentSyncStage()
	out["startedAt"] = syncStartedAt.Load()
	out["doneSeq"] = syncDoneSeq.Load()
	if lr := lastSyncResultCopy(); lr != nil {
		out["lastResult"] = lr
	}
	out["history"] = loadSyncHistory(10)
	return out
}

func trackGroupSet(tracks []PlaylistTrack) map[string]bool {
	m := make(map[string]bool, len(tracks))
	for _, t := range tracks {
		m[trackGroupKey(t.Song)] = true
	}
	return m
}

// findPlaylistMatch locates a playlist in another snapshot by id first, then by
// folded name, so incremental counts line up with how mergeSyncData folds them.
func findPlaylistMatch(list []UserPlaylist, target UserPlaylist) *UserPlaylist {
	for i := range list {
		if list[i].ID == target.ID && target.ID != "" {
			return &list[i]
		}
	}
	want := normalizeKey(target.Name)
	if want == "" {
		return nil
	}
	for i := range list {
		if normalizeKey(list[i].Name) == want {
			return &list[i]
		}
	}
	return nil
}

// syncDiffStats computes how many items arrived from remote into local
// (added*) and how many local items were missing on remote and uploaded
// (uploaded*) by [mergedPlaylists] / [mergedLiked].
func syncDiffStats(before Library, remote SyncFile, remoteExists bool,
	mergedPlaylists []UserPlaylist, mergedLiked []PlaylistTrack) (addedPlaylists, addedLiked, addedTracks, uploadedLiked, uploadedTracks int) {
	beforeLikedSet := trackGroupSet(before.Liked)
	for _, t := range mergedLiked {
		if !beforeLikedSet[trackGroupKey(t.Song)] {
			addedLiked++
		}
	}
	for _, mp := range mergedPlaylists {
		beforePl := findPlaylistMatch(before.Playlists, mp)
		if beforePl == nil {
			addedPlaylists++
		}
		beforeTracks := map[string]bool{}
		if beforePl != nil {
			beforeTracks = trackGroupSet(beforePl.Tracks)
		}
		for _, tr := range mp.Tracks {
			if !beforeTracks[trackGroupKey(tr.Song)] {
				addedTracks++
			}
		}
	}

	remoteLikedSet := map[string]bool{}
	if remoteExists {
		remoteLikedSet = trackGroupSet(remote.Liked)
	}
	for _, t := range mergedLiked {
		if !remoteLikedSet[trackGroupKey(t.Song)] {
			uploadedLiked++
		}
	}
	for _, mp := range mergedPlaylists {
		remotePl := (*UserPlaylist)(nil)
		if remoteExists {
			remotePl = findPlaylistMatch(remote.Playlists, mp)
		}
		remoteTracks := map[string]bool{}
		if remotePl != nil {
			remoteTracks = trackGroupSet(remotePl.Tracks)
		}
		for _, tr := range mp.Tracks {
			if !remoteTracks[trackGroupKey(tr.Song)] {
				uploadedTracks++
			}
		}
	}
	return
}

// RunSyncNow runs one bidirectional sync as a manual run (kept for tests and
// direct callers).
func RunSyncNow() map[string]any {
	return runSyncNow(true)
}

// runSyncNow serialises behind any in-flight login, settings check or scheduled
// sync on davRunMu instead of failing with "正在同步中". A manual click that
// arrives during a background sync simply waits for its turn and then runs to
// completion, returning a normal ok:true result.
func runSyncNow(manual bool) map[string]any {
	cfg0 := loadSyncConfig()
	if !syncLoggedIn(cfg0) {
		return syncErrorResult("尚未登录云同步")
	}

	davRunMu.Lock()
	defer davRunMu.Unlock()

	started := time.Now()
	syncStartedAt.Store(started.UnixMilli())
	syncRunning.Store(true)
	setSyncStage("正在连接服务器")
	defer func() {
		syncRunning.Store(false)
		setSyncStage("")
		lastRunEndUnix.Store(time.Now().UnixMilli())
	}()

	recordErr := func(msg string) map[string]any {
		recordSyncResult(false, msg)
		out := syncErrorResult(msg)
		ended := time.Now()
		dur := ended.Sub(started).Milliseconds()
		out["endedAt"] = ended.UnixMilli()
		out["durationMs"] = dur
		out["history"] = appendHistoryAndLoad(syncHistoryEntry{
			At: ended.UnixMilli(), Ok: false, Message: "同步失败", Error: msg,
			DurationMs: dur, Manual: manual,
		})
		publishSyncResult(out)
		return out
	}

	recordOK := func(uploaded bool, msg string, mp []UserPlaylist, ml []PlaylistTrack,
		addedPl, addedLiked, addedTracks, upLiked, upTracks int) map[string]any {
		recordSyncResult(true, "")
		out := syncPublicMap(loadSyncConfig())
		out["uploaded"] = uploaded
		out["playlists"] = len(mp)
		out["liked"] = len(ml)
		out["addedPlaylists"] = addedPl
		out["addedLiked"] = addedLiked
		out["addedTracks"] = addedTracks
		out["uploadedLiked"] = upLiked
		out["uploadedTracks"] = upTracks
		out["message"] = msg
		ended := time.Now()
		dur := ended.Sub(started).Milliseconds()
		out["endedAt"] = ended.UnixMilli()
		out["durationMs"] = dur
		out["history"] = appendHistoryAndLoad(syncHistoryEntry{
			At: ended.UnixMilli(), Ok: true, Message: msg, Uploaded: uploaded,
			AddedPlaylists: addedPl, AddedLiked: addedLiked, AddedTracks: addedTracks,
			UploadedLiked: upLiked, UploadedTracks: upTracks,
			DurationMs: dur, Manual: manual,
		})
		publishSyncResult(out)
		return out
	}

	cfg := loadSyncConfig()
	resolvedFolder, folderURL, err := resolveSyncTargetFolder(cfg.URL, cfg.Folder, cfg.Username, cfg.Password, false)
	if err != nil {
		return recordErr(err.Error())
	}
	if resolvedFolder != cfg.Folder {
		cfg.Folder = resolvedFolder
		_ = saveSyncConfig(cfg)
	}
	fileURL := joinURLFile(folderURL, syncFileName)

	for attempt := 0; attempt < 3; attempt++ {
		setSyncStage("正在连接服务器")
		raw, etag, err := davGetFile(fileURL, cfg.Username, cfg.Password)
		if err != nil {
			return recordErr(err.Error())
		}
		var remote SyncFile
		remoteExists := len(raw) > 0
		if remoteExists {
			if err := json.Unmarshal(raw, &remote); err != nil {
				msg := "远端同步文件格式异常，已停止同步以免覆盖数据"
				return recordErr(msg)
			}
			if remote.Version > syncFileVersion {
				msg := "远端同步数据来自更新版本的应用，请先升级本机版本"
				return recordErr(msg)
			}
		}

		before := loadLibrary()
		setSyncStage("正在合并歌单")
		mp, ml, mt, err := applyMergedToLocal(remote)
		if err != nil {
			return recordErr(err.Error())
		}
		_ = mt
		addedPl, addedLiked, addedTracks, upLiked, upTracks := syncDiffStats(before, remote, remoteExists, mp, ml)

		if remoteExists && syncContentEqual(remote, mp, ml, mt) {
			return recordOK(false, "已是最新，无需上传", mp, ml, addedPl, addedLiked, addedTracks, 0, 0)
		}

		payload := SyncFile{
			Version:     syncFileVersion,
			UpdatedAt:   time.Now().UnixMilli(),
			DeviceID:    cfg.DeviceID,
			Playlists:   mp,
			Liked:       ml,
			SyncRemoved: mt,
		}
		data, err := json.Marshal(payload)
		if err != nil {
			return recordErr(err.Error())
		}
		setSyncStage("正在上传核对")
		_, err = davPutFile(fileURL, data, etag, cfg.Username, cfg.Password)
		if err != nil {
			var de *davError
			if errors.As(err, &de) && de.code == "precondition" {
				continue
			}
			return recordErr(err.Error())
		}

		vraw, _, verr := davGetFile(fileURL, cfg.Username, cfg.Password)
		if verr == nil && len(vraw) > 0 {
			var vf SyncFile
			if json.Unmarshal(vraw, &vf) == nil && syncContentEqual(vf, mp, ml, mt) {
				return recordOK(true, "同步完成", mp, ml, addedPl, addedLiked, addedTracks, upLiked, upTracks)
			}
		}
	}

	msg := "多台设备同时更新，合并重试未收敛，请稍后重试"
	return recordErr(msg)
}

func appendHistoryAndLoad(entry syncHistoryEntry) []syncHistoryEntry {
	appendSyncHistory(entry)
	return loadSyncHistory(10)
}
