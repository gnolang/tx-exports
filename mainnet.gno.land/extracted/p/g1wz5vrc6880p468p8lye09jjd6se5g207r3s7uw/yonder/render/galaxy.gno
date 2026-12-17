package render

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// GalaxySpan is how many sectors a galaxy map shows on each side.
const GalaxySpan int64 = 5

const (
	galaxyTile = Size / GalaxySpan              // 128 px per sector
	galaxyCell = galaxyTile / cosmos.SectorSize // 8 px per cell
)

// dotWidth is the drawn size of a star of each class on the galaxy map.
var dotWidth = [7]string{"7.5", "6.5", "5.5", "4.6", "4", "3.4", "3"}

// GalaxyStars lists every star of the GalaxySpan x GalaxySpan sectors centred
// on sector (csx, csy), with its class: all a galaxy map needs.
func GalaxyStars(csx, csy int64) []cosmos.StarPoint {
	half := GalaxySpan / 2
	side := GalaxySpan * cosmos.SectorSize
	return cosmos.AreaStars((csx-half)*cosmos.SectorSize, (csy-half)*cosmos.SectorSize, side, side)
}

// Explorer colours on the galaxy map, for the explorers with the most claims
// in view; everyone else is drawn in OtherColor.
var ExplorerColors = [6]string{"#ff7a59", "#5ec8ff", "#c58cff", "#ff6fb5", "#7ee0c3", "#e9ff70"}

// OtherColor marks claims by explorers beyond the first six in view.
const OtherColor = "#aab4c8"

// Claim is a claimed star on the galaxy map. Owner indexes ExplorerColors,
// or is -1 for OtherColor. Fleet is 1 for Amber, 2 for Azure, 0 for neither.
type Claim struct {
	X, Y  int64
	Owner int
	Fleet int
}

// Trail is one explorer's flight path through the map: their claims in the
// order they made them.
type Trail struct {
	Owner  int
	Points []cosmos.Coord
}

// GalaxyOverlay is what the game adds to the galaxy map; any part may be
// empty.
type GalaxyOverlay struct {
	Names    []Blip   // landmarks (rare bright stars) to label
	Claims   []Claim  // claimed stars in view
	Trails   []Trail  // explorers' flight paths
	Owners   []string // legend names for ExplorerColors, in order
	Today    Blip     // the star of the day, if HasToday
	HasToday bool
	Ship     Blip // the viewer's ship, if HasShip
	HasShip  bool
	Reach    int64 // cells the ship can fly now
	Range    int64 // cells a full tank reaches
	FuelStep int64 // cells one fuel flies: rings are drawn this far apart
}

const galaxyH = 724 // the map, then the legend band

// galaxyPos is where star (x, y) is drawn: its cell's centre, nudged by up
// to 2 px so the stars do not line up in a lattice (a full hash per star
// would cost far more gas). x0 and yTop are the map's west column and north
// row.
func galaxyPos(x0, yTop, x, y int64) (int64, int64) {
	h := uint64(x*73856093) ^ uint64(y*19349663)
	h ^= h >> 13
	return (x-x0)*galaxyCell + galaxyCell/2 + int64(h%5) - 2, (yTop-y)*galaxyCell + galaxyCell/2 + int64((h>>7)%5) - 2
}

func ownerColor(o int) string {
	if o >= 0 && o < len(ExplorerColors) {
		return hex(ExplorerColors[o])
	}
	return hex(OtherColor)
}

