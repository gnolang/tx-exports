package funnel

import (
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/r/nt/grc20reg/v0"

	gnsmath "gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
)

// This file holds the building blocks of Funnel's pages. They only use
// gnoweb's own markdown components (gno-button, gno-frame, gno-columns,
// gno-icon, gno-details, alerts) and one inline SVG image, so the pages look
// like the rest of gno.land in both themes.

const (
	fullRangeTick = 887000 // a band wider than this is drawn as full range
	bandWidth     = 640
	bandHeight    = 74
)

var q96 = u256.NewUint(1).Lsh(u256.NewUint(1), 96)

func icon(name string) string { return "<gno-icon name=\"" + name + "\" />" }

// button renders a gno-button. variant is "" (primary) or "outline".
func button(href, label, variant string) string {
	s := "<gno-button href=\"" + htmlAttr(href) + "\" label=\"" + htmlAttr(label) + "\""
	if variant != "" {
		s += " variant=\"" + variant + "\""
	}
	return s + " />"
}

// alert renders a gnoweb alert block. kind is NOTE, TIP, INFO, SUCCESS,
// WARNING or CAUTION; body is one paragraph.
func alert(kind, title, body string) string {
	return "> [!" + kind + "] " + title + "\n> " + body + "\n\n"
}

// details wraps markdown in a collapsed gno-details block.
func details(summary, body string) string {
	return "<gno-details summary=\"" + htmlAttr(summary) + "\">\n\n" + body + "\n</gno-details>\n\n"
}

// cards lays frames out in rows of perRow, the way the gno.land home page
// lays out its app cards.
func cards(items []string, perRow int) string {
	var b strings.Builder
	for i := 0; i < len(items); i += perRow {
		b.WriteString("<gno-columns>\n")
		for j := i; j < i+perRow && j < len(items); j++ {
			if j > i {
				b.WriteString("<gno-columns-sep>\n")
			}
			b.WriteString("<gno-frame>\n\n" + items[j] + "\n</gno-frame>\n")
		}
		b.WriteString("</gno-columns>\n\n")
	}
	return b.String()
}

func frame(body string) string { return "<gno-frame>\n\n" + body + "\n</gno-frame>\n\n" }

// chainBanner says where this instance runs.
func chainBanner() string {
	id := runtime.ChainID()
	if id == "gnoland-1" {
		return alert("SUCCESS", "Live on mainnet", "ZapIn, ZapOut, Rebalance and AddTo have all run as real transactions on `gnoland-1`, and Funnel's own balances were zero after each one.")
	}
	return alert("NOTE", "Running on "+id, "This instance trades against GnoSwap on this network.")
}

// decimalsOf returns a token's decimals for display.
func decimalsOf(tokenKey string) int {
	if tokenKey == wugnotKey {
		return 6 // 1 wugnot base unit is 1 ugnot; the token itself reports 0
	}
	if tok := grc20reg.Get(tokenKey); tok != nil {
		return tok.GetDecimals()
	}
	return 0
}

func pow10(n int) *u256.Uint {
	return u256.MustFromDecimal("1" + strings.Repeat("0", n))
}

// priceAtTick is the price of one whole token0 in token1 at tick, with about
// four significant digits.
func priceAtTick(tick int32, dec0, dec1 int) string {
	const extra = 12 // keep precision for prices well below 1
	sqrtP := gnsmath.TickMathGetSqrtRatioAtTick(tick)
	out := u256.MulDiv(u256.MulDiv(pow10(dec0+extra), sqrtP, q96), sqrtP, q96)
	return sigDigits(out.ToString(), dec1+extra, 4)
}

// sigDigits formats an integer string scaled by 10^decimals with about sig
// significant digits, e.g. ("4081234", 6, 4) -> "4.081".
func sigDigits(digits string, decimals, sig int) string {
	digits = strings.TrimLeft(digits, "0")
	if digits == "" {
		return "0"
	}
	for len(digits) <= decimals {
		digits = "0" + digits
	}
	whole, frac := digits[:len(digits)-decimals], digits[len(digits)-decimals:]
	if len(whole) > 15 {
		return whole[:1] + "." + whole[1:3] + "e" + strconv.Itoa(len(whole)-1)
	}
	if whole != "0" {
		keep := sig - len(whole)
		if keep <= 0 {
			return groupThousands(whole)
		}
		if keep < len(frac) {
			frac = frac[:keep]
		}
		frac = strings.TrimRight(frac, "0")
		if frac == "" {
			return groupThousands(whole)
		}
		return groupThousands(whole) + "." + frac
	}
	lead := len(frac) - len(strings.TrimLeft(frac, "0"))
	end := lead + sig
	if end > len(frac) {
		end = len(frac)
	}
	frac = strings.TrimRight(frac[:end], "0")
	if frac == "" {
		return "0"
	}
	return "0." + frac
}

