package chiptune

import (
	"strings"
	"testing"
)

func mustSong(t *testing.T, key, scale string, tempo int) Song {
	t.Helper()
	s, err := NewSong(key, scale, tempo)
	if err != nil {
		t.Fatalf("NewSong: %v", err)
	}
	return s
}

func TestParseKey(t *testing.T) {
	cases := map[string]int{"C": 0, "c#": 1, "Db": 1, "D": 2, " eb ": 3, "F#": 6, "Bb": 10, "B": 11}
	for in, want := range cases {
		got, err := ParseKey(in)
		if err != nil || got != want {
			t.Errorf("ParseKey(%q) = %d, %v; want %d", in, got, err, want)
		}
	}
	for _, bad := range []string{"", "H", "C##", "Cb"} {
		if _, err := ParseKey(bad); err != ErrBadKey {
			t.Errorf("ParseKey(%q) should fail", bad)
		}
	}
	if KeyName(13) != "C#" || KeyName(-1) != "B" {
		t.Errorf("KeyName wraps incorrectly")
	}
}

func TestFindScale(t *testing.T) {
	if _, err := FindScale("Dorian"); err != nil {
		t.Errorf("dorian should exist: %v", err)
	}
	if _, err := FindScale("lydian-augmented"); err != ErrBadScale {
		t.Errorf("unknown scale should fail")
	}
	if len(Scales()) != 8 {
		t.Errorf("expected 8 scales, got %d", len(Scales()))
	}
}

func TestValidateTrack(t *testing.T) {
	ok := []struct {
		track   int
		pattern string
	}{
		{Lead, EmptyTrack},
		{Lead, "0-2-4-..7---e-d.a9876543210....."},
		{Bass, "0---....4---....5---....4---...."},
		{Drums, "k.h.s.h.k.h.s.h.k.h.s.h.k.hks.ho"},
	}
	for _, c := range ok {
		if err := ValidateTrack(c.track, c.pattern); err != nil {
			t.Errorf("ValidateTrack(%d, %q) = %v", c.track, c.pattern, err)
		}
	}
	bad := []struct {
		track   int
		pattern string
		err     error
	}{
		{Lead, "0", ErrBadLength},
		{Lead, EmptyTrack + ".", ErrBadLength},
		{Lead, "-...............................", ErrBadSustain},
		{Lead, "0.-.............................", ErrBadSustain},
		{Lead, "f...............................", ErrBadSymbol},
		{Lead, "k...............................", ErrBadSymbol},
		{Drums, "0...............................", ErrBadSymbol},
		{Drums, "k-..............................", ErrBadSymbol},
		{4, EmptyTrack, ErrBadTrack},
		{-1, EmptyTrack, ErrBadTrack},
	}
	for _, c := range bad {
		if err := ValidateTrack(c.track, c.pattern); err != c.err {
			t.Errorf("ValidateTrack(%d, %q) = %v, want %v", c.track, c.pattern, err, c.err)
		}
	}
}

func TestSetStep(t *testing.T) {
	p, err := SetStep(Lead, EmptyTrack, 0, "4")
	if err != nil || p[0] != '4' {
		t.Fatalf("SetStep note: %q %v", p, err)
	}
	p, _ = SetStep(Lead, p, 1, "-")
	p, _ = SetStep(Lead, p, 2, "-")
	if !strings.HasPrefix(p, "4--.") {
		t.Fatalf("holds not set: %q", p)
	}
	// clearing the note also clears its holds
	p, err = SetStep(Lead, p, 0, ".")
	if err != nil || p != EmptyTrack {
		t.Fatalf("clear should cascade: %q %v", p, err)
	}
	if _, err := SetStep(Lead, EmptyTrack, 5, "-"); err != ErrBadSustain {
		t.Errorf("hold after rest must fail, got %v", err)
	}
	if _, err := SetStep(Lead, EmptyTrack, 32, "1"); err != ErrBadStep {
		t.Errorf("step 32 must fail")
	}
	if _, err := SetStep(Lead, EmptyTrack, 0, "12"); err != ErrBadSymbol {
		t.Errorf("multi-char symbol must fail")
	}
	if _, err := SetStep(Drums, EmptyTrack, 3, "s"); err != nil {
		t.Errorf("drum set: %v", err)
	}
}

func TestNewSongValidation(t *testing.T) {
	if _, err := NewSong("X", "major", 120); err != ErrBadKey {
		t.Errorf("bad key")
	}
	if _, err := NewSong("C", "nope", 120); err != ErrBadScale {
		t.Errorf("bad scale")
	}
	if _, err := NewSong("C", "major", 59); err != ErrBadTempo {
		t.Errorf("bad tempo low")
	}
	if _, err := NewSong("C", "major", 201); err != ErrBadTempo {
		t.Errorf("bad tempo high")
	}
	s := mustSong(t, "C", "major", 120)
	s.Tracks[Bass] = "bad"
	if err := s.Validate(); err == nil || !strings.HasPrefix(err.Error(), "Bass: ") {
		t.Errorf("track error should name the track, got %v", err)
	}
}