// GalaxySVG draws the stars from GalaxyStars(csx, csy) as a star chart: one
// dot per star, coloured and sized by class, over nebulae, with the sector
// grid, edge coordinates and the centre sector outlined. Rare hot stars glow
// and flare. The overlay adds the game: landmark names, claimed stars ringed
// in their explorer's colour, flight paths, the star of the day, and the
// viewer's ship with how far its fuel reaches. A legend runs along the foot.
func GalaxySVG(csx, csy int64, stars []cosmos.StarPoint, o GalaxyOverlay) string {
	half := GalaxySpan / 2
	x0 := (csx - half) * cosmos.SectorSize
	yTop := (csy+half+1)*cosmos.SectorSize - 1

	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='640' height='` + n(galaxyH) + `' viewBox='0 0 640 ` + n(galaxyH) + `'%3E` + phone(640) + sceneDefs +
		`%3Crect width='640' height='` + n(galaxyH) + `' fill='%2303040b'/%3E` + nebulae(csx*31+7, csy*37+11, 640, 640, 4)
	grid := ""
	for i := int64(1); i < GalaxySpan; i++ {
		p := n(i * galaxyTile)
		grid += "M" + p + " 0V640M0 " + p + "H640"
	}
	out += `%3Cpath stroke='%2330405e' stroke-dasharray='2 6' d='` + grid + `'/%3E`
	c := n(half * galaxyTile)
	out += `%3Crect x='` + c + `' y='` + c + `' width='` + n(galaxyTile) + `' height='` + n(galaxyTile) + `' rx='6' fill='%233ddc84' fill-opacity='.05' stroke='%233ddc84' stroke-width='1.5'%3E` +
		`%3Canimate attributeName='stroke-opacity' values='.35;.9;.35' dur='4s' repeatCount='indefinite'/%3E%3C/rect%3E`

	// The ship's reach, under the stars: what a full tank covers, faint, and
	// what the fuel on board covers now.
	if o.HasShip {
		sx, sy := galaxyPos(x0, yTop, o.Ship.X, o.Ship.Y)
		// A ring for each fuel the ship has, up to six: what each costs.
		if o.FuelStep > 0 {
			rings := o.Reach / o.FuelStep
			if rings > 6 {
				rings = 6
			}
			for k := int64(1); k <= rings; k++ {
				r := k * o.FuelStep * galaxyCell
				out += `%3Ccircle cx='` + n(sx) + `' cy='` + n(sy) + `' r='` + n(r) + `' fill='none' stroke='%233ddc84' stroke-opacity='.28'/%3E`
				if ty := sy - r - 3; ty > 24 {
					label := n(k)
					if k == 1 {
						label = "1 fuel"
					}
					out += cls("s", otext(sx, ty, "10", "%233ddc84", "sans-serif", "middle", label))
				}
			}
		}
		if o.Range > 0 {
			out += `%3Ccircle cx='` + n(sx) + `' cy='` + n(sy) + `' r='` + n(o.Range*galaxyCell) + `' fill='none' stroke='%233ddc84' stroke-opacity='.3' stroke-dasharray='3 7'/%3E`
		}
		if o.Reach > 0 {
			out += `%3Ccircle cx='` + n(sx) + `' cy='` + n(sy) + `' r='` + n(o.Reach*galaxyCell) + `' fill='%233ddc84' fill-opacity='.07' stroke='%233ddc84' stroke-opacity='.8' stroke-width='1.5'%3E` +
				`%3Canimate attributeName='fill-opacity' values='.04;.1;.04' dur='5s' repeatCount='indefinite'/%3E%3C/circle%3E`
		}
	}

	// Flight paths, also under the stars.
	for _, tr := range o.Trails {
		if len(tr.Points) < 2 {
			continue
		}
		d := ""
		for i, p := range tr.Points {
			px, py := galaxyPos(x0, yTop, p.X, p.Y)
			if i == 0 {
				d += "M" + n(px) + " " + n(py)
			} else {
				d += "L" + n(px) + " " + n(py)
			}
		}
		out += `%3Cpath d='` + d + `' fill='none' stroke='` + ownerColor(tr.Owner) + `' stroke-opacity='.55' stroke-width='1.5' stroke-dasharray='5 4'%3E` +
			`%3Canimate attributeName='stroke-dashoffset' from='18' to='0' dur='1.5s' repeatCount='indefinite'/%3E%3C/path%3E`
	}

	// One path per class: thousands of stars as a handful of elements. Each
	// row of cells is collected separately first, which keeps the strings
	// being extended short (concatenation copies the whole string).
	var paths [7]string
	glow := ""
	var row [7]string
	rowY := int64(-1 << 62)
	for _, p := range stars {
		if p.Y != rowY {
			for k := range row {
				paths[k] += row[k]
				row[k] = ""
			}
			rowY = p.Y
		}
		px, py := galaxyPos(x0, yTop, p.X, p.Y)
		row[p.Class] += "M" + n(px) + " " + n(py) + "h0"
		if p.Class <= cosmos.ClassA {
			glow += `%3Ccircle cx='` + n(px) + `' cy='` + n(py) + `' r='18' fill='url(%23c` + n(int64(p.Class)) + `)'/%3E`
			if p.Class <= cosmos.ClassB {
				glow += flare(px, py, 16)
			}
		}
	}
	for k := range row {
		paths[k] += row[k]
	}
	out += glow
	twinkle := [7]string{"", "", "", "", "7s", "5s", "3.5s"} // G, K, M stars shimmer
	for k := len(paths) - 1; k >= 0; k-- {                   // coolest first, hottest on top
		if paths[k] == "" {
			continue
		}
		out += `%3Cpath stroke='` + hex(sceneStarColors[k]) + `' stroke-linecap='round' stroke-width='` + dotWidth[k] + `' d='` + paths[k] + `'`
		if twinkle[k] != "" {
			out += `%3E%3Canimate attributeName='opacity' values='.6;1;.6' dur='` + twinkle[k] + `' repeatCount='indefinite'/%3E%3C/path%3E`
		} else {
			out += `/%3E`
		}
	}

	// Claimed stars: a ring in their explorer's colour.
	for _, cl := range o.Claims {
		px, py := galaxyPos(x0, yTop, cl.X, cl.Y)
		if cl.Fleet == 1 || cl.Fleet == 2 { // territory: a glow in the fleet's colour
			out += `%3Ccircle cx='` + n(px) + `' cy='` + n(py) + `' r='17' fill='` + hex(FleetColors[cl.Fleet-1]) + `' fill-opacity='.45'/%3E`
		}
		out += `%3Ccircle cx='` + n(px) + `' cy='` + n(py) + `' r='5.5' fill='none' stroke='` + ownerColor(cl.Owner) + `' stroke-width='1.6'/%3E`
	}

	// Landmarks: the rare bright stars, by name.
	for _, b := range o.Names {
		if o.HasShip && b.X == o.Ship.X && b.Y == o.Ship.Y {
			continue
		}
		px, py := galaxyPos(x0, yTop, b.X, b.Y)
		anchor, lx := "start", px+12
		if px > 520 {
			anchor, lx = "end", px-12
		}
		out += cls("s", otext(lx, py+4, "11", "%23d4e0ff", "sans-serif", anchor, b.Name))
	}

	// The star of the day: a gold target.
	if o.HasToday {
		px, py := galaxyPos(x0, yTop, o.Today.X, o.Today.Y)
		out += `%3Cg stroke='%23ffd479' stroke-width='1.5' fill='none'%3E%3Ccircle cx='` + n(px) + `' cy='` + n(py) + `' r='13'%3E` +
			`%3Canimate attributeName='r' values='11;16;11' dur='2.5s' repeatCount='indefinite'/%3E%3C/circle%3E` +
			`%3Cpath d='M` + n(px-22) + " " + n(py) + "h7M" + n(px+15) + " " + n(py) + "h7M" + n(px) + " " + n(py-22) + "v7M" + n(px) + " " + n(py+15) + `v7'/%3E%3C/g%3E`
		out += cls("s", otext(px, py-26, "11", "%23ffd479", "sans-serif", "middle", "Star of the day: "+o.Today.Name))
	}

	// The viewer's ship: an arrow pointing north, in a pulsing beacon.
	if o.HasShip {
		px, py := galaxyPos(x0, yTop, o.Ship.X, o.Ship.Y)
		out += `%3Ccircle cx='` + n(px) + `' cy='` + n(py) + `' r='10' fill='none' stroke='%233ddc84' stroke-width='2'%3E` +
			`%3Canimate attributeName='r' values='10;22' dur='2s' repeatCount='indefinite'/%3E` +
			`%3Canimate attributeName='stroke-opacity' values='.9;0' dur='2s' repeatCount='indefinite'/%3E%3C/circle%3E`
		out += `%3Cpath d='M` + n(px) + " " + n(py-12) + "l8 19l-8 -5l-8 5z' fill='%233ddc84' stroke='%2303040b' stroke-width='1.5'/%3E"
		out += cls("t", otext(px, py+28, "13", "%233ddc84", "sans-serif", "middle", "YOU"))
	}

	// Sector labels, top-left of each tile.
	for r := int64(0); r < GalaxySpan; r++ {
		for k := int64(0); k < GalaxySpan; k++ {
			col := "%235d6a85"
			if r == half && k == half {
				col = "%233ddc84"
			}
			out += cls("m", otext(k*galaxyTile+6, r*galaxyTile+18, "12", col, "monospace", "start", n(csx-half+k)+", "+n(csy+half-r)))
		}
	}
	out += `%3Crect width='640' height='640' fill='url(%23vig)'/%3E`

	// Scale and compass.
	out += `%3Cpath d='M20 622h80' stroke='%23aab4c8' stroke-width='1.5'/%3E%3Cpath d='M20 617v10M100 617v10' stroke='%23aab4c8'/%3E`
	out += cls("m", otext(110, 626, "11", "%23aab4c8", "sans-serif", "start", "10 cells = 1 fuel"))
	out += cls("s", otext(620, 628, "12", "%238a93a8", "monospace", "end", "N ↑"))

	// The legend.
	out += `%3Cpath d='M0 640.5h640' stroke='%2330405e'/%3E`
	for k := int64(0); k < 7; k++ {
		cx := 28 + k*40
		out += `%3Ccircle cx='` + n(cx) + `' cy='666' r='` + dotRadius[k] + `' fill='` + hex(sceneStarColors[k]) + `'/%3E`
		out += cls("s", otext(cx+8, 670, "11", "%23aab4c8", "sans-serif", "start", classLetters[k:k+1]))
	}
	fleets := false
	for _, cl := range o.Claims {
		fleets = fleets || cl.Fleet != 0
	}
	if fleets {
		for i, name := range [2]string{"Amber Fleet", "Azure Fleet"} {
			x := int64(312 + i*100)
			out += `%3Ccircle cx='` + n(x) + `' cy='666' r='8' fill='` + hex(FleetColors[i]) + `' fill-opacity='.55'/%3E`
			out += cls("s", otext(x+13, 670, "11", "%23aab4c8", "sans-serif", "start", name))
		}
	} else {
		out += cls("m", otext(310, 670, "11", "%238a93a8", "sans-serif", "start", "hot and rare to cool and common"))
	}
	out += `%3Ccircle cx='520' cy='666' r='5.5' fill='none' stroke='%23aab4c8' stroke-width='1.6'/%3E`
	out += cls("s", otext(532, 670, "11", "%23aab4c8", "sans-serif", "start", "claimed"))
	if len(o.Owners) == 0 {
		out += cls("s", otext(20, 702, "12", "%238a93a8", "sans-serif", "start", "Nobody has claimed a star here yet."))
	} else {
		x := int64(20)
		for i, name := range o.Owners {
			if i >= len(ExplorerColors) || x > 560 {
				break
			}
			out += `%3Cpath d='M` + n(x) + ` 698h16' stroke='` + ownerColor(i) + `' stroke-width='3' stroke-linecap='round'/%3E`
			out += cls("s", otext(x+22, 702, "12", "%23eef1f8", "sans-serif", "start", name))
			x += 34 + int64(len(name))*7
		}
	}
	return out + `%3C/svg%3E`
}

// dotRadius is a legend dot's radius for each class, matching dotWidth.
var dotRadius = [7]string{"5", "4.5", "4", "3.5", "3", "2.7", "2.4"}
