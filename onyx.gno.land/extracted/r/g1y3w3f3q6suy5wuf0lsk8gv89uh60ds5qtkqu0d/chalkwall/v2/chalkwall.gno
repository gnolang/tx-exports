// Package chalkwall is a collaborative, on-chain pixel wall for gno.land.
//
// Anyone can paint the 64×64 wall, one pixel (Paint) or up to 16 pixels
// (Stroke) per transaction. Painting spends "ink" from a per-address token
// bucket that refills with block time, so the wall stays a shared canvas
// instead of a race between bots. Every pixel remembers who painted it last.
//
// The whole UI is rendered by Render(): the wall is an on-chain generated
// SVG, and each tile has a clickable emoji grid where every square opens a
// pre-filled Paint transaction in gnoweb. No frontend, no indexer.
//
// Other realms can read the wall (PixelAt, WallImage, PainterStats) to embed
// it or build on top of it, and can paint through it too (their realm
// address gets its own ink well).
package chalkwall

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/g1y3w3f3q6suy5wuf0lsk8gv89uh60ds5qtkqu0d/pixelgrid/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
)

const (
	// WallSize is the side of the square wall, in pixels.
	WallSize = 64
	// TileSize is the side of one tile (the unit of the clickable editor).
	TileSize = 16
	// MaxStroke is the maximum number of pixels in one Stroke transaction.
	MaxStroke = 16
	// InkCapacity is the maximum ink an address can hold.
	InkCapacity = 24
	// InkRefill is the time needed to regain one drop of ink.
	InkRefill = 20 * time.Second
	// FeedSize is the number of recent strokes kept for the activity feed.
	FeedSize = 12
	// MaxSeasonTitle bounds season titles.
	MaxSeasonTitle = 64

	// keeper is the address allowed to close a season. It is the address
	// that owns this realm's namespace (the deployer).
	keeper address = "g1y3w3f3q6suy5wuf0lsk8gv89uh60ds5qtkqu0d"
)

// Painter holds an address's ink well and all-time stats.
type Painter struct {
	id      uint32 // compact id used in per-pixel stamps
	addr    address
	season  int // last season this painter painted in
	ink     *pixelgrid.Bucket
	pixels  int // pixels painted, all time
	strokes int // paint transactions, all time
	first   int64 // unix seconds
	last    int64 // unix seconds
}

// StrokeEvent is one entry of the recent activity feed. Only the first
// pixel is kept, to keep the feed's storage footprint flat.
type StrokeEvent struct {
	painter address
	first   pixelgrid.Pixel
	count   int
	at      int64
	height  int64
}

// Season is an archived, frozen copy of the wall.
type Season struct {
	number   int
	title    string
	art      *pixelgrid.Grid
	closedAt int64
	height   int64
	strokes  int
	painters int
	winner   address // top painter of the season, holder of the minted Season NFT
	winnerPx int
}

var (
	palette = pixelgrid.Chalk
	inkCfg  = pixelgrid.BucketConfig{Capacity: InkCapacity, Refill: InkRefill}

	wall     *pixelgrid.Grid
	stamps   *pixelgrid.Stamps // who/when/how often, per pixel (current season)
	painters avl.Tree          // address -> *Painter
	seasonCounts avl.Tree      // address -> pixels painted this season (reset on CloseSeason)

	nft       *grc721.Token // "Chalkwall Seasons": one GRC721 per archived season
	nftLedger *grc721.PrivateLedger
	byID     avl.Tree          // idKey(id) -> address
	ranking  avl.Tree          // rankKey(pixels, address) -> address
	feed     []*StrokeEvent
	seasons  []*Season

	season          = 1
	seasonStrokes   int
	seasonPainters  int
	totalStrokes    int
	totalPixels     int
	realmPathPrefix string // e.g. "/r/<ns>/chalkwall/v2", used for links
)

func init(cur realm) {
	wall = pixelgrid.NewGrid(WallSize, WallSize, TileSize)
	stamps = pixelgrid.NewStamps(WallSize, WallSize, TileSize)
	realmPathPrefix = trimDomain(cur.PkgPath())
	nft, nftLedger = grc721.NewToken("Chalkwall Seasons", "CHALK", 0, cur)
}

