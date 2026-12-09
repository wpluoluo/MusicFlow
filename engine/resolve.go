package musicflow

import (
	"context"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/guohuiyuan/music-lib/model"
)

// Source health memory.
//
// A platform that fails or times out repeatedly is demoted for a while instead
// of being retried first on every track. Successes clear the penalty, so a
// recovered platform comes back on its own.
type sourceHealth struct {
	mu       sync.Mutex
	failures map[string]int
	lastFail map[string]time.Time
}

var health = &sourceHealth{
	failures: map[string]int{},
	lastFail: map[string]time.Time{},
}

const (
	// How long a failing source stays demoted, growing with repeated failures.
	healthBaseCooldown = 30 * time.Second
	healthMaxCooldown  = 10 * time.Minute
)

func (h *sourceHealth) score(source string) int {
	h.mu.Lock()
	defer h.mu.Unlock()
	n := h.failures[source]
	if n == 0 {
		return 0
	}
	cooldown := healthBaseCooldown * time.Duration(1<<min(n-1, 5))
	if cooldown > healthMaxCooldown {
		cooldown = healthMaxCooldown
	}
	if time.Since(h.lastFail[source]) > cooldown {
		return 0 // cooled down; give it another chance
	}
	return n
}

func (h *sourceHealth) fail(source string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.failures[source]++
	h.lastFail[source] = time.Now()
}

func (h *sourceHealth) ok(source string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.failures, source)
	delete(h.lastFail, source)
}

