package beam

import "testing"

// A 5x3 board: a white lantern facing east, a mirror that must flip, a crystal below.
const simple = "v1;5;3;.....;.....;.....;"

func TestParseEncodeRoundTrip(t *testing.T) {
	in := "v1;5;3;...............;S01W1-,M31?r,T32W-;m0h0"
	if _, err := Parse(in); err == nil {
		t.Fatal("expected an error for a bad orientation")
	}
	in = "v1;5;3;..........#....;S01W1-,M310r,T32W-;m1h0"
	l, err := Parse(in)
	if err != nil {
		t.Fatal(err)
	}
	if got := l.Encode(); got != in {
		t.Fatalf("round trip: got %q", got)
	}
}

func TestMirrorPuzzle(t *testing.T) {
	// Lantern at (0,1) shines east; mirror at (3,1) starts '/', sending light north.
	// Flipping it to '\' sends the light south onto the crystal at (3,2).
	l, err := Parse("v1;5;3;...............;S01W1-,M310r,T32W-;m0h0")
	if err != nil {
		t.Fatal(err)
	}
	if Trace(l, l.Pieces).Solved {
		t.Fatal("start position must not be solved")
	}
	cost, err := Verify(l, "r311")
	if err != nil || cost != 1 {
		t.Fatalf("want cost 1, got %d %v", cost, err)
	}
	if _, err := Verify(l, "r310"); err == nil {
		t.Fatal("unflipped mirror must fail")
	}
	if _, err := Verify(l, "r311,r310"); err == nil {
		t.Fatal("turning a piece twice must fail")
	}
}

func TestPlacement(t *testing.T) {
	// Lantern faces east along row 1; crystal at (2,0). Place a mirror '/' at (2,1).
	l, err := Parse("v1;4;3;............;S01W1-,T20W-;m1h0")
	if err != nil {
		t.Fatal(err)
	}
	cost, err := Verify(l, "p21m0")
	if err != nil || cost != 1 {
		t.Fatalf("want 1, got %d %v", cost, err)
	}
	if _, err := Verify(l, "p21m0,p31m0"); err == nil {
		t.Fatal("satchel has only one mirror")
	}
	if _, err := Verify(l, "p01m0"); err == nil {
		t.Fatal("cannot place on an occupied tile")
	}
	// A '\' placement costs two and sends light south, missing the crystal.
	if _, err := Verify(l, "p21m1"); err == nil {
		t.Fatal("wrong orientation must fail")
	}
}

func TestPrismAndMixing(t *testing.T) {
	// White light enters a prism heading east: red goes north, green east, blue south.
	l, err := Parse("v1;5;5;.........................;S02W1-,P22-,T20R-,T42G-,T24B-;m0h0")
	if err != nil {
		t.Fatal(err)
	}
	r := Trace(l, l.Pieces)
	if !r.Solved || r.Lit != 3 {
		t.Fatalf("prism split failed: %+v", r)
	}
	// Red and green lanterns meeting in one crystal make yellow.
	l, err = Parse("v1;5;5;.........................;S02R1-,S20G2-,T22Y-;m0h0")
	if err != nil {
		t.Fatal(err)
	}
	if !Trace(l, l.Pieces).Solved {
		t.Fatal("red + green should make yellow")
	}
}

func TestFilterAndHalfMirror(t *testing.T) {
	// White light: half-mirror at (2,1) sends a copy north to (2,0); the rest goes
	// east through a red glass at (3,1) onto a red crystal at (4,1).
	l, err := Parse("v1;5;3;...............;S01W1-,H210r,F31R-,T41R-,T20W-;m0h0")
	if err != nil {
		t.Fatal(err)
	}
	if !Trace(l, l.Pieces).Solved {
		t.Fatal("half-mirror and filter should light both crystals")
	}
}

func TestRockAndLoops(t *testing.T) {
	// A rock blocks the beam.
	l, err := Parse("v1;5;3;......##.......;S01W1-,T41W-;m0h0")
	if err != nil {
		t.Fatal(err)
	}
	if Trace(l, l.Pieces).Solved {
		t.Fatal("rock must block light")
	}
	// Four mirrors in a ring with a half-mirror feeding it must terminate.
	l, err = Parse("v1;6;6;....................................;S02W1-,H220-,M420-,M441-,M240-,T50W-;m0h0")
	if err != nil {
		t.Fatal(err)
	}
	_ = Trace(l, l.Pieces)
}

func TestSourceTurnCost(t *testing.T) {
	// Lantern faces north; crystal is west: three clockwise quarter turns.
	l, err := Parse("v1;3;3;.........;S11W0r,T01W-;m0h0")
	if err != nil {
		t.Fatal(err)
	}
	cost, err := Verify(l, "r113")
	if err != nil || cost != 3 {
		t.Fatalf("want 3, got %d %v", cost, err)
	}
}

var _ = simple
