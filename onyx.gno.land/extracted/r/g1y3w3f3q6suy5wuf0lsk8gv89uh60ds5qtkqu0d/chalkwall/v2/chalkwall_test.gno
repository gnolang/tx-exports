package chalkwall

import (
	"strings"
	"testing"

	"gno.land/p/g1y3w3f3q6suy5wuf0lsk8gv89uh60ds5qtkqu0d/pixelgrid/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

// resetState gives every test a blank wall.
// Note: testing.SetRealm applies to the calling frame, so tests call it
// directly rather than through a helper.
func resetState() {
	wall = pixelgrid.NewGrid(WallSize, WallSize, TileSize)
	painters = avl.Tree{}
	ranking = avl.Tree{}
	stamps = pixelgrid.NewStamps(WallSize, WallSize, TileSize)
	byID = avl.Tree{}
	seasonPainters = 0
	feed = nil
	seasons = nil
	seasonCounts = avl.Tree{}
	season = 1
	seasonStrokes = 0
	totalStrokes = 0
	totalPixels = 0
}

func TestPaintSinglePixel(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Paint(cross(cur), 3, 4, 2)

	uassert.Equal(t, 2, PixelAt(3, 4))
	uassert.Equal(t, alice, PainterOf(3, 4))
	uassert.Equal(t, InkCapacity-1, InkOf(alice))
	uassert.Equal(t, InkCapacity, InkOf(bob), "unknown painters have a full well")

	painted, uniq, strokes, pixels := Stats()
	uassert.Equal(t, 1, painted)
	uassert.Equal(t, 1, uniq)
	uassert.Equal(t, 1, strokes)
	uassert.Equal(t, 1, pixels)

	px, st := PainterStats(alice)
	uassert.Equal(t, 1, px)
	uassert.Equal(t, 1, st)
}

func TestStrokeIsAllOrNothing(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	// Last pixel is off the wall: nothing must be painted, no ink spent.
	uassert.AbortsWithMessage(t, cur, "chalkwall: pixel (64,0) is off the wall (0..63)", func() {
		Stroke(cross(cur), "0,0,1;1,0,1;64,0,1")
	})
	uassert.Equal(t, 0, PixelAt(0, 0))
	uassert.Equal(t, 0, PixelAt(1, 0))
	uassert.Equal(t, InkCapacity, InkOf(alice))

	Stroke(cross(cur), "0,0,1;1,0,3;2,0,8")
	uassert.Equal(t, 1, PixelAt(0, 0))
	uassert.Equal(t, 3, PixelAt(1, 0))
	uassert.Equal(t, 8, PixelAt(2, 0))
	uassert.Equal(t, InkCapacity-3, InkOf(alice))
	_, _, strokes, pixels := Stats()
	uassert.Equal(t, 1, strokes)
	uassert.Equal(t, 3, pixels)
}

func TestValidationMessages(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "chalkwall: pixel (-1,5) is off the wall (0..63)", func() { Paint(cross(cur), -1, 5, 1) })
	uassert.AbortsWithMessage(t, cur, "chalkwall: unknown color 9 (palette is 0..8)", func() { Paint(cross(cur), 1, 1, 9) })
	uassert.AbortsWithMessage(t, cur, "chalkwall: stroke is empty", func() { Stroke(cross(cur), "  ") })
	uassert.AbortsWithMessage(t, cur, `chalkwall: malformed pixel, expected "x,y,color"`, func() { Stroke(cross(cur), "1,2") })
	uassert.AbortsWithMessage(t, cur, "chalkwall: stroke paints the same pixel twice", func() { Stroke(cross(cur), "1,2,3;1,2,4") })
	long := strings.Repeat("1,1,1;", 0)
	for i := 0; i <= MaxStroke; i++ {
		long += itoa(i) + ",0,1;"
	}
	uassert.AbortsWithMessage(t, cur, "chalkwall: stroke has too many pixels", func() { Stroke(cross(cur), long) })
	uassert.Equal(t, InkCapacity, InkOf(alice), "failed transactions spend no ink")
}

