package musicflow

import (
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/guohuiyuan/music-lib/model"
)

// Cover backfill.
//
// Every platform returns covers for most tracks, but the ones that fail are
// exactly the rows a user notices. Rather than showing a broken tile we look
// the same title/artist up on the other platforms and take the first artwork we
// find. This mirrors how media scrapers (Navidrome, 音流) fill artwork: query
// the metadata sources you have, cache the result, fall back to a placeholder
// only when every source misses.

type coverKey struct {
	name   string
	artist string
}

var (
	coverMu    sync.RWMutex
	coverCache = map[coverKey]string{}
	coverMiss  = map[coverKey]time.Time{}
	coverOrder []coverKey
)

const maxCoverCache = 800

// putCover stores a cover URL and evicts the oldest past the cap.
func putCover(key coverKey, url string) {
	coverMu.Lock()
	defer coverMu.Unlock()
	if _, exists := coverCache[key]; !exists {
		coverOrder = append(coverOrder, key)
	}
	coverCache[key] = url
	for len(coverOrder) > maxCoverCache {
		oldest := coverOrder[0]
		coverOrder = coverOrder[1:]
		delete(coverCache, oldest)
	}
}

const coverMissTTL = 30 * time.Minute

// placeholderCoverPatterns matches the generic "no artwork" images the
// platforms serve. They are non-empty URLs, so without this check they would be
// rendered as if they were real album art.
var placeholderCoverPatterns = []string{
	"default_cover",
	"default-cover",
	"no_cover",
	"nocover",
	"placeholder",
	"avatar",
	"default.png",
	"default.jpg",
	"artist_default",
	"album_default",
	"user_default",
	"music_default",
}

// isPlaceholderCover reports whether a cover URL is a generic placeholder.
func isPlaceholderCover(raw string) bool {
	if strings.TrimSpace(raw) == "" {
		return true
	}
	low := strings.ToLower(raw)
	for _, p := range placeholderCoverPatterns {
		if strings.Contains(low, p) {
			return true
		}
	}
	return false
}

func normalizeCoverKey(name, artist string) coverKey {
	return coverKey{name: normalizeKey(name), artist: normalizeKey(artist)}
}

// LookupCover finds artwork for a track by asking each platform's search.
// Results are cached in memory, and misses are remembered briefly so a row
// without any artwork does not trigger a fresh lookup on every rebuild.
// Only artwork from a row with the same title (and, when both sides credit an
// artist, the same leading artist) is accepted: a wrong cover is worse than a
// placeholder.
func LookupCover(name, artist string, timeout time.Duration) string {
	key := normalizeCoverKey(name, artist)
	if key.name == "" {
		return ""
	}

	coverMu.RLock()
	if v, ok := coverCache[key]; ok {
		coverMu.RUnlock()
		return v
	}
	if t, ok := coverMiss[key]; ok && time.Since(t) < coverMissTTL {
		coverMu.RUnlock()
		return ""
	}
	coverMu.RUnlock()

	keyword := strings.TrimSpace(name + " " + artist)
	wantArtist := firstArtist(artist)
	type result struct {
		cover string
	}
	done := make(chan result, len(sources))

	for _, s := range sources {
		go func(s source) {
			type sr struct{ list []model.Song }
			ch := make(chan sr, 1)
			go func() {
				l, err := searchPlatform(s.name, keyword)
				if err != nil {
					ch <- sr{}
					return
				}
				ch <- sr{l}
			}()
			select {
			case r := <-ch:
				best := ""
				for _, it := range r.list {
					if isPlaceholderCover(it.Cover) {
						continue
					}
					if normalizeKey(it.Name) != key.name {
						continue
					}
					if got := firstArtist(it.Artist); wantArtist != "" && got != "" && wantArtist != got {
						continue
					}
					best = it.Cover
					break
				}
				done <- result{best}
			case <-time.After(timeout):
				done <- result{}
			}
		}(s)
	}

	for i := 0; i < len(sources); i++ {
		r := <-done
		if !isPlaceholderCover(r.cover) {
			putCover(key, r.cover)
			return r.cover
		}
	}

	coverMu.Lock()
	coverMiss[key] = time.Now()
	// Expired misses are only ever read; prune them here so the map does not
	// grow for the lifetime of the process.
	if len(coverMiss) > maxCoverCache {
		now := time.Now()
		for k, t := range coverMiss {
			if now.Sub(t) > coverMissTTL {
				delete(coverMiss, k)
			}
		}
	}
	coverMu.Unlock()
	return ""
}

// coverFillWorkers bounds how many lookups run at once while a batch is being
// backfilled; a lookup fans out to every platform, so a handful of workers is
// already plenty of parallel traffic.
const coverFillWorkers = 8

// FillCovers backfills missing artwork for a batch, preserving order.
//
// [timeout] is the budget for starting new lookups, not for the whole batch:
// lookups already running get their full timeout so a slow answer is not
// mistaken for "no artwork exists", and the batch may overrun the budget by up
// to one lookup's timeout. The kuwo top lists carry 300 tracks and come with no
// artwork at all, and filling them one row at a time took 20–40 s — past the
// client's read timeout, which is what made a chart open to an error instead
// of a list. Rows not reached before the budget runs out keep their
// placeholder; completed lookups are cached, so the next load of the same list
// continues where this one stopped.
func FillCovers(songs []Song, timeout time.Duration) []Song {
	deadline := time.Now().Add(timeout)
	var next atomic.Int64
	var wg sync.WaitGroup
	workers := coverFillWorkers
	if workers > len(songs) {
		workers = len(songs)
	}
	for w := 0; w < workers; w++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for {
				i := int(next.Add(1) - 1)
				if i >= len(songs) {
					return
				}
				if !isPlaceholderCover(songs[i].Cover) {
					continue
				}
				if time.Now().After(deadline) {
					return
				}
				// The full timeout, not what is left of the budget: a lookup
				// cut short would be remembered as "no artwork exists" for a
				// track that does have some.
				songs[i].Cover = LookupCover(songs[i].Name, songs[i].Artist, timeout)
			}
		}()
	}
	wg.Wait()
	return songs
}

// proxiedCover rewrites a cover URL so the client can load it even when the
// origin rejects direct requests (some CDNs check Referer/UA).
func proxiedCover(raw, source string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if strings.HasPrefix(raw, "//") {
		raw = "https:" + raw
	}
	if !strings.HasPrefix(raw, "http") {
		return ""
	}
	return "/cover?src=" + url.QueryEscape(source) + "&u=" + url.QueryEscape(raw)
}

// clearLookupCaches drops the cached cover and lyric lookups.
//
// These are pure caches: a miss simply triggers a fresh lookup, so clearing them
// is always safe and is what "清理缓存" should do.
func clearLookupCaches() {
	coverMu.Lock()
	coverCache = map[coverKey]string{}
	coverMiss = map[coverKey]time.Time{}
	coverOrder = nil
	coverMu.Unlock()

	lyricMu.Lock()
	lyricCache = map[lyricKey]string{}
	lyricMiss = map[lyricKey]time.Time{}
	lyricOrder = nil
	lyricMu.Unlock()
}
