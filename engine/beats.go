package musicflow

import (
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"math"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"

	"github.com/hajimehoshi/go-mp3"
)

// Offline beat analysis.
//
// The pulse visualiser needs to know where the beats are. Doing that live means
// an FFT every frame for the whole session, which is the constant cost this
// project avoids. Instead each track is analysed once, after download, and the
// grid is stored. Playback only maps position to a beat index.
//
// Everything runs on one background worker with its own queue. Nothing here
// takes the library lock or blocks playback: enqueueing is a non-blocking send
// that drops work when the queue is full.

// BeatGrid is the precomputed rhythm of one track.
type BeatGrid struct {
	BPM    float64 `json:"bpm"`
	AltBPM float64 `json:"altBpm"` // the octave neighbour, for visual choice
	Step int     `json:"step"`  // ms between beats
	Beats []int  `json:"beats"` // ms offsets
	Conf     float64 `json:"confidence"` // 0..1, how clear the rhythm is
	BarStart int     `json:"barStart"`   // which beat index begins a bar
	BarEvery int     `json:"barEvery"`   // beats per bar
	At   int64   `json:"at"`         // when it was computed
}

const (
	beatFrame    = 1024
	beatHop      = 512
	beatSkipMs   = 8000
	beatMaxMs    = 70000
	beatMinBPM   = 60.0
	beatMaxBPM   = 200.0
	beatMaxQueue = 24
	beatGridCap  = 512
	beatWindowMs = 40000 // analysed span after the best region is chosen
	beatBar      = 4     // beats per bar for the accent pulse
)

type beatJob struct {
	key  string
	path string
	url  string
}

var (
	beatOnce   sync.Once
	beatQueue  = make(chan beatJob, beatMaxQueue)
	beatMu     sync.Mutex
	beatCache  = map[string]BeatGrid{}
	beatLoaded bool
	beatInFly  = map[string]bool{}
)

// BeatGridFor returns the stored grid for a song key, if analysed.
func BeatGridFor(key string) (BeatGrid, bool) {
	startBeatWorker()
	beatMu.Lock()
	defer beatMu.Unlock()
	loadBeatsLocked()
	g, ok := beatCache[key]
	return g, ok
}

// EnqueueBeatAnalysis schedules a track for analysis.
//
// Never blocks and never fails loudly: a full queue simply leaves the track
// unanalysed, and the visualiser keeps its synthetic fallback.
func EnqueueBeatAnalysis(key, path string) {
	if key == "" || path == "" || filepath.Ext(path) != ".mp3" {
		// Only MP3 decodes without cgo; other formats keep the fallback.
		return
	}
	startBeatWorker()

	beatMu.Lock()
	loadBeatsLocked()
	_, done := beatCache[key]
	busy := beatInFly[key]
	if !done && !busy {
		beatInFly[key] = true
	}
	beatMu.Unlock()
	if done || busy {
		return
	}

	select {
	case beatQueue <- beatJob{key: key, path: path}:
	default:
		beatMu.Lock()
		delete(beatInFly, key)
		beatMu.Unlock()
	}
}

func startBeatWorker() {
	beatOnce.Do(func() {
		go func() {
			for job := range beatQueue {
				func() {
					defer func() {
						// A malformed file must never take the worker down.
						if r := recover(); r != nil {
							beatMu.Lock()
							delete(beatInFly, job.key)
							beatMu.Unlock()
						}
					}()
					var (
						grid BeatGrid
						err  error
					)
					if job.url != "" {
						grid, err = analyzeBeatStream(job.url)
					} else {
						grid, err = analyzeBeatFile(job.path)
					}

					beatMu.Lock()
					delete(beatInFly, job.key)
					if err == nil && grid.BPM > 0 {
						grid.At = time.Now().UnixMilli()
						beatCache[job.key] = grid
						saveBeatsLocked()
					}
					beatMu.Unlock()
				}()
			}
		}()
	})
}

func beatFilePath() string {
	return filepath.Join(filepath.Dir(libraryPath()), "beats.json")
}

func loadBeatsLocked() {
	if beatLoaded {
		return
	}
	beatLoaded = true
	raw, err := os.ReadFile(beatFilePath())
	if err != nil {
		return
	}
	var stored map[string]BeatGrid
	if json.Unmarshal(raw, &stored) == nil && stored != nil {
		beatCache = stored
	}
}

func saveBeatsLocked() {
	// Worker-only writes to its own file, so finishing a track never rewrites
	// the library document that playback is reading.
	raw, err := json.Marshal(beatCache)
	if err != nil {
		return
	}
	tmp := beatFilePath() + ".tmp"
	if os.WriteFile(tmp, raw, 0o644) == nil {
		_ = os.Rename(tmp, beatFilePath())
	}
}

