// Package chalkbot is a tiny example of building on Chalkwall: a realm that
// imports chalkwall/v2, paints with ITS OWN ink well, and embeds the live wall
// in its own Render output.
//
// Anyone can call Tick: the bot walks a frame around the edge of the wall, one
// pixel per call, in rotating chalk colors. The ink is the bot's, not the
// caller's, so the frame fills at the bot's refill rate (one pixel every 20 s)
// no matter how many people poke it.
package chalkbot

import (
	"strconv"
	"strings"

	"gno.land/r/g1y3w3f3q6suy5wuf0lsk8gv89uh60ds5qtkqu0d/chalkwall/v2"
)

const frameLen = 4*chalkwall.WallSize - 4 // pixels on the border of the wall

var (
	next  int // how many frame pixels the bot has painted
	ticks int // successful Tick calls
)

// Tick paints the bot's next frame pixel on the wall, spending the bot's ink.
// It aborts, spending nothing, when the bot's ink well is empty.
func Tick(cur realm) {
	x, y := framePos(next % frameLen)
	chalkwall.Paint(cross(cur), x, y, 1+next%8)
	next++
	ticks++
}

// Painted returns how many frame pixels the bot has painted so far.
func Painted() int { return next }

// framePos maps a frame index to a wall coordinate, clockwise from (0,0).
func framePos(i int) (int, int) {
	n := chalkwall.WallSize
	switch {
	case i < n:
		return i, 0
	case i < 2*n-1:
		return n - 1, i - (n - 1)
	case i < 3*n-2:
		return n - 1 - (i - (2*n - 2)), n - 1
	default:
		return 0, n - 1 - (i - (3*n - 3))
	}
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# 🤖 chalkbot\n\n")
	b.WriteString("An example realm built on [Chalkwall](/r/g1y3w3f3q6suy5wuf0lsk8gv89uh60ds5qtkqu0d/chalkwall/v2). ")
	b.WriteString("It imports the wall, paints with **its own ink well** and embeds the live wall below.\n\n")
	b.WriteString(chalkwall.WallImage(6) + "\n\n")
	b.WriteString("- Frame pixels painted: **" + strconv.Itoa(next) + "** of " + strconv.Itoa(frameLen) + " per lap\n")
	b.WriteString("- Successful ticks: " + strconv.Itoa(ticks) + "\n\n")
	b.WriteString("Call **Tick** to make the bot paint its next pixel (it spends the bot's ink, not yours):\n\n")
	b.WriteString("<gno-form exec=\"Tick\">\n</gno-form>\n")
	return b.String()
}
