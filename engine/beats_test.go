package musicflow

import (
	"math"
	"testing"
)

// The FFT is hand-written, so it gets its own check: a pure tone must land in
// the bin its frequency belongs to.
func TestFFTMagnitudesFindsToneBin(t *testing.T) {
	const n = 8192
	const rate = 44100.0
	const freq = 1000.0
	sig := make([]float64, n)
	for i := range sig {
		sig[i] = math.Sin(2 * math.Pi * freq * float64(i) / rate)
	}
	re, im := fftMagnitudes(sig)

	bestBin, bestMag := 0, 0.0
	for k := 1; k < n/2; k++ {
		if m := math.Hypot(re[k], im[k]); m > bestMag {
			bestBin, bestMag = k, m
		}
	}
	want := int(math.Round(freq * n / rate)); // 186
	if bestBin < want-2 || bestBin > want+2 {
		t.Fatalf("peak at bin %d, want about %d", bestBin, want)
	}
}

// A click track with a known tempo. Beats are where the pulse visualiser will
// land, so getting this wrong is immediately visible on screen.
func TestDetectBeatsOnClickTrack(t *testing.T) {
	const rate = 44100
	const bpm = 120
	const seconds = 20
	n := rate * seconds
	sig := make([]float64, n)

	period := float64(rate) * 60 / bpm
	for start := 0.0; start < float64(n)-100; start += period {
		// Short decaying burst: broadband, which is what an onset detector
		// is meant to pick out of a quiet background.
		for i := 0; i < 400; i++ {
			idx := int(start) + i
			if idx >= n {
				break
			}
			sig[idx] += math.Sin(float64(i)*0.7) * math.Exp(-float64(i)/60)
		}
	}

	grid := detectBeats(sig, rate)
	if grid.BPM <= 0 {
		t.Fatalf("no tempo detected on a clean click track")
	}
	// Half or double tempo are the classic octave errors; accept either and
	// insist only that the grid is evenly spaced and plausible.
	ok := false
	for _, target := range []float64{470, 530, 940, 1060} {
		if math.Abs(float64(grid.Step)-target) < target*0.06 {
			ok = true
		}
	}
	if !ok {
		t.Fatalf("step %d ms does not match 120 BPM or its octave (bpm %.1f)", grid.Step, grid.BPM)
	}
	if len(grid.Beats) < 10 {
		t.Fatalf("only %d beats found", len(grid.Beats))
	}
	// Beats follow the music, so spacing wobbles around the period rather than
	// being exactly constant. Allow a generous band and check it is tight enough
	// to look like a beat instead of scattered noise.
	for i := 1; i < len(grid.Beats); i++ {
		gap := grid.Beats[i] - grid.Beats[i-1]
		lo := float64(grid.Step) * 0.6
		hi := float64(grid.Step) * 1.6
		if float64(gap) < lo || float64(gap) > hi {
			t.Fatalf("gap %d ms is far from the %.0f ms period", gap, float64(grid.Step))
		}
	}
	if grid.Conf < 0.3 {
		t.Fatalf("confidence %.2f too low for a clean click track", grid.Conf)
	}
}

func TestDetectBeatsIgnoresSilence(t *testing.T) {
	grid := detectBeats(make([]float64, 44100*5), 44100)
	if grid.BPM != 0 || len(grid.Beats) != 0 {
		t.Fatalf("silence produced a grid: %+v", grid)
	}
}
