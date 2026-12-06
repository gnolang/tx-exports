// Package atlas holds the pure geometry of the Undercroft: grid positions,
// compass directions and walking paths. It has no state and imports no realm,
// so any realm (or tool) can use it to reason about the same map.
package atlas

import "strconv"

// Radius bounds the grid: X and Y both live in [-Radius, Radius].
const Radius = 12

// Dir is a compass direction. North is "up" on the survey (Y decreases).
type Dir int

const (
	North Dir = iota
	East
	South
	West
)

// Dirs lists the four directions in clockwise order, starting at North.
var Dirs = [4]Dir{North, East, South, West}

var dirNames = [4]string{"north", "east", "south", "west"}

// Valid reports whether d is one of the four compass directions.
func (d Dir) Valid() bool { return d >= North && d <= West }

// String returns the lowercase name ("north").
func (d Dir) String() string {
	if !d.Valid() {
		return "nowhere"
	}
	return dirNames[d]
}

// Letter returns the single-letter form ("n").
func (d Dir) Letter() string {
	if !d.Valid() {
		return "?"
	}
	return dirNames[d][:1]
}

// Opposite returns the direction you came from.
func (d Dir) Opposite() Dir { return (d + 2) % 4 }

// ParseDir accepts "n", "north", "N" or "North" (and the other three).
func ParseDir(s string) (Dir, bool) {
	switch lower(s) {
	case "n", "north", "up":
		return North, true
	case "e", "east", "right":
		return East, true
	case "s", "south", "down":
		return South, true
	case "w", "west", "left":
		return West, true
	}
	return 0, false
}

// Pos is a cell on the grid. (0,0) is the Trapdoor under the tavern.
type Pos struct{ X, Y int }

// Origin is the Trapdoor cell.
var Origin = Pos{0, 0}

// Step returns the neighbouring cell in direction d.
func (p Pos) Step(d Dir) Pos {
	switch d {
	case North:
		return Pos{p.X, p.Y - 1}
	case East:
		return Pos{p.X + 1, p.Y}
	case South:
		return Pos{p.X, p.Y + 1}
	case West:
		return Pos{p.X - 1, p.Y}
	}
	return p
}

// In reports whether p lies inside the bounded grid.
func (p Pos) In() bool {
	return p.X >= -Radius && p.X <= Radius && p.Y >= -Radius && p.Y <= Radius
}

// Adjacent reports whether q is one orthogonal step from p, and in which direction.
func (p Pos) Adjacent(q Pos) (Dir, bool) {
	for _, d := range Dirs {
		if p.Step(d) == q {
			return d, true
		}
	}
	return 0, false
}

// Key is a fixed-width, sortable storage key: "12:09" for (0,-3).
// Sorting keys sorts cells column by column, then row by row.
func (p Pos) Key() string { return pad2(p.X+Radius) + ":" + pad2(p.Y+Radius) }

// ParseKey is the inverse of Key.
func ParseKey(k string) (Pos, bool) {
	if len(k) != 5 || k[2] != ':' {
		return Pos{}, false
	}
	x, err1 := strconv.Atoi(k[:2])
	y, err2 := strconv.Atoi(k[3:])
	if err1 != nil || err2 != nil {
		return Pos{}, false
	}
	p := Pos{x - Radius, y - Radius}
	return p, p.In()
}

// String renders "(x,y)".
func (p Pos) String() string {
	return "(" + strconv.Itoa(p.X) + "," + strconv.Itoa(p.Y) + ")"
}

// ParsePath reads a walking route such as "nnee", "n n e", "3n2e" or
// "north,east". Counts repeat the next direction. It returns the steps or a
// human-readable error. max caps the number of steps.
func ParsePath(s string, max int) ([]Dir, string) {
	var out []Dir
	count := 0
	i := 0
	for i < len(s) {
		c := s[i]
		switch {
		case c == ' ' || c == ',' || c == '-':
			i++
		case c >= '0' && c <= '9':
			count = count*10 + int(c-'0')
			if count > max {
				return nil, "route is longer than " + strconv.Itoa(max) + " steps"
			}
			i++
		default:
			j := i
			for j < len(s) && isLetter(s[j]) {
				j++
			}
			if j == i {
				return nil, "unexpected character " + strconv.Quote(string(c))
			}
			word := s[i:j]
			var dirs []Dir
			if d, ok := ParseDir(word); ok {
				dirs = []Dir{d}
			} else {
				// a run of letters like "nnee"
				for k := 0; k < len(word); k++ {
					d, ok := ParseDir(word[k : k+1])
					if !ok {
						return nil, "unknown direction " + strconv.Quote(word)
					}
					dirs = append(dirs, d)
				}
			}
			n := 1
			if count > 0 {
				n = count
			}
			for r := 0; r < n; r++ {
				out = append(out, dirs...)
			}
			if len(out) > max {
				return nil, "route is longer than " + strconv.Itoa(max) + " steps"
			}
			count = 0
			i = j
		}
	}
	if count > 0 {
		return nil, "a count must be followed by a direction"
	}
	if len(out) == 0 {
		return nil, "empty route"
	}
	return out, ""
}

func pad2(n int) string {
	if n < 10 {
		return "0" + strconv.Itoa(n)
	}
	return strconv.Itoa(n)
}

func isLetter(c byte) bool { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') }

func lower(s string) string {
	b := []byte(s)
	for i, c := range b {
		if c >= 'A' && c <= 'Z' {
			b[i] = c + 32
		}
	}
	return string(b)
}
