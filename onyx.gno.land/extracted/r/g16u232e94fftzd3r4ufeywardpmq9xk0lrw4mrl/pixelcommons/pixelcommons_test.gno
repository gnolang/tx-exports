package pixelcommons

import (
	"strings"
	"testing"
)

func reset() {
	for i := range pixels {
		pixels[i] = 0
	}
	epoch = 1
	epochStart = 0
	epochPaints = 0
	totalPaints = 0
	treasury = 0
	gallery = nil
	dayOf = map[string]int64{}
	paintsOf = map[string]int{}
	epochSeen = map[string]int{}
	contribCnt = 0
	lastPaintAt = 0
}

func TestPackingRoundTrip(t *testing.T) {
	reset()
	setPixel(0, 0, 15)
	setPixel(31, 31, 9)
	setPixel(16, 0, 3)
	setPixel(15, 0, 12)
	if PixelAt(0, 0) != 15 || PixelAt(31, 31) != 9 || PixelAt(16, 0) != 3 || PixelAt(15, 0) != 12 {
		t.Fatalf("packing round-trip failed: %d %d %d %d",
			PixelAt(0, 0), PixelAt(31, 31), PixelAt(16, 0), PixelAt(15, 0))
	}
	if PixelAt(1, 0) != 0 || PixelAt(-1, 0) != -1 || PixelAt(32, 0) != -1 {
		t.Fatalf("neighbor/bounds wrong")
	}
	setPixel(0, 0, 0)
	if PixelAt(0, 0) != 0 {
		t.Fatalf("clearing a pixel failed")
	}
}

func TestSeedDrawsMug(t *testing.T) {
	reset()
	seed()
	nonBlank := 0
	for y := 0; y < Height; y++ {
		for x := 0; x < Width; x++ {
			if PixelAt(x, y) != 0 {
				nonBlank++
			}
		}
	}
	if nonBlank < 50 {
		t.Fatalf("seed too small: %d pixels", nonBlank)
	}
}

func TestPriceCurve(t *testing.T) {
	if PriceFor(0) != 0 || PriceFor(1) != 1000 || PriceFor(2) != 2000 ||
		PriceFor(3) != 4000 || PriceFor(10) != 512000 {
		t.Fatalf("price curve wrong: %d %d %d %d %d",
			PriceFor(0), PriceFor(1), PriceFor(2), PriceFor(3), PriceFor(10))
	}
}

func TestPaintFreeFirstPixel(cur realm, t *testing.T) {
	reset()
	epochStart = 1 << 62 // no rollover during test (time is small in tests? guard below)
	epochStart = 0
	// Use a far-future epochStart relative to test clock by rolling logic:
	// maybeRollover only fires when now >= epochStart+EpochLength, and the
	// test clock starts near genesis, so epochStart=0 is safe for 7 days.
	msg := Paint(cross(cur), 5, 5, 2)
	if PixelAt(5, 5) != 2 {
		t.Fatalf("pixel not painted")
	}
	if epochPaints != 1 || totalPaints != 1 || contribCnt != 1 {
		t.Fatalf("counters wrong: %d %d %d", epochPaints, totalPaints, contribCnt)
	}
	if !strings.Contains(msg, "1000ugnot") {
		t.Fatalf("message should quote next price: %q", msg)
	}
}

func TestBounds(t *testing.T) {
	reset()
	// Paint panics out of bounds (a crossing panic cannot be recovered in
	// tests); PixelAt is the read-side guard and must report -1.
	if PixelAt(32, 0) != -1 || PixelAt(0, 32) != -1 || PixelAt(-1, -1) != -1 {
		t.Fatalf("bounds guard wrong")
	}
}

func TestRolloverSnapshots(t *testing.T) {
	reset()
	seed()
	setPixel(1, 1, 2)
	epochPaints = 7
	contribCnt = 3
	maybeRollover(EpochLength + 1)
	if epoch != 2 || len(gallery) != 1 {
		t.Fatalf("rollover failed: epoch=%d gallery=%d", epoch, len(gallery))
	}
	s := gallery[0]
	if s.Epoch != 1 || s.Paints != 7 || s.Contributors != 3 || s.Hash == "" {
		t.Fatalf("snapshot wrong: %+v", s)
	}
	if epochPaints != 0 || contribCnt != 0 {
		t.Fatalf("counters not reset")
	}
	// Fresh canvas is re-seeded, user pixel gone.
	if PixelAt(1, 1) != 0 {
		t.Fatalf("canvas not cleared on rollover")
	}
}

func TestRenderRoutes(t *testing.T) {
	reset()
	seed()
	home := Render("")
	if !strings.Contains(home, "Pixel Commons") || !strings.Contains(home, "Epoch:") {
		t.Fatalf("home render missing pieces")
	}
	svg := Render("svg")
	if !strings.HasPrefix(svg, "<svg") || !strings.Contains(svg, "</svg>") {
		t.Fatalf("svg render malformed")
	}
	if !strings.Contains(Render("gallery"), "gallery") {
		t.Fatalf("gallery render missing")
	}
	if !strings.Contains(Render("help"), "Paint") {
		t.Fatalf("help render missing")
	}
}

func TestHashChangesWithCanvas(t *testing.T) {
	reset()
	h1 := canvasHash()
	setPixel(3, 3, 5)
	if canvasHash() == h1 {
		t.Fatalf("hash did not change after paint")
	}
}
