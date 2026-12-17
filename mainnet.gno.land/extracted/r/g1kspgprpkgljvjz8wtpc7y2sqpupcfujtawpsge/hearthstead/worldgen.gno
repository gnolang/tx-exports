package hearthstead

// The world is generated, not stored: every tile's terrain comes from a few
// layers of power-of-two integer value noise over a fixed seed, so a 128x128
// world costs zero storage and every node computes the same land. Only what
// players build is kept in state.

const (
	WorldW    = 128
	WorldH    = 128
	worldSeed = 20261218
)

// Terrain kinds.
const (
	TGrass = iota
	TForest
	TMountain
	TWater
	TSand
	TFlowers
	numTerrain
)

var terrainNames = [numTerrain]string{"grass", "forest", "mountain", "water", "sand", "meadow"}

// Deterministic rare resource landmarks scattered across the 128x128 world
// (zero storage). Working within 1 tile grants +30% yield (and +1 bonus gold
// at a Gold Vein).
const (
	LNone = iota
	LAncientOak
	LGoldVein
	LFertileGlade
	LRichShoal
	numLandmarks
)

var landmarkNames = [numLandmarks]string{"", "Ancient Oak", "Gold Vein", "Fertile Glade", "Rich Shoal"}

// landmarkOnTile derives the rare landmark on tile (x, y) given its terrain t.
func landmarkOnTile(x, y, t int) int {
	if x < 4 || y < 4 || x >= WorldW-4 || y >= WorldH-4 {
		return LNone
	}
	h := hash32(x, y, worldSeed+7)
	switch t {
	case TForest:
		if h%53 == 0 {
			return LAncientOak
		}
	case TMountain:
		if h%43 == 0 {
			return LGoldVein
		}
	case TFlowers:
		if h%11 == 0 {
			return LFertileGlade
		}
	case TWater:
		if h%79 == 0 {
			return LRichShoal
		}
	}
	return LNone
}

// landmarkAt returns the rare landmark on tile (x, y), or LNone.
func landmarkAt(x, y int) int {
	return landmarkOnTile(x, y, terrainAt(x, y))
}

// nearLandmark reports whether landmark kind l lies within r tiles of (x, y).
func nearLandmark(x, y, r, l int) bool {
	if r == 1 {
		_, _, lm := scan3x3(x, y)
		return lm&(1<<uint(l)) != 0
	}
	for dy := -r; dy <= r; dy++ {
		for dx := -r; dx <= r; dx++ {
			if landmarkAt(x+dx, y+dy) == l {
				return true
			}
		}
	}
	return false
}

