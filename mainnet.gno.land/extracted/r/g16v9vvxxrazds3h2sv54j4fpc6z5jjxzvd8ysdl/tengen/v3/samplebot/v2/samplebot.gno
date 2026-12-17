// Package samplebot is a minimal external bot realm that implements p/bot.Bot
// and p/bot.Reasoner and registers itself with r/tengen/v3/arena/v2.
//
// It shows how any third-party Gno realm can plug a deterministic Go strategy
// into the Tengen Bot Arena without modifying the arena itself.
package samplebot

import (
	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/bot"
	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/moul/md/v0"
	"gno.land/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/arena/v2"
)

const (
	BotID      = "sample-corner"
	BotName    = "Sample Corner Bot"
	BotSummary = "External realm bot: takes captures, claims star points, and plays safe liberties."
	arenaPath  = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/arena/v2"
)

var registered bool

// CornerBot is a small deterministic strategy:
//  1. Take any legal capture immediately.
//  2. Claim open star points (corners and Tengen) while avoiding self-atari.
//  3. Otherwise play a safe interior or edge point with at least two liberties.
//  4. Pass if no safe non-eye move remains.
type CornerBot struct{}

var (
	_ bot.Bot      = CornerBot{}
	_ bot.Reasoner = CornerBot{}
)

func (CornerBot) Move(b *goban.Board, color goban.Stone) goban.Point {
	pt, _ := (CornerBot{}).MoveWithReason(b, color)
	return pt
}

func (CornerBot) MoveWithReason(b *goban.Board, color goban.Stone) (goban.Point, string) {
	if b.IsOver() {
		return goban.NoPoint, "game over"
	}
	board := b
	if b.Turn != color {
		board = b.Clone()
		board.Turn = color
	}
	size := board.Size
	opp := color.Opponent()

	// 1. Capture any opponent group currently in atari.
	for y := 0; y < size; y++ {
		for x := 0; x < size; x++ {
			if board.At(x, y) != goban.Empty || !touchesColor(board, x, y, opp) {
				continue
			}
			sim := board.Clone()
			if captured, err := sim.Play(x, y); err == nil && len(captured) > 0 {
				return goban.Point{X: x, Y: y}, "captures opponent stones"
			}
		}
	}

	// 2. Claim open star points (corners first, then Tengen).
	for _, sp := range goban.StarPoints(size) {
		if board.At(sp.X, sp.Y) != goban.Empty {
			continue
		}
		if isSafeMove(board, sp.X, sp.Y, color) {
			return sp, "claims star point"
		}
	}

	// 3. Play a safe interior intersection with at least two liberties.
	for y := 1; y < size-1; y++ {
		for x := 1; x < size-1; x++ {
			if board.At(x, y) != goban.Empty {
				continue
			}
			if isSafeMove(board, x, y, color) {
				return goban.Point{X: x, Y: y}, "builds interior shape"
			}
		}
	}

	// 4. Fall back to safe edge points.
	for y := 0; y < size; y++ {
		for x := 0; x < size; x++ {
			if x > 0 && x < size-1 && y > 0 && y < size-1 {
				continue
			}
			if board.At(x, y) != goban.Empty {
				continue
			}
			if isSafeMove(board, x, y, color) {
				return goban.Point{X: x, Y: y}, "extends on the edge"
			}
		}
	}

	return goban.NoPoint, "passes safely"
}

func touchesColor(b *goban.Board, x, y int, c goban.Stone) bool {
	dirs := [4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
	for _, d := range dirs {
		nx, ny := x+d[0], y+d[1]
		if b.InBounds(nx, ny) && b.At(nx, ny) == c {
			return true
		}
	}
	return false
}

func isSimpleOwnEye(b *goban.Board, x, y int, me goban.Stone) bool {
	dirs := [4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
	for _, d := range dirs {
		nx, ny := x+d[0], y+d[1]
		if b.InBounds(nx, ny) && b.At(nx, ny) != me {
			return false
		}
	}
	return true
}

func isSafeMove(b *goban.Board, x, y int, me goban.Stone) bool {
	if isSimpleOwnEye(b, x, y, me) {
		return false
	}
	sim := b.Clone()
	if _, err := sim.Play(x, y); err != nil {
		return false
	}
	// Require at least two adjacent empty points or a friendly neighbour with liberties.
	dirs := [4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
	adjEmpty := 0
	for _, d := range dirs {
		nx, ny := x+d[0], y+d[1]
		if sim.InBounds(nx, ny) && sim.At(nx, ny) == goban.Empty {
			adjEmpty++
		}
	}
	return adjEmpty >= 2
}

// Register registers CornerBot with r/tengen/v3/arena/v2. Anyone may trigger it once.
func Register(cur realm) {
	arena.RegisterBot(cross(cur), BotID, BotName, BotSummary, CornerBot{})
	registered = true
}

// Render describes this sample bot realm in gnoweb.
func Render(_ string) string {
	status := "not yet registered in the arena"
	if registered {
		status = "registered as `" + BotID + "` in the arena"
	}
	return md.H1(BotName) +
		BotSummary + "\n\n" +
		"**Status:** " + status + "\n\n" +
		md.Link("Open the Tengen Bot Arena", arenaPath) + "\n"
}