func TestInkRunsOutAndRefills(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Stroke(cross(cur), strokeRow(0, 16, 2))
	Stroke(cross(cur), strokeRow(1, 8, 2))
	uassert.Equal(t, 0, InkOf(alice))
	uassert.AbortsWithMessage(t, cur, "chalkwall: not enough ink: need 1, have 0; next drop in 20s", func() {
		Paint(cross(cur), 10, 10, 4)
	})

	// 4 blocks × 5s = 20s of block time: exactly one drop.
	testing.SkipHeights(4)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 1, InkOf(alice))
	Paint(cross(cur), 10, 10, 4)
	uassert.Equal(t, 0, InkOf(alice))

	// A long nap refills to the cap, never beyond.
	testing.SkipHeights(10000)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, InkCapacity, InkOf(alice))

	// Ink wells are per address.
	testing.SetRealm(testing.NewUserRealm(bob))
	Paint(cross(cur), 20, 20, 5)
	uassert.Equal(t, InkCapacity-1, InkOf(bob))
}

func TestOverpaintTracksProvenance(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Paint(cross(cur), 5, 5, 2)
	testing.SetRealm(testing.NewUserRealm(bob))
	Paint(cross(cur), 5, 5, 6)
	uassert.Equal(t, 6, PixelAt(5, 5))
	uassert.Equal(t, bob, PainterOf(5, 5))
	_, _, count, _ := pixelStamp(5, 5)
	uassert.Equal(t, 2, count)

	// Erasing with slate (0) is allowed and frees the pixel count.
	Paint(cross(cur), 5, 5, 0)
	painted, _, _, _ := Stats()
	uassert.Equal(t, 0, painted)
	uassert.Equal(t, "", string(PainterOf(6, 6)))
	uassert.Equal(t, -1, PixelAt(64, 64))
}

func TestLeaderboardOrdering(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Stroke(cross(cur), "0,0,1;1,0,1;2,0,1")
	testing.SetRealm(testing.NewUserRealm(bob))
	Stroke(cross(cur), "0,1,2;1,1,2;2,1,2;3,1,2;4,1,2")
	testing.SetRealm(testing.NewUserRealm(carol))
	Paint(cross(cur), 9, 9, 3)
	testing.SetRealm(testing.NewUserRealm(alice))
	Stroke(cross(cur), "0,2,1;1,2,1;2,2,1") // alice: 6 px, overtakes bob

	uassert.Equal(t, 1, rankOf(alice))
	uassert.Equal(t, 2, rankOf(bob))
	uassert.Equal(t, 3, rankOf(carol))
	uassert.Equal(t, 0, rankOf(testutils.TestAddress("nobody")))
	uassert.Equal(t, 3, ranking.Size(), "one ranking entry per painter")

	out := Render("leaderboard")
	ia := strings.Index(out, shortAddr(alice))
	ib := strings.Index(out, shortAddr(bob))
	ic := strings.Index(out, shortAddr(carol))
	uassert.True(t, ia > 0 && ia < ib && ib < ic, out)
	uassert.True(t, strings.Contains(out, "| 🥇 | "+painterLink(alice)+" | 6 | 2 |"), out)
}

func TestRealmsCanPaintWithTheirOwnInk(cur realm, t *testing.T) {
	resetState()
	bot := testing.NewCodeRealm("gno.land/r/demo/chalkbot")
	testing.SetRealm(bot)
	Paint(cross(cur), 7, 7, 7)
	uassert.Equal(t, bot.Address(), PainterOf(7, 7))
	uassert.Equal(t, InkCapacity-1, InkOf(bot.Address()))
}

func TestFeedIsBounded(cur realm, t *testing.T) {
	resetState()
	for i := 0; i < FeedSize+5; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("p" + itoa(i))))
		Paint(cross(cur), i, 0, 1+i%8)
	}
	uassert.Equal(t, FeedSize, len(feed))
	// Oldest kept event is the 6th stroke (x=5).
	uassert.Equal(t, 5, feed[0].first.X)
	_, uniq, strokes, _ := Stats()
	uassert.Equal(t, FeedSize+5, uniq)
	uassert.Equal(t, FeedSize+5, strokes)
}

