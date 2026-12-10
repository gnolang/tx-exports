package seedbeat

import (
	"strings"
	"testing"
)

func TestFromSeedAndEncodeDecode(t *testing.T) {
	for i := uint64(1); i <= 10; i++ {
		p := FromSeed(i * 1337)
		if err := p.Validate(); err != nil {
			t.Fatalf("seed %d produced invalid patch: %v", i, err)
		}
		enc := p.Encode()
		dec, err := Decode(enc)
		if err != nil {
			t.Fatalf("decode failed for %q: %v", enc, err)
		}
		if dec != p {
			t.Fatalf("roundtrip mismatch: got %+v, want %+v", dec, p)
		}
	}
}

func TestValidateRejectsBadInputs(t *testing.T) {
	p := FromSeed(42)
	p.Symmetry = 5
	if err := p.Validate(); err == nil {
		t.Fatal("expected symmetry=5 to fail validation")
	}
	p = FromSeed(42)
	p.BPM = 200
	if err := p.Validate(); err == nil {
		t.Fatal("expected bpm=200 to fail validation")
	}
	p = FromSeed(42)
	p.LeadMask = 0
	p.BassMask = 0
	if err := p.Validate(); err == nil {
		t.Fatal("expected empty sequencer masks to fail validation")
	}
}

func TestDecodeRejectsNarrowingOverflow(t *testing.T) {
	if _, err := Decode("260:0:0:0:96:4:0:9249:1011:1"); err == nil {
		t.Fatal("expected overflowing symmetry to fail before uint8 conversion")
	}
	if _, err := Decode("4:0:0:0:65632:4:0:9249:1011:1"); err == nil {
		t.Fatal("expected overflowing BPM to fail before uint16 conversion")
	}
}

func TestRemixDeterminismAndValidity(t *testing.T) {
	a := FromSeed(101)
	b := FromSeed(202)
	c1 := Remix(a, b, 999)
	c2 := Remix(a, b, 999)
	if c1 != c2 {
		t.Fatalf("Fold is not deterministic: %+v != %+v", c1, c2)
	}
	if err := c1.Validate(); err != nil {
		t.Fatalf("folded child invalid: %v", err)
	}
	if c1.Seed == a.Seed || c1.Seed == b.Seed {
		t.Fatalf("expected child seed to differ from parents")
	}
}

func TestRenderSVGAndMarkdown(t *testing.T) {
	p := FromSeed(777)
	svgStr := RenderSVG(p, 2)
	if !strings.HasPrefix(svgStr, "<svg ") || !strings.HasSuffix(svgStr, "</svg>") {
		t.Fatalf("unexpected SVG wrapper: %q", svgStr[:40])
	}
	if !strings.Contains(svgStr, "<polygon ") {
		t.Fatal("expected emblem polygons in SVG output")
	}
	if !strings.Contains(svgStr, "GEN 2") {
		t.Fatal("expected generation stamp in SVG output")
	}
	md := RenderMarkdown(p, 2, "Pattern #1")
	if !strings.HasPrefix(md, "![Pattern #1](data:image/svg+xml;base64,") {
		t.Fatalf("unexpected markdown data URI: %q", md[:50])
	}
}
