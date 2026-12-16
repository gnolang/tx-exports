// Package marble is the physics of Racket: a marble falling through a room of
// ramps and bells, in integers only so that every machine computes the same room.
//
// reference/marble.py in the repository is the definition and
// testdata/vectors.json holds the cases every implementation must reproduce.
// All values are in 1/1024 of a unit. Division truncates toward zero.
package marble

import "strconv"

const (
	Unit   = 1024       // one unit
	RoomW  = 100 * Unit // a room is 100 units wide
	RoomH  = 75 * Unit  // and 75 tall; y grows downward
	Radius = 3 * Unit   // marble radius

	// MaxSteps is how long a marble gets to leave a room.
	MaxSteps = 900

	gravity     = 14
	maxSpeed    = 2000
	sampleEvery = 5
	reach       = 6 * Unit // how close the marble comes to a bell to ring it: both are 3 in radius
)

// State is the marble: position and velocity.
type State struct{ X, Y, VX, VY int }

// Ramp is a segment between two points in whole units. A spring bounces harder than wood.
type Ramp struct {
	X1, Y1, X2, Y2 int
	Spring         bool
}

// Point is a position: of the marble in 1/1024 of a unit, or of a bell in whole units.
type Point struct{ X, Y int }

// Result is what happened to a marble in one room.
type Result struct {
	OK      bool
	Reason  string // "", "stuck", "escaped" or "missed bell N"
	Exit    State  // the entry state of the next room: y is relative to the room below
	Steps   int
	Samples []Point // the start, then every fifth step, then the exit when it fell out
	Hits    int     // fresh strikes on ramps; resting on one counts once
	Rings   []int   // the step at which each bell first rang, or -1
}

// Simulate drops a marble with state start through ramps. It must ring every
// bell, by passing through it, and then leave through the bottom.
func Simulate(start State, ramps []Ramp, bells []Point) Result {
	s := start
	resting := make([]bool, len(ramps))
	res := Result{Samples: []Point{{s.X, s.Y}}, Rings: make([]int, len(bells))}
	for i := range bells {
		res.Rings[i] = -1
	}
	stop := func(steps int, reason string) Result {
		res.OK, res.Reason, res.Steps = reason == "", reason, steps
		res.Exit = State{s.X, s.Y - RoomH, s.VX, s.VY}
		return res
	}

	for step := 1; step <= MaxSteps; step++ {
		s.fall()
		for i, p := range ramps {
			impact, touching := s.collide(p)
			if impact > 0 && !resting[i] {
				res.Hits++
			}
			resting[i] = touching
		}
		for i, b := range bells {
			if res.Rings[i] < 0 && s.near(b) {
				res.Rings[i] = step
			}
		}
		if s.Y < 0 {
			return stop(step, "escaped")
		}
		if step%sampleEvery == 0 {
			res.Samples = append(res.Samples, Point{s.X, s.Y})
		}
		if s.Y > RoomH {
			res.Samples = append(res.Samples, Point{s.X, s.Y})
			for i, rang := range res.Rings {
				if rang < 0 {
					return stop(step, "missed bell "+strconv.Itoa(i+1))
				}
			}
			return stop(step, "")
		}
	}
	return stop(MaxSteps, "stuck")
}

// fall advances the marble by one step of gravity and the side walls.
func (s *State) fall() {
	s.VX = clamp(s.VX, -maxSpeed, maxSpeed)
	s.VY = clamp(s.VY+gravity, -maxSpeed, maxSpeed)
	s.X += s.VX
	s.Y += s.VY
	if s.X < Radius {
		s.X = Radius
		if s.VX < 0 {
			s.VX = -s.VX * 4 / 10
		}
	} else if s.X > RoomW-Radius {
		s.X = RoomW - Radius
		if s.VX > 0 {
			s.VX = -s.VX * 4 / 10
		}
	}
}

// collide pushes the marble out of ramp p and bounces it. It reports how
// fast the marble arrived (0 if it was leaving) and whether it touched the ramp.
func (s *State) collide(p Ramp) (impact int, touching bool) {
	ax, ay := p.X1*Unit, p.Y1*Unit
	ex, ey := p.X2*Unit-ax, p.Y2*Unit-ay
	length2 := ex*ex + ey*ey

	// The closest point on the ramp.
	t := clamp((s.X-ax)*ex+(s.Y-ay)*ey, 0, length2)
	px := ax + ex*(t/Unit)/(length2/Unit)
	py := ay + ey*(t/Unit)/(length2/Unit)

	dx, dy := s.X-px, s.Y-py
	d2 := dx*dx + dy*dy
	if d2 >= Radius*Radius || d2 == 0 {
		return 0, false
	}
	d := isqrt(d2)
	nx, ny := dx*Unit/d, dy*Unit/d // the unit normal, pointing at the marble
	s.X = px + nx*Radius/Unit
	s.Y = py + ny*Radius/Unit

	bounce := 14 // wood, in tenths
	if p.Spring {
		bounce = 18
	}
	vn := (s.VX*nx + s.VY*ny) / Unit // speed along the normal; negative when arriving
	if vn < 0 {
		s.VX -= vn * nx / Unit * bounce / 10
		s.VY -= vn * ny / Unit * bounce / 10
		return -vn, true
	}
	return 0, true
}

// near reports whether the marble is close enough to ring bell b.
func (s *State) near(b Point) bool {
	dx, dy := s.X-b.X*Unit, s.Y-b.Y*Unit
	return dx*dx+dy*dy < reach*reach
}

// isqrt is five Newton steps from Radius: enough below Radius squared, and
// never zero there, but not a general square root.
func isqrt(n int) int {
	d := Radius
	for i := 0; i < 5; i++ {
		d = (d + n/d) / 2
	}
	return d
}

func clamp(v, lo, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}
