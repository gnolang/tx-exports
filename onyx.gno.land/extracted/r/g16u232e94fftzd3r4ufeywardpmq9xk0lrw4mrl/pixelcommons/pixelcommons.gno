// Package pixelcommons is Pixel Commons: one shared 32x32 canvas that
// everyone paints together, one free pixel per address per day.
//
// Extra pixels on the same day cost ugnot, doubling with each extra pixel
// (anti-spam, and every extra paint is a real transaction). Every 7 days
// the epoch rolls over: the finished canvas is snapshotted (FNV-1a hash,
// paint count, contributor count) into an on-chain gallery, and a fresh
// blank canvas starts.
//
// The canvas is packed 4 bits per pixel into 64 uint64 words. Render("")
// draws the canvas as an emoji grid plus stats; Render("svg") returns a
// standalone SVG generated from state; Render("gallery") lists past
// epochs; Render("help") explains how to paint.
package pixelcommons

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	Width       = 32
	Height      = 32
	Colors      = 16
	EpochLength = 7 * 24 * 60 * 60 // seconds
	DayLength   = 24 * 60 * 60
	BasePrice   = 1000 // ugnot for the first extra pixel of the day
	MaxExtras   = 10   // paid extras per address per day
	Denom       = "ugnot"
)

// Palette: index -> hex color. Index 0 is the blank background.
var palette = [Colors]string{
	"#101418", "#ffffff", "#e03131", "#f08c00",
	"#ffd43b", "#69db7c", "#38d9a9", "#4dabf7",
	"#9775fa", "#f783ac", "#a0522d", "#868e96",
	"#1864ab", "#2b8a3e", "#fff3bf", "#343a40",
}

var paletteEmoji = [Colors]string{
	"⬛", "⬜", "🟥", "🟧",
	"🟨", "🟩", "🟩", "🟦",
	"🟪", "🟪", "🟫", "⬜",
	"🟦", "🟩", "🟨", "⬛",
}

type Snapshot struct {
	Epoch        int
	Hash         string
	Paints       int
	Contributors int
	EndedAt      int64
}

var (
	pixels      [64]uint64 // 1024 pixels * 4 bits
	epoch       int
	epochStart  int64
	epochPaints int
	totalPaints int
	treasury    int64 // ugnot collected from extra pixels
	gallery     []Snapshot

	// Per-address daily usage, keyed by address string.
	dayOf       = map[string]int64{}
	paintsOf    = map[string]int{}
	epochSeen   = map[string]int{} // address -> last epoch it painted in
	contribCnt  int
	lastPainter address
	lastPaintAt int64
)

func init(cur realm) {
	epoch = 1
	epochStart = time.Now().Unix()
	seed()
}

// seed draws a small tavern mug so a fresh canvas is never blank.
// Seeded pixels are labeled as such in Render; they are not user paints.
func seed() {
	// Mug body (amber) with foam (cream) and a handle, centered.
	rows := []string{
		"....FFFFF...",
		"...FFFFFFF..",
		"...AAAAAAA..",
		"...AAAAAAA.A",
		"...AAAAAAA..A",
		"...AAAAAAA.A",
		"...AAAAAAA..",
		"....AAAAA...",
	}
	for dy, row := range rows {
		for dx, ch := range row {
			var c int
			switch ch {
			case 'F':
				c = 14
			case 'A':
				c = 3
			default:
				continue
			}
			setPixel(10+dx, 11+dy, c)
		}
	}
	// Ground line.
	for x := 6; x < 26; x++ {
		setPixel(x, 21, 10)
	}
}

func setPixel(x, y, color int) {
	idx := y*Width + x
	word := idx / 16
	shift := uint((idx % 16) * 4)
	pixels[word] &^= 0xF << shift
	pixels[word] |= uint64(color) << shift
}

// PixelAt returns the color index at (x, y), or -1 out of bounds.
func PixelAt(x, y int) int {
	if x < 0 || x >= Width || y < 0 || y >= Height {
		return -1
	}
	idx := y*Width + x
	return int((pixels[idx/16] >> uint((idx%16)*4)) & 0xF)
}

func canvasHash() string {
	// FNV-1a 64 over the packed words.
	h := uint64(1469598103934665603)
	for _, w := range pixels {
		for i := 0; i < 8; i++ {
			h ^= (w >> uint(i*8)) & 0xFF
			h *= 1099511628211
		}
	}
	return strconv.FormatUint(h, 16)
}

func maybeRollover(now int64) {
	for now >= epochStart+EpochLength {
		gallery = append(gallery, Snapshot{
			Epoch:        epoch,
			Hash:         canvasHash(),
			Paints:       epochPaints,
			Contributors: contribCnt,
			EndedAt:      epochStart + EpochLength,
		})
		epoch++
		epochStart += EpochLength
		epochPaints = 0
		contribCnt = 0
		for i := range pixels {
			pixels[i] = 0
		}
		seed()
	}
}

// PriceFor returns the ugnot price of the next pixel for an address that
// has already painted `used` pixels today. First pixel is free.
func PriceFor(used int) int64 {
	if used <= 0 {
		return 0
	}
	price := int64(BasePrice)
	for i := 1; i < used; i++ {
		price *= 2
	}
	return price
}