// analyzeBeatFile decodes a short window of an MP3 and derives its rhythm.
func analyzeBeatFile(path string) (BeatGrid, error) {
	f, err := os.Open(path)
	if err != nil {
		return BeatGrid{}, err
	}
	defer f.Close()

	dec, err := mp3.NewDecoder(f)
	if err != nil {
		return BeatGrid{}, err
	}
	rate := dec.SampleRate()

	// Skip the intro: slow fades and spoken openings wreck tempo estimates.
	skipBytes := int64(rate) * 2 * 2 * beatSkipMs / 1000
	if _, err := f.Seek(skipBytes, 0); err != nil {
		return BeatGrid{}, err
	}
	dec, err = mp3.NewDecoder(f)
	if err != nil {
		return BeatGrid{}, err
	}

	want := rate * 2 * 2 * beatMaxMs / 1000
	buf := make([]byte, 64*1024)
	samples := make([]float64, 0, want/4)
	read := 0
	for read < want {
		n, rerr := dec.Read(buf)
		if n > 0 {
			read += n
			// 16-bit little endian stereo: average the channels to mono.
			for i := 0; i+3 < n; i += 4 {
				l := int16(uint16(buf[i]) | uint16(buf[i+1])<<8)
				r := int16(uint16(buf[i+2]) | uint16(buf[i+3])<<8)
				samples = append(samples, float64(int32(l)+int32(r))/2)
			}
		}
		if rerr != nil || n == 0 {
			break
		}
	}
	if len(samples) < rate {
		return BeatGrid{}, os.ErrInvalid
	}
	return detectBeats(samples, rate), nil
}

// detectBeats is the pure part: audio in, grid out.
//
// Three refinements over a single-pass estimate:
//   - the loudest 40 s span is chosen instead of assuming the intro is skippable
//   - tempo is voted across three sub-windows, so one odd passage cannot decide
//   - beats come from dynamic programming, and the bar accent is measured, not
//     assumed to start on beat zero
func detectBeats(samples []float64, rate int) BeatGrid {
	frameRate := float64(rate) / float64(beatHop)
	if len(samples) < beatFrame*4 {
		return BeatGrid{}
	}

	win := make([]float64, beatFrame)
	for i := range win {
		win[i] = 0.5 - 0.5*math.Cos(2*math.Pi*float64(i)/float64(beatFrame-1))
	}

	spec := spectrogram(samples, win)
	full := percussiveOnsets(spec)
	if len(full) < 32 {
		return BeatGrid{}
	}

	// Pick the most active span: intros, outros and quiet breakdowns give bad
	// estimates, and where they sit differs per track.
	spanFrames := int(float64(beatWindowMs) * frameRate / 1000)
	if spanFrames > len(full) {
		spanFrames = len(full)
	}
	bestOff, bestSum := 0, -1.0
	for off := 0; off+spanFrames <= len(full); off += 8 {
		var s float64
		for i := off; i < off+spanFrames; i++ {
			s += full[i]
		}
		if s > bestSum {
			bestSum, bestOff = s, off
		}
	}
	env := full[bestOff : bestOff+spanFrames]

	// Vote tempo across thirds; the median rejects a single misleading passage.
	third := spanFrames / 3
	if third < 16 {
		return BeatGrid{}
	}
	periods := make([]float64, 0, 3)
	altBPM := 0.0
	confs := make([]float64, 0, 3)
	for part := 0; part < 3; part++ {
		from := part * third
		to := from + third
		if to > len(env) {
			to = len(env)
		}
		p, _, alt, c := estimateTempo(env[from:to], frameRate)
		if p > 0 {
			periods = append(periods, p)
			confs = append(confs, c)
			altBPM = alt
		}
	}
	if len(periods) == 0 {
		return BeatGrid{}
	}
	sortedP := append([]float64(nil), periods...)
	for i := 1; i < len(sortedP); i++ {
		for j := i; j > 0 && sortedP[j] < sortedP[j-1]; j-- {
			sortedP[j], sortedP[j-1] = sortedP[j-1], sortedP[j]
		}
	}
	period := sortedP[len(sortedP)/2]
	conf := 0.0
	for _, c := range confs {
		conf += c
	}
	conf /= float64(len(confs))

	frames := trackBeats(env, period)
	if len(frames) < 4 {
		return BeatGrid{}
	}

	beats := make([]int, 0, beatGridCap)
	for _, f := range frames {
		if len(beats) >= beatGridCap {
			break
		}
		beats = append(beats, (bestOff+f)*beatHop*1000/rate)
	}
	sort.Ints(beats)

	// Measure the bar phase: which position in the group of four carries the most
	// percussive energy. Assuming beat 0 starts the bar is wrong half the time.
	phaseSum := make([]float64, beatBar)
	for i, f := range frames {
		phaseSum[i%beatBar] += env[f]
	}
	barStart := 0
	for i := 1; i < beatBar; i++ {
		if phaseSum[i] > phaseSum[barStart] {
			barStart = i
		}
	}

	return BeatGrid{
		BPM:      math.Round((60*frameRate/period)*10) / 10,
		AltBPM:   math.Round(altBPM*10) / 10,
		Step:     int(math.Round(period * 1000 / frameRate)),
		Beats:    beats,
		Conf:     math.Round(conf*100) / 100,
		BarStart: barStart,
		BarEvery: beatBar,
	}
}