// Paint paints one pixel. color is a palette index (0 = slate = erase).
// It costs one drop of ink.
func Paint(cur realm, x, y, color int) {
	paint(cur.Previous().Address(), []pixelgrid.Pixel{{X: x, Y: y, C: color}})
}

// Stroke paints up to MaxStroke pixels in one transaction, encoded as
// "x,y,color;x,y,color;...". It costs one drop of ink per pixel.
func Stroke(cur realm, pixels string) {
	px, err := pixelgrid.ParseStroke(pixels, MaxStroke)
	if err != nil {
		panic("chalkwall: " + err.Error())
	}
	paint(cur.Previous().Address(), px)
}

// CloseSeason archives the current wall under a title and starts a fresh
// season with a blank wall. Only the keeper can call it. Painter stats and
// the leaderboard are all-time and survive across seasons.
func CloseSeason(cur realm, title string) {
	if cur.Previous().Address() != keeper {
		panic("chalkwall: only the keeper can close a season")
	}
	if title == "" || len(title) > MaxSeasonTitle {
		panic("chalkwall: season title must be 1.." + strconv.Itoa(MaxSeasonTitle) + " bytes")
	}
	winner, winnerPx := topSeasonPainter()
	seasons = append(seasons, &Season{
		number:   season,
		title:    title,
		art:      wall.Clone(),
		closedAt: time.Now().Unix(),
		height:   runtime.ChainHeight(),
		strokes:  seasonStrokes,
		painters: seasonPainters,
		winner:   winner,
		winnerPx: winnerPx,
	})
	chain.Emit("SeasonClosed", "season", strconv.Itoa(season), "title", title, "winner", winner.String())

	// Mint the season as a GRC721 to its top painter (or to the keeper when
	// nobody painted), so the finished mural is a tradable collectible.
	if err := nftLedger.Mint(winner, grc721.TokenID(strconv.Itoa(season))); err != nil {
		panic("chalkwall: mint season NFT: " + err.Error())
	}

	season++
	wall.Clear()
	stamps.Reset()
	seasonPainters = 0
	seasonStrokes = 0
	seasonCounts = avl.Tree{}
	feed = nil
}

func paint(caller address, px []pixelgrid.Pixel) {
	if len(px) == 0 {
		panic("chalkwall: nothing to paint")
	}
	// Validate everything before mutating anything.
	for _, p := range px {
		if !wall.InBounds(p.X, p.Y) {
			panic("chalkwall: pixel (" + strconv.Itoa(p.X) + "," + strconv.Itoa(p.Y) +
				") is off the wall (0.." + strconv.Itoa(WallSize-1) + ")")
		}
		if !palette.Valid(p.C) {
			panic("chalkwall: unknown color " + strconv.Itoa(p.C) + " (palette is 0.." + strconv.Itoa(palette.Len()-1) + ")")
		}
	}

	now := time.Now()
	unix := now.Unix()
	height := runtime.ChainHeight()
	pt := getOrCreatePainter(caller, now)
	if !pt.ink.Take(inkCfg, now, len(px)) {
		have := pt.ink.Available(inkCfg, now)
		panic("chalkwall: not enough ink: need " + strconv.Itoa(len(px)) + ", have " + strconv.Itoa(have) +
			"; next drop in " + humanDuration(pt.ink.NextIn(inkCfg, now)))
	}

	for _, p := range px {
		wall.Set(p.X, p.Y, p.C)
		stamps.Record(p.X, p.Y, pt.id, unix)
	}

	// Stats and leaderboard.
	ranking.Remove(rankKey(pt.pixels, caller))
	pt.pixels += len(px)
	pt.strokes++
	pt.last = unix
	ranking.Set(rankKey(pt.pixels, caller), caller)
	if pt.season != season {
		pt.season = season
		seasonPainters++
	}
	seasonCounts.Set(string(caller), seasonPixels(caller)+len(px))
	seasonStrokes++
	totalStrokes++
	totalPixels += len(px)

	// Activity feed (bounded).
	// Copy into a fresh slice so the dropped events are actually released.
	if len(feed) >= FeedSize {
		kept := make([]*StrokeEvent, FeedSize-1, FeedSize)
		copy(kept, feed[len(feed)-FeedSize+1:])
		feed = kept
	}
	feed = append(feed, &StrokeEvent{painter: caller, first: px[0], count: len(px), at: unix, height: height})

	first := px[0]
	chain.Emit("Paint",
		"painter", caller.String(),
		"pixels", strconv.Itoa(len(px)),
		"x", strconv.Itoa(first.X),
		"y", strconv.Itoa(first.Y),
		"color", strconv.Itoa(first.C),
		"season", strconv.Itoa(season),
	)
}

