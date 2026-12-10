package musicflow

import "math"

// Signal processing for beat detection.
//
// Separated from beats.go so the readable orchestration there is not buried
// under the numeric work. Everything is plain Go arithmetic: no cgo, no model,
// and cheap enough to run once per downloaded track.

// spectrogram returns log magnitudes, frames x (frame/2) bins.
func spectrogram(samples []float64, win []float64) [][]float64 {
	frame := len(win)
	n := 1 + (len(samples)-frame)/beatHop
	if n < 1 {
		return nil
	}
	out := make([][]float64, n)
	buf := make([]float64, frame)
	for f := 0; f < n; f++ {
		off := f * beatHop
		for i := 0; i < frame; i++ {
			buf[i] = samples[off+i] * win[i]
		}
		re, im := fftMagnitudes(buf)
		row := make([]float64, frame/2)
		for k := range row {
			row[k] = math.Log1p(math.Hypot(re[k], im[k]))
		}
		out[f] = row
	}
	return out
}

// medianOf copies and sorts a small window; the slices are tiny so this is
// cheaper than a selection algorithm.
func medianOf(v []float64) float64 {
	if len(v) == 0 {
		return 0
	}
	cp := append([]float64(nil), v...)
	sortFloats(cp)
	return cp[len(cp)/2]
}

func sortFloats(v []float64) {
	// Insertion sort: windows are at most ~17 entries.
	for i := 1; i < len(v); i++ {
		for j := i; j > 0 && v[j] < v[j-1]; j-- {
			v[j], v[j-1] = v[j-1], v[j]
		}
	}
}

// percussiveOnsets separates percussive from harmonic energy, then measures how
// much percussive energy appeared since the previous frame.
//
// A plain spectral-flux detector fires on melody and chord changes too. Median
// filtering along time keeps the sustained part (harmonic), filtering along
// frequency keeps the sharp part (percussive); the difference is what a drum hit
// looks like. This is the standard HPSS trick and it is what makes the pulse
// follow the beat instead of the singing.
func percussiveOnsets(spec [][]float64) []float64 {
	if len(spec) < 3 {
		return nil
	}
	frames := len(spec)
	bins := len(spec[0])
	const halfT = 8 // ~90 ms of context along time
	const halfF = 8 // neighbouring bins for the percussive estimate

	energy := make([]float64, frames)
	prev := make([]float64, bins)
	col := make([]float64, 0, 2*halfT+1)
	band := make([]float64, 0, 2*halfF+1)

	for f := 0; f < frames; f++ {
		var sum float64
		for b := 0; b < bins; b++ {
			// Harmonic estimate: median over time at this bin.
			col = col[:0]
			for t := f - halfT; t <= f+halfT; t++ {
				if t >= 0 && t < frames {
					col = append(col, spec[t][b])
				}
			}
			harm := medianOf(col)

			// Percussive estimate: median across frequency in this frame.
			band = band[:0]
			for k := b - halfF; k <= b+halfF; k++ {
				if k >= 0 && k < bins {
					band = append(band, spec[f][k])
				}
			}
			perc := medianOf(band)

			// Keep the part that is sharp but not sustained.
			v := math.Min(spec[f][b], perc)
			if v < harm {
				v = 0
			}
			sum += v
		}
		// Half-wave rectified difference: only increases are onsets.
		if f > 0 && sum > prev[0] {
			energy[f] = sum - prev[0]
		}
		prev[0] = sum
	}

	// Normalise so the tempo and DP stages see comparable magnitudes.
	max := 0.0
	for _, v := range energy {
		if v > max {
			max = v
		}
	}
	if max > 0 {
		for i := range energy {
			energy[i] /= max
		}
	}
	return energy
}

