// Package render draws Yonder as SVG pictures: star-system views with animated
// orbits, and sector star maps. It is pure (no chain state), so any realm can
// use it, and every picture has a bounded size.
//
// Pictures are returned as URL-safe SVG text (ready for a data URI); use Image
// to embed one in gnoweb Markdown.
//
// Gas notes (measured with gno test, gno v1.8.1): building text with the
// native + operator is ~100x cheaper than strings.Builder, whose methods run
// as interpreted code, and strconv number formatting costs ~28k gas per call.
// So this package concatenates with + and formats small numbers from a
// lookup table filled once at deploy time.
package render

import (
	"strconv"

	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// BlockTenths is the average block time in tenths of a second (3.7 s on the
// Onyx testnet, measured 2026-12-06). Animations use it so planets glide at
// the same speed as the chain moves them.
const BlockTenths int64 = 37

// Size is the width and height of every picture, in pixels.
const Size = 640

// nums[i] is the decimal text of i, for the numbers pictures use most.
var nums [1024]string

// glows holds one radial-gradient glow per star class (ids g0..g6).
var glows string

func init() {
	for i := range nums {
		nums[i] = strconv.Itoa(i)
	}
	glows = `%3Cdefs%3E`
	for c := cosmos.ClassO; c <= cosmos.ClassM; c++ {
		col := hex(cosmos.Star{Class: c}.Color())
		glows += `%3CradialGradient id='g` + strconv.Itoa(int(c)) + `'%3E%3Cstop offset='0' stop-color='%23fff'/%3E%3Cstop offset='.3' stop-color='` + col + `'/%3E%3Cstop offset='1' stop-color='` + col + `' stop-opacity='0'/%3E%3C/radialGradient%3E`
	}
	glows += `%3C/defs%3E`
	sceneDefs = buildSceneDefs()
	keyTimesOrbit = buildKeyTimes(orbitSteps)
	keyTimesComet = buildKeyTimes(cometSteps)
}

// n formats an integer, cheaply for 0..1023.
func n(v int64) string {
	if v >= 0 && v < int64(len(nums)) {
		return nums[v]
	}
	return strconv.FormatInt(v, 10)
}

// Image wraps an SVG from this package as a Markdown image gnoweb can show.
// The SVG is already written URL-safe (%3C for <, %23 for #, single quotes),
// so it goes into a plain data URI as is: base64-encoding it would cost about
// 4 million gas per kilobyte.
func Image(alt, svg string) string {
	return "![" + alt + "](<data:image/svg+xml;utf8," + svg + ">)"
}

// hex makes a colour like "#ff8800" URL-safe: "%23ff8800".
func hex(col string) string {
	return "%23" + col[1:]
}

const svgOpen = `%3Csvg xmlns='http://www.w3.org/2000/svg' width='640' height='640' viewBox='0 0 640 640'%3E`

// background paints deep space and a deterministic dusting of faint stars,
// drawn as two paths of zero-length round-capped segments (one dim, one
// bright) instead of one element per star.
func background(x, y int64, count uint64) string {
	out := `%3Crect width='640' height='640' fill='%2305060f'/%3E`
	for layer := uint64(0); layer < 2; layer++ {
		if layer == 0 {
			out += `%3Cpath stroke='%23fff' stroke-linecap='round' stroke-width='1.6' stroke-opacity='.25' d='`
		} else {
			out += `%3Cpath stroke='%23fff' stroke-linecap='round' stroke-width='2' stroke-opacity='.6' d='`
		}
		for i := layer; i < count; i += 2 {
			v := cosmos.Noise(x, y, i)
			out += "M" + nums[v%640] + " " + nums[(v>>16)%640] + "h0"
		}
		out += `'/%3E`
	}
	return out
}

func text(x, y int64, size, fill, font, s string) string {
	return `%3Ctext x='` + n(x) + `' y='` + n(y) + `' fill='` + fill + `' font-size='` + size + `' font-family='` + font + `'%3E` + s + `%3C/text%3E`
}

// seconds formats tenths of a second as "12.3".
func seconds(tenths int64) string {
	return n(tenths/10) + "." + nums[tenths%10]
}

// Phones. A picture shrinks to fit a narrow screen, and its labels shrink
// with it until they cannot be read. Each picture therefore carries a small
// style sheet: when it is drawn narrower than 70% of its own width, labels
// in a group of class "s" grow to read as about 10.5 px, titles ("t") as
// about 17 px, minor labels ("m") and desktop-only ones ("d") hide, and
// phone-only ones ("p") appear. Media queries inside an SVG image measure
// the image itself, so this follows the picture's size on screen, phone or
// narrow window alike.

// phone is the style sheet for a picture w units wide.
func phone(w int64) string {
	return phoneStyle(w, w*21/680, w/20)
}

// phoneStyle is phone with the label and title sizes, in picture units.
func phoneStyle(w, small, title int64) string {
	return `%3Cstyle%3E.p{display:none}@media (max-width:` + n(w*7/10) + `px){.s text{font-size:` + n(small) + `px}.t text{font-size:` + n(title) +
		`px}.m,.d{display:none}.p{display:inline}}%3C/style%3E`
}

// cls wraps part of a picture in a group of class c (see phone).
func cls(c, s string) string {
	return `%3Cg class='` + c + `'%3E` + s + `%3C/g%3E`
}