func TestCloseSeason(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Stroke(cross(cur), "1,1,2;2,2,3")
	uassert.AbortsWithMessage(t, cur, "chalkwall: only the keeper can close a season", func() {
		CloseSeason(cross(cur), "Mine now")
	})

	testing.SetRealm(testing.NewUserRealm(keeper))
	uassert.AbortsWithMessage(t, cur, "chalkwall: season title must be 1..64 bytes", func() {
		CloseSeason(cross(cur), "")
	})
	CloseSeason(cross(cur), "First <light> & *chalk*")

	uassert.Equal(t, 2, CurrentSeason())
	uassert.Equal(t, 1, len(seasons))
	uassert.Equal(t, 0, PixelAt(1, 1), "new season starts blank")
	uassert.Equal(t, "", string(PainterOf(1, 1)))
	uassert.Equal(t, 2, seasons[0].art.Get(1, 1), "archive keeps the art")
	uassert.Equal(t, 1, seasons[0].painters)
	uassert.Equal(t, 1, seasons[0].strokes)
	px, _ := PainterStats(alice)
	uassert.Equal(t, 2, px, "stats are all-time")

	gallery := Render("gallery")
	uassert.True(t, strings.Contains(gallery, "Season 1: First &lt;light&gt; & \\*chalk\\*"), gallery)
	season1 := Render("gallery/1")
	uassert.True(t, strings.Contains(season1, "2 pixels painted by 1 painters in 1 strokes"), season1)
	uassert.True(t, strings.Contains(Render("gallery/2"), "Not found"))
}

func TestRenderHome(cur realm, t *testing.T) {
	resetState()
	out := Render("")
	for _, want := range []string{
		"# 🍺 Chalkwall",
		"![Chalkwall, season 1](data:image/svg+xml;utf8,",
		"## 🧭 Pick a tile to paint",
		`<gno-form exec="Paint">`,
		`<gno-form exec="Stroke">`,
		`<gno-form path="painter">`,
		"_Nobody yet. The first pixel is yours._",
		"_The wall is quiet. Pick up some chalk!_",
		"## 📖 House rules",
		"](" + realmPathPrefix + ":tile/3/3)",
	} {
		uassert.True(t, strings.Contains(out, want), "home is missing: "+want)
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	Paint(cross(cur), 12, 40, 4)
	out = Render("")
	uassert.True(t, strings.Contains(out, "### 🎨 1\npixels on the wall (0.0%)"), out)
	uassert.True(t, strings.Contains(out, "1. 🥇 "+painterLink(alice)+" · **1** px"), out)
	uassert.True(t, strings.Contains(out, painterLink(alice)+" painted 🟨 at [(12,40)]("+realmPathPrefix+":pixel/12/40)"), out)
}

func TestRenderTileEditor(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Paint(cross(cur), 17, 33, 5)

	out := Render("tile/1/2?c=6")
	uassert.True(t, strings.Contains(out, "# 🧱 Tile B3"), out)
	uassert.True(t, strings.Contains(out, "### Brush: 🟦 Lake Blue"), out)
	// The painted pixel shows its color and links to a pre-filled Paint tx.
	uassert.True(t, strings.Contains(out, "[🟩]("+realmPathPrefix+"$help&func=Paint&color=6&x=17&y=33)"), out)
	// An empty neighbour links too.
	uassert.True(t, strings.Contains(out, "[⬛]("+realmPathPrefix+"$help&func=Paint&color=6&x=16&y=32)"), out)
	uassert.True(t, strings.Contains(out, "1/256 painted"), out)
	// 16 rows of 16 clickable squares.
	uassert.Equal(t, TileSize*TileSize, strings.Count(out, "$help&func=Paint&color=6&x="))
	// Neighbour navigation keeps the brush.
	uassert.True(t, strings.Contains(out, "[⬆️ B2]("+realmPathPrefix+":tile/1/1?c=6)"), out)
	uassert.True(t, strings.Contains(out, "[⬅️ A3]("+realmPathPrefix+":tile/0/2?c=6)"), out)

	// Bad brush falls back to red; corner tiles have only two neighbours.
	corner := Render("tile/0/0?c=99")
	uassert.True(t, strings.Contains(corner, "### Brush: 🟥 Brick Red"), corner)
	uassert.False(t, strings.Contains(corner, "⬆️"), corner)
	uassert.False(t, strings.Contains(corner, "⬅️"), corner)
}

func TestRenderPixelAndPainter(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(bob))
	Paint(cross(cur), 0, 63, 8)

	px := Render("pixel/0/63")
	uassert.True(t, strings.Contains(px, "| Color | 🟫 Oak Brown (`8`) |"), px)
	uassert.True(t, strings.Contains(px, "| Last painted by | "+painterLink(bob)+" |"), px)
	uassert.True(t, strings.Contains(px, "| Tile | [A4]("), px)
	empty := Render("pixel/1/1")
	uassert.True(t, strings.Contains(empty, "nobody yet this season"), empty)

	pp := Render("painter/" + bob.String())
	uassert.True(t, strings.Contains(pp, "### 🫙 23/24\nink right now"), pp)
	uassert.True(t, strings.Contains(pp, "### ⏳ 20s\nuntil the next drop"), pp)
	uassert.True(t, strings.Contains(pp, "### 🏅 #1\nall-time rank"), pp)
	// Query-string form works too.
	uassert.Equal(t, pp, Render("painter?addr="+bob.String()))
	fresh := Render("painter/" + carol.String())
	uassert.True(t, strings.Contains(fresh, "has not painted yet"), fresh)
}

