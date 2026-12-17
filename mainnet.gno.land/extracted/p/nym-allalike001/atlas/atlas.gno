// Package atlas draws a map of places joined by compass directions.
//
// It is given rooms and the exits people have walked through, nothing else.
// Layout puts each room on a grid so that north is up wherever that is
// possible, and SVG turns the result into a picture. Both are deterministic:
// the same rooms always give the same map.
package atlas

import "strings"

// Directions, clockwise from north, then the four that are not on a compass.
const (
	North = iota
	NorthEast
	East
	SouthEast
	South
	SouthWest
	West
	NorthWest
	Up
	Down
	In
	Out
)

// Names are the short forms of the directions, as players type them.
var Names = []string{"n", "ne", "e", "se", "s", "sw", "w", "nw", "u", "d", "in", "out"}

const long = " north northeast east southeast south southwest west northwest up down enter exit "

// step is how each direction moves on the grid. Up and down have no honest
// place on paper, so they lean to a side that compass exits rarely use.
var step = [][2]int{
	{0, -1}, {1, -1}, {1, 0}, {1, 1}, {0, 1}, {-1, 1}, {-1, 0}, {-1, -1},
	{1, -1}, {-1, 1}, {1, 0}, {-1, 0},
}

// Direction returns the direction a command asks for: "n", "north",
// "go north", "walk ne". It returns -1 for anything else.
func Direction(command string) int {
	w := strings.Fields(strings.ToLower(command))
	if len(w) == 2 && (w[0] == "go" || w[0] == "walk" || w[0] == "run" || w[0] == "climb") {
		w = w[1:]
	}
	if len(w) != 1 {
		return -1
	}
	for i, n := range Names {
		if w[0] == n {
			return i
		}
	}
	for i, n := range strings.Fields(long) {
		if w[0] == n {
			return i
		}
	}
	return -1
}

// Exit is a way out of a room that somebody has used.
type Exit struct {
	Dir int
	To  int // ID of the room behind it
}

// Room is a place on the map.
type Room struct {
	ID    int
	Name  string
	Exits []Exit
	Marks int // things worth a dot: notes left there, say
}

// Spot is where Layout put a room.
type Spot struct {
	X, Y int
}

// Layout gives every room a cell of its own. It walks the exits breadth first
// from the first room, in both directions: a room goes one step in the
// direction that leads to it, slides on if that cell is taken, and settles
// for the nearest free cell if it keeps hitting others. Rooms that no exit
// connects to the first form islands, which are packed below it in rows.
func Layout(rooms []Room) []Spot {
	index := map[int]int{}
	for i, r := range rooms {
		index[r.ID] = i
	}
	// ways[i] are the rooms next to room i and the step that leads there.
	ways := make([][]way, len(rooms))
	for i, r := range rooms {
		for _, e := range r.Exits {
			if to, ok := index[e.To]; ok && to != i {
				d := step[e.Dir]
				ways[i] = append(ways[i], way{to, d[0], d[1]})
				ways[to] = append(ways[to], way{i, -d[0], -d[1]})
			}
		}
	}
	spots := make([]Spot, len(rooms))
	placed := make([]bool, len(rooms))
	var left, right, x, y, tall int // the first island's sides, then a cursor
	for i := range rooms {
		if placed[i] {
			continue
		}
		island := settle(i, ways, spots, placed)
		x0, y0, x1, y1 := bounds(spots, island)
		if i == 0 {
			left, right = x0, x1
			if right < left+9 {
				right = left + 9
			}
			x, y, tall = left, y1+2, 0
			continue
		}
		if x > left && x+x1-x0 > right {
			x, y, tall = left, y+tall+1, 0
		}
		for _, r := range island {
			spots[r].X += x - x0
			spots[r].Y += y - y0
		}
		x += x1 - x0 + 2
		if y1-y0+1 > tall {
			tall = y1 - y0 + 1
		}
	}
	return spots
}

type way struct{ to, dx, dy int }

// settle places every room connected to first and returns them.
func settle(first int, ways [][]way, spots []Spot, placed []bool) []int {
	island := []int{first}
	placed[first] = true
	taken := map[int]bool{cell(Spot{}): true}
	for i := 0; i < len(island); i++ {
		r := island[i]
		for _, w := range ways[r] {
			if placed[w.to] {
				continue
			}
			p := free(taken, spots[r], w)
			spots[w.to], placed[w.to], taken[cell(p)] = p, true, true
			island = append(island, w.to)
		}
	}
	return island
}

// free returns the cell a step away, the one after it, or the nearest free.
func free(taken map[int]bool, from Spot, w way) Spot {
	near := Spot{from.X + w.dx, from.Y + w.dy}
	if !taken[cell(near)] {
		return near
	}
	if far := (Spot{near.X + w.dx, near.Y + w.dy}); !taken[cell(far)] {
		return far
	}
	for ring := 1; ; ring++ {
		for dy := -ring; dy <= ring; dy++ {
			for dx := -ring; dx <= ring; dx++ {
				p := Spot{near.X + dx, near.Y + dy}
				if (dx == ring || dx == -ring || dy == ring || dy == -ring) && !taken[cell(p)] {
					return p
				}
			}
		}
	}
}

func cell(s Spot) int { return (s.Y+5000)*10000 + s.X + 5000 }

func bounds(spots []Spot, which []int) (x0, y0, x1, y1 int) {
	x0, y0 = spots[which[0]].X, spots[which[0]].Y
	x1, y1 = x0, y0
	for _, i := range which {
		s := spots[i]
		if s.X < x0 {
			x0 = s.X
		}
		if s.X > x1 {
			x1 = s.X
		}
		if s.Y < y0 {
			y0 = s.Y
		}
		if s.Y > y1 {
			y1 = s.Y
		}
	}
	return
}
