package musicflow

import (
	"bytes"
	"encoding/binary"
	"math"
	"net/http/httptest"
	"testing"
)

// The ingest endpoint is what the Android and desktop decoders deliver into, so it
// is tested with the same synthetic click track the detector uses.
func TestBeatsIngestFromPCM(t *testing.T) {
	const rate = 22050
	const bpm = 120
	const seconds = 16

	raw := make([]byte, 0, rate*seconds*2)
	period := float64(rate) * 60 / bpm
	sig := make([]float64, rate*seconds)
	for start := 0.0; start < float64(len(sig))-400; start += period {
		for i := 0; i < 300; i++ {
			idx := int(start) + i
			if idx < len(sig) {
				sig[idx] += math.Sin(float64(i)*0.7) * math.Exp(-float64(i)/50)
			}
		}
	}
	for _, v := range sig {
		v = math.Max(-32768, math.Min(32767, v*8000))
		var b [2]byte
		binary.LittleEndian.PutUint16(b[:], uint16(int16(v)))
		raw = append(raw, b[0], b[1])
	}

	req := httptest.NewRequest("POST", "/beats/ingest?key=test-key&rate=22050", bytes.NewReader(raw))
	rec := httptest.NewRecorder()
	handleBeatsIngest(rec, req)

	if rec.Code != 200 {
		t.Fatalf("ingest returned %d: %s", rec.Code, rec.Body.String())
	}
	if _, ok := BeatGridFor("test-key"); !ok {
		t.Fatal("grid was not stored for the key")
	}
}