// estimateTempo finds the beat period from the onset envelope.
//
// Autocorrelation alone prefers slower tempi and confuses octaves, so the score
// is weighted by a prior centred on 120 BPM. The second-best peak gives a
// confidence: a clean rhythm produces one dominant period, a wash of noise does
// not.
func estimateTempo(env []float64, frameRate float64) (period float64, bpm float64, altBPM float64, confidence float64) {
	n := len(env)
	if n < 16 {
		return 0, 0, 0, 0
	}
	minLag := int(math.Floor(frameRate * 60 / beatMaxBPM))
	maxLag := int(math.Ceil(frameRate * 60 / beatMinBPM))
	if minLag < 2 {
		minLag = 2
	}
	if maxLag > n-2 {
		maxLag = n - 2
	}
	if maxLag <= minLag {
		return 0, 0, 0, 0
	}

	ac := make([]float64, maxLag+1)
	for lag := minLag; lag <= maxLag; lag++ {
		var s float64
		for i := 0; i+lag < n; i++ {
			s += env[i] * env[i+lag]
		}
		ac[lag] = s / float64(n-lag)
	}

	// Prior: a broad Gaussian in log2 tempo space around 120 BPM.
	const centre = 120.0
	const sigmaOct = 0.7
	scored := make([]float64, maxLag+1)
	best, bestLag := -1.0, 0
	for lag := minLag; lag <= maxLag; lag++ {
		if ac[lag] <= 0 {
			continue
		}
		candidate := 60 * frameRate / float64(lag)
		oct := math.Log2(candidate / centre)
		prior := math.Exp(-(oct * oct) / (2 * sigmaOct * sigmaOct))
		scored[lag] = ac[lag] * prior
		if scored[lag] > best {
			best, bestLag = scored[lag], lag
		}
	}
	if bestLag == 0 {
		return 0, 0, 0, 0
	}

	// Octave check: if double or triple the lag scores nearly as well, the slower
	// reading is usually the real beat.
	for _, d := range []int{2, 3} {
		if lag := bestLag * d; lag <= maxLag && scored[lag] > best*0.85 {
			best, bestLag = scored[lag], lag
			break
		}
	}

	// Confidence: how far the winner stands above everything unrelated to it.
	second := 0.0
	for lag := minLag; lag <= maxLag; lag++ {
		if lag > bestLag-3 && lag < bestLag+3 {
			continue
		}
		if scored[lag] > second {
			second = scored[lag]
		}
	}
	if best > 0 && second >= 0 {
		confidence = (best - second) / best
	}
	if confidence < 0 {
		confidence = 0
	}
	if confidence > 1 {
		confidence = 1
	}

	period = float64(bestLag)
	bpm = 60 * frameRate / period
	// The same peak one octave away, reported so the visual can prefer whichever
	// reads closer to a dancing tempo.
	if bestLag*2 <= maxLag {
		altBPM = 30 * frameRate / period
	} else if bestLag > minLag*2 {
		altBPM = 120 * frameRate / period
	} else {
		altBPM = bpm
	}
	return period, bpm, altBPM, confidence
}

// trackBeats picks actual beat positions with dynamic programming.
//
// Drawing evenly spaced beats from one anchor drifts away from the music as soon
// as the tempo moves. The DP walks the onset envelope and prefers paths whose
// spacing stays near the estimated period, but lets individual beats land where
// the energy actually is.
func trackBeats(env []float64, period float64) []int {
	n := len(env)
	if n < 4 || period < 2 {
		return nil
	}
	minLag := int(period * 0.72)
	if minLag < 2 {
		minLag = 2
	}
	maxLag := int(period*1.38) + 1

	const tightness = 6.0
	score := make([]float64, n)
	prev := make([]int, n)
	for i := 0; i < n; i++ {
		best, bestPrev := math.Inf(-1), -1
		for lag := minLag; lag <= maxLag && lag <= i; lag++ {
			r := math.Log(float64(lag) / period)
			s := score[i-lag] - tightness*r*r
			if s > best {
				best, bestPrev = s, i-lag
			}
		}
		if bestPrev >= 0 {
			score[i] = env[i] + best
			prev[i] = bestPrev
		} else {
			score[i] = env[i]
			prev[i] = -1
		}
	}

	end := 0
	for i := 1; i < n; i++ {
		if score[i] > score[end] {
			end = i
		}
	}

	beats := make([]int, 0, n)
	for i := end; i >= 0; i = prev[i] {
		beats = append(beats, i)
		if prev[i] < 0 {
			break
		}
	}
	for l, r := 0, len(beats)-1; l < r; l, r = l+1, r-1 {
		beats[l], beats[r] = beats[r], beats[l]
	}
	return beats
}
