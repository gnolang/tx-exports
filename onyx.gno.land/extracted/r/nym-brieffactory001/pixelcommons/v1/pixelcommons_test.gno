package pixelcommons

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

var (
	ann = address("g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq")
	ben = address("g1ackfgr8h9wj9uw3fp96uf9q2tq9at3w4gdd7ec")
)

func TestPaintAndTerritory(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ann))
	Paint(cross(cur), 0, 0, 8)
	uassert.Equal(t, 8, PixelAt(0, 0))
	PaintRow(cross(cur), 2, 5, "88a.a")
	uassert.Equal(t, 8, PixelAt(2, 5))
	uassert.Equal(t, 10, PixelAt(4, 5))
	uassert.Equal(t, int(DefaultColor), PixelAt(5, 5)) // '.' skipped
	uassert.Equal(t, 10, PixelAt(6, 5))
	uassert.Equal(t, MaxInk-5, Ink(ann))

	// ben paints over one of ann's pixels and takes it
	testing.SetRealm(testing.NewUserRealm(ben))
	Paint(cross(cur), 2, 5, 12)
	pa := painters.Get(ann.String()).(*Painter)
	pb := painters.Get(ben.String()).(*Painter)
	uassert.Equal(t, 4, pa.Owned)
	uassert.Equal(t, 5, pa.Strokes)
	uassert.Equal(t, 1, pb.Owned)
	uassert.Equal(t, 6, Strokes())
	uassert.Equal(t, 1024, len(Canvas()))
	uassert.Equal(t, "8", Canvas()[0:1])
}

func TestInkLimitsAndRefill(cur realm, t *testing.T) {
	who := address("g1nl5s2pvsrtvpw4ze6hy47dy7ncaewn9r7kk2ml")
	testing.SetRealm(testing.NewUserRealm(who))
	row := strings.Repeat("3", 32)
	for y := 0; y < 4; y++ { // 128 drops
		PaintRow(cross(cur), 0, 10+y, row)
	}
	uassert.Equal(t, int64(0), Ink(who))
	uassert.AbortsContains(t, cur, "not enough ink", func() {
		Paint(cross(cur), 0, 0, 1)
	})
	testing.SkipHeights(3)
	uassert.Equal(t, int64(3), Ink(who))
	PaintRow(cross(cur), 0, 20, "777")
	uassert.Equal(t, int64(0), Ink(who))
	testing.SkipHeights(1000)
	uassert.Equal(t, MaxInk, Ink(who)) // capped
}

func TestValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ann))
	uassert.AbortsContains(t, cur, "out of bounds", func() { Paint(cross(cur), 32, 0, 1) })
	uassert.AbortsContains(t, cur, "out of bounds", func() { Paint(cross(cur), 0, -1, 1) })
	uassert.AbortsContains(t, cur, "palette index", func() { Paint(cross(cur), 0, 0, 16) })
	uassert.AbortsContains(t, cur, "right edge", func() { PaintRow(cross(cur), 30, 0, "123") })
	uassert.AbortsContains(t, cur, "hex digits", func() { PaintRow(cross(cur), 0, 0, "12z") })
	uassert.AbortsContains(t, cur, "nothing to paint", func() { PaintRow(cross(cur), 0, 0, "...") })
	uassert.AbortsContains(t, cur, "1 to 32", func() { PaintRow(cross(cur), 0, 0, "") })
}

func TestSnapshotsAndRender(cur realm, t *testing.T) {
	who := address("g1m0y4r4m80h56x3a6lza6mnn7q8skpp6g6v44w5")
	testing.SetRealm(testing.NewUserRealm(who))
	before := len(snapshots)
	PaintRow(cross(cur), 0, 30, strings.Repeat("e", 32))
	PaintRow(cross(cur), 0, 31, strings.Repeat("f", 32))
	uassert.True(t, len(snapshots) > before, "a frame is taken every 50 strokes")

	home := Render("")
	uassert.True(t, strings.Contains(home, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(home, "Territory"))
	uassert.True(t, strings.Contains(Render("grid"), "with grid"))
	uassert.True(t, strings.Contains(Render("timelapse"), "frame at block"))
	uassert.True(t, strings.Contains(Render("painter/"+who.String()), "Pixels held"))
	uassert.True(t, strings.Contains(Render("nope"), "Not found"))
}