func TestRenderNotFound(t *testing.T) {
	resetState()
	for _, p := range []string{"nope", "tile/4/0", "tile/a/b", "pixel/64/0", "painter/notanaddress", "gallery/1", "tile/1"} {
		uassert.True(t, strings.Contains(Render(p), "# 🕳️ Not found"), "expected 404 for "+p)
	}
}

func TestWallImageForOtherRealms(cur realm, t *testing.T) {
	resetState()
	img := WallImage(2)
	uassert.True(t, strings.HasPrefix(img, "![Chalkwall season 1](data:image/svg+xml;utf8,"), img)
	w, h := Size()
	uassert.Equal(t, WallSize, w)
	uassert.Equal(t, WallSize, h)
	uassert.Equal(t, WallImage(4), WallImage(0), "invalid scales fall back to 4")
}

func TestInitSetsRealmLinks(t *testing.T) {
	// init() derives every link from the deployed package path, so the same
	// code renders correct links under any namespace.
	uassert.Equal(t, "/r/g1y3w3f3q6suy5wuf0lsk8gv89uh60ds5qtkqu0d/chalkwall/v2", realmPathPrefix)
	uassert.Equal(t, "/r/x/y", trimDomain("gno.land/r/x/y"))
	uassert.Equal(t, "g1abcde…wxyz", shortAddr("g1abcdefghijklmnopqrstuvwxyz0123456wxyz"))
	uassert.Equal(t, "B3", tileName(1, 2))
	uassert.Equal(t, "12.5%", percent(1, 8))
	uassert.Equal(t, "1m 5s", humanDuration(65*1000000000))
}

func strokeRow(y, n, c int) string {
	s := ""
	for x := 0; x < n; x++ {
		if x > 0 {
			s += ";"
		}
		s += itoa(x) + "," + itoa(y) + "," + itoa(c)
	}
	return s
}

func itoa(n int) string { return pad(n, 1) }

// resetNFT gives a test a fresh Season NFT ledger.
func resetNFT(cur realm) {
	nft, nftLedger = grc721.NewToken("Chalkwall Seasons", "CHALK", 0, cur)
}

func grc721Err() string {
	return grc721.ErrCallerIsNotOwnerOrApproved.Error()
}

// ---- v2: shapes and Season NFTs -------------------------------------------

