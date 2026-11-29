package gnome

import (
	"strings"
	"testing"
)

func TestSVGDrawsAGnome(t *testing.T) {
	s := SVG(Look{Tone: 0, Eyes: 3, Hat: 2, Outfit: 1}, "happy", 160)
	for _, want := range []string{`<svg xmlns="http://www.w3.org/2000/svg"`, `width="160"`, coats[1], palette[0][1], `fill="#fbf6ee"`, `r="10" fill="#fff"`, eyeParts[3][0].d} {
		if !strings.Contains(s, want) {
			t.Fatalf("missing %q", want)
		}
	}
	if !strings.HasSuffix(s, "</svg>") {
		t.Fatal("not closed")
	}
}

func TestMoodsChangeTheFace(t *testing.T) {
	l := Look{Tone: 4, Eyes: 5, Hat: 1, Outfit: 2}
	if strings.Contains(SVG(l, "asleep", 0), eyeParts[5][0].d) {
		t.Fatal("a sleeper shows no open eyes")
	}
	if !strings.Contains(SVG(l, "ghost", 0), ghost[1]) || !strings.Contains(SVG(l, "ghost", 0), `opacity=".7"`) {
		t.Fatal("a ghost is pale")
	}
	if !strings.Contains(SVG(l, "sad", 0), "M54 84C64 56 84 22 144 19") {
		t.Fatal("a sad gnome's hat droops")
	}
}

func TestEveryLookRenders(t *testing.T) {
	for h := 0; h < Variants; h++ {
		s := SVG(Look{Tone: h, Eyes: h, Hat: h, Outfit: h}, "flat", 64)
		if len(s) < 800 || !strings.HasSuffix(s, "</svg>") {
			t.Fatalf("look %d broken", h)
		}
	}
	if SVG(Look{Tone: 99, Eyes: -3, Hat: 50, Outfit: 11}, "weird", 9999) == "" {
		t.Fatal("out-of-range input must still render")
	}
}

func TestDataURI(t *testing.T) {
	if !strings.HasPrefix(DataURI(Look{}, "happy", 64), "data:image/svg+xml;base64,") {
		t.Fatal("bad data uri")
	}
}
