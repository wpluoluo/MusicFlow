package musicflow

import (
	"encoding/json"
	"reflect"
	"sort"
	"strings"
)

// Sync format for fnOS WebDAV playlist/liked synchronisation.
//
// Merge rules (state-based CRDT style so two devices compute the same result
// regardless of merge order, and re-merging a result changes nothing):
//   - Add timestamps use max; deletion timestamps use max (union by key).
//   - A playlist, track or liked entry exists iff max(addedAt) > tombstoneAt.
//   - Tracks are grouped across sources by normalised title + first artist so a
//     song added from netease on one device and qq on another does not duplicate.
//   - Playlists fold by trimmed name into one canonical ID so two devices that
//     created "跑步" offline end up with a single playlist, not two.

const (
	syncFileVersion     = 1
	syncFileName        = "musicflow-sync.json"
	tombDurationSlopSec = 5
)

type SyncTombstoneEntry struct {
	PlID  string `json:"plID,omitempty"`  // owning playlist id for track removals
	Ref   string `json:"ref"`             // playlist id or song.key()
	Group string `json:"group,omitempty"` // cross-source track group key
	Dur   int    `json:"dur,omitempty"`   // duration in seconds (0 = unknown)
	At    int64  `json:"at"`              // deletion time, Unix ms
}

type SyncTombstones struct {
	Playlists []SyncTombstoneEntry `json:"playlists,omitempty"`
	Tracks    []SyncTombstoneEntry `json:"tracks,omitempty"`
	Liked     []SyncTombstoneEntry `json:"liked,omitempty"`
}

// SyncFile is the JSON document stored on the NAS.
type SyncFile struct {
	Version     int             `json:"version"`
	UpdatedAt   int64           `json:"updatedAt"`
	DeviceID    string          `json:"deviceId,omitempty"`
	Playlists   []UserPlaylist  `json:"playlists"`
	Liked       []PlaylistTrack `json:"liked"`
	SyncRemoved *SyncTombstones `json:"syncRemoved,omitempty"`
}

// syncPayload is the part of SyncFile compared to decide whether to upload.
type syncPayload struct {
	Version     int             `json:"version"`
	Playlists   []UserPlaylist  `json:"playlists"`
	Liked       []PlaylistTrack `json:"liked"`
	SyncRemoved *SyncTombstones `json:"syncRemoved,omitempty"`
}

func trackGroupKey(s Song) string {
	return normalizeKey(s.Name) + "|" + firstArtist(s.Artist)
}

// trackIdentityKey is the grouping key shared by local library edits and sync
// merges. Using owner|id locally but name|artist during sync let one song be
// added twice locally and then silently merged away by sync (or vice versa).
func trackIdentityKey(s Song) string {
	if strings.TrimSpace(s.Name) != "" {
		if k := trackGroupKey(s); k != "|" {
			return k
		}
	}
	return s.key()
}

// sameLibraryTrack reports whether two song entries describe the same library
// item, using the exact grouping key cloud sync merges by.
func sameLibraryTrack(a, b Song) bool {
	return trackIdentityKey(a) == trackIdentityKey(b)
}

func ensureSyncTombstones(lib *Library) {
	if lib.SyncRemoved == nil {
		lib.SyncRemoved = &SyncTombstones{}
	}
}

func tombSubKey(e SyncTombstoneEntry) string {
	if e.Group != "" {
		return "g:" + e.Group
	}
	return "r:" + e.Ref
}

// tombListKey identifies a tombstone within one of the three tombstone lists.
func tombListKey(e SyncTombstoneEntry, perPlaylist bool) string {
	if perPlaylist {
		return e.PlID + "\x1f" + tombSubKey(e)
	}
	// Playlist tombstones have Group == "" and use Ref (the playlist ID).
	// Liked tombstones carry Group so cross-source unlikes share one tombstone.
	return tombSubKey(e)
}

func mergeTombEntry(a, b SyncTombstoneEntry) SyncTombstoneEntry {
	if b.At > a.At {
		a.At = b.At
	}
	if a.Group == "" {
		a.Group = b.Group
	}
	if a.Dur == 0 {
		a.Dur = b.Dur
	}
	if a.Ref == "" {
		a.Ref = b.Ref
	}
	if a.PlID == "" {
		a.PlID = b.PlID
	}
	return a
}

func mergeTombstoneLists(perPlaylist bool, lists ...[]SyncTombstoneEntry) []SyncTombstoneEntry {
	byKey := map[string]SyncTombstoneEntry{}
	for _, list := range lists {
		for _, e := range list {
			if e.Ref == "" && e.Group == "" {
				continue
			}
			k := tombListKey(e, perPlaylist)
			if old, ok := byKey[k]; ok {
				byKey[k] = mergeTombEntry(old, e)
			} else {
				byKey[k] = e
			}
		}
	}
	out := make([]SyncTombstoneEntry, 0, len(byKey))
	for _, e := range byKey {
		out = append(out, e)
	}
	if len(out) == 0 {
		return nil
	}
	sort.Slice(out, func(i, j int) bool {
		return tombListKey(out[i], perPlaylist) < tombListKey(out[j], perPlaylist)
	})
	return out
}