func getOrCreatePainter(addr address, now time.Time) *Painter {
	if v := painters.Get(string(addr)); v != nil {
		return v.(*Painter)
	}
	id := uint32(painters.Size() + 1)
	pt := &Painter{id: id, addr: addr, ink: pixelgrid.NewBucket(inkCfg, now), first: now.Unix()}
	painters.Set(string(addr), pt)
	byID.Set(idKey(id), addr)
	return pt
}

func getPainter(addr address) *Painter {
	if v := painters.Get(string(addr)); v != nil {
		return v.(*Painter)
	}
	return nil
}

// ---- Read-only API, usable by other realms -------------------------------

// Size returns the wall dimensions in pixels.
func Size() (int, int) { return wall.Width(), wall.Height() }

// CurrentSeason returns the current season number (starting at 1).
func CurrentSeason() int { return season }

// PixelAt returns the palette index at (x, y), or -1 if out of bounds.
func PixelAt(x, y int) int {
	if !wall.InBounds(x, y) {
		return -1
	}
	return wall.Get(x, y)
}

// PainterOf returns who last painted (x, y) this season ("" if nobody).
func PainterOf(x, y int) address {
	if !wall.InBounds(x, y) {
		return ""
	}
	addr, _, _, ok := pixelStamp(x, y)
	if !ok {
		return ""
	}
	return addr
}

// pixelStamp resolves the stamp of (x, y) to the painter's address.
func pixelStamp(x, y int) (addr address, unix int64, count int, ok bool) {
	id, unix, count, ok := stamps.Get(x, y)
	if !ok {
		return "", 0, 0, false
	}
	v := byID.Get(idKey(id))
	if v == nil {
		return "", 0, 0, false
	}
	return v.(address), unix, count, true
}

// InkOf returns how much ink addr can spend right now.
func InkOf(addr address) int {
	if pt := getPainter(addr); pt != nil {
		return pt.ink.Available(inkCfg, time.Now())
	}
	return InkCapacity
}

// PainterStats returns all-time pixels and strokes for addr.
func PainterStats(addr address) (pixels, strokes int) {
	if pt := getPainter(addr); pt != nil {
		return pt.pixels, pt.strokes
	}
	return 0, 0
}

// Stats returns global counters: painted pixels currently on the wall,
// unique painters (all time), strokes (all time), pixels painted (all time).
func Stats() (painted, uniquePainters, strokes, pixels int) {
	return wall.Painted(), painters.Size(), totalStrokes, totalPixels
}

// WallImage returns the current wall as a markdown image, so any realm can
// embed the live wall in its own Render output.
func WallImage(scale int) string {
	if scale <= 0 || scale > 16 {
		scale = 4
	}
	return "![Chalkwall season " + strconv.Itoa(season) + "](" +
		wall.DataURI(palette, pixelgrid.SVGOptions{Scale: scale, Title: "Chalkwall"}) + ")"
}

// ---- Season NFTs (GRC721) -------------------------------------------------

func seasonPixels(addr address) int {
	if v := seasonCounts.Get(string(addr)); v != nil {
		return v.(int)
	}
	return 0
}