// fftMagnitudes is an iterative radix-2 FFT returning real and imaginary parts.
//
// Written out instead of taken as a dependency: it is the textbook algorithm,
// and keeping the build free of cgo is the whole constraint here.
func fftMagnitudes(x []float64) ([]float64, []float64) {
	n := len(x)
	re := make([]float64, n)
	im := make([]float64, n)
	copy(re, x)

	// Bit-reversal permutation.
	j := 0
	for i := 1; i < n; i++ {
		bit := n >> 1
		for ; j&bit != 0; bit >>= 1 {
			j ^= bit
		}
		j ^= bit
		if i < j {
			re[i], re[j] = re[j], re[i]
		}
	}

	for length := 2; length <= n; length <<= 1 {
		ang := -2 * math.Pi / float64(length)
		wr, wi := math.Cos(ang), math.Sin(ang)
		for i := 0; i < n; i += length {
			cr, ci := 1.0, 0.0
			for k := 0; k < length/2; k++ {
				ur, ui := re[i+k], im[i+k]
				vr := re[i+k+length/2]*cr - im[i+k+length/2]*ci
				vi := re[i+k+length/2]*ci + im[i+k+length/2]*cr
				re[i+k], im[i+k] = ur+vr, ui+vi
				re[i+k+length/2], im[i+k+length/2] = ur-vr, ui-vi
				cr, ci = cr*wr-ci*wi, cr*wi+ci*wr
			}
		}
	}
	return re, im
}

// SweepDownloadsForBeats queues every downloaded MP3 that has no grid yet.
//
// Without this, only tracks downloaded after the feature existed ever get
// analysed, so a library that predates it looks like the feature does not work.
// Runs once at startup, on the same background worker, and yields between files.
func SweepDownloadsForBeats(dir string) {
	startBeatWorker()
	go func() {
		entries, err := os.ReadDir(dir)
		if err != nil {
			return
		}
		for _, e := range entries {
			if e.IsDir() || filepath.Ext(e.Name()) != ".mp3" {
				continue
			}
			// Keyed by filename, which is what the downloader produces for a
			// track, so the app's lookup matches.
			EnqueueBeatAnalysis(strings.TrimSuffix(e.Name(), ".mp3"),
				filepath.Join(dir, e.Name()))
			time.Sleep(50 * time.Millisecond)
		}
	}()
}

// BeatStats reports how many tracks have a grid, for diagnostics.
func BeatStats() (total int, analysed int, withConfidence int) {
	startBeatWorker()
	beatMu.Lock()
	defer beatMu.Unlock()
	loadBeatsLocked()
	total = len(beatCache)
	for _, g := range beatCache {
		if g.BPM > 0 {
			analysed++
		}
		if g.Conf >= 0.25 {
			withConfidence++
		}
	}
	return total, analysed, withConfidence
}

// EnqueueBeatFromURL analyses the first stretch of a resolved stream.
//
// This is the path that removes the "must already be downloaded" limitation: the
// bytes are read, decoded and discarded, so nothing is written to disk and a
// track can be analysed the first time it plays.
func EnqueueBeatFromURL(key, url string) {
	if key == "" || url == "" {
		return
	}
	startBeatWorker()

	beatMu.Lock()
	loadBeatsLocked()
	_, done := beatCache[key]
	busy := beatInFly[key]
	if !done && !busy {
		beatInFly[key] = true
	}
	beatMu.Unlock()
	if done || busy {
		return
	}

	select {
	case beatQueue <- beatJob{key: key, url: url}:
	default:
		beatMu.Lock()
		delete(beatInFly, key)
		beatMu.Unlock()
	}
}

// analyzeBeatStream decodes a stream in memory and keeps only the samples.
//
// No temporary file: the response body is decoded as it arrives, and the samples
// are dropped once the grid is computed. The read stops as soon as enough audio
// has been seen, so a long track costs about forty seconds of transfer.
func analyzeBeatStream(url string) (BeatGrid, error) {
	req, err := os.CreateTemp("", "") // placeholder, removed below
	if err != nil {
		return BeatGrid{}, err
	}
	_ = req.Close()
	_ = os.Remove(req.Name())
	return analyzeBeatURL(url)
}

func analyzeBeatURL(url string) (BeatGrid, error) {
	// Enough mono samples for the longest analysed span.
	rateCap := 44100 * beatMaxMs / 1000
	client := newHTTPClient(20 * time.Second)
	resp, err := client.Get(url)
	if err != nil {
		return BeatGrid{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return BeatGrid{}, os.ErrInvalid
	}

	limit := int64(beatMaxMs) * 1000 // generous byte budget before decode caps it
	_ = limit
	samples, rate, derr := decodeMonoPCM(io.LimitReader(resp.Body, 8<<20), rateCap)
	if derr != nil {
		return BeatGrid{}, derr
	}
	if len(samples) < rate {
		return BeatGrid{}, os.ErrInvalid
	}
	return detectBeats(samples, rate), nil
}
