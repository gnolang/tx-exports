package goban

import "strconv"

// Score is an area-scoring result in half points, komi included.
type Score struct {
	Black, White int
	Owner        []Color // per point (y*size+x): stone colour, territory owner, or Empty for neutral
}

// AreaScore counts stones plus surrounded empty points for each side, after
// removing the given dead stones (each point listed is taken off the board for
// counting only; the game itself is not changed). Komi goes to White.
func (g *Game) AreaScore(dead [][2]int) Score {
	cells := make([]Color, len(g.cells))
	copy(cells, g.cells)
	for _, d := range dead {
		if g.on(d[0], d[1]) {
			cells[d[1]*g.size+d[0]] = Empty
		}
	}
	owner := make([]Color, len(cells))
	seen := make([]bool, len(cells))
	pts := [3]int{}
	for p, c := range cells {
		if c != Empty {
			owner[p] = c
			pts[c]++
			continue
		}
		if seen[p] {
			continue
		}
		// Flood the empty region and note which colours border it.
		region := []int{}
		borders := [3]bool{}
		seen[p] = true
		stack := []int{p}
		for len(stack) > 0 {
			q := stack[len(stack)-1]
			stack = stack[:len(stack)-1]
			region = append(region, q)
			for _, n := range g.neighbors(q) {
				if cells[n] != Empty {
					borders[cells[n]] = true
				} else if !seen[n] {
					seen[n] = true
					stack = append(stack, n)
				}
			}
		}
		who := Empty
		if borders[Black] && !borders[White] {
			who = Black
		} else if borders[White] && !borders[Black] {
			who = White
		}
		for _, q := range region {
			owner[q] = who
		}
		if who != Empty {
			pts[who] += len(region)
		}
	}
	return Score{Black: 2 * pts[Black], White: 2*pts[White] + g.komi, Owner: owner}
}

// Result formats the score the SGF way: "B+3.5", "W+0.5" or "0" for a draw.
func (s Score) Result() string {
	d := s.Black - s.White
	w := "B+"
	if d < 0 {
		w, d = "W+", -d
	}
	if d == 0 {
		return "0"
	}
	out := w + strconv.Itoa(d/2)
	if d%2 == 1 {
		out += ".5"
	}
	return out
}
