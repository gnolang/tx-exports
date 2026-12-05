package goban

import "strconv"

// Score is an area-scoring tally. Values ending in Half are in half
// points so komi can be added without floats.
type Score struct {
	BlackStones, WhiteStones       int
	BlackTerritory, WhiteTerritory int
	Neutral                        int
	BlackHalf, WhiteHalf           int // totals including komi, x2
	// Owner of every point after dead stones are removed:
	// Black/White for stones and territory, Empty for dame.
	Owner []Color
}

// Score counts the position by area: each side's living stones plus
// the empty regions bordered only by that side. Stones marked dead are
// treated as removed. White receives komi.
func (g *Game) Score() Score {
	b := g.Board.Clone()
	for i := range b.Points {
		if g.IsDead(i) {
			b.Points[i] = Empty
		}
	}
	n := len(b.Points)
	owner := make([]Color, n)
	visited := make([]bool, n)
	var s Score
	for i := 0; i < n; i++ {
		switch b.Points[i] {
		case Black:
			s.BlackStones++
			owner[i] = Black
			continue
		case White:
			s.WhiteStones++
			owner[i] = White
			continue
		}
		if visited[i] {
			continue
		}
		// Flood the empty region and record which colors border it.
		region := []int{}
		stack := []int{i}
		visited[i] = true
		touchB, touchW := false, false
		for len(stack) > 0 {
			cur := stack[len(stack)-1]
			stack = stack[:len(stack)-1]
			region = append(region, cur)
			for _, nb := range b.neighbors(cur) {
				switch b.Points[nb] {
				case Black:
					touchB = true
				case White:
					touchW = true
				default:
					if !visited[nb] {
						visited[nb] = true
						stack = append(stack, nb)
					}
				}
			}
		}
		var who Color
		switch {
		case touchB && !touchW:
			who = Black
			s.BlackTerritory += len(region)
		case touchW && !touchB:
			who = White
			s.WhiteTerritory += len(region)
		default:
			s.Neutral += len(region)
		}
		for _, r := range region {
			owner[r] = who
		}
	}
	s.BlackHalf = 2 * (s.BlackStones + s.BlackTerritory)
	s.WhiteHalf = 2*(s.WhiteStones+s.WhiteTerritory) + g.KomiHalf
	s.Owner = owner
	return s
}

// FormatHalf renders a half-point value, e.g. 13 -> "6.5", 8 -> "4".
func FormatHalf(v int) string {
	neg := v < 0
	if neg {
		v = -v
	}
	out := strconv.Itoa(v / 2)
	if v%2 == 1 {
		out += ".5"
	}
	if neg {
		out = "-" + out
	}
	return out
}

// Result returns the conventional result string, e.g. "B+3.5", "W+R",
// "B+T" (timeout), or "" if the game is not finished.
func (g *Game) Result() string {
	if g.Phase != Finished {
		return ""
	}
	switch g.Reason {
	case "resign":
		return g.Winner.Short() + "+R"
	case "timeout":
		return g.Winner.Short() + "+T"
	case "score":
		return g.Winner.Short() + "+" + FormatHalf(g.MarginHalf)
	}
	return g.Winner.Short() + "+F"
}
