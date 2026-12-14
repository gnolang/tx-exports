package marble

import (
	"strconv"
	"strings"
)

// Path draws samples as an SVG path fragment: an "l" command of relative
// moves in tenths of a unit, one per sample after the first. A room ends where
// the next begins, so fragments of consecutive rooms concatenate into one path.
// Each move is the difference of rounded positions, so rounding never adds up.
func Path(samples []Point) string {
	var b strings.Builder
	b.WriteString("l")
	px, py := Tenths(samples[0].X), Tenths(samples[0].Y)
	for _, p := range samples[1:] {
		x, y := Tenths(p.X), Tenths(p.Y)
		b.WriteString(" " + strconv.Itoa(x-px) + " " + strconv.Itoa(y-py))
		px, py = x, y
	}
	return b.String()
}

// Tenths converts a position to the tenths of a unit that Path uses.
func Tenths(v int) int { return v * 10 / Unit }