// scan3x3 evaluates terrain and landmarks once across the 3x3 neighbourhood of
// (x, y) using batch-lattice sampling (4x fewer hashes than 9x terrainAt).
func scan3x3(x, y int) (center int, terrMask uint32, lmMask uint32) {
	x0, y0, x1, y1 := x-1, y-1, x+1, y+1
	if x0 < 0 || y0 < 0 || x1 >= WorldW || y1 >= WorldH {
		for dy := -1; dy <= 1; dy++ {
			for dx := -1; dx <= 1; dx++ {
				wx, wy := x+dx, y+dy
				t := terrainAt(wx, wy)
				if dx == 0 && dy == 0 {
					center = t
				}
				terrMask |= 1 << uint(t)
				if l := landmarkOnTile(wx, wy, t); l != LNone {
					lmMask |= 1 << uint(l)
				}
			}
		}
		return center, terrMask, lmMask
	}
	fillLat := func(x0, y0, w, h, seed int) [9]int {
		var out [9]int
		s := uint32(seed) * 2246822519
		for dy := 0; dy < h; dy++ {
			uy := uint32(y0+dy)*668265263 + s
			row := dy * w
			for dx := 0; dx < w; dx++ {
				hc := uint32(x0+dx)*374761393 + uy
				hc = (hc ^ (hc >> 13)) * 1274126177
				out[row+dx] = int((hc ^ (hc >> 16)) >> 22)
			}
		}
		return out
	}
	e1x, e1y := x0>>4, y0>>4
	e1w, e1h := (x1>>4)-e1x+2, (y1>>4)-e1y+2
	latE1 := fillLat(e1x, e1y, e1w, e1h, worldSeed)

	e2x, e2y := x0>>3, y0>>3
	e2w, e2h := (x1>>3)-e2x+2, (y1>>3)-e2y+2
	latE2 := fillLat(e2x, e2y, e2w, e2h, worldSeed+1)
	latM := fillLat(e2x, e2y, e2w, e2h, worldSeed+3)

	rx, ry := x0>>5, y0>>5
	rw, rh := (x1>>5)-rx+2, (y1>>5)-ry+2
	latR := fillLat(rx, ry, rw, rh, worldSeed+2)

	for wy := y0; wy <= y1; wy++ {
		for wx := x0; wx <= x1; wx++ {
			e1 := sampleLattice(latE1[:], e1w, e1x, e1y, wx, wy, 4)
			e2 := sampleLattice(latE2[:], e2w, e2x, e2y, wx, wy, 3)
			elev := classifyElev(wx, wy, (2*e1+e2)/3)
			var t int
			switch {
			case elev < 330:
				t = TWater
			case elev > 700:
				t = TMountain
			default:
				rv := sampleLattice(latR[:], rw, rx, ry, wx, wy, 5)
				if rv > 496 && rv < 528 {
					t = TWater
				} else if elev < 370 {
					t = TSand
				} else {
					m := sampleLattice(latM[:], e2w, e2x, e2y, wx, wy, 3)
					if abs(wx-WorldW/2) < 6 && abs(wy-WorldH/2) < 6 {
						m -= 220
					}
					if m > 585 {
						t = TForest
					} else if hash32(wx, wy, worldSeed+4)%23 == 0 {
						t = TFlowers
					} else {
						t = TGrass
					}
				}
			}
			if wx == x && wy == y {
				center = t
			}
			terrMask |= 1 << uint(t)
			if l := landmarkOnTile(wx, wy, t); l != LNone {
				lmMask |= 1 << uint(l)
			}
		}
	}
	return center, terrMask, lmMask
}

// hash32 mixes a coordinate pair and a seed into 32 well-spread bits.
func hash32(x, y, seed int) uint32 {
	h := uint32(x)*374761393 + uint32(y)*668265263 + uint32(seed)*2246822519
	h = (h ^ (h >> 13)) * 1274126177
	return h ^ (h >> 16)
}

// lattice is a pseudo-random value in 0..1023 at a lattice point.
func lattice(x, y, seed int) int {
	h := uint32(x)*374761393 + uint32(y)*668265263 + uint32(seed)*2246822519
	h = (h ^ (h >> 13)) * 1274126177
	return int((h ^ (h >> 16)) >> 22)
}

// noiseP2 interpolates lattice values spaced (1<<shift) tiles apart for
// non-negative (x, y); result is in 0..1023.
func noiseP2(x, y, shift, seed int) int {
	scale := 1 << uint(shift)
	mask := scale - 1
	x0, y0 := x>>uint(shift), y>>uint(shift)
	fx, fy := x&mask, y&mask
	ix, iy := scale-fx, scale-fy

	s := uint32(seed) * 2246822519
	ux0, ux1 := uint32(x0)*374761393+s, uint32(x0+1)*374761393+s
	uy0, uy1 := uint32(y0)*668265263, uint32(y0+1)*668265263

	h := (ux0 + uy0)
	h = (h ^ (h >> 13)) * 1274126177
	v00 := int((h ^ (h >> 16)) >> 22)

	h = (ux1 + uy0)
	h = (h ^ (h >> 13)) * 1274126177
	v10 := int((h ^ (h >> 16)) >> 22)

	h = (ux0 + uy1)
	h = (h ^ (h >> 13)) * 1274126177
	v01 := int((h ^ (h >> 16)) >> 22)

	h = (ux1 + uy1)
	h = (h ^ (h >> 13)) * 1274126177
	v11 := int((h ^ (h >> 16)) >> 22)

	a := v00*ix + v10*fx
	b := v01*ix + v11*fx
	return (a*iy + b*fy) >> uint(shift*2)
}

