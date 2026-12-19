package musicflow

import (
	"context"
	"math"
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

// resolveAttempt is one platform's answer: either a verified URL, or a miss.
// fault marks attempts where the platform itself failed (search error,
// download error, dead URL). A platform that answered cleanly but simply does
// not carry the track is healthy, so it must not be demoted: without this,
// repeatedly tapping one unavailable song cooled every platform down for
// minutes.
type resolveAttempt struct {
	cand  resolveCandidate
	ok    bool
	fault bool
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
	results := make(chan resolveAttempt, len(candidates))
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
			miss := func(fault bool) {
				results <- resolveAttempt{cand: resolveCandidate{name: name}, fault: fault}
			}
			// download turns a chosen row into a verified stream. The lyric is
			// fetched only once the audio works, so a dead candidate does not
			// spend a lyric request.
			download := func(row model.Song) bool {
				u, err := sr.dl(&row)
				if err != nil || strings.TrimSpace(u) == "" {
					return false
				}
				if !probePlayable(u, name) {
					return false
				}
				out := Resolved{
					URL: u, Source: name, Cover: row.Cover,
					Bitrate: row.Bitrate, Ext: row.Ext,
				}
				if lrc, lerr := sr.lyric(&row); lerr == nil {
					out.Lyric = lrc
				}
				results <- resolveAttempt{
					cand: resolveCandidate{
						name: name, out: out,
						score:   -health.score(name),
						elapsed: time.Since(started),
					},
					ok: true,
				}
				return true
			}

			owner := ownerOf(s)
			if mc.ID != "" && name == owner {
				// The id came from this platform, so it is the fastest route —
				// but it can be stale, or point at a paid release the platform
				// refuses to stream. Before giving up on the platform, look the
				// title up there again; the catalogue may carry the same
				// recording under another id (or a free one).
				if download(mc) {
					return
				}
				list, err := searchPlatform(name, keyword)
				if err != nil {
					miss(true)
					return
				}
				if len(list) == 0 {
					miss(false)
					return
				}
				best := pickBest(list, s)
				if !plausibleMatch(best, s) || best.ID == mc.ID {
					miss(false)
					return
				}
				best.Source = name
				if download(best) {
					return
				}
				miss(true)
				return
			}

			// Only the platform the id came from may use it. A merged row lists
			// every source that carries the track, but the id is meaningless on
			// the others: kuwo turned netease's 436346833 into a podcast
			// episode instead of the song.
			list, err := searchPlatform(name, keyword)
			if err != nil {
				miss(true)
				return
			}
			if len(list) == 0 {
				miss(false)
				return
			}
			best := pickBest(list, s)
			if !plausibleMatch(best, s) {
				miss(false)
				return
			}
			best.Source = name
			if download(best) {
				return
			}
			miss(true)
		}(sr, name)
	}

	// Take the first successful, verified candidate.
	var winner *resolveCandidate
	for i := 0; i < len(candidates); i++ {
		select {
		case r := <-results:
			if r.ok {
				health.ok(r.cand.name)
				c := r.cand
				winner = &c
			} else if r.fault && r.cand.name != "" {
				// Record which platforms actually failed so a broken one is
				// demoted even when another source covers the track.
				health.fail(r.cand.name)
			}
		case <-time.After(9 * time.Second):
			i = len(candidates) // stop waiting; use whatever succeeded
		}
		if winner != nil {
			break
		}
	}

	if winner == nil {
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
//
// Plausible candidates outrank everything else before the finer score is
// applied: the first row a platform returns is often a soundalike or a cover,
// and taking it just because it scored highest among implausible rows is how a
// wrong track used to win over the exact version further down the page.
func pickBest(list []model.Song, want Song) model.Song {
	best := list[0]
	bestScore := math.Inf(-1)
	for _, it := range list {
		score := 0.0
		if plausibleMatch(it, want) {
			score += 10
		}
		switch {
		case normalizeKey(it.Name) == normalizeKey(want.Name):
			score += 4
		case titleNear(normalizeKey(want.Name), normalizeKey(it.Name)):
			score += 2
		}
		// Artist strings differ in separators across platforms ("、" vs " / "),
		// so compare the first credited name only.
		if a, b := firstArtist(it.Artist), firstArtist(want.Artist); a != "" && a == b {
			score += 2
		}
		if durationsCompatible(it.Duration, want.Duration) && it.Duration > 0 && want.Duration > 0 {
			score += 1
		}
		if score > bestScore {
			bestScore = score
			best = it
		}
	}
	return best
}

// ownerOf reports which platform [s]'s id belongs to.
//
// Rows built by a search carry Owner. Rows that predate it (a saved playlist,
// an older client) only have the comma-joined Source, where the first entry is
// the platform that supplied the id.
func ownerOf(s Song) string {
	if o := strings.TrimSpace(s.Owner); o != "" {
		return o
	}
	first := strings.TrimSpace(strings.SplitN(s.Source, ",", 2)[0])
	if first == "" {
		return strings.TrimSpace(s.Source)
	}
	return first
}

// matchDurationSlack is how far two platforms' lengths may differ for the same
// recording. Platform metadata is not in sync to the second, but a gap larger
// than this is a different cut (original vs remix, short vs album version).
const matchDurationSlack = 3

// durationsCompatible reports whether two lengths can describe the same cut.
// An unknown length (0, as migu reports) is no evidence either way, so it is
// treated as compatible; callers that need positive confirmation check for
// non-zero lengths themselves.
func durationsCompatible(a, b int) bool {
	if a <= 0 || b <= 0 {
		return true
	}
	d := a - b
	if d < 0 {
		d = -d
	}
	return d <= matchDurationSlack
}

// editionMarker is what platforms append to (or drop from) a version label:
// the same recording is "虞兮叹 (DJ沈念版)" on kugou and "虞兮叹 (DJ沈念)" on
// netease and kuwo, and QQ keeps the bare title. Requiring byte-identical
// normalized titles made those rows look like different songs, so a track that
// was only ever offered as a paid release on its own platform could not fall
// back to a platform that streams it.
const editionMarker = "版"

// titleNear reports whether the candidate title could name the wanted track
// although the two differ slightly.
//
//   - Same title once a trailing "版" is ignored: "虞兮叹 (DJ沈念版)" and
//     "虞兮叹 (DJ沈念)".
//   - Candidate wrote the bare title without the wanted edition marker:
//     "虞兮叹" for "虞兮叹 (DJ沈念版)".
//
// The second form is only an indication: the bare title is also the original
// version's name, so plausibleMatch still requires both durations to agree.
//
// Both arguments are expected to be normalized already.
func titleNear(wantNorm, candidateNorm string) bool {
	if candidateNorm == "" {
		return false
	}
	if wantNorm == candidateNorm {
		return true
	}
	if strings.TrimSuffix(wantNorm, editionMarker) == strings.TrimSuffix(candidateNorm, editionMarker) {
		return true
	}
	if strings.HasPrefix(wantNorm, candidateNorm) {
		rest := wantNorm[len(candidateNorm):]
		if strings.HasSuffix(rest, editionMarker) {
			return true
		}
	}
	return false
}

// plausibleMatch rejects a cross-platform search hit that is not the same
// track. Without it, looking a song up on a platform that does not have it
// happily downloads whatever ranked first for the keyword.
func plausibleMatch(candidate model.Song, want Song) bool {
	if strings.TrimSpace(candidate.ID) == "" {
		return false
	}
	cn, wn := normalizeKey(candidate.Name), normalizeKey(want.Name)
	if cn != wn {
		// The titles differ slightly, e.g. 沈念版 vs 沈念. Accept it only where
		// the difference is an edition marker, and for the bare-title form
		// require the lengths to confirm it — otherwise the original cut (a
		// few seconds longer or shorter) would silently answer a request for
		// the remix.
		if !titleNear(wn, cn) {
			return false
		}
		if strings.TrimSuffix(wn, editionMarker) != strings.TrimSuffix(cn, editionMarker) {
			if want.Duration <= 0 || candidate.Duration <= 0 || !durationsCompatible(candidate.Duration, want.Duration) {
				return false
			}
		}
	}
	// Artist strings differ in separators across platforms ("、" vs " / "), so
	// compare the first credited name only.
	if a, b := firstArtist(candidate.Artist), firstArtist(want.Artist); a != "" && b != "" && a != b {
		return false
	}
	return true
}

// firstArtist returns the leading credited name, lowercased.
func firstArtist(s string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	// Split on the separators the five platforms use between artists.
	for _, sep := range []string{"、", " / ", "/", "&", "feat.", "ft."} {
		if i := strings.Index(s, sep); i > 0 {
			s = s[:i]
		}
	}
	return normalizeKey(s)
}
