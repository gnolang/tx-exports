package marble

// Layouts is how many sets of bells a builder can choose from under one parent.
const Layouts = 3

// bands keep one bell high, one in the middle and one low.
var bands = [3][2]int{{17, 27}, {34, 45}, {52, 63}}

// Bells hangs the three bells of a room built under parent, top to bottom, in
// whole units. The parent's id and the layout decide them, so nobody picks an
// easy place. Neighbours are at least 24 units apart sideways, so one straight
// fall can't ring them all.
func Bells(parent, layout int) []Point {
	h := (parent*7919 + layout*104729 + 1) % 2147483647
	draw := func(lo, hi int) int {
		h = h * 48271 % 2147483647
		return lo + h/1024%(hi-lo+1)
	}
	for i := 0; i < 4; i++ { // neighbouring ids start out alike
		draw(0, 1)
	}
	bells := make([]Point, len(bands))
	for i, band := range bands {
		x := draw(9, 91)
		if i > 0 {
			prev := bells[i-1].X
			if gap := x - prev; gap > -24 && gap < 24 {
				if prev < 50 {
					x = prev + 24 + draw(0, 12)
				} else {
					x = prev - 24 - draw(0, 12)
				}
			}
		}
		bells[i] = Point{x, draw(band[0], band[1])}
	}
	return bells
}