// topSeasonPainter returns the painter with the most pixels this season.
// Ties go to the lowest address, so the result is deterministic. With no
// painters at all, the keeper receives the NFT.
func topSeasonPainter() (address, int) {
	best, bestPx := keeper, 0
	seasonCounts.Iterate("", "", func(k string, v any) bool {
		if n := v.(int); n > bestPx {
			best, bestPx = address(k), n
		}
		return false
	})
	return best, bestPx
}

// SeasonOwner returns the holder of the Season NFT for an archived season.
func SeasonOwner(n int) address {
	owner, err := nft.OwnerOf(grc721.TokenID(strconv.Itoa(n)))
	if err != nil {
		return ""
	}
	return owner
}

// NFT returns a read-only GRC721 view of the Season NFT collection, for
// wallets, indexers and other realms.
func NFT() grc721.Teller { return nft.ReadonlyTeller() }

// TransferSeason sends the Season NFT you own to another address.
func TransferSeason(cur realm, to address, n int) {
	if !to.IsValid() {
		panic("chalkwall: invalid recipient address")
	}
	t := nftLedger.CallerTeller()
	if err := t.TransferFrom(0, cur, cur.Previous().Address(), to, grc721.TokenID(strconv.Itoa(n))); err != nil {
		panic("chalkwall: " + err.Error())
	}
}

// ---- Shape tools ---------------------------------------------------------

// Line paints a straight line from (x0,y0) to (x1,y1), at most MaxStroke
// pixels long, one drop of ink per pixel.
func Line(cur realm, x0, y0, x1, y1, color int) {
	paint(cur.Previous().Address(), linePixels(x0, y0, x1, y1, color))
}

// Rect paints a filled rectangle with corners (x0,y0) and (x1,y1), at most
// MaxStroke pixels in total, one drop of ink per pixel.
func Rect(cur realm, x0, y0, x1, y1, color int) {
	paint(cur.Previous().Address(), rectPixels(x0, y0, x1, y1, color))
}

func abs(n int) int {
	if n < 0 {
		return -n
	}
	return n
}

func checkCorners(x0, y0, x1, y1 int) {
	for _, v := range []int{x0, y0, x1, y1} {
		if v < 0 || v >= WallSize {
			panic("chalkwall: coordinates must be within 0.." + strconv.Itoa(WallSize-1))
		}
	}
}

func linePixels(x0, y0, x1, y1, color int) []pixelgrid.Pixel {
	checkCorners(x0, y0, x1, y1)
	dx, dy := abs(x1-x0), abs(y1-y0)
	n := dx
	if dy > n {
		n = dy
	}
	n++
	if n > MaxStroke {
		panic("chalkwall: a line can have at most " + strconv.Itoa(MaxStroke) + " pixels (this one has " + strconv.Itoa(n) + ")")
	}
	px := make([]pixelgrid.Pixel, 0, n)
	sx, sy := 1, 1
	if x0 > x1 {
		sx = -1
	}
	if y0 > y1 {
		sy = -1
	}
	err := dx - dy
	x, y := x0, y0
	for {
		px = append(px, pixelgrid.Pixel{X: x, Y: y, C: color})
		if x == x1 && y == y1 {
			break
		}
		e2 := 2 * err
		if e2 > -dy {
			err -= dy
			x += sx
		}
		if e2 < dx {
			err += dx
			y += sy
		}
	}
	return px
}

func rectPixels(x0, y0, x1, y1, color int) []pixelgrid.Pixel {
	checkCorners(x0, y0, x1, y1)
	if x0 > x1 {
		x0, x1 = x1, x0
	}
	if y0 > y1 {
		y0, y1 = y1, y0
	}
	w, h := x1-x0+1, y1-y0+1
	if w*h > MaxStroke {
		panic("chalkwall: a rectangle can have at most " + strconv.Itoa(MaxStroke) + " pixels (this one has " + strconv.Itoa(w*h) + ")")
	}
	px := make([]pixelgrid.Pixel, 0, w*h)
	for y := y0; y <= y1; y++ {
		for x := x0; x <= x1; x++ {
			px = append(px, pixelgrid.Pixel{X: x, Y: y, C: color})
		}
	}
	return px
}
