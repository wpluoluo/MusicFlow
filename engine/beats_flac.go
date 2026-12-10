package musicflow

import (
	"bufio"
	"io"

	"github.com/hajimehoshi/go-mp3"
	"github.com/mewkiz/flac"
)

// Decoding dispatch.
//
// The sources do not agree on a format: measured, netease serves MP3, kuwo serves
// AAC and migu serves FLAC. Supporting only MP3 covered one source in four, which
// is why the pulse appeared to do nothing at all.
//
// MP3 and FLAC both have pure-Go decoders, so both are handled here. AAC still
// needs a platform decoder and is left to the caller.

// decodeMonoPCM reads audio from r and returns mono samples plus the sample rate.
//
// The format is sniffed from the first four bytes rather than from a file
// extension, because a stream URL often carries none.
func decodeMonoPCM(r io.Reader, maxSamples int) ([]float64, int, error) {
	br := bufio.NewReaderSize(r, 1<<16)

	head, _ := br.Peek(4)
	if len(head) == 4 && string(head) == "fLaC" {
		return decodeFlacMono(br, maxSamples)
	}
	return decodeMp3Mono(br, maxSamples)
}

func decodeMp3Mono(r io.Reader, maxSamples int) ([]float64, int, error) {
	dec, err := mp3.NewDecoder(r)
	if err != nil {
		return nil, 0, err
	}
	rate := dec.SampleRate()

	out := make([]float64, 0, maxSamples)
	buf := make([]byte, 64*1024)
	for len(out) < maxSamples {
		n, rerr := dec.Read(buf)
		if n > 0 {
			for i := 0; i+3 < n; i += 4 {
				l := int16(uint16(buf[i]) | uint16(buf[i+1])<<8)
				r := int16(uint16(buf[i+2]) | uint16(buf[i+3])<<8)
				out = append(out, float64(int32(l)+int32(r))/2)
				if len(out) >= maxSamples {
					break
				}
			}
		}
		if rerr != nil || n == 0 {
			break
		}
	}
	return out, rate, nil
}

func decodeFlacMono(r io.Reader, maxSamples int) ([]float64, int, error) {
	stream, err := flac.New(r)
	if err != nil {
		return nil, 0, err
	}
	rate := int(stream.Info.SampleRate)
	channels := int(stream.Info.NChannels)

	out := make([]float64, 0, maxSamples)
	for len(out) < maxSamples {
		frame, ferr := stream.Next()
		if ferr == io.EOF {
			break
		}
		if ferr != nil {
			return out, rate, nil // keep what was decoded; a truncated tail is fine
		}
		if len(frame.Subframes) == 0 {
			continue
		}
		top := frame.Subframes[0].Samples
		usable := channels
		if len(frame.Subframes) < usable {
			usable = len(frame.Subframes)
		}
		for i := range top {
			var sum float64
			for c := 0; c < usable; c++ {
				if i < len(frame.Subframes[c].Samples) {
					sum += float64(frame.Subframes[c].Samples[i])
				}
			}
			out = append(out, sum/float64(usable))
			if len(out) >= maxSamples {
				break
			}
		}
	}
	return out, rate, nil
}
