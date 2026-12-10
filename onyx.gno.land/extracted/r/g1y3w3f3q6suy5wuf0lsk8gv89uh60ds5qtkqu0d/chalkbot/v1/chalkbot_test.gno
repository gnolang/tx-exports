package chalkbot

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1y3w3f3q6suy5wuf0lsk8gv89uh60ds5qtkqu0d/chalkwall/v2"
)

func TestFramePosCoversTheBorderOnce(t *testing.T) {
	seen := map[string]bool{}
	for i := 0; i < frameLen; i++ {
		x, y := framePos(i)
		onEdge := x == 0 || y == 0 || x == chalkwall.WallSize-1 || y == chalkwall.WallSize-1
		uassert.True(t, onEdge, "pixel "+strconv.Itoa(i)+" is not on the border")
		k := strconv.Itoa(x) + "," + strconv.Itoa(y)
		uassert.False(t, seen[k], "duplicate "+k)
		seen[k] = true
	}
	uassert.Equal(t, frameLen, len(seen))
}

func TestTickPaintsWithTheBotsOwnInk(cur realm, t *testing.T) {
	Tick(cross(cur))
	Tick(cross(cur))
	uassert.Equal(t, 2, Painted())
	uassert.Equal(t, 1, chalkwall.PixelAt(0, 0))
	uassert.Equal(t, 2, chalkwall.PixelAt(1, 0))
	painter := chalkwall.PainterOf(0, 0)
	uassert.Equal(t, painter, chalkwall.PainterOf(1, 0), "one painter: the bot realm")
	uassert.Equal(t, chalkwall.InkCapacity-2, chalkwall.InkOf(painter))
	uassert.True(t, strings.Contains(Render(""), "Frame pixels painted: **2**"))
}
