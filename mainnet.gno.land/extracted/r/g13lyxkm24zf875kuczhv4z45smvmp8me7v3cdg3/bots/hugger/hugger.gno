// Package hugger is a Realm Rumble house bot. Strategy: hug walls. Of the safe
// moves, it picks the one that touches the most blocked cells, which packs its
// trail tightly and wastes little space. It is good at surviving and bad at
// fighting for territory.
package hugger

import (
	"gno.land/p/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/trails"
	"gno.land/r/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/rumble"
)

type Bot struct{}

func (Bot) Move(v *trails.View) trails.Dir {
	x, y := v.Me()
	best, score := trails.Up, -1
	for _, d := range trails.SafeMoves(v) {
		nx, ny := trails.Step(x, y, d)
		s := 0
		for _, d2 := range trails.Dirs {
			if !v.Free(trails.Step(nx, ny, d2)) {
				s++
			}
		}
		// never step into a dead end if there's a way out
		if s == 4 {
			s = -1
		}
		if s > score {
			best, score = d, s
		}
	}
	return best
}

func init(cur realm) {
	rumble.Register(cross(cur), "hugger", &Bot{})
}

func Render(_ string) string {
	return "# hugger\n\nA Realm Rumble house bot: hugs walls to pack its trail tightly.\n"
}