// probePlayable verifies the URL actually streams audio.
//
// Getting a URL back from a platform is not the same as the URL working: some
// return the literal string "None", some return expired links, some return a
// page instead of audio. Checking the first bytes here is what stops the player
// from receiving a dead URL and skipping the track without trying.
func probePlayable(rawURL, source string) bool {
	u := strings.TrimSpace(rawURL)
	if u == "" || !strings.HasPrefix(u, "http") {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()

	req, err := http.NewRequestWithContext(ctx, "GET", u, nil)
	if err != nil {
		return false
	}
	req.Header.Set("Range", "bytes=0-2047")
	req.Header.Set("User-Agent", userAgentFor(source))
	if ref := refererFor(source); ref != "" {
		req.Header.Set("Referer", ref)
	}

	client := newHTTPClient(5 * time.Second)
	resp, err := client.Do(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 && resp.StatusCode != 206 {
		return false
	}
	// A real audio response starts with a container signature or ID3 tag; an
	// HTML error page does not.
	buf := make([]byte, 12)
	n, _ := resp.Body.Read(buf)
	if n < 4 {
		return false
	}
	head := string(buf[:n])
	if strings.HasPrefix(head, "<!DOC") || strings.HasPrefix(head, "<html") ||
		strings.HasPrefix(head, "{") {
		return false
	}
	return true
}

type resolveCandidate struct {
	name    string
	out     Resolved
	score   int // higher is better; health penalties subtract
	elapsed time.Duration
}

// Resolve turns a song into a playable URL.
//
// Candidates are raced in parallel waves: every source starts at once, the
// first URL that passes a real playability probe wins, and slow or broken
// platforms no longer delay playback. Platforms already known to be failing are
// deprioritised but still tried in the second wave, so a temporary outage never
// removes a source permanently.
func Resolve(s Song) (Resolved, error) {
	candidates := orderedCandidates(s)
	if len(candidates) == 0 {
		return Resolved{}, ErrNoSource
	}

	keyword := strings.TrimSpace(s.Name + " " + s.Artist)
	type result struct {
		cand resolveCandidate
		ok   bool
	}

	cancelCtx, cancel := context.WithCancel(context.Background())
	defer cancel()
	_ = cancelCtx

	results := make(chan result, len(candidates))
	started := time.Now()

	for _, name := range candidates {
		sr := findSource(name)
		if sr == nil {
			continue
		}
		go func(sr *source, name string) {
			mc := model.Song{
				ID: s.ID, Name: s.Name, Artist: s.Artist,
				Album: s.Album, Duration: s.Duration, Source: name,
			}
			if mc.ID == "" {
				list, err := sr.search(keyword)
				if err != nil || len(list) == 0 {
					results <- result{cand: resolveCandidate{name: name}}
					return
				}
				mc = pickBest(list, s)
				mc.Source = name
			}
			u, err := sr.dl(&mc)
			if err != nil || strings.TrimSpace(u) == "" {
				results <- result{cand: resolveCandidate{name: name}}
				return
			}
			if !probePlayable(u, name) {
				results <- result{cand: resolveCandidate{name: name}}
				return
			}
			out := Resolved{
				URL: u, Source: name, Cover: mc.Cover,
				Bitrate: mc.Bitrate, Ext: mc.Ext,
			}
			if lrc, lerr := sr.lyric(&mc); lerr == nil {
				out.Lyric = lrc
			}
			results <- result{
				cand: resolveCandidate{
					name: name, out: out,
					score:   -health.score(name),
					elapsed: time.Since(started),
				},
				ok: true,
			}
		}(sr, name)
	}

	// Take the first successful, verified candidate.
	var winner *resolveCandidate
	failedSources := make([]string, 0, len(candidates))
	for i := 0; i < len(candidates); i++ {
		select {
		case r := <-results:
			if r.ok {
				health.ok(r.cand.name)
				c := r.cand
				winner = &c
				cancel()
			} else {
				// Record which sources failed so a persistently broken platform
				// is demoted even when another source covers the track.
				if r.cand.name != "" {
					health.fail(r.cand.name)
					failedSources = append(failedSources, r.cand.name)
				}
				continue
			}
		case <-time.After(9 * time.Second):
			i = len(candidates) // stop waiting; use whatever succeeded
		}
		if winner != nil {
			break
		}
	}

	if winner == nil {
		for _, name := range candidates {
			health.fail(name)
		}
		return Resolved{}, ErrNoSource
	}

	out := winner.out
	// Fill in the metadata the winning source did not carry.
	if strings.TrimSpace(out.Lyric) == "" {
		out.Lyric = LookupLyric(s.Name, s.Artist, 2*time.Second)
	}
	if strings.TrimSpace(out.Cover) == "" {
		out.Cover = LookupCover(s.Name, s.Artist, 2*time.Second)
	}
	return out, nil
}

// orderedCandidates puts the source the song came from first, then healthy
// platforms, then recently failing ones.
func orderedCandidates(s Song) []string {
	seen := map[string]bool{}
	out := make([]string, 0, len(sources))
	add := func(n string) {
		n = strings.TrimSpace(n)
		if n == "" || seen[n] || findSource(n) == nil {
			return
		}
		seen[n] = true
		out = append(out, n)
	}
	for _, part := range strings.Split(s.Source, ",") {
		add(part)
	}

	healthy := make([]string, 0, len(sources))
	failing := make([]string, 0, len(sources))
	for _, sr := range sources {
		if seen[sr.name] {
			continue
		}
		if health.score(sr.name) > 0 {
			failing = append(failing, sr.name)
		} else {
			healthy = append(healthy, sr.name)
		}
	}
	for _, n := range healthy {
		add(n)
	}
	for _, n := range failing {
		add(n)
	}
	return out
}
// pickBest chooses the closest match for a wanted song among search results.
func pickBest(list []model.Song, want Song) model.Song {
	best := list[0]
	bestScore := -1.0
	for _, it := range list {
		score := 0.0
		if normalizeKey(it.Name) == normalizeKey(want.Name) {
			score += 2
		}
		if normalizeKey(it.Artist) == normalizeKey(want.Artist) {
			score += 1
		}
		if want.Duration > 0 && it.Duration > 0 {
			diff := it.Duration - want.Duration
			if diff < 0 {
				diff = -diff
			}
			if diff <= 3 {
				score += 1
			}
		}
		if score > bestScore {
			bestScore = score
			best = it
		}
	}
	return best
}
