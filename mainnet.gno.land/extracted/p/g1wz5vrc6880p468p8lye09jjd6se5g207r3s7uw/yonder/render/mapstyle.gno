package render

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// Shared looks for the star maps, matching the system scene.

// nebulae paints count soft coloured clouds over a w x h picture, placed
// from the seed (x, y) so each map has its own sky.
func nebulae(x, y, w, h int64, count uint64) string {
	out := ""
	for i := uint64(0); i < count; i++ {
		v := cosmos.Noise(x, y, 500+i)
		out += `%3Ccircle cx='` + n(int64(v%uint64(w))) + `' cy='` + n(int64((v>>12)%uint64(h))) + `' r='` + n(int64(160+(v>>24)%180)) + `' fill='url(%23n` + n(int64((v>>40)%5)) + `)'/%3E`
	}
	return out
}

// farStars is a faint twinkling dust of distant stars, in two layers.
func farStars(x, y, w, h int64, count uint64) string {
	out := ""
	durs := [2]string{"5s", "8s"}
	for layer := uint64(0); layer < 2; layer++ {
		out += `%3Cpath stroke='%23fff' stroke-linecap='round' stroke-width='1.3' d='`
		for i := layer; i < count; i += 2 {
			v := cosmos.Noise(x, y, i)
			out += "M" + n(int64(v%uint64(w))) + " " + n(int64((v>>16)%uint64(h))) + "h0"
		}
		out += `'%3E%3Canimate attributeName='opacity' values='.1;.5;.1' dur='` + durs[layer] + `' repeatCount='indefinite'/%3E%3C/path%3E`
	}
	return out
}

// otext is text with a dark outline, readable over stars and glows. anchor
// is "start" or "middle".
func otext(x, y int64, size, fill, font, anchor, s string) string {
	return `%3Ctext x='` + n(x) + `' y='` + n(y) + `' text-anchor='` + anchor + `' fill='` + fill + `' font-size='` + size + `' font-family='` + font +
		`' stroke='%2303040b' stroke-width='3' stroke-opacity='.85' paint-order='stroke'%3E` + s + `%3C/text%3E`
}

// flare is a small lens-flare cross centred on (x, y), half-width w.
func flare(x, y, w int64) string {
	return `%3Crect x='` + n(x-w) + `' y='` + n(y) + `' width='` + n(2*w) + `' height='1' fill='url(%23fh)'/%3E` +
		`%3Crect x='` + n(x) + `' y='` + n(y-w/2) + `' width='1' height='` + n(w) + `' fill='url(%23fv)'/%3E`
}