func floorDiv(a, b int) int {
	q := a / b
	if a%b != 0 && (a < 0) != (b < 0) {
		q--
	}
	return q
}

func inWorld(x, y int) bool {
	return x >= 0 && y >= 0 && x < Span && y < Span && cellLand(x>>cellShift, y>>cellShift)
}

func abs(n int) int {
	if n < 0 {
		return -n
	}
	return n
}

func classifyElev(x, y, elev int) int {
	if edge := coastDistance(x, y); edge < coastBand {
		elev -= (coastBand - edge) * 60
	}
	// New land stands a little higher than the old coast, so most of it is dry.
	if x >= WorldW || y >= WorldH {
		elev += landRise
	}
	// Gently shape a habitable starter valley around the centre of the island
	// so newcomers spawn on open grass with forest, river and hills nearby.
	dx, dy := abs(x-WorldW/2), abs(y-WorldH/2)
	d := dx
	if dy > d {
		d = dy
	}
	if d < 10 {
		w := 10 - d
		elev = (elev*(10-w) + 490*w) / 10
	}
	return elev
}

// terrainAt is the natural terrain of a tile; outside the world is sea.
func terrainAt(x, y int) int {
	if !inWorld(x, y) {
		return TWater
	}
	elev := (2*noiseP2(x, y, 4, worldSeed) + noiseP2(x, y, 3, worldSeed+1)) / 3
	elev = classifyElev(x, y, elev)
	if elev < 330 {
		return TWater
	}
	if elev > 700 {
		return TMountain
	}
	// Rivers follow the mid-line of a slow noise field.
	river := noiseP2(x, y, 5, worldSeed+2)
	if river > 496 && river < 528 {
		return TWater
	}
	if elev < 370 {
		return TSand
	}
	moist := noiseP2(x, y, 3, worldSeed+3)
	if abs(x-WorldW/2) < 6 && abs(y-WorldH/2) < 6 {
		moist -= 220
	}
	if moist > 585 {
		return TForest
	}
	if hash32(x, y, worldSeed+4)%23 == 0 {
		return TFlowers
	}
	return TGrass
}

// buildLattice precomputes a rectangular slice of lattice points so batch
// terrain queries (viewport and minimap) hash each lattice corner once.
func buildLattice(x0, y0, w, h, seed int) []int {
	out := make([]int, w*h)
	s := uint32(seed) * 2246822519
	for dy := 0; dy < h; dy++ {
		uy := uint32(y0+dy)*668265263 + s
		row := dy * w
		for dx := 0; dx < w; dx++ {
			hc := uint32(x0+dx)*374761393 + uy
			hc = (hc ^ (hc >> 13)) * 1274126177
			out[row+dx] = int((hc ^ (hc >> 16)) >> 22)
		}
	}
	return out
}

func sampleLattice(lat []int, w, x0, y0, x, y, shift int) int {
	scale := 1 << uint(shift)
	mask := scale - 1
	gx := (x >> uint(shift)) - x0
	gy := (y >> uint(shift)) - y0
	fx, fy := x&mask, y&mask
	ix, iy := scale-fx, scale-fy
	i := gy*w + gx
	a := lat[i]*ix + lat[i+1]*fx
	b := lat[i+w]*ix + lat[i+w+1]*fx
	return (a*iy + b*fy) >> uint(shift*2)
}

