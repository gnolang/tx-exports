package atlas

import (
	"strings"
	"testing"
)

func TestSurveySVG(t *testing.T) {
	cells := []Cell{
		{Pos{0, 0}, KindHouse, 0},
		{Pos{1, 0}, KindLiving, 1},
		{Pos{1, 1}, KindChamber, 2},
		{Pos{-1, 0}, KindSealed, 3},
	}
	svg := SurveySVG(cells, Pos{1, 0}, true)
	if !strings.HasPrefix(svg, "<svg") || !strings.HasSuffix(svg, "</svg>") {
		t.Fatal("not an svg document")
	}
	// bounding box: x -2..2, y -1..2 => 5x4 cells
	if !strings.Contains(svg, `width="150" height="120"`) {
		t.Errorf("unexpected size in %s", svg[:120])
	}
	// two passages (0,0)-(1,0) and (1,0)-(1,1) plus (-1,0)-(0,0): 3 passages x 2 strokes
	if n := strings.Count(svg, `stroke-dasharray="2 3"`); n != 3 {
		t.Errorf("want 3 passages, got %d", n)
	}
	if !strings.Contains(svg, `fill="#c46a12"`) {
		t.Error("lantern missing")
	}
	if strings.Count(svg, "<text") != 4 {
		t.Error("every room needs its number")
	}
}

func TestSurveyEmptyAndNoLantern(t *testing.T) {
	svg := SurveySVG(nil, Origin, false)
	if strings.Contains(svg, "#c46a12") {
		t.Error("lantern drawn when hidden")
	}
	if !strings.Contains(svg, `width="90" height="90"`) {
		t.Error("empty survey should still show the 3x3 around the origin")
	}
}

func TestSurveyImage(t *testing.T) {
	img := SurveyImage("map", []Cell{{Origin, KindHouse, 0}}, Origin, true)
	if !strings.HasPrefix(img, "![map](data:image/svg+xml;base64,") || !strings.HasSuffix(img, ")") {
		t.Errorf("bad image markdown: %.60s", img)
	}
}
