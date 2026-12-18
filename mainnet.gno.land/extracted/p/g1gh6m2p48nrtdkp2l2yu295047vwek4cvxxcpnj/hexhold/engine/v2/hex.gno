package engine

// Hexes use axial coordinates (q, r) with the centre at (0, 0). A map of
// radius R holds every hex within R steps of the centre. Hexes are numbered
// row by row: r from -R to R, q ascending inside a row.

// NumDirs is the number of neighbours of a hex.
const NumDirs = 6

// TileCount is the number of hexes on a map of the given radius.
func TileCount(radius int) int { return 3*radius*(radius+1) + 1 }

// Distance is the number of steps between two hexes.
func Distance(q1, r1, q2, r2 int) int {
	dq, dr := q1-q2, r1-r2
	return (abs(dq) + abs(dr) + abs(dq+dr)) / 2
}

// Index returns the number of the hex at (q, r), or -1 if it is off the map.
func Index(radius, q, r int) int {
	if Distance(q, r, 0, 0) > radius {
		return -1
	}
	return rowStart(radius, r) + q - firstQ(radius, r)
}

// Coord returns the axial coordinates of hex i, which must be on the map.
func Coord(radius, i int) (q, r int) {
	r = -radius
	for r < radius && i >= rowStart(radius, r+1) {
		r++
	}
	return firstQ(radius, r) + i - rowStart(radius, r), r
}

// Neighbor returns the hex next to i in direction d (0 to 5), or -1 at the
// edge of the map.
func Neighbor(radius, i, d int) int {
	q, r := Coord(radius, i)
	switch d {
	case 0:
		q++
	case 1:
		q++
		r--
	case 2:
		r--
	case 3:
		q--
	case 4:
		q--
		r++
	default:
		r++
	}
	return Index(radius, q, r)
}

// Adjacent reports whether hexes a and b share an edge.
func Adjacent(radius, a, b int) bool {
	qa, ra := Coord(radius, a)
	qb, rb := Coord(radius, b)
	return Distance(qa, ra, qb, rb) == 1
}

// rotate turns hex i by 60 degrees around the centre.
func (w *World) rotate(i int) int {
	q, r := w.Coord(i)
	return w.Index(-r, q+r)
}

func firstQ(radius, r int) int {
	if r < 0 {
		return -radius - r
	}
	return -radius
}

// rowStart is the number of hexes in the rows above row r.
func rowStart(radius, r int) int {
	y := r + radius
	if y <= radius {
		return y*(radius+1) + y*(y-1)/2
	}
	below := 2*radius + 1 - y // rows from r to the last one
	return TileCount(radius) - below*(radius+1) - below*(below-1)/2
}

func abs(v int) int {
	if v < 0 {
		return -v
	}
	return v
}
