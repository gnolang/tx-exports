package render

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// WarpSVG is the banner shown after a warp: stars stretch into streaks as
// the ship drops out of hyperspace, a flash, and then the destination star
// glows into view with its name. It plays once when the page loads (every
// animation ends with fill='freeze'), leaving the star and name on screen.
// seed varies the streak pattern.
func WarpSVG(name string, class cosmos.Class, seed int64) string {
	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='800' height='200' viewBox='0 0 800 200'%3E` + phone(800) + sceneDefs +
		`%3Crect width='800' height='200' rx='12' fill='%2303040b'/%3E` + farStars(seed, 11, 800, 200, 70)

	// Two layers of streaks rushing outwards from the centre at different
	// speeds. Each is a ring of short dashes scaled up from the middle; the
	// stroke keeps its width while the group grows.
	for layer := int64(0); layer < 2; layer++ {
		d := ""
		for i := int64(0); i < 36; i++ {
			v := cosmos.Noise(seed, layer, uint64(i))
			deg := i*10 + int64(v%10)
			r0 := 6 + int64((v>>8)%14)
			r1 := r0 + 5 + int64((v>>16)%8)
			s, c := cosmos.Sin(deg), cosmos.Cos(deg)
			d += "M" + n(r0*c/1000) + " " + n(r0*s/1000/3) + "L" + n(r1*c/1000) + " " + n(r1*s/1000/3)
		}
		// At scale 1 the dashes sit 60 to 320 px from the centre (sin and cos
		// are in 1/10000, divided by 1000 above), squashed vertically to fit
		// the wide banner. The scale speeds up as it goes, like a rush.
		dur, to := "1.4s", ".5;2;8"
		if layer == 1 {
			dur, to = "1.8s", ".3;1;4"
		}
		out += `%3Cg transform='translate(400 100)'%3E%3Cpath d='` + d + `' stroke='%23cfe0ff' stroke-width='1.6' stroke-linecap='round' vector-effect='non-scaling-stroke' opacity='0'%3E` +
			`%3CanimateTransform attributeName='transform' type='scale' values='.1;` + to + `' dur='` + dur + `' fill='freeze'/%3E` +
			`%3Canimate attributeName='opacity' values='0;1;1;0' keyTimes='0;0.15;0.75;1' dur='` + dur + `' fill='freeze'/%3E%3C/path%3E%3C/g%3E`
	}

	// The flash as the ship drops out, then the star swelling into view.
	out += `%3Crect width='800' height='200' rx='12' fill='%23dfe8ff' opacity='0'%3E` +
		`%3Canimate attributeName='opacity' values='0;.55;0' dur='.6s' begin='1.4s' fill='freeze'/%3E%3C/rect%3E`
	cn := n(int64(class))
	out += `%3Ccircle cx='400' cy='100' r='0' fill='url(%23c` + cn + `)'%3E` +
		`%3Canimate attributeName='r' values='0;150;90' dur='1.2s' begin='1.5s' fill='freeze'/%3E%3C/circle%3E` +
		`%3Ccircle cx='400' cy='100' r='0' fill='url(%23s` + cn + `)'%3E` +
		`%3Canimate attributeName='r' values='0;30;22' dur='1.2s' begin='1.5s' fill='freeze'/%3E%3C/circle%3E`

	// The words come last.
	words := cls("s", otext(400, 48, "13", "%233ddc84", "monospace", "middle", "HYPERSPACE JUMP COMPLETE")) +
		cls("t", otext(400, 172, "26", "%23eef1f8", "sans-serif", "middle", "Arrived at "+name))
	out += `%3Cg opacity='0'%3E` + words + `%3Canimate attributeName='opacity' values='0;1' dur='.8s' begin='1.9s' fill='freeze'/%3E%3C/g%3E`
	return out + `%3Cpath d='M0 0h800v200h-800z' fill='url(%23vig)'/%3E%3C/svg%3E`
}
