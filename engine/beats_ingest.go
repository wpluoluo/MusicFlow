package musicflow

import (
	"encoding/binary"
	"io"
	"net/http"
	"strconv"
	"time"
)

// Ingestion point for audio decoded elsewhere.
//
// AAC has no pure-Go decoder, and adding cgo would break the Android build. So the
// platforms decode with their own hardware decoders -- MediaCodec on Android,
// libmpv on desktop -- and hand the raw samples here. This endpoint is the single
// seam both of them plug into, which keeps the analysis code shared and testable.
//
// Body: raw PCM, signed 16-bit little endian, mono. Query: key, rate (Hz).
func handleBeatsIngest(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	key := q.Get("key")
	if key == "" {
		http.Error(w, "missing key", http.StatusBadRequest)
		return
	}
	rate, _ := strconv.Atoi(q.Get("rate"))
	if rate < 8000 || rate > 96000 {
		rate = 44100
	}

	// 60 s of 16-bit mono at 96 kHz is the ceiling; anything larger is a mistake.
	raw, err := io.ReadAll(io.LimitReader(r.Body, 60*96000*2))
	if err != nil || len(raw) < rate {
		http.Error(w, "not enough samples", http.StatusBadRequest)
		return
	}

	samples := make([]float64, 0, len(raw)/2)
	for i := 0; i+1 < len(raw); i += 2 {
		samples = append(samples, float64(int16(binary.LittleEndian.Uint16(raw[i:]))))
	}

	grid := detectBeats(samples, rate)
	if grid.BPM <= 0 {
		http.Error(w, "no rhythm found", http.StatusUnprocessableEntity)
		return
	}
	grid.At = time.Now().UnixMilli()

	beatMu.Lock()
	loadBeatsLocked()
	beatCache[key] = grid
	saveBeatsLocked()
	beatMu.Unlock()

	writeJSON(w, grid)
}
