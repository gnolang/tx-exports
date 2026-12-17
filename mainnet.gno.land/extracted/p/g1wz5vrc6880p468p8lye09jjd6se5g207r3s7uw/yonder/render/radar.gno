package render

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// Pictures for the places where there is nothing to see: empty space gets a
// ship's radar showing the stars around you, and a page that does not exist
// gets a lost probe drifting in the dark.

// RadarRange is how many cells the radar reaches in each direction.
const RadarRange = 6

const (
	radarSize = 560
	radarC    = 280 // centre
	radarCell = 38  // pixels per cell
	radarDur  = 60  // tenths of a second per sweep
)

// Blip is a named star to label on the radar.
type Blip struct {
	X, Y int64
	Name string
}

// RadarSVG draws a ship's radar centred on (x, y): range rings, a turning
// sweep, and the stars within RadarRange cells (from cosmos.AreaStars). Each
// star flashes as the sweep passes over it. The stars in named get a label.
func RadarSVG(x, y int64, stars []cosmos.StarPoint, named []Blip) string {
	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='560' height='560' viewBox='0 0 560 560'%3E` + phone(560) + sceneDefs +
		`%3ClinearGradient id='sw' x1='0' y1='0' x2='1' y2='0'%3E` + stop("0", "%233ddc84", ".0") + stop("1", "%233ddc84", ".35") + `%3C/linearGradient%3E` +
		`%3CradialGradient id='scr'%3E` + stop("0", "%230b1f17", "1") + stop("1", "%2304080a", "1") + `%3C/radialGradient%3E` +
		`%3Crect width='560' height='560' rx='16' fill='%2303050a'/%3E`
	outer := int64(RadarRange*radarCell + 16)
	out += `%3Ccircle cx='280' cy='280' r='` + n(outer) + `' fill='url(%23scr)' stroke='%233ddc84' stroke-opacity='.6' stroke-width='2'/%3E`

	// Range rings every two cells, a crosshair, and bearing ticks.
	for k := int64(2); k <= RadarRange; k += 2 {
		out += `%3Ccircle cx='280' cy='280' r='` + n(k*radarCell) + `' fill='none' stroke='%233ddc84' stroke-opacity='.22'/%3E`
		out += cls("m", otext(radarC+4, radarC-k*radarCell-4, "11", "%233ddc84", "monospace", "start", n(k)))
	}
	out += `%3Cpath stroke='%233ddc84' stroke-opacity='.22' d='M280 ` + n(radarC-outer) + `V` + n(radarC+outer) + `M` + n(radarC-outer) + ` 280H` + n(radarC+outer) + `'/%3E`
	ticks := ""
	for deg := int64(0); deg < 360; deg += 15 {
		s, c := cosmos.Sin(deg), cosmos.Cos(deg)
		in := outer - 6
		if deg%90 == 0 {
			in = outer - 12
		}
		ticks += "M" + n(radarC+in*s/10000) + " " + n(radarC-in*c/10000) + "L" + n(radarC+outer*s/10000) + " " + n(radarC-outer*c/10000)
	}
	out += `%3Cpath stroke='%233ddc84' stroke-opacity='.6' d='` + ticks + `'/%3E`
	out += cls("s", otext(280, radarC-outer-8, "13", "%233ddc84", "monospace", "middle", "N"))

	// The sweep: a fading wedge with a bright leading edge, turning clockwise
	// from north.
	out += `%3Cg%3E%3Cpath d='M280 280L` + n(radarC-outer*5/10) + ` ` + n(radarC-outer*87/100) + `A` + n(outer) + ` ` + n(outer) + ` 0 0 1 280 ` + n(radarC-outer) + `Z' fill='url(%23sw)'/%3E` +
		`%3Cpath d='M280 280V` + n(radarC-outer) + `' stroke='%233ddc84' stroke-width='2'/%3E` +
		`%3CanimateTransform attributeName='transform' type='rotate' from='0 280 280' to='360 280 280' dur='` + seconds(radarDur) + `s' repeatCount='indefinite'/%3E%3C/g%3E`

	// Stars, flashing as the sweep passes their bearing.
	for _, p := range stars {
		dx, dy := p.X-x, p.Y-y
		if dx*dx+dy*dy > RadarRange*RadarRange {
			continue
		}
		px, py := radarC+dx*radarCell, radarC-dy*radarCell
		r := int64(9 - p.Class)
		begin := seconds(bearing(dx, dy) * radarDur / 360)
		out += `%3Ccircle cx='` + n(px) + `' cy='` + n(py) + `' r='` + n(r*2) + `' fill='url(%23c` + n(int64(p.Class)) + `)' opacity='.3'%3E` +
			`%3Canimate attributeName='opacity' values='1;.3' dur='` + seconds(radarDur) + `s' begin='` + begin + `s' repeatCount='indefinite'/%3E%3C/circle%3E`
		out += `%3Ccircle cx='` + n(px) + `' cy='` + n(py) + `' r='` + n(r/2+2) + `' fill='url(%23s` + n(int64(p.Class)) + `)'/%3E`
	}
	for _, b := range named {
		px, py := radarC+(b.X-x)*radarCell, radarC-(b.Y-y)*radarCell
		out += `%3Ccircle cx='` + n(px) + `' cy='` + n(py) + `' r='11' fill='none' stroke='%233ddc84' stroke-dasharray='3 3'/%3E`
		out += cls("s", otext(px, py+27, "12", "%23dfe4ee", "sans-serif", "middle", b.Name))
	}

	// You, at the centre.
	out += `%3Cpath d='M280 268l7 18l-7 -5l-7 5z' fill='%23eef1f8'/%3E` +
		`%3Ccircle cx='280' cy='280' r='14' fill='none' stroke='%23eef1f8' stroke-opacity='.6'%3E` +
		`%3Canimate attributeName='r' values='8;26' dur='2s' repeatCount='indefinite'/%3E%3Canimate attributeName='stroke-opacity' values='.7;0' dur='2s' repeatCount='indefinite'/%3E%3C/circle%3E`
	out += cls("s", otext(16, 32, "13", "%233ddc84", "monospace", "start", "SHORT-RANGE SCAN")+
		otext(16, 546, "12", "%238a93a8", "monospace", "start", "you: "+n(x)+", "+n(y)))
	out += cls("m", otext(544, 546, "12", "%238a93a8", "monospace", "end", "rings: 2 cells"))
	return out + `%3C/svg%3E`
}

// bearing is the compass direction of (dx, dy) from the centre, in degrees
// clockwise from north (dy grows northwards). It uses a straight-line
// approximation of the arctangent, good to about 4 degrees, plenty for
// timing a radar flash.
func bearing(dx, dy int64) int64 {
	ax, ay := dx, dy
	if ax < 0 {
		ax = -ax
	}
	if ay < 0 {
		ay = -ay
	}
	if ax == 0 && ay == 0 {
		return 0
	}
	var a int64 // angle away from the north-south axis
	if ay >= ax {
		a = 45 * ax / ay
	} else {
		a = 90 - 45*ay/ax
	}
	switch {
	case dx >= 0 && dy >= 0:
		return a
	case dx >= 0:
		return 180 - a
	case dy < 0:
		return 180 + a
	}
	return 360 - a
}

// LostSVG is the picture for a page that does not exist: deep space and a
// small probe tumbling slowly past, its beacon blinking, under the words
// SIGNAL LOST. seed varies the sky.
func LostSVG(seed int64) string {
	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='800' height='260' viewBox='0 0 800 260'%3E` + phone(800) + sceneDefs +
		`%3Crect width='800' height='260' rx='12' fill='%2303040b'/%3E` +
		nebulae(seed, 7, 800, 260, 3) + farStars(seed, 7, 800, 260, 90)
	// The probe: a body, two solar panels and an antenna, drifting right to
	// left while it slowly tumbles.
	out += `%3Cg%3E%3Cg%3E` +
		`%3Crect x='-9' y='-7' width='18' height='14' rx='2' fill='%23c9ced8'/%3E` +
		`%3Crect x='-38' y='-5' width='24' height='10' fill='%233a5bb0' stroke='%238fb0ff' stroke-width='.8'/%3E` +
		`%3Crect x='14' y='-5' width='24' height='10' fill='%233a5bb0' stroke='%238fb0ff' stroke-width='.8'/%3E` +
		`%3Cpath d='M-14 0H-9M9 0H14M0 -7V-17' stroke='%23c9ced8' stroke-width='1.5'/%3E` +
		`%3Ccircle cy='-18' r='2.5' fill='%23ff6a3d'%3E%3Canimate attributeName='opacity' values='1;.1;1' dur='1.4s' repeatCount='indefinite'/%3E%3C/circle%3E` +
		`%3CanimateTransform attributeName='transform' type='rotate' from='0' to='-360' dur='40s' repeatCount='indefinite'/%3E%3C/g%3E` +
		`%3CanimateTransform attributeName='transform' type='translate' values='860 150;-60 110' dur='60s' repeatCount='indefinite'/%3E%3C/g%3E`
	out += `%3Ctext x='400' y='112' text-anchor='middle' fill='%23eef1f8' fill-opacity='.9' font-size='40' font-family='monospace' letter-spacing='12'%3ESIGNAL LOST` +
		`%3Canimate attributeName='fill-opacity' values='.9;.9;.3;.9;.9' keyTimes='0;0.9;0.93;0.96;1' dur='5s' repeatCount='indefinite'/%3E%3C/text%3E`
	out += cls("d", otext(400, 146, "14", "%238a93a8", "sans-serif", "middle", "No chart covers these coordinates. Plot a new course below."))
	out += cls("p", cls("s", otext(400, 156, "14", "%238a93a8", "sans-serif", "middle", "Plot a new course below.")))
	return out + `%3Cpath d='M0 0h800v260h-800z' fill='url(%23vig)'/%3E%3C/svg%3E`
}