func groupThousands(s string) string {
	if len(s) <= 4 {
		return s
	}
	var b strings.Builder
	pre := len(s) % 3
	if pre > 0 {
		b.WriteString(s[:pre])
	}
	for i := pre; i < len(s); i += 3 {
		if b.Len() > 0 {
			b.WriteString(",")
		}
		b.WriteString(s[i : i+3])
	}
	return b.String()
}

// compactNumber shows a large integer string as e.g. "4.53e15".
func compactNumber(s string) string {
	s = strings.TrimLeft(s, "0")
	if s == "" {
		return "0"
	}
	if len(s) <= 6 {
		return groupThousands(s)
	}
	return s[:1] + "." + s[1:3] + "e" + strconv.Itoa(len(s)-1)
}

// priceBand draws a position's band against the pool's current price as an
// inline SVG image. The second band, if newLower < newUpper, is the band a
// rebalance would move to.
func priceBand(poolPath string, lower, upper, current int32, newLower, newUpper int32) string {
	t0, t1, _ := splitPoolPath(poolPath)
	dec0, dec1 := decimalsOf(t0), decimalsOf(t1)
	hasNew := newLower < newUpper

	lo, hi := lower, upper
	if hasNew {
		lo, hi = min32(lo, newLower), max32(hi, newUpper)
	}
	lo, hi = min32(lo, current), max32(hi, current)
	full := lower <= -fullRangeTick && upper >= fullRangeTick
	d0, d1 := int64(lo), int64(hi)
	if !full {
		pad := (d1-d0)/4 + 10
		d0, d1 = d0-pad, d1+pad
	}
	if d1 <= d0 {
		d1 = d0 + 1
	}
	x := func(t int32) int64 {
		return 24 + (bandWidth-48)*(int64(t)-d0)/(d1-d0)
	}

	inRange := current >= lower && current < upper
	col := "#226c57"
	if !inRange {
		col = "#c2410c"
	}
	var s strings.Builder
	s.WriteString("<svg xmlns='http://www.w3.org/2000/svg' width='" + itoa(bandWidth) + "' height='" + itoa(bandHeight) + "' viewBox='0 0 " + itoa(bandWidth) + " " + itoa(bandHeight) + "' font-family='Inter,system-ui,sans-serif' font-size='12'>")
	s.WriteString("<rect x='24' y='34' width='" + itoa(bandWidth-48) + "' height='8' rx='4' fill='#d4d4d4'/>")
	drawBand := func(l, u int32, color string, dashed bool) {
		xl, xu := x(l), x(u)
		if xu-xl < 4 {
			xu = xl + 4
		}
		s.WriteString("<rect x='" + i64(xl) + "' y='30' width='" + i64(xu-xl) + "' height='16' rx='5' fill='" + color + "' fill-opacity='0.2' stroke='" + color + "' stroke-width='1.5'")
		if dashed {
			s.WriteString(" stroke-dasharray='4 3'")
		}
		s.WriteString("/>")
		if full {
			return
		}
		s.WriteString("<text x='" + i64(xl) + "' y='66' text-anchor='middle' fill='#777'>" + priceAtTick(l, dec0, dec1) + "</text>")
		s.WriteString("<text x='" + i64(xu) + "' y='66' text-anchor='middle' fill='#777'>" + priceAtTick(u, dec0, dec1) + "</text>")
	}
	if hasNew {
		drawBand(lower, upper, "#888888", true)
		drawBand(newLower, newUpper, "#226c57", false)
	} else {
		drawBand(lower, upper, col, false)
	}
	xc := x(current)
	s.WriteString("<line x1='" + i64(xc) + "' y1='18' x2='" + i64(xc) + "' y2='54' stroke='#888' stroke-width='2'/>")
	s.WriteString("<text x='" + i64(xc) + "' y='13' text-anchor='middle' font-weight='600' fill='#888'>now " + priceAtTick(current, dec0, dec1) + "</text>")
	s.WriteString("</svg>")

	alt := "Price band of " + symbol(t1) + " per " + symbol(t0)
	return "![" + alt + "](data:image/svg+xml;utf8," + svgEscape(s.String()) + ")\n\n" +
		"<small>" + symbol(t1) + " per " + symbol(t0) + ". The bar is the band the position earns fees in; the line is the price now.</small>\n\n"
}

func svgEscape(s string) string {
	return strings.NewReplacer("%", "%25", "<", "%3C", ">", "%3E", "#", "%23", " ", "%20", "'", "%27", "\"", "%22", "(", "%28", ")", "%29", "\n", "").Replace(s)
}

func itoa(n int) string  { return strconv.Itoa(n) }
func i64(n int64) string { return strconv.FormatInt(n, 10) }
func min32(a, b int32) int32 {
	if a < b {
		return a
	}
	return b
}

func max32(a, b int32) int32 {
	if a > b {
		return a
	}
	return b
}
