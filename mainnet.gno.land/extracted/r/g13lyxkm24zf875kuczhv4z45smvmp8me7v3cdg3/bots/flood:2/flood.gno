// Package flood is a Realm Rumble house bot. Strategy: territory. For each safe
// move it counts how many cells it could still reach (a flood fill) and how
// many of those it reaches before the opponent, and picks the move that
// claims the most. It is the strongest house bot, and the most expensive:
// a full-board search per candidate move, about 5 million gas a move.
// Can you beat it more cheaply?
package flood

import (
	"gno.land/p/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/trails"
	"gno.land/r/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/rumble"
)

type Bot struct{}

func (Bot) Move(v *trails.View) trails.Dir {
	gr := v.Grid() // one cheap local copy of the board
	x, y := v.Me()
	ox, oy := v.Them()
	best, score := trails.Up, -1<<30
	for _, d := range trails.Dirs {
		nx, ny := trails.Step(x, y, d)
		if !gr.Free(nx, ny) {
			continue
		}
		gr[ny*trails.Width+nx] = trails.Mine // try the move
		s := territory(&gr, nx, ny, ox, oy)*4 + trails.Reachable(&gr, nx, ny, 0)
		gr[ny*trails.Width+nx] = trails.Empty
		// avoid the cell the opponent might also move into: a head-on crash
		if abs(nx-ox)+abs(ny-oy) == 1 {
			s -= 50
		}
		if s > score {
			best, score = d, s
		}
	}
	return best
}

// territory counts the empty cells that a breadth-first search from my head
// reaches strictly before one from the opponent's head.
func territory(gr *trails.Grid, mx, my, ox, oy int) int {
	const n = trails.Width * trails.Height
	var owner [n]int // 0 unseen, 1 mine, 2 theirs, 3 contested
	var depth [n]int
	var queue [n]int
	head, tail := 0, 0
	a, b := my*trails.Width+mx, oy*trails.Width+ox
	owner[a], owner[b] = 1, 2
	queue[0], queue[1] = a, b
	tail = 2
	count := 0
	for head < tail {
		k := queue[head]
		head++
		o := owner[k]
		if o == 3 {
			continue // contested: nobody expands from it
		}
		cx := k % trails.Width
		for i := 0; i < 4; i++ {
			nk := -1
			switch i {
			case 0:
				if k >= trails.Width {
					nk = k - trails.Width
				}
			case 1:
				if cx < trails.Width-1 {
					nk = k + 1
				}
			case 2:
				if k < n-trails.Width {
					nk = k + trails.Width
				}
			case 3:
				if cx > 0 {
					nk = k - 1
				}
			}
			if nk < 0 || gr[nk] != trails.Empty {
				continue
			}
			switch {
			case owner[nk] == 0:
				owner[nk] = o
				depth[nk] = depth[k] + 1
				queue[tail] = nk
				tail++
				if o == 1 {
					count++
				}
			case owner[nk] != o && owner[nk] != 3 && depth[nk] == depth[k]+1:
				// reached by both sides at the same depth: nobody owns it
				if owner[nk] == 1 {
					count--
				}
				owner[nk] = 3
			}
		}
	}
	return count
}

func abs(x int) int {
	if x < 0 {
		return -x
	}
	return x
}

func init(cur realm) {
	rumble.Register(cross(cur), "flood", &Bot{})
}

func Render(_ string) string {
	return "# flood\n\nA Realm Rumble house bot: flood-fills the board to claim the most territory.\n"
}
// Resubmitted on 17 Dec 2026 to retry approval. No code change.
