package trails

// Step returns the cell reached by moving from x, y in direction d.
func Step(x, y int, d Dir) (int, int) {
	dx, dy := d.Delta()
	return x + dx, y + dy
}

// SafeMoves returns the directions that don't crash immediately.
func SafeMoves(v *View) []Dir {
	x, y := v.Me()
	var out []Dir
	for _, d := range Dirs {
		if v.Free(Step(x, y, d)) {
			out = append(out, d)
		}
	}
	return out
}

// Reachable counts the empty cells reachable from x, y (not counting x, y
// itself), walking through empty cells only. It is a flood fill over a Grid,
// capped at limit cells (0 means no cap) to keep gas predictable.
func Reachable(gr *Grid, x, y, limit int) int {
	var seen [Width * Height]bool
	var queue [Width * Height]int
	head, tail := 0, 0
	start := y*Width + x
	seen[start] = true
	queue[tail] = start
	tail++
	count := 0
	for head < tail {
		k := queue[head]
		head++
		cx := k % Width
		// up, right, down, left
		if k >= Width {
			n := k - Width
			if !seen[n] && gr[n] == Empty {
				seen[n] = true
				queue[tail] = n
				tail++
				count++
			}
		}
		if cx < Width-1 {
			n := k + 1
			if !seen[n] && gr[n] == Empty {
				seen[n] = true
				queue[tail] = n
				tail++
				count++
			}
		}
		if k < Width*(Height-1) {
			n := k + Width
			if !seen[n] && gr[n] == Empty {
				seen[n] = true
				queue[tail] = n
				tail++
				count++
			}
		}
		if cx > 0 {
			n := k - 1
			if !seen[n] && gr[n] == Empty {
				seen[n] = true
				queue[tail] = n
				tail++
				count++
			}
		}
		if limit > 0 && count >= limit {
			return limit
		}
	}
	return count
}