func upsertTombstone(list []SyncTombstoneEntry, e SyncTombstoneEntry) []SyncTombstoneEntry {
	return mergeTombstoneLists(false, list, []SyncTombstoneEntry{e})
}

func upsertTrackTombstone(list []SyncTombstoneEntry, e SyncTombstoneEntry) []SyncTombstoneEntry {
	return mergeTombstoneLists(true, list, []SyncTombstoneEntry{e})
}

func removeTombstonesForPlaylist(list []SyncTombstoneEntry, plID string) []SyncTombstoneEntry {
	out := make([]SyncTombstoneEntry, 0, len(list))
	for _, e := range list {
		if e.Ref != plID {
			out = append(out, e)
		}
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

func removeTrackTombstones(list []SyncTombstoneEntry, plID, group string) []SyncTombstoneEntry {
	out := make([]SyncTombstoneEntry, 0, len(list))
	for _, e := range list {
		if e.PlID == plID && e.Group == group {
			continue
		}
		out = append(out, e)
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

func removeGroupTombstones(list []SyncTombstoneEntry, group string) []SyncTombstoneEntry {
	out := make([]SyncTombstoneEntry, 0, len(list))
	for _, e := range list {
		if e.Group == group {
			continue
		}
		out = append(out, e)
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

func durationClose(a, b int) bool {
	if a <= 0 || b <= 0 {
		return true
	}
	d := a - b
	if d < 0 {
		d = -d
	}
	return d <= tombDurationSlopSec
}

func posTime(p UserPlaylist) int64 {
	if p.UpdatedAt > p.CreatedAt {
		return p.UpdatedAt
	}
	return p.CreatedAt
}

func songTieFingerprint(s Song) string {
	b, _ := json.Marshal(s)
	return string(b)
}

// trackLess ranks which PlaylistTrack becomes the surviving representative of a
// group: latest addition first, then deterministic song identity tie-breaks.
func trackLess(a, b PlaylistTrack) bool {
	if a.AddedAt != b.AddedAt {
		return a.AddedAt > b.AddedAt
	}
	ka, kb := a.Song.key(), b.Song.key()
	if ka != kb {
		return ka < kb
	}
	return songTieFingerprint(a.Song) < songTieFingerprint(b.Song)
}

func mergeLikedTracks(local, remote []PlaylistTrack, localTombs, remoteTombs []SyncTombstoneEntry) ([]PlaylistTrack, []SyncTombstoneEntry) {
	tombs := mergeTombstoneLists(false, localTombs, remoteTombs)
	groupTombs := map[string][]SyncTombstoneEntry{}
	refTombs := map[string][]SyncTombstoneEntry{}
	for _, tm := range tombs {
		if tm.Group != "" {
			groupTombs[tm.Group] = append(groupTombs[tm.Group], tm)
		} else {
			refTombs[tm.Ref] = append(refTombs[tm.Ref], tm)
		}
	}

	// Bucket candidates by cross-source group key.
	groups := map[string][]PlaylistTrack{}
	for _, t := range local {
		g := trackGroupKey(t.Song)
		groups[g] = append(groups[g], t)
	}
	for _, t := range remote {
		g := trackGroupKey(t.Song)
		groups[g] = append(groups[g], t)
	}

	keys := make([]string, 0, len(groups))
	for k := range groups {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	out := make([]PlaylistTrack, 0, len(keys))
	for _, g := range keys {
		items := groups[g]
		sort.Slice(items, func(i, j int) bool { return trackLess(items[i], items[j]) })
		var addAt int64
		for _, t := range items {
			if t.AddedAt > addAt {
				addAt = t.AddedAt
			}
		}
		candTombs := append([]SyncTombstoneEntry{}, groupTombs[g]...)
		seenRef := map[string]bool{}
		for _, t := range items {
			ref := t.Song.key()
			if seenRef[ref] {
				continue
			}
			seenRef[ref] = true
			candTombs = append(candTombs, refTombs[ref]...)
		}
		var removeAt int64
		for _, tm := range candTombs {
			if durationClose(tm.Dur, items[0].Song.Duration) && tm.At > removeAt {
				removeAt = tm.At
			}
		}
		if len(items) == 0 || addAt <= removeAt {
			continue
		}
		winner := items[0]
		winner.AddedAt = addAt
		out = append(out, winner)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].AddedAt != out[j].AddedAt {
			return out[i].AddedAt > out[j].AddedAt
		}
		return out[i].Song.key() < out[j].Song.key()
	})
	if out == nil {
		out = []PlaylistTrack{}
	}
	return out, tombs
}

func mergePlaylistTracks(cands []PlaylistTrack, plIDs []string, allTrackTombs []SyncTombstoneEntry) []PlaylistTrack {
	idSet := map[string]bool{}
	for _, id := range plIDs {
		idSet[id] = true
	}
	tombs := make([]SyncTombstoneEntry, 0, len(allTrackTombs))
	for _, t := range allTrackTombs {
		if idSet[t.PlID] {
			tombs = append(tombs, t)
		}
	}

	groups := map[string][]PlaylistTrack{}
	for _, t := range cands {
		g := trackGroupKey(t.Song)
		groups[g] = append(groups[g], t)
	}
	keys := make([]string, 0, len(groups))
	for k := range groups {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	out := make([]PlaylistTrack, 0, len(keys))
	for _, g := range keys {
		items := groups[g]
		sort.Slice(items, func(i, j int) bool { return trackLess(items[i], items[j]) })
		var addAt int64
		for _, t := range items {
			if t.AddedAt > addAt {
				addAt = t.AddedAt
			}
		}
		var removeAt int64
		for _, tm := range tombs {
			if tm.Group != "" && tm.Group != g {
				continue
			}
			if tm.Group == "" {
				match := false
				for _, t := range items {
					if tm.Ref == t.Song.key() {
						match = true
						break
					}
				}
				if !match {
					continue
				}
			}
			if !durationClose(tm.Dur, items[0].Song.Duration) {
				continue
			}
			if tm.At > removeAt {
				removeAt = tm.At
			}
		}
		if len(items) == 0 || addAt <= removeAt {
			continue
		}
		winner := items[0]
		winner.AddedAt = addAt
		out = append(out, winner)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].AddedAt != out[j].AddedAt {
			return out[i].AddedAt < out[j].AddedAt
		}
		return out[i].Song.key() < out[j].Song.key()
	})
	if out == nil {
		out = []PlaylistTrack{}
	}
	return out
}

// mergeSyncData merges two snapshots of playlists, liked songs and tombstones.
// It is pure: no I/O, no clock reads, no random values.
func mergeSyncData(localPlaylists []UserPlaylist, localLiked []PlaylistTrack, localTombs *SyncTombstones,
	remotePlaylists []UserPlaylist, remoteLiked []PlaylistTrack, remoteTombs *SyncTombstones) ([]UserPlaylist, []PlaylistTrack, *SyncTombstones) {

	lt := localTombs
	if lt == nil {
		lt = &SyncTombstones{}
	}
	rt := remoteTombs
	if rt == nil {
		rt = &SyncTombstones{}
	}

	// Collect playlists by ID (one entry per ID, max UpdatedAt etc.).
	byID := map[string][]UserPlaylist{}
	for _, p := range localPlaylists {
		byID[p.ID] = append(byID[p.ID], p)
	}
	for _, p := range remotePlaylists {
		byID[p.ID] = append(byID[p.ID], p)
	}
	plTombs := mergeTombstoneLists(false, lt.Playlists, rt.Playlists)
	plTombAt := map[string]int64{}
	for _, t := range plTombs {
		plTombAt[t.Ref] = t.At
	}

	// Per ID: is it still alive and what are its surviving tracks?
	type idState struct {
		p       UserPlaylist
		alive   bool
		bestUpd int64
		tracks  []PlaylistTrack
	}
	idStates := map[string]idState{}
	for id, list := range byID {
		sorted := append([]UserPlaylist(nil), list...)
		sort.Slice(sorted, func(i, j int) bool {
			ti, tj := posTime(sorted[i]), posTime(sorted[j])
			if ti != tj {
				return ti > tj
			}
			return sorted[i].Name < sorted[j].Name
		})
		bestUpd := int64(0)
		minCreated := int64(0)
		var tracks []PlaylistTrack
		for _, p := range sorted {
			if t := posTime(p); t > bestUpd {
				bestUpd = t
			}
			if p.CreatedAt > 0 && (minCreated == 0 || p.CreatedAt < minCreated) {
				minCreated = p.CreatedAt
			}
			tracks = append(tracks, p.Tracks...)
		}
		p := sorted[0]
		p.ID = id
		p.CreatedAt = minCreated
		p.UpdatedAt = bestUpd
		p.Tracks = nil
		alive := bestUpd > plTombAt[id]
		idStates[id] = idState{p: p, alive: alive, bestUpd: bestUpd, tracks: tracks}
	}

	// Group all IDs by trimmed playlist name for same-name folding.
	nameBucket := map[string][]string{}
	for id := range idStates {
		name := strings.TrimSpace(idStates[id].p.Name)
		nameBucket[name] = append(nameBucket[name], id)
	}
	names := make([]string, 0, len(nameBucket))
	for n := range nameBucket {
		names = append(names, n)
	}
	sort.Strings(names)

	allTrackTombs := mergeTombstoneLists(true, lt.Tracks, rt.Tracks)

	mergedPlaylists := make([]UserPlaylist, 0, len(names))
	for _, name := range names {
		ids := nameBucket[name]
		sort.Strings(ids)
		// Alive playlists take part in canonical election and track pooling.
		liveIDs := make([]string, 0, len(ids))
		for _, id := range ids {
			if idStates[id].alive {
				liveIDs = append(liveIDs, id)
			}
		}
		if len(liveIDs) == 0 {
			continue // playlist deleted everywhere
		}

		// Canonical ID: largest UpdatedAt, tie-break smallest ID.
		canonical := liveIDs[0]
		for _, id := range liveIDs[1:] {
			a, b := idStates[id], idStates[canonical]
			if a.bestUpd > b.bestUpd || (a.bestUpd == b.bestUpd && id < canonical) {
				canonical = id
			}
		}
		cp := idStates[canonical].p
		cp.ID = canonical
		cp.Name = name
		if cp.Name == "" {
			cp.Name = "新建歌单"
		}
		minCreated := int64(0)
		maxUpd := int64(0)
		var pooledTracks []PlaylistTrack
		var bucketAllIDs []string
		bucketAllIDs = append(bucketAllIDs, ids...) // includes folded losers for track tomb lookup
		for _, id := range liveIDs {
			st := idStates[id]
			if st.p.CreatedAt > 0 && (minCreated == 0 || st.p.CreatedAt < minCreated) {
				minCreated = st.p.CreatedAt
			}
			if st.bestUpd > maxUpd {
				maxUpd = st.bestUpd
			}
			pooledTracks = append(pooledTracks, st.tracks...)
			if id != canonical {
				plTombs = mergeTombstoneLists(false, plTombs, []SyncTombstoneEntry{
					{Ref: id, At: st.bestUpd},
				})
			}
		}
		cp.CreatedAt = minCreated
		cp.UpdatedAt = maxUpd
		cp.Tracks = mergePlaylistTracks(pooledTracks, bucketAllIDs, allTrackTombs)
		mergedPlaylists = append(mergedPlaylists, cp)
	}
	sort.Slice(mergedPlaylists, func(i, j int) bool {
		if mergedPlaylists[i].CreatedAt != mergedPlaylists[j].CreatedAt {
			return mergedPlaylists[i].CreatedAt < mergedPlaylists[j].CreatedAt
		}
		return mergedPlaylists[i].ID < mergedPlaylists[j].ID
	})

	mergedLiked, mergedLikedTombs := mergeLikedTracks(localLiked, remoteLiked, lt.Liked, rt.Liked)
	finalTombs := &SyncTombstones{
		Playlists: mergeTombstoneLists(false, plTombs),
		Tracks:    allTrackTombs,
		Liked:     mergedLikedTombs,
	}
	return mergedPlaylists, mergedLiked, finalTombs
}

// syncContentEqual reports whether remote already holds the merged state, so
// no PUT is needed on a no-op sync.
func syncContentEqual(remote SyncFile, playlists []UserPlaylist, liked []PlaylistTrack, tombs *SyncTombstones) bool {
	rp := remote.Playlists
	if rp == nil {
		rp = []UserPlaylist{}
	}
	rl := remote.Liked
	if rl == nil {
		rl = []PlaylistTrack{}
	}
	return reflect.DeepEqual(rp, playlists) &&
		reflect.DeepEqual(rl, liked) &&
		tombstonesEqual(remote.SyncRemoved, tombs)
}

func tombstonesEqual(a, b *SyncTombstones) bool {
	na := mergeTombstoneLists(false, pickPlaylistsTombs(a))
	nb := mergeTombstoneLists(false, pickPlaylistsTombs(b))
	ta := mergeTombstoneLists(true, pickTracksTombs(a))
	tb := mergeTombstoneLists(true, pickTracksTombs(b))
	la := mergeTombstoneLists(false, pickLikedTombs(a))
	lb := mergeTombstoneLists(false, pickLikedTombs(b))
	return reflect.DeepEqual(na, nb) && reflect.DeepEqual(ta, tb) && reflect.DeepEqual(la, lb)
}

func pickPlaylistsTombs(t *SyncTombstones) []SyncTombstoneEntry {
	if t == nil {
		return nil
	}
	return t.Playlists
}
func pickTracksTombs(t *SyncTombstones) []SyncTombstoneEntry {
	if t == nil {
		return nil
	}
	return t.Tracks
}
func pickLikedTombs(t *SyncTombstones) []SyncTombstoneEntry {
	if t == nil {
		return nil
	}
	return t.Liked
}
