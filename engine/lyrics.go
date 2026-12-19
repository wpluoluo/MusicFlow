package musicflow

import (
	"strings"
	"sync"
	"time"

	"github.com/guohuiyuan/music-lib/model"
)

// Lyric backfill.
//
// Not every platform serves lyrics for every track, and a missing lyric is more
// visible than a missing cover. When the current source returns nothing we ask
// the others for the same title/artist and keep the first timed result, which is
// the same strategy used for artwork.

type lyricKey struct {
	name   string
	artist string
}

var (
	lyricMu    sync.RWMutex
	lyricCache = map[lyricKey]string{}
	lyricMiss  = map[lyricKey]time.Time{}
	// lyricOrder tracks insertion order so the cache can be bounded; each entry
	// holds a full LRC document, so an unbounded map grows by megabytes.
	lyricOrder []lyricKey
)

const maxLyricCache = 400

// putLyric stores a lyric and evicts the oldest entries past the cap.
func putLyric(key lyricKey, text string) {
	lyricMu.Lock()
	defer lyricMu.Unlock()
	if _, exists := lyricCache[key]; !exists {
		lyricOrder = append(lyricOrder, key)
	}
	lyricCache[key] = text
	for len(lyricOrder) > maxLyricCache {
		oldest := lyricOrder[0]
		lyricOrder = lyricOrder[1:]
		delete(lyricCache, oldest)
	}
}

const lyricMissTTL = 20 * time.Minute

func normalizeLyricKey(name, artist string) lyricKey {
	return lyricKey{name: normalizeKey(name), artist: normalizeKey(artist)}
}

// hasTimestamps reports whether the payload looks like real LRC rather than
// plain text, so we can prefer timed lyrics when several sources answer.
func hasTimestamps(s string) bool {
	return strings.Contains(s, "[") && strings.Contains(s, ":")
}

// LookupLyric finds timed lyrics for a track on any platform.
func LookupLyric(name, artist string, timeout time.Duration) string {
	key := normalizeLyricKey(name, artist)
	if key.name == "" {
		return ""
	}

	lyricMu.RLock()
	if v, ok := lyricCache[key]; ok {
		lyricMu.RUnlock()
		return v
	}
	if t, ok := lyricMiss[key]; ok && time.Since(t) < lyricMissTTL {
		lyricMu.RUnlock()
		return ""
	}
	lyricMu.RUnlock()

	keyword := strings.TrimSpace(name + " " + artist)
	type res struct {
		text string
	}
	done := make(chan res, len(sources))

	for _, s := range sources {
		go func(s source) {
			ch := make(chan res, 1)
			go func() {
				list, err := searchPlatform(s.name, keyword)
				if err != nil || len(list) == 0 {
					ch <- res{}
					return
				}
				best := pickBest(list, Song{Name: name, Artist: artist})
				if strings.TrimSpace(best.ID) == "" {
					ch <- res{}
					return
				}
				var cand model.Song = best
				cand.Source = s.name
				lrc, lerr := s.lyric(&cand)
				if lerr != nil {
					ch <- res{}
					return
				}
				ch <- res{lrc}
			}()
			select {
			case r := <-ch:
				done <- r
			case <-time.After(timeout):
				done <- res{}
			}
		}(s)
	}

	best := ""
	for i := 0; i < len(sources); i++ {
		r := <-done
		if strings.TrimSpace(r.text) == "" {
			continue
		}
		// Prefer timed lyrics, but accept plain text as a last resort.
		if hasTimestamps(r.text) {
			best = r.text
			break
		}
		if best == "" {
			best = r.text
		}
	}

	if best == "" {
		lyricMu.Lock()
		lyricMiss[key] = time.Now()
		if len(lyricMiss) > maxLyricCache {
			now := time.Now()
			for k, t := range lyricMiss {
				if now.Sub(t) > lyricMissTTL {
					delete(lyricMiss, k)
				}
			}
		}
		lyricMu.Unlock()
	} else {
		putLyric(key, best)
	}
	return best
}