// fillViewTerrain fills a ViewH x ViewW grid starting at (ox, oy), bit-identical
// to calling terrainAt on each tile while hashing each lattice corner once.
func fillViewTerrain(ox, oy int, terr *[ViewH][ViewW]int, used *[numTerrain]bool) {
	// Fast lattice bounds for clamped viewport inside [0..WorldW).
	x1, y1 := ox+ViewW-1, oy+ViewH-1
	if ox < 0 || oy < 0 || x1 >= WorldW || y1 >= WorldH {
		for r := 0; r < ViewH; r++ {
			for c := 0; c < ViewW; c++ {
				t := terrainAt(ox+c, oy+r)
				terr[r][c] = t
				used[t] = true
			}
		}
		return
	}
	e1x, e1y := ox>>4, oy>>4
	e1w, e1h := (x1>>4)-e1x+2, (y1>>4)-e1y+2
	latE1 := buildLattice(e1x, e1y, e1w, e1h, worldSeed)

	e2x, e2y := ox>>3, oy>>3
	e2w, e2h := (x1>>3)-e2x+2, (y1>>3)-e2y+2
	latE2 := buildLattice(e2x, e2y, e2w, e2h, worldSeed+1)
	latM := buildLattice(e2x, e2y, e2w, e2h, worldSeed+3)

	rx, ry := ox>>5, oy>>5
	rw, rh := (x1>>5)-rx+2, (y1>>5)-ry+2
	latR := buildLattice(rx, ry, rw, rh, worldSeed+2)

	for r := 0; r < ViewH; r++ {
		wy := oy + r
		for c := 0; c < ViewW; c++ {
			wx := ox + c
			e1 := sampleLattice(latE1, e1w, e1x, e1y, wx, wy, 4)
			e2 := sampleLattice(latE2, e2w, e2x, e2y, wx, wy, 3)
			elev := classifyElev(wx, wy, (2*e1+e2)/3)
			var t int
			switch {
			case elev < 330:
				t = TWater
			case elev > 700:
				t = TMountain
			default:
				rv := sampleLattice(latR, rw, rx, ry, wx, wy, 5)
				if rv > 496 && rv < 528 {
					t = TWater
				} else if elev < 370 {
					t = TSand
				} else {
					m := sampleLattice(latM, e2w, e2x, e2y, wx, wy, 3)
					if abs(wx-WorldW/2) < 6 && abs(wy-WorldH/2) < 6 {
						m -= 220
					}
					if m > 585 {
						t = TForest
					} else if hash32(wx, wy, worldSeed+4)%23 == 0 {
						t = TFlowers
					} else {
						t = TGrass
					}
				}
			}
			terr[r][c] = t
			used[t] = true
		}
	}
}

func walkable(t int) bool { return t != TWater && t != TMountain }

func buildableTerrain(t int) bool { return t == TGrass || t == TFlowers || t == TSand }

// spawnPoint is the n-th arrival's starting tile: grass or meadow picked
// pseudo-randomly in a square around the world centre that widens as the
// village grows, so newcomers spread out. It costs a few terrain lookups
// however many villagers there are.
func spawnPoint(n int) (int, int) {
	cx, cy := WorldW/2, WorldH/2
	r := 6 + isqrt(4*n)
	if r > WorldW/2-8 {
		r = WorldW/2 - 8
	}
	for try := 0; try < 48; try++ {
		h := hash32(n, try, worldSeed+5)
		x := cx - r + int(h%uint32(2*r+1))
		y := cy - r + int((h>>16)%uint32(2*r+1))
		if t := terrainAt(x, y); t == TGrass || t == TFlowers {
			return x, y
		}
	}
	// Practically never: fall back to the nearest grass to the centre.
	for d := 0; d < WorldW/2; d++ {
		for dx := -d; dx <= d; dx++ {
			for _, dy := range []int{-d, d} {
				if t := terrainAt(cx+dx, cy+dy); t == TGrass || t == TFlowers {
					return cx + dx, cy + dy
				}
			}
		}
	}
	return cx, cy
}

func isqrt(n int) int {
	r := 0
	for (r+1)*(r+1) <= n {
		r++
	}
	return r
}
