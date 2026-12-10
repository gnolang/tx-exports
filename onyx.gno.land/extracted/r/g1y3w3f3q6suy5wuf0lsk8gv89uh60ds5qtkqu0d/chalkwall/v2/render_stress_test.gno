package chalkwall

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// fillWorstCase paints adversarial noise: no two horizontal neighbours share
// a color, so the SVG renderer cannot merge any run (4096 sub-paths).
func fillWorstCase() {
	resetState()
	for y := 0; y < WallSize; y++ {
		for x := 0; x < WallSize; x++ {
			wall.Set(x, y, 1+(x+y*3)%8)
		}
	}
}

// These tests guard the read path against a "paint noise to break the UI"
// attack. Measured with `gno test -v` (v1.8.0-rc.1): worst-case home ≈ 0.8B
// gas, worst-case tile ≈ 0.6B gas, versus the 3B per-query budget
// (DefaultQueryMaxGas). An empty wall renders in ≈ 45M gas.

func TestWorstCaseHomeRenders(t *testing.T) {
	fillWorstCase()
	out := Render("")
	uassert.True(t, strings.Contains(out, "### 🎨 4096\npixels on the wall (100.0%)"))
	uassert.True(t, strings.Count(out, "](data:image/svg+xml;utf8,") == 1+WallSize/TileSize*WallSize/TileSize)
}

func TestWorstCaseTileRenders(t *testing.T) {
	fillWorstCase()
	out := Render("tile/3/3")
	uassert.True(t, strings.Contains(out, "256/256 painted"))
}
