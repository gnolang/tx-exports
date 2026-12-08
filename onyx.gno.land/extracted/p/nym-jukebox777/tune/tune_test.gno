package tune

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const demo = `bpm=112;key=A;scale=minor
kick=x...x...x...x...
snare=....x.......x...
hat=..x...x...x...x.
bass=1...1.5.4...4.3.
lead=5-3-1...3-5-6...`

func TestParseDemo(t *testing.T) {
	tn, err := Parse(demo)
	urequire.NoError(t, err)
	uassert.Equal(t, 112, tn.BPM)
	uassert.Equal(t, 9, tn.Key)
	uassert.Equal(t, "minor", tn.Scale)
	// 16-step tracks are repeated to fill both bars.
	uassert.Equal(t, "x...x...x...x...x...x...x...x...", tn.Kick)
	uassert.Equal(t, Steps, len(tn.Lead))
}

func TestRoundTrip(t *testing.T) {
	tn := MustParse(demo)
	again, err := Parse(tn.String())
	urequire.NoError(t, err)
	uassert.Equal(t, tn.String(), again.String())
	uassert.True(t, strings.HasPrefix(tn.String(), "bpm=112;key=A;scale=minor;kick="))
}

func TestSeparatorsAndCase(t *testing.T) {
	tn, err := Parse("BPM: 90 ; Key: bb ; Scale: PENTA ; kick = x... x... | x... x... ; lead=1-2-3-5-........")
	urequire.NoError(t, err)
	uassert.Equal(t, 10, tn.Key)
	uassert.Equal(t, "penta", tn.Scale)
	uassert.Equal(t, strings.Repeat(".", Steps), tn.Snare) // missing tracks rest
}

func TestParseErrors(t *testing.T) {
	cases := []struct {
		in  string
		err error
	}{
		{"key=C;scale=major;kick=x...x...x...x...", ErrMissing},
		{"bpm=59;key=C;scale=major;kick=x...x...x...x...", ErrBPM},
		{"bpm=181;key=C;scale=major;kick=x...x...x...x...", ErrBPM},
		{"bpm=fast;key=C;scale=major;kick=x...x...x...x...", ErrBPM},
		{"bpm=100;key=H;scale=major;kick=x...x...x...x...", ErrKey},
		{"bpm=100;key=C;scale=lydian;kick=x...x...x...x...", ErrScale},
		{"bpm=100;key=C;scale=major;kick=x...x...", ErrLength},
		{"bpm=100;key=C;scale=major;kick=x...o...x...x...", ErrDrumStep},
		{"bpm=100;key=C;scale=major;lead=1...0...1...1...", ErrMelodyStep},
		{"bpm=100;key=C;scale=major;lead=-...1...1...1...", ErrHold},
		{"bpm=100;key=C;scale=major;lead=1..-1...1...1...", ErrHold},
		{"bpm=100;key=C;scale=major;kick=................", ErrSilent},
		{"bpm=100;key=C;scale=major;drums=x...x...x...x...", ErrUnknownField},
		{"bpm=100;bpm=90;key=C;scale=major;kick=x...x...x...x...", ErrDuplicate},
		{"bpm=100;key=C;scale=major;just words", ErrUnknownField},
		{strings.Repeat("x", MaxInputLen+1), ErrTooLong},
	}
	for _, c := range cases {
		_, err := Parse(c.in)
		uassert.ErrorIs(t, err, c.err, c.in)
	}
}

func TestTiming(t *testing.T) {
	tn := MustParse("bpm=120;key=C;scale=major;kick=x...x...x...x...")
	// Two bars of 4/4 at 120 bpm = 8 beats * 500 ms.
	uassert.Equal(t, int64(4000), tn.LoopMs())
	uassert.Equal(t, int64(32000), tn.PlayMs(8))
	uassert.Equal(t, 8, tn.Notes())
}

func TestPitch(t *testing.T) {
	uassert.Equal(t, 0, Semitone("major", 1))
	uassert.Equal(t, 11, Semitone("major", 7))
	uassert.Equal(t, 12, Semitone("major", 8)) // wraps to the octave
	uassert.Equal(t, 12, Semitone("penta", 6))
	uassert.Equal(t, 19, Semitone("penta", 9))

	tn := MustParse(demo)
	uassert.Equal(t, 36+9, tn.MIDI("bass", 0))   // A2
	uassert.Equal(t, 60+9+7, tn.MIDI("lead", 0)) // degree 5 of A minor = E5
	uassert.Equal(t, -1, tn.MIDI("lead", 1))     // hold
	uassert.Equal(t, -1, tn.MIDI("kick", 0))     // not melodic
	uassert.Equal(t, -1, tn.MIDI("lead", 99))
}

func TestScore(t *testing.T) {
	tn := MustParse(demo)
	svg := tn.Score(DefaultPalette)
	uassert.True(t, strings.HasPrefix(svg, "<svg "))
	uassert.True(t, strings.HasSuffix(svg, "</svg>"))
	uassert.True(t, strings.Contains(svg, "LEAD"))
	md := tn.ScoreMarkdown("score", DefaultPalette)
	uassert.True(t, strings.HasPrefix(md, "![score](data:image/svg+xml;base64,"))
}

func TestFixed(t *testing.T) {
	uassert.Equal(t, "12.34", fixed(1234))
	uassert.Equal(t, "12.3", fixed(1230))
	uassert.Equal(t, "12.05", fixed(1205))
	uassert.Equal(t, "12", fixed(1200))
	uassert.Equal(t, "-0.5", fixed(-50))
}

func TestJSON(t *testing.T) {
	q := Quote("a\"b\\c\n\x01<")
	uassert.True(t, strings.HasSuffix(q, "u0001"+"\\"+"u003c\""), q)
	uassert.True(t, strings.HasPrefix(q, "\"a\\\"b\\\\c\\n"), q)
	uassert.Equal(t, `"naïve"`, Quote("naïve"))
	js := MustParse(demo).JSON()
	uassert.True(t, strings.Contains(js, `"bpm":112`))
	uassert.True(t, strings.Contains(js, `"key":"A"`))
	uassert.True(t, strings.Contains(js, `"loopMs":4285`))
}
