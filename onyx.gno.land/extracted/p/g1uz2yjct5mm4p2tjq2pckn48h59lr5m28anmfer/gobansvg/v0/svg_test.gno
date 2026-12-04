package gobansvg

import (
	"encoding/base64"
	"strings"
	"testing"
)

type fake struct {
	n     int
	cells map[[2]int]uint8
}

func (f fake) Size() int         { return f.n }
func (f fake) At(x, y int) uint8 { return f.cells[[2]int{x, y}] }

func count(s, sub string) int { return strings.Count(s, sub) }

func TestEmptyBoards(t *testing.T) {
	for _, c := range []struct{ n, stars int }{{9, 5}, {13, 9}, {19, 9}} {
		s := SVG(fake{n: c.n}, Options{Last: [2]int{-1, -1}})
		if !strings.HasPrefix(s, `<svg xmlns="http://www.w3.org/2000/svg" width="360"`) || !strings.HasSuffix(s, `</svg>`) {
			t.Fatalf("%d: not an svg document", c.n)
		}
		if got := count(s, "<line "); got != 2*c.n {
			t.Fatalf("%d: %d grid lines", c.n, got)
		}
		if got := count(s, `class="star"`); got != c.stars {
			t.Fatalf("%d: %d star points", c.n, got)
		}
		if got := count(s, "<text "); got != 2*c.n {
			t.Fatalf("%d: %d labels", c.n, got)
		}
		if count(s, `class="stone"`) != 0 || count(s, `class="last"`) != 0 {
			t.Fatalf("%d: empty board has marks", c.n)
		}
		if strings.Contains(s, ">I<") {
			t.Fatal("column I must be skipped")
		}
	}
}

func TestStonesAndMarks(t *testing.T) {
	b := fake{n: 9, cells: map[[2]int]uint8{{2, 2}: 1, {3, 2}: 2, {4, 4}: 2}}
	owner := make([]uint8, 81)
	owner[0] = 1  // empty point owned by black
	owner[40] = 1 // dead white stone at (4,4) counted for black
	owner[2*9+2] = 1
	s := SVG(b, Options{
		Pixels:    200,
		Last:      [2]int{3, 2},
		Dead:      [][2]int{{4, 4}},
		Owner:     owner,
		Highlight: [][2]int{{3, 2}},
	})
	if count(s, `class="stone"`) != 3 || count(s, `fill="#111" stroke="#000"`) != 1 {
		t.Fatalf("stones: %s", s)
	}
	if count(s, `class="last"`) != 1 || !strings.Contains(s, `class="last" cx="`) {
		t.Fatal("last-move marker missing")
	}
	if count(s, `class="dead"`) != 1 || count(s, `opacity="0.45"`) != 1 {
		t.Fatal("dead mark missing")
	}
	// Territory squares only on empty or dead points: (0,0) and the dead stone, not the live black stone.
	if got := count(s, `class="terr"`); got != 2 {
		t.Fatalf("territory squares: %d", got)
	}
	if count(s, `class="target"`) != 1 {
		t.Fatal("highlight missing")
	}
	if !strings.Contains(s, `width="200"`) {
		t.Fatal("pixel size ignored")
	}
}

func TestLastMarkerIgnoredOffBoardOrEmpty(t *testing.T) {
	b := fake{n: 9, cells: map[[2]int]uint8{}}
	for _, l := range [][2]int{{-1, -1}, {9, 0}, {4, 4}} {
		if count(SVG(b, Options{Last: l}), `class="last"`) != 0 {
			t.Fatalf("marker drawn for %v", l)
		}
	}
}

func TestDataURL(t *testing.T) {
	svg := SVG(fake{n: 9}, Options{Last: [2]int{-1, -1}})
	u := DataURL(svg)
	const pre = "data:image/svg+xml;base64,"
	if !strings.HasPrefix(u, pre) || strings.ContainsAny(u, " \n") {
		t.Fatal("data url must be base64 with no spaces")
	}
	raw, err := base64.StdEncoding.DecodeString(u[len(pre):])
	if err != nil || string(raw) != svg {
		t.Fatal("round trip")
	}
}
