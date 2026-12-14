// Package growth holds Budwood's growth rules and drawing: a tree from a few
// integer traits, the same tree in the realm (gnoweb) and in the browser.
//
// Integers only. Division truncates toward zero, hashing wraps on 32 bits and
// the sine is a table, so the output is identical in Gno and in JavaScript
// (prototype/first-frame/grow.mjs and draw.mjs repeat these rules; shared test
// vectors keep them equal).
//
// Coordinates: root at (0, 0), y grows downward, one unit is about 0.1 screen px.
package growth

const (
	MaxAge        = 7   // generations a tree grows
	MaxGrafts     = 4   // cuttings one tree can carry
	LimitSegments = 440 // 431 is the most MaxAge can produce, so the limit never cuts wood
	LimitFlowers  = 260
	LimitLeaves   = 110

	Spacing = 190 // closest two blossom centres may sit
	Clear   = 150 // closest a new branch may pass to another
	BudStem = 96  // a bud stands on a stem of 96 percent of a unit radius

	ScionMin = 1100 // a cutting is at least this long when it is bound, even on a short stock

	noCut = 1 << 30
)

// wood kinds
const (
	kBole = iota
	kLimb
	kSprout
	kScion
)

// Habit is how a tree holds its limbs.
type Habit struct {
	Leader, Lateral    int
	AngleLo, AngleHi   int
	UpLeader, UpLateral int
	DroopFrom, Droop   int
	Third              int
}

var Habits = [3]Habit{
	{Leader: 85, Lateral: 70, AngleLo: 28, AngleHi: 40, UpLeader: 24, UpLateral: 12, DroopFrom: 99, Droop: 0, Third: 30},
	{Leader: 83, Lateral: 76, AngleLo: 46, AngleHi: 64, UpLeader: 16, UpLateral: 5, DroopFrom: 99, Droop: 0, Third: 30},
	{Leader: 84, Lateral: 76, AngleLo: 42, AngleHi: 58, UpLeader: 12, UpLateral: 0, DroopFrom: 4, Droop: 30, Third: 14},
}

// side views of a blossom, three sizes; a stem of 94 percent of the radius
var sideR = [3]int{112, 136, 166}
var sideStem = [3]int{105, 127, 156}

// sin(0..90 degrees) * 10000
var sinTable = [91]int{0, 175, 349, 523, 698, 872, 1045, 1219, 1392, 1564, 1736, 1908, 2079, 2250, 2419, 2588, 2756, 2924, 3090, 3256,
	3420, 3584, 3746, 3907, 4067, 4226, 4384, 4540, 4695, 4848, 5000, 5150, 5299, 5446, 5592, 5736, 5878, 6018, 6157, 6293,
	6428, 6561, 6691, 6820, 6947, 7071, 7193, 7314, 7431, 7547, 7660, 7771, 7880, 7986, 8090, 8192, 8290, 8387, 8480, 8572,
	8660, 8746, 8829, 8910, 8988, 9063, 9135, 9205, 9272, 9336, 9397, 9455, 9511, 9563, 9613, 9659, 9703, 9744, 9781, 9816,
	9848, 9877, 9903, 9925, 9945, 9962, 9976, 9986, 9994, 9998, 10000}

func div(a, b int) int { return a / b }

func imin(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func imax(a, b int) int {
	if a > b {
		return a
	}
	return b
}

func clamp(v, lo, hi int) int { return imin(imax(v, lo), hi) }

func isin(d int) int {
	d %= 360
	if d < 0 {
		d += 360
	}
	if d <= 90 {
		return sinTable[d]
	}
	if d <= 180 {
		return sinTable[180-d]
	}
	if d <= 270 {
		return -sinTable[d-180]
	}
	return -sinTable[360-d]
}

func icos(d int) int { return isin(d + 90) }

// along returns the offset of len units in direction deg.
func along(ln, deg int) (int, int) {
	return div(icos(deg)*ln, 10000), div(isin(deg)*ln, 10000)
}

func isqrt(n int) int {
	if n < 2 {
		return n
	}
	x := n
	y := div(x+1, 2)
	for y < x {
		x = y
		y = div(x+div(n, x), 2)
	}
	return x
}

// mix is a 32-bit hash of (seed, node, salt). Each draw is keyed by the node,
// not by call order, so wood that has grown never moves when the tree ages.
func mix(seed uint32, node int, salt int) uint32 {
	h := seed ^ (uint32(node) * 0x9e3779b1)
	h = h ^ (uint32(salt) * 0x85ebca6b)
	h = (h ^ (h >> 16)) * 0x7feb352d
	h = (h ^ (h >> 15)) * 0x846ca68b
	return h ^ (h >> 16)
}

// Mix is mix for other packages: a hash of three numbers.
func Mix(seed uint32, node int, salt int) uint32 { return mix(seed, node, salt) }

func pick(seed uint32, node, salt, lo, hi int) int {
	return lo + int(mix(seed, node, salt)%uint32(hi-lo+1))
}

// sign is 1 when the low bit of the hash is set, else -1.
func sign(h uint32) int {
	if h&1 == 1 {
		return 1
	}
	return -1
}

// toward turns heading a toward target by pct percent.
func toward(a, target, pct int) int {
	d := (((target-a)%360)+540)%360 - 180
	return a + div(d*pct, 100)
}

// degrees a segment's wood has turned from its chord at t: about 0.115 per unit of bend
func turn(bend, t int) int { return div(bend*(1000-2*t)*115, 1000000) }

// bezPoint is a point on the quadratic curve (x0 y0) (cx cy) (x1 y1) at t / 1000.
func bezPoint(x0, y0, cx, cy, x1, y1, t int) (int, int) {
	u := 1000 - t
	return div(u*u*x0+2*u*t*cx+t*t*x1, 1000000), div(u*u*y0+2*u*t*cy+t*t*y1, 1000000)
}

func area(ax, ay, bx, by, px, py int) int { return (bx-ax)*(py-ay) - (by-ay)*(px-ax) }

func split(p, q int) bool { return (p > 0 && q < 0) || (p < 0 && q > 0) }

// crosses reports whether piece a-b properly crosses piece c-d.
func crosses(ax, ay, bx, by, cx, cy, dx, dy int) bool {
	return split(area(ax, ay, bx, by, cx, cy), area(ax, ay, bx, by, dx, dy)) &&
		split(area(cx, cy, dx, dy, ax, ay), area(cx, cy, dx, dy, bx, by))
}

// gap is the squared distance from point p to the straight piece a-b.
func gap(px, py, ax, ay, bx, by int) int {
	dx := bx - ax
	dy := by - ay
	l := dx*dx + dy*dy
	t := 0
	if l != 0 {
		t = imin(imax(div(((px-ax)*dx+(py-ay)*dy)*1000, l), 0), 1000)
	}
	qx := ax + div(dx*t, 1000) - px
	qy := ay + div(dy*t, 1000) - py
	return qx*qx + qy*qy
}
