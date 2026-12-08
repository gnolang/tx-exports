package lode

// The rules engine: the daily cave and the route simulator. Everything here is
// deterministic, so the cave for a given day is the same for every player, and
// web/engine.js reproduces it exactly (engine_test.gno pins both to the same
// test vectors).

const (
	W = 9 // columns
	H = 9 // rows

	StartOil   = 20
	StartPicks = 2
	StepCost   = 1
	DigCost    = 3 // a step into rock, swinging a pick
	GemValue   = 10
	GeodeValue = 30
	FlaskOil   = 6
	MaxRoute   = 120
)

// Tiles, one byte each in the 81-byte cave string (row by row, top first).
const (
	Rock  = '#'
	Floor = '.'
	Gem   = 'g'
	Geode = 'G'
	Flask = 'o'
	Start = 'S'
	Exit  = 'E'
)

// Run outcomes.
const (
	Escaped    = "escaped"     // reached the ladder
	LanternOut = "lantern-out" // ran out of oil on the way
)

// rng is splitmix64: tiny, fast, and easy to reproduce in JavaScript with BigInt.
type rng struct{ s uint64 }

func (r *rng) next() uint64 {
	r.s += 0x9E3779B97F4A7C15
	z := r.s
	z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ^ (z >> 27)) * 0x94D049BB133111EB
	return z ^ (z >> 31)
}

// intn returns a number in [0, n).
func (r *rng) intn(n int) int { return int(r.next() % uint64(n)) }

const salt = 0x4C414E5445524E21 // "LANTERN!"

// Cave builds day `day`'s cave. Days count from the Unix epoch (UTC).
func Cave(day int) string {
	for k := 0; k < 64; k++ {
		c := build(((uint64(day) * 0x100000001B3) ^ salt) + uint64(k)*0x9E3779B97F4A7C15)
		d := shortest(c)
		if d >= 9 && d <= 14 {
			return c
		}
	}
	return build(uint64(day) ^ salt) // practically unreachable; still always solvable
}

func build(seed uint64) string {
	r := &rng{s: seed}
	g := make([]byte, W*H)
	for i := range g {
		g[i] = Rock
	}
	sy, ey := r.intn(H), r.intn(H)
	x, y := 0, sy
	g[y*W+x] = Floor
	// A guaranteed path: a wandering walk from the left wall to the exit on the right.
	for steps := 0; (x != W-1 || y != ey) && steps < 400; steps++ {
		switch d := r.intn(4); {
		case d < 2 && x < W-1:
			x++
		case d == 2 && y > 0:
			y--
		case d == 3 && y < H-1:
			y++
		default:
			if y < ey {
				y++
			} else if y > ey {
				y--
			} else if x < W-1 {
				x++
			}
		}
		g[y*W+x] = Floor
	}
	// Open more of the cave.
	for i := range g {
		if g[i] == Rock && r.intn(100) < 42 {
			g[i] = Floor
		}
	}
	g[sy*W] = Start
	g[ey*W+W-1] = Exit
	// Treasure on open floor: five gems and two oil flasks.
	place(r, g, Gem, 5)
	place(r, g, Flask, 2)
	// The geode is buried in a rock face next to open floor: only a pick reaches it.
	for tries := 0; tries < 400; tries++ {
		i := r.intn(W * H)
		if i%W == 0 || g[i] != Rock {
			continue
		}
		open := false
		for _, n := range neighbours(i%W, i/W) {
			if g[n] == Floor {
				open = true
			}
		}
		if open {
			g[i] = Geode
			break
		}
	}
	return string(g)
}

func place(r *rng, g []byte, t byte, n int) {
	for tries := 0; n > 0 && tries < 400; tries++ {
		i := r.intn(W * H)
		if g[i] == Floor && i%W != 0 {
			g[i] = t
			n--
		}
	}
}

func neighbours(x, y int) []int {
	var out []int
	if y > 0 {
		out = append(out, (y-1)*W+x)
	}
	if y < H-1 {
		out = append(out, (y+1)*W+x)
	}
	if x > 0 {
		out = append(out, y*W+x-1)
	}
	if x < W-1 {
		out = append(out, y*W+x+1)
	}
	return out
}

// shortest is the fewest steps from S to E without breaking rock, or -1.
func shortest(c string) int {
	s, e := -1, -1
	for i := 0; i < len(c); i++ {
		if c[i] == Start {
			s = i
		} else if c[i] == Exit {
			e = i
		}
	}
	dist := make([]int, len(c))
	for i := range dist {
		dist[i] = -1
	}
	dist[s] = 0
	q := []int{s}
	for len(q) > 0 {
		i := q[0]
		q = q[1:]
		if i == e {
			return dist[i]
		}
		for _, n := range neighbours(i%W, i/W) {
			if dist[n] < 0 && c[n] != Rock && c[n] != Geode {
				dist[n] = dist[i] + 1
				q = append(q, n)
			}
		}
	}
	return -1
}

// Result is what a route earns.
type Result struct {
	Status   string // Escaped or LanternOut
	Score    int    // treasure + 2 per drop of oil left; 0 unless Escaped
	Treasure int
	Oil      int
	Picks    int
	Steps    int
	Path     []int // cells visited, start first
}

// Simulate plays `route` (letters U, D, L, R) through cave `c`. It returns an
// error string for a route that breaks the rules (walls without picks, leaving
// the cave, moves after escaping, stopping short of the ladder); running out of
// oil is a legal, scoreless run.
func Simulate(c string, route string) (Result, string) {
	if len(route) == 0 {
		return Result{}, "empty route"
	}
	if len(route) > MaxRoute {
		return Result{}, "route too long"
	}
	g := []byte(c)
	pos := -1
	for i := 0; i < len(g); i++ {
		if g[i] == Start {
			pos = i
		}
	}
	res := Result{Oil: StartOil, Picks: StartPicks, Path: []int{pos}}
	for k := 0; k < len(route); k++ {
		x, y := pos%W, pos/W
		switch route[k] {
		case 'U', 'u':
			y--
		case 'D', 'd':
			y++
		case 'L', 'l':
			x--
		case 'R', 'r':
			x++
		default:
			return Result{}, "use only the letters U, D, L and R"
		}
		if x < 0 || x >= W || y < 0 || y >= H {
			return Result{}, "the route walks out of the cave"
		}
		n := y*W + x
		cost := StepCost
		if g[n] == Rock || g[n] == Geode { // dig through
			if res.Picks == 0 {
				return Result{}, "no pick swings left to break the rock"
			}
			res.Picks--
			cost = DigCost
		}
		if res.Oil < cost {
			res.Status = LanternOut
			res.Oil = 0
			res.Score = 0
			return res, ""
		}
		res.Oil -= cost
		res.Steps++
		pos = n
		res.Path = append(res.Path, pos)
		switch g[n] {
		case Gem:
			res.Treasure += GemValue
		case Geode:
			res.Treasure += GeodeValue
		case Flask:
			res.Oil += FlaskOil
		case Exit:
			if k != len(route)-1 {
				return Result{}, "the route keeps going after the ladder"
			}
			res.Status = Escaped
			res.Score = res.Treasure + 2*res.Oil
			return res, ""
		}
		if g[n] != Exit {
			g[n] = Floor
		}
	}
	return Result{}, "the route stops before the ladder"
}