func TestPitchAndMIDI(t *testing.T) {
	s := mustSong(t, "C", "major", 120)
	// lead degree 0 is C5 = 72; degree 7 is one octave up
	if s.Pitch(Lead, 0) != 72 || s.Pitch(Lead, 7) != 84 || s.Pitch(Lead, 2) != 76 {
		t.Errorf("major pitches wrong: %d %d %d", s.Pitch(Lead, 0), s.Pitch(Lead, 7), s.Pitch(Lead, 2))
	}
	if s.Pitch(Bass, 0) != 48 || s.Pitch(Harmony, 0) != 60 {
		t.Errorf("track octaves wrong")
	}
	d := mustSong(t, "D", "pentatonic", 120)
	// pentatonic degree 5 wraps to the next octave root
	if d.Pitch(Lead, 5) != 74+12 || d.Pitch(Lead, 14) != 74+24+9 {
		t.Errorf("pentatonic wrap wrong: %d %d", d.Pitch(Lead, 5), d.Pitch(Lead, 14))
	}
	s.Tracks[Lead] = "0-." + strings.Repeat(".", 29)
	s.Tracks[Drums] = "ksho" + strings.Repeat(".", 28)
	m := s.MIDI(Lead)
	if m[0] != 72 || m[1] != Sustain || m[2] != Rest {
		t.Errorf("lead midi wrong: %v", m[:3])
	}
	dm := s.MIDI(Drums)
	if dm[0] != 36 || dm[1] != 38 || dm[2] != 42 || dm[3] != 46 || dm[4] != Rest {
		t.Errorf("drum midi wrong: %v", dm[:5])
	}
	if s.NoteCount() != 5 {
		t.Errorf("NoteCount = %d, want 5", s.NoteCount())
	}
	if s.DurationMillis() != 4000 {
		t.Errorf("32 steps at 120bpm should last 4000ms, got %d", s.DurationMillis())
	}
}

func TestABC(t *testing.T) {
	s := mustSong(t, "C", "major", 100)
	// C (2 steps) rest(2) E(4) ... last note F held across the bar line
	s.Tracks[Lead] = "0-..2---......3-" + "--..............."[:16]
	s.Tracks[Bass] = "0..............." + "0..............."
	s.Tracks[Drums] = "k...s..." + "k...s..." + "k...s..." + "k...s..."
	got := s.ABC("Test Tune", "g1abc")
	want := "X:1\nT:Test Tune\nC:g1abc\nM:4/4\nL:1/16\nQ:1/4=100\n%%score (1 2 3 4)\nK:C\n" +
		"V:1 name=\"Lead\" clef=treble\n%%MIDI program 80\nc2z2e4z6f2- | f2z14 |]\n" +
		"V:2 name=\"Harmony\" clef=treble\n%%MIDI program 81\nz16 | z16 |]\n" +
		"V:3 name=\"Bass\" clef=bass\n%%MIDI program 38\nC,z15 | C,z15 |]\n" +
		"V:4 name=\"Drums\" clef=perc\n%%MIDI channel 10\nC,,z3D,,z3C,,z3D,,z3 | C,,z3D,,z3C,,z3D,,z3 |]\n"
	if got != want {
		t.Errorf("ABC mismatch\n got: %q\nwant: %q", got, want)
	}
}

func TestABCAccidentals(t *testing.T) {
	// A minor harmonic has G#; in D blues the b5 is G#. Here: C# then C in
	// the same bar must print an explicit natural.
	notes := []int{61, 60}
	for len(notes) < Steps {
		notes = append(notes, Rest)
	}
	got := abcVoice(notes)
	if !strings.HasPrefix(got, "^C=Cz14 |") {
		t.Errorf("natural sign missing: %q", got)
	}
}

func TestJSON(t *testing.T) {
	s := mustSong(t, "A", "minor", 90)
	s.Tracks[Lead] = "0-" + strings.Repeat(".", 30)
	j := s.JSON(`"id":7`)
	for _, part := range []string{`{"id":7,"tempo":90`, `"key":"A"`, `"scale":"minor"`,
		`"midi":[81,-2,-1`, `{"name":"Drums","pattern":"................................"`} {
		if !strings.Contains(j, part) {
			t.Errorf("JSON missing %q in %s", part, j)
		}
	}
	if Quote("a\"b\\c\n") != `"a\"b\\c\u000a"` {
		t.Errorf("Quote = %s", Quote("a\"b\\c\n"))
	}
}

func TestContour(t *testing.T) {
	s := mustSong(t, "C", "major", 120)
	s.Tracks[Lead] = "0-.e" + strings.Repeat(".", 28)
	c := s.Contour()
	if !strings.HasPrefix(c, "▁▁·█·") {
		t.Errorf("contour = %q", c)
	}
}

func TestSVG(t *testing.T) {
	s := mustSong(t, "C", "major", 120)
	s.Tracks[Lead] = "0-2-4-" + strings.Repeat(".", 26)
	s.Tracks[Drums] = "k" + strings.Repeat(".", 31)
	svg := s.SVG(`<Tavern & "Song">`)
	if !strings.HasPrefix(svg, "<svg") || !strings.HasSuffix(svg, "</svg>") {
		t.Fatalf("not an svg document")
	}
	if strings.Contains(svg, "<Tavern") || !strings.Contains(svg, "&lt;Tavern &amp; &quot;Song&quot;&gt;") {
		t.Errorf("title must be escaped")
	}
	// 3 lead notes of width 2 steps (34px) + 1 kick
	if strings.Count(svg, `width="34"`) != 3 || strings.Count(svg, TrackColors[Drums]) != 1 {
		t.Errorf("unexpected note shapes")
	}
	img := s.SVGImage("x [y]")
	if !strings.HasPrefix(img, "![x y](data:image/svg+xml;base64,") {
		t.Errorf("bad markdown image prefix: %.60s", img)
	}
	empty := mustSong(t, "C", "major", 120)
	lo, hi := empty.pitchRange()
	if hi-lo < 12 {
		t.Errorf("empty song range too small")
	}
}