// Paint places one pixel. The first pixel per address per UTC day is
// free; extras must attach exactly PriceFor(used) ugnot via -send.
func Paint(cur realm, x, y, color int) string {
	if !cur.IsCurrent() {
		panic("pixelcommons: realm capability is not current")
	}
	if x < 0 || x >= Width || y < 0 || y >= Height {
		panic("pixelcommons: pixel out of bounds")
	}
	if color < 0 || color >= Colors {
		panic("pixelcommons: color out of range 0-15")
	}
	now := time.Now().Unix()
	maybeRollover(now)

	caller := cur.Previous().Address()
	key := caller.String()
	day := now / DayLength
	if dayOf[key] != day {
		dayOf[key] = day
		paintsOf[key] = 0
	}
	used := paintsOf[key]
	if used > MaxExtras {
		panic("pixelcommons: daily paint limit reached, come back tomorrow")
	}
	price := PriceFor(used)
	if price == 0 {
		if len(unsafe.OriginSend()) != 0 {
			panic("pixelcommons: first pixel of the day is free, send no coins")
		}
	} else {
		// OriginSend is only guaranteed to have landed here on a direct
		// user call; reject intermediary realms/scripts.
		if !cur.Previous().IsUserCall() {
			panic("pixelcommons: paid pixels must be a direct user call with -send")
		}
		sent := unsafe.OriginSend()
		if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount != price {
			panic("pixelcommons: attach exactly " + strconv.FormatInt(price, 10) + "ugnot for this extra pixel")
		}
		treasury += price
	}

	setPixel(x, y, color)
	paintsOf[key] = used + 1
	epochPaints++
	totalPaints++
	if epochSeen[key] != epoch {
		epochSeen[key] = epoch
		contribCnt++
	}
	lastPainter = caller
	lastPaintAt = now

	next := PriceFor(used + 1)
	return "painted (" + strconv.Itoa(x) + "," + strconv.Itoa(y) + ") color " +
		strconv.Itoa(color) + " in epoch " + strconv.Itoa(epoch) +
		"; your next pixel today costs " + strconv.FormatInt(next, 10) + "ugnot"
}

// Stats returns headline numbers for dashboards and the demo.
func Stats() (epochNow, paintsThisEpoch, paintsTotal, contributors int, treasuryUgnot int64) {
	return epoch, epochPaints, totalPaints, contribCnt, treasury
}

func Render(path string) string {
	switch path {
	case "svg":
		return renderSVG()
	case "gallery":
		return renderGallery()
	case "help":
		return renderHelp()
	default:
		return renderHome()
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🎨 Pixel Commons\n\n")
	b.WriteString("One shared 32×32 canvas. **One free pixel per address per day** — ")
	b.WriteString("extra pixels cost ugnot, doubling each time. Every 7 days the canvas ")
	b.WriteString("is snapshotted into the gallery and a fresh one begins.\n\n")
	for y := 0; y < Height; y++ {
		for x := 0; x < Width; x++ {
			b.WriteString(paletteEmoji[PixelAt(x, y)])
		}
		b.WriteString("\n\n")
	}
	b.WriteString("**Epoch:** " + strconv.Itoa(epoch) +
		" · **Paints this epoch:** " + strconv.Itoa(epochPaints) +
		" · **Contributors:** " + strconv.Itoa(contribCnt) +
		" · **Total paints:** " + strconv.Itoa(totalPaints) +
		" · **Treasury:** " + strconv.FormatInt(treasury, 10) + " ugnot\n\n")
	if lastPaintAt > 0 {
		b.WriteString("Last painter: `" + lastPainter.String() + "`\n\n")
	}
	b.WriteString("The mug is seeded at epoch start so the canvas is never blank; ")
	b.WriteString("every other pixel was placed by a painter. ")
	b.WriteString("See `Render(\"help\")` to paint, `Render(\"svg\")` for the SVG, ")
	b.WriteString("`Render(\"gallery\")` for past epochs.\n")
	return b.String()
}

func renderSVG() string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512" viewBox="0 0 32 32" shape-rendering="crispEdges">`)
	b.WriteString(`<rect width="32" height="32" fill="` + palette[0] + `"/>`)
	for y := 0; y < Height; y++ {
		for x := 0; x < Width; x++ {
			c := PixelAt(x, y)
			if c == 0 {
				continue
			}
			b.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) +
				`" width="1" height="1" fill="` + palette[c] + `"/>`)
		}
	}
	b.WriteString("</svg>")
	return b.String()
}

func renderGallery() string {
	var b strings.Builder
	b.WriteString("# 🖼️ Pixel Commons gallery\n\n")
	if len(gallery) == 0 {
		b.WriteString("No finished epochs yet — epoch " + strconv.Itoa(epoch) + " is live now.\n")
		return b.String()
	}
	b.WriteString("| Epoch | Canvas hash | Paints | Contributors |\n|---|---|---|---|\n")
	for _, s := range gallery {
		b.WriteString("| " + strconv.Itoa(s.Epoch) + " | `" + s.Hash + "` | " +
			strconv.Itoa(s.Paints) + " | " + strconv.Itoa(s.Contributors) + " |\n")
	}
	return b.String()
}

func renderHelp() string {
	return "# How to paint\n\n" +
		"Call `Paint(x, y, color)` with x,y in 0–31 and color in 0–15.\n\n" +
		"- First pixel each UTC day: **free** (send no coins).\n" +
		"- Extra pixels: attach ugnot with `-send`, price doubles each time " +
		"(1000, 2000, 4000, … ugnot), max " + strconv.Itoa(MaxExtras+1) + " pixels/day.\n" +
		"- Epochs last 7 days; finished canvases land in `Render(\"gallery\")`.\n\n" +
		"```sh\ngnokey maketx call -pkgpath \"gno.land/r/<deployer>/pixelcommons\" " +
		"-func Paint -args 16 -args 16 -args 2 " +
		"-gas-fee 2000ugnot -gas-wanted 2000000 " +
		"-chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n```\n"
}