func TestLinePixels(t *testing.T) {
	px := linePixels(2, 2, 6, 2, 3)
	uassert.Equal(t, 5, len(px))
	uassert.Equal(t, 6, px[4].X)
	diag := linePixels(0, 0, 4, 4, 1)
	uassert.Equal(t, 5, len(diag))
	for i, p := range diag {
		uassert.Equal(t, i, p.X)
		uassert.Equal(t, i, p.Y)
	}
	rev := linePixels(5, 5, 1, 3, 2) // right-to-left, shallow slope
	uassert.Equal(t, 5, len(rev))
	uassert.Equal(t, 5, rev[0].X)
	uassert.Equal(t, 1, rev[4].X)
	uassert.Equal(t, 3, rev[4].Y)
	single := linePixels(9, 9, 9, 9, 1)
	uassert.Equal(t, 1, len(single))
}

func TestLineAndRectTransactions(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Line(cross(cur), 10, 10, 14, 10, 4)
	for x := 10; x <= 14; x++ {
		uassert.Equal(t, 4, PixelAt(x, 10))
	}
	Rect(cross(cur), 3, 3, 5, 5, 6) // 9 pixels
	uassert.Equal(t, 6, PixelAt(4, 4))
	uassert.Equal(t, 6, PixelAt(5, 3))
	uassert.Equal(t, 0, PixelAt(6, 3))
	uassert.Equal(t, InkCapacity-14, InkOf(alice))
	uassert.Equal(t, 1, seasonPixels(bob)+1)
	uassert.Equal(t, 14, seasonPixels(alice))
}

func TestShapeLimits(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "chalkwall: a line can have at most 16 pixels (this one has 17)", func() {
		Line(cross(cur), 0, 0, 16, 0, 1)
	})
	uassert.AbortsWithMessage(t, cur, "chalkwall: a rectangle can have at most 16 pixels (this one has 25)", func() {
		Rect(cross(cur), 0, 0, 4, 4, 1)
	})
	uassert.AbortsWithMessage(t, cur, "chalkwall: coordinates must be within 0..63", func() {
		Line(cross(cur), 0, 0, 64, 0, 1)
	})
	uassert.Equal(t, InkCapacity, InkOf(alice), "failed shapes cost no ink")
}

func TestSeasonNFTGoesToTopPainterAndTransfers(cur realm, t *testing.T) {
	resetState()
	resetNFT(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Stroke(cross(cur), "1,1,2;2,2,3")
	testing.SetRealm(testing.NewUserRealm(bob))
	Stroke(cross(cur), "5,5,2;6,6,3;7,7,3;8,8,1")

	testing.SetRealm(testing.NewUserRealm(keeper))
	CloseSeason(cross(cur), "Bob wins")
	uassert.Equal(t, bob, SeasonOwner(1))
	uassert.Equal(t, bob, seasons[0].winner)
	uassert.Equal(t, 4, seasons[0].winnerPx)
	bal, err := NFT().BalanceOf(bob)
	uassert.NoError(t, err)
	uassert.Equal(t, int64(1), bal)
	uassert.Equal(t, int64(1), NFT().TotalSupply())

	// the new season starts a fresh count: carol wins season 2
	testing.SetRealm(testing.NewUserRealm(carol))
	Paint(cross(cur), 1, 1, 1)
	testing.SetRealm(testing.NewUserRealm(keeper))
	CloseSeason(cross(cur), "Carol wins")
	uassert.Equal(t, carol, SeasonOwner(2))

	// an empty season goes to the keeper
	CloseSeason(cross(cur), "Nobody came")
	uassert.Equal(t, keeper, SeasonOwner(3))

	// only the holder can transfer
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "chalkwall: "+grc721Err(), func() {
		TransferSeason(cross(cur), alice, 1)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	TransferSeason(cross(cur), alice, 1)
	uassert.Equal(t, alice, SeasonOwner(1))

	page := Render("gallery/1")
	uassert.True(t, strings.Contains(page, "Season NFT"), page)
	uassert.True(t, strings.Contains(page, painterLink(alice)), page)
	uassert.Equal(t, "", string(SeasonOwner(99)))
}

func TestRenderHasShapeForms(t *testing.T) {
	resetState()
	out := Render("")
	uassert.True(t, strings.Contains(out, "<gno-form exec=\"Line\">"))
	uassert.True(t, strings.Contains(out, "<gno-form exec=\"Rect\">"))
}
