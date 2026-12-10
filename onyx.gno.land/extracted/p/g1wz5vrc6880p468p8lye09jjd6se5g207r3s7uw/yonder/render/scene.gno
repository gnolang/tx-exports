package render

import (
	"strconv"

	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// The scene is a star system seen at a slant, like a camera above the orbital
// plane: orbits become ellipses, planets pass in front of the star and behind
// it, and each planet's lit side faces its sun as it travels.
const (
	sceneW         = 800
	sceneH         = 500
	sceneCX        = 400
	sceneCY        = 262
	sceneTilt      = 40  // orbits are squashed to this percent of their width
	sceneOrbitMin  = 62  // px, innermost orbit's half-width
	sceneOrbitSpan = 298 // px, from innermost to outermost orbit (labels fit)
)

const sceneOpen = `%3Csvg xmlns='http://www.w3.org/2000/svg' width='800' height='500' viewBox='0 0 800 500'%3E`

// sceneDefs holds the gradients every scene shares; built once in init.
var sceneDefs string

// Display colours: more saturated than the catalogue colours in cosmos, so
// the scene reads at a glance (hot stars blue, cool stars red).
var (
	sceneStarColors = [7]string{"#6f8cff", "#8fb0ff", "#d4e0ff", "#fff4dc", "#ffdf8a", "#ffad5c", "#ff6a3d"}
	coronaSize      = [7]int64{80, 70, 55, 48, 44, 40, 34} // corona radius, tenths of the disc radius

	// Planet base colours by type (molten ... dwarf).
	planetBase = [10]string{"%233a1a12", "%23a09a94", "%23f0c050", "%23e0a050", "%232a6fd6", "%231f5fd0", "%23a9cde0", "%23e0b07a", "%235fd0e8", "%23b8aca0"}
	typeLabels = [10]string{"molten", "barren", "greenhouse", "desert", "terran", "ocean", "frozen", "gas giant", "ice giant", "dwarf"}

	nebulaColors = [5]string{"#6b3fa0", "#1f6f8b", "#8b2f6b", "#2b4c9b", "#8b4a2b"}
)

func buildSceneDefs() string {
	d := `%3Cdefs%3E`
	for c := 0; c < 7; c++ {
		col := sceneStarColors[c]
		id := strconv.Itoa(c)
		// Star disc: white-hot centre, darker rim (limb darkening).
		d += `%3CradialGradient id='s` + id + `' cx='.45' cy='.42' r='.6'%3E` +
			stop("0", mix(col, 255, 255, 255, 75), "1") + stop(".55", hex(col), "1") + stop("1", mix(col, 0, 0, 0, 25), "1") +
			`%3C/radialGradient%3E`
		// Corona: a wide, soft halo.
		d += `%3CradialGradient id='c` + id + `'%3E` +
			stop("0", hex(col), ".75") + stop(".3", hex(col), ".25") + stop("1", hex(col), "0") +
			`%3C/radialGradient%3E`
	}
	for i, col := range nebulaColors {
		d += `%3CradialGradient id='n` + strconv.Itoa(i) + `'%3E` +
			stop("0", hex(col), ".55") + stop(".5", hex(col), ".18") + stop("1", hex(col), "0") +
			`%3C/radialGradient%3E`
	}
	// Planet shading, lit from local "up": the turning layer keeps that side
	// towards the star.
	d += `%3CradialGradient id='sh' cx='.5' cy='.5' r='.5' fx='.5' fy='.12'%3E` +
		stop("0", "%23fff", ".45") + stop(".35", "%23fff", "0") + stop(".6", "%23000", ".2") +
		stop(".85", "%23000", ".7") + stop("1", "%23000", ".9") + `%3C/radialGradient%3E`
	d += `%3CclipPath id='ball' clipPathUnits='objectBoundingBox'%3E%3Ccircle cx='.5' cy='.5' r='.5'/%3E%3C/clipPath%3E`
	d += `%3ClinearGradient id='tr'%3E` + stop("0", "%23fff", "0") + stop("1", "%23fff", ".25") + `%3C/linearGradient%3E`
	d += `%3CradialGradient id='atm'%3E` + stop(".55", "%2370ffd0", "0") + stop(".78", "%2370ffd0", ".6") + stop("1", "%2370ffd0", "0") + `%3C/radialGradient%3E`
	d += `%3CradialGradient id='vig' r='.75'%3E` + stop(".55", "%23000", "0") + stop("1", "%23000", ".75") + `%3C/radialGradient%3E`
	d += `%3ClinearGradient id='fh'%3E` + stop("0", "%23fff", "0") + stop(".5", "%23fff", ".55") + stop("1", "%23fff", "0") + `%3C/linearGradient%3E`
	d += `%3ClinearGradient id='fv' x2='0' y2='1'%3E` + stop("0", "%23fff", "0") + stop(".5", "%23fff", ".4") + stop("1", "%23fff", "0") + `%3C/linearGradient%3E`
	d += `%3CradialGradient id='cm'%3E` + stop("0", "%23fff", ".95") + stop(".35", "%23a8f0ff", ".45") + stop("1", "%23a8f0ff", "0") + `%3C/radialGradient%3E`
	d += `%3ClinearGradient id='ct'%3E` + stop("0", "%2380e0ff", "0") + stop("1", "%23e8fbff", ".75") + `%3C/linearGradient%3E`
	d += `%3ClinearGradient id='wm' x2='0' y2='1'%3E` + stop("0", "%23ffffff", "1") + stop("1", "%23a9c4ff", "1") + `%3C/linearGradient%3E`
	d += `%3ClinearGradient id='veil' x2='0' y2='1'%3E` + stop("0", "%2303040b", ".85") + stop("1", "%2303040b", "0") + `%3C/linearGradient%3E`
	d += `%3ClinearGradient id='temp'%3E` + stop("0", "%23ff4a2a", "1") + stop(".25", "%23ff9a3d", "1") + stop(".45", "%23ffe08a", "1") +
		stop(".6", "%23fff6e8", "1") + stop(".8", "%23cfe0ff", "1") + stop("1", "%237f9cff", "1") + `%3C/linearGradient%3E`
	d += `%3Cfilter id='blur'%3E%3CfeGaussianBlur stdDeviation='8'/%3E%3C/filter%3E`
	d += `%3CclipPath id='front'%3E%3Crect y='262' width='800' height='238'/%3E%3C/clipPath%3E`
	return d + `%3C/defs%3E`
}

func stop(offset, col, opacity string) string {
	return `%3Cstop offset='` + offset + `' stop-color='` + col + `' stop-opacity='` + opacity + `'/%3E`
}

// mix blends colour "#rrggbb" towards (r, g, b) by pct percent and returns it
// URL-safe ("%23rrggbb").
func mix(col string, r, g, b, pct int64) string {
	ch := func(i int, to int64) string {
		v, _ := strconv.ParseInt(col[i:i+2], 16, 64)
		v += (to - v) * pct / 100
		const digits = "0123456789abcdef"
		return string([]byte{digits[v>>4], digits[v&15]})
	}
	return "%23" + ch(1, r) + ch(3, g) + ch(5, b)
}

// sceneOrbit maps an orbit to its half-width in pixels, on a square-root
// scale so tight inner orbits and distant outer ones fit in one picture.
func sceneOrbit(a, aMax int64) int64 {
	if aMax <= 0 {
		return sceneOrbitMin
	}
	if a > aMax {
		a = aMax
	}
	return sceneOrbitMin + sceneOrbitSpan*cosmos.Isqrt(uint64(a)*1_000_000/uint64(aMax))/1000
}

func ellipsePath(r int64) string {
	ry := n(r * sceneTilt / 100)
	return "M" + n(sceneCX-r) + " " + n(sceneCY) + "a" + n(r) + " " + ry + " 0 1 0 " + n(2*r) + " 0a" + n(r) + " " + ry + " 0 1 0 -" + n(2*r) + " 0Z"
}

// au formats milli-AU with two decimals: 292 -> "0.29".
func au(mAU int64) string {
	frac := (mAU % 1000) / 10
	s := n(mAU/1000) + "."
	if frac < 10 {
		s += "0"
	}
	return s + n(frac)
}

// SystemScene draws system s at block height as a slanted 3D-style scene.
// Speed works as in SystemSVG: 1 is the chain's pace, more is a time-lapse.
func SystemScene(s cosmos.System, height, speed int64) string {
	if speed < 1 {
		speed = 1
	}
	out := sceneBody(s, height, speed)
	out += cls("t", text(24, 40, "26", "%23eef1f8", "Georgia,serif", s.Name))
	out += cls("s", text(24, 66, "12", "%238a93a8", "monospace", s.Star.Spectral()+" "+s.Star.Kind()+" · ("+n(s.X)+", "+n(s.Y)+")"))
	clock := "block " + n(height)
	if speed > 1 {
		clock += " · time-lapse ×" + n(speed)
	}
	out += cls("s", text(24, 480, "12", "%238a93a8", "monospace", clock))
	out += cls("m", text(580, 480, "11", "%23545d72", "monospace", "orbits: square-root scale"))
	return out + `%3C/svg%3E`
}

// HeroScene is the title screen: system s in time-lapse behind a glowing
// YONDER wordmark, a tagline, and the system's name as the star of the day.
func HeroScene(s cosmos.System, height int64) string {
	out := sceneBody(s, height, 20)
	// A dark veil at the top so the title reads over any system.
	out += `%3Crect width='800' height='150' fill='url(%23veil)'/%3E`
	word := `' x='400' y='78' text-anchor='middle' font-family='Georgia,serif' font-size='64' letter-spacing='18'%3EYONDER%3C/text%3E`
	out += `%3Ctext filter='url(%23blur)' fill='%238fb0ff' opacity='.7` + word
	out += `%3Ctext fill='url(%23wm)` + word
	out += cls("s", ctext(400, 112, "14", "%23aab4c8", "a galaxy of 640 billion stars that costs nothing to exist"))
	out += cls("s", ctext(400, 468, "13", "%23dfe4ee", "Star of the day: "+s.Name+" · "+s.Star.Spectral()+" "+s.Star.Kind()))
	out += cls("m", ctext(400, 488, "10", "%236b7690", "block "+n(height)+" · time-lapse ×20 · computed, never stored"))
	return out + `%3C/svg%3E`
}

// sceneBody draws everything of the scene except its captions, leaving the
// svg element open.
func sceneBody(s cosmos.System, height, speed int64) string {
	aMax := s.HZOuterMAU
	if k := len(s.Planets); k > 0 && s.Planets[k-1].OrbitMAU > aMax {
		aMax = s.Planets[k-1].OrbitMAU
	}

	out := sceneOpen + phone(sceneW) + sceneDefs + `%3Crect width='800' height='500' fill='%2303040b'/%3E`

	// Nebula clouds, different for every system.
	for i := uint64(0); i < 3; i++ {
		v := cosmos.Noise(s.X, s.Y, 500+i)
		out += `%3Ccircle cx='` + n(int64(v%800)) + `' cy='` + n(int64((v>>12)%500)) + `' r='` + n(int64(180+(v>>24)%160)) + `' fill='url(%23n` + n(int64((v>>40)%5)) + `)'/%3E`
	}
	out += twinkles(s.X, s.Y)

	// Habitable zone: a green band between two ellipses, labelled at its
	// front right.
	labels := ""
	if s.HZInnerMAU < aMax {
		ri, ro := sceneOrbit(s.HZInnerMAU, aMax), sceneOrbit(s.HZOuterMAU, aMax)
		out += `%3Cpath fill-rule='evenodd' fill='%233ddc84' fill-opacity='.1' d='` + ellipsePath(ro) + ellipsePath(ri) + `'/%3E`
		labels += cls("m", text(sceneCX+ro*8/10+6, sceneCY+ro*sceneTilt/100*6/10+12, "12", "%233ddc84", "sans-serif", "habitable zone"))
	}

	// Orbits, with their distance where there is room for the label.
	orbits := ""
	planets := ""
	lastLabel := int64(-100)
	for i, p := range s.Planets {
		r := sceneOrbit(p.OrbitMAU, aMax)
		orbits += ellipsePath(r)
		planets += scenePlanet(s, p, r, height, speed)
		if r-lastLabel >= 34 || i == len(s.Planets)-1 && r-lastLabel >= 22 {
			unit := ""
			if i == len(s.Planets)-1 {
				unit = " AU"
			}
			labels += cls("m", text(sceneCX-r+3, sceneCY+13, "11", "%236b7690", "monospace", au(p.OrbitMAU)+unit))
			lastLabel = r
		}
	}
	if orbits != "" {
		out += `%3Cpath fill='none' stroke='%238aa0c8' stroke-opacity='.22' d='` + orbits + `'/%3E`
	}
	if a, ok := AsteroidBelt(s); ok {
		out += belt(s, sceneOrbit(a, aMax))
	}
	out += labels

	// Planets behind the star, the star, then the same planets again but only
	// where they are in front of it (the lower half of the picture).
	out += planets + sceneStar(s)
	if planets != "" {
		out += `%3Cg clip-path='url(%23front)'%3E` + planets + `%3C/g%3E`
	}
	if HasComet(s) {
		out += comet(s)
	}

	return out + `%3Crect width='800' height='500' fill='url(%23vig)'/%3E`
}

// twinkles is the starry background in three layers that fade in and out
// at different rhythms.
func twinkles(x, y int64) string {
	out := ""
	durs := [3]string{"4s", "6.5s", "9s"}
	widths := [3]string{"1.4", "1.8", "2.3"}
	for layer := uint64(0); layer < 3; layer++ {
		out += `%3Cpath stroke='%23fff' stroke-linecap='round' stroke-width='` + widths[layer] + `' d='`
		for i := layer; i < 105; i += 3 {
			v := cosmos.Noise(x, y, i)
			out += "M" + n(int64(v%800)) + " " + n(int64((v>>16)%500)) + "h0"
		}
		out += `'%3E%3Canimate attributeName='opacity' values='.15;.8;.15' dur='` + durs[layer] + `' repeatCount='indefinite'/%3E%3C/path%3E`
	}
	return out
}

// sceneStar draws the sun: an outer glow for the rare hot ones, a pulsing
// corona, prominences that flare up and fade at the edge, lens-flare
// streaks, the disc with sunspots drifting across it, and a shimmer (a
// restless flicker on red dwarfs, which are often flare stars).
func sceneStar(s cosmos.System) string {
	st := s.Star
	sr := 12 + cosmos.Isqrt(uint64(st.RadiusMS))/4
	if sr > 34 {
		sr = 34
	}
	id := n(int64(st.Class))
	cx, cy := n(sceneCX), n(sceneCY)
	col := sceneStarColors[st.Class]
	cr := sr * coronaSize[st.Class] / 10
	out := ""
	if st.Class <= cosmos.ClassA {
		out += `%3Ccircle cx='` + cx + `' cy='` + cy + `' r='` + n(cr*2) + `' fill='url(%23c` + id + `)' opacity='.45'/%3E`
	}
	out += `%3Ccircle cx='` + cx + `' cy='` + cy + `' r='` + n(cr) + `' fill='url(%23c` + id + `)'%3E` +
		`%3Canimate attributeName='r' values='` + n(cr*88/100) + `;` + n(cr*112/100) + `;` + n(cr*88/100) + `' dur='7s' repeatCount='indefinite'/%3E%3C/circle%3E`

	// Prominences: loops of gas rising from the edge, behind the disc.
	v := cosmos.Noise(s.X, s.Y, 730)
	glow := mix(col, 255, 255, 255, 35)
	durs := [2]string{"6s", "8.5s"}
	begins := [2]string{"0s", "3.5s"}
	for i := 0; i < 2; i++ {
		a := int64((v >> (uint(i) * 9)) % 360)
		px := func(deg, rr int64) string { return n(sceneCX + rr*cosmos.Cos(deg)/10000) }
		py := func(deg, rr int64) string { return n(sceneCY - rr*cosmos.Sin(deg)/10000) }
		out += `%3Cpath fill='none' stroke='` + glow + `' stroke-width='2.5' stroke-linecap='round' opacity='0' d='M` +
			px(a-14, sr) + " " + py(a-14, sr) + "Q" + px(a, sr*17/10) + " " + py(a, sr*17/10) + " " + px(a+14, sr) + " " + py(a+14, sr) +
			`'%3E%3Canimate attributeName='opacity' values='0;.9;.6;0' dur='` + durs[i] + `' begin='` + begins[i] + `' repeatCount='indefinite'/%3E%3C/path%3E`
	}

	fw, fh := sr*8, sr*3
	out += `%3Crect x='` + n(sceneCX-fw) + `' y='` + n(sceneCY-1) + `' width='` + n(2*fw) + `' height='2' fill='url(%23fh)'/%3E`
	out += `%3Crect x='` + n(sceneCX-1) + `' y='` + n(sceneCY-fh) + `' width='2' height='` + n(2*fh) + `' fill='url(%23fv)'/%3E`
	out += `%3Ccircle cx='` + cx + `' cy='` + cy + `' r='` + n(sr) + `' fill='url(%23s` + id + `)'/%3E`

	// Sunspots drifting across the face, clipped to the disc.
	spots := ""
	for i := int64(0); i < 3; i++ {
		w := cosmos.Noise(s.X, s.Y, 740+uint64(i))
		spots += `%3Cellipse cx='` + n(sceneCX+(i-1)*sr*13/10) + `' cy='` + n(sceneCY+int64(w%uint64(sr+1))-sr/2) + `' rx='` + n(sr/6+1) + `' ry='` + n(sr/9+1) + `' fill='` + mix(col, 0, 0, 0, 55) + `' opacity='.5'/%3E`
	}
	out += `%3CclipPath id='disc'%3E%3Ccircle cx='` + cx + `' cy='` + cy + `' r='` + n(sr) + `'/%3E%3C/clipPath%3E%3Cg clip-path='url(%23disc)'%3E%3Cg%3E` + spots +
		`%3CanimateTransform attributeName='transform' type='translate' from='-` + n(2*sr) + ` 0' to='` + n(2*sr) + ` 0' dur='45s' repeatCount='indefinite'/%3E%3C/g%3E%3C/g%3E`

	flicker, fdur := "0;.18;0", "2.6s"
	if st.Class == cosmos.ClassM {
		flicker, fdur = "0;.3;.05;.38;0;.12;0", "1.6s"
	}
	return out + `%3Ccircle cx='` + cx + `' cy='` + cy + `' r='` + n(sr) + `' fill='%23fff' opacity='0'%3E%3Canimate attributeName='opacity' values='` + flicker + `' dur='` + fdur + `' repeatCount='indefinite'/%3E%3C/circle%3E`
}

// scenePlanet draws one planet travelling its orbit of half-width r,
// starting where the chain says it is at this height. It is two layers that
// move together, on the same track and clock, and grow as the planet swings
// towards the viewer and shrink as it goes behind the star:
//
//	body   atmosphere, rings, surface, moons, label (does not turn, so cloud
//	       bands stay level)
//	shade  day and night sides and a short trail (turns with the motion, so
//	       the light keeps facing the star)
func scenePlanet(s cosmos.System, p cosmos.Planet, r, height, speed int64) string {
	t, depth := orbitTrack(r, p.AngleAt(height)/1000)
	periodBlocks := p.PeriodMDays / cosmos.MilliDaysPerBlock
	if periodBlocks < 1 {
		periodBlocks = 1
	}
	dur := seconds(orbitTenths(periodBlocks, speed))
	motion := motionAttrs(t, dur, keyTimesOrbit)
	// Evenly spaced values: the same clock as the track's keyTimes.
	grow := `%3CanimateTransform attributeName='transform' type='scale' dur='` + dur + `s' repeatCount='indefinite' values='` + depth + `'/%3E`

	pr := 4 + cosmos.Isqrt(uint64(p.RadiusCE))/2
	rx, rry := n(pr*21/10), n(pr*11/20)

	// Body.
	out := `%3Cg%3E`
	if p.Habitable() {
		out += `%3Ccircle r='` + n(pr+6) + `' fill='url(%23atm)'/%3E`
	}
	if p.Rings {
		out += `%3Cellipse rx='` + rx + `' ry='` + rry + `' fill='none' stroke='%23e9dcc0' stroke-opacity='.5' stroke-width='2'/%3E`
	}
	out += `%3Cg clip-path='url(%23ball)'%3E` + surface(p.Type, pr, cosmos.Noise(s.X, s.Y, 600+uint64(p.Index))) + `%3C/g%3E`
	if p.Rings {
		out += `%3Cpath fill='none' stroke='%23e9dcc0' stroke-opacity='.9' stroke-width='2' d='M-` + rx + ` 0A` + rx + ` ` + rry + ` 0 0 0 ` + rx + ` 0'/%3E`
	}
	for i := int64(0); i < p.Moons && i < 2; i++ {
		// A small tilted orbit around the planet; round moons, not squashed.
		mrx := pr*13/10 + 5 + i*5
		mry := mrx * sceneTilt / 100
		marc := "A" + n(mrx) + " " + n(mry) + " 0 1 0 "
		out += `%3Ccircle r='1.8' fill='%23d5d9e0'%3E%3CanimateMotion dur='` + n(5+i*4) + `s' repeatCount='indefinite' path='M` + n(mrx) + ` 0` + marc + `-` + n(mrx) + ` 0` + marc + n(mrx) + ` 0'/%3E%3C/circle%3E`
	}
	col := "%23aab4c8"
	if p.Habitable() {
		col = "%233ddc84"
	}
	// The full label on wide screens; just the letter, larger, on phones.
	out += `%3Ctext class='d' y='` + n(pr+15) + `' text-anchor='middle' fill='` + col + `' font-size='12' font-family='sans-serif'%3E` + p.Letter + " · " + typeLabels[p.Type] + `%3C/text%3E`
	out += `%3Ctext class='p' y='` + n(pr+26) + `' text-anchor='middle' fill='` + col + `' font-size='26' font-weight='bold' font-family='sans-serif' stroke='%2303040b' stroke-width='4' paint-order='stroke'%3E` + p.Letter + `%3C/text%3E`
	out += motion + `/%3E` + grow + `%3C/g%3E`

	// Shade and trail.
	tl := pr * 3
	if tl > 22 {
		tl = 22
	}
	out += `%3Cg%3E%3Crect x='-` + n(pr+tl) + `' y='-1' width='` + n(tl) + `' height='2' fill='url(%23tr)'/%3E%3Ccircle r='` + n(pr) + `' fill='url(%23sh)'/%3E`
	return out + motion + ` rotate='auto'/%3E` + grow + `%3C/g%3E`
}

// surface draws a planet's face in its own coordinates (centre 0, 0, radius
// pr), from a per-planet random number v: bands on giants, continents and
// clouds on terran worlds, ice caps, craters, glowing cracks on lava worlds.
func surface(t cosmos.PlanetType, pr int64, v uint64) string {
	return `%3Ccircle r='` + n(pr) + `' fill='` + planetBase[t] + `'/%3E` + surfaceFeatures(t, pr, v)
}

// surfaceFeatures is surface without the base disc, so a portrait can scroll
// the features across a fixed disc and make the planet seem to turn.
func surfaceFeatures(t cosmos.PlanetType, pr int64, v uint64) string {
	out := ""
	at := func(k uint) int64 { return int64((v>>(k*6))%uint64(pr+1)) - pr/2 } // a spot near the middle
	ellipse := func(cx, cy, erx, ery int64, fill, op string) string {
		return `%3Cellipse cx='` + n(cx) + `' cy='` + n(cy) + `' rx='` + n(erx) + `' ry='` + n(ery) + `' fill='` + fill + `' opacity='` + op + `'/%3E`
	}
	band := func(y, h int64, fill, op string) string {
		return `%3Crect x='-` + n(pr) + `' y='` + n(y) + `' width='` + n(2*pr) + `' height='` + n(h) + `' fill='` + fill + `' opacity='` + op + `'/%3E`
	}
	switch t {
	case cosmos.GasGiant:
		for i := int64(0); i < 3; i++ {
			out += band(-pr*6/10+i*pr*45/100, pr/4+1, "%23a0643a", ".55")
		}
		out += band(-pr/10, pr/8+1, "%23fff0d8", ".5")
		if v%2 == 0 {
			out += ellipse(pr/3, pr*3/10, pr/4+1, pr/7+1, "%23c0583a", ".85")
		}
	case cosmos.IceGiant:
		out += band(-pr/2, pr/6+1, "%23e0fbff", ".35") + band(pr/4, pr/6+1, "%233a9ab8", ".4")
	case cosmos.Terran:
		out += ellipse(at(0), at(1), pr/2+1, pr/3+1, "%233fa55a", ".95")
		out += ellipse(at(2), at(3), pr/3+1, pr/4+1, "%238a7a4a", ".9")
		out += ellipse(at(4), at(5), pr/3+1, pr/5+1, "%233fa55a", ".9")
		out += ellipse(at(6), -pr/3, pr/2+1, pr/8+1, "%23fff", ".6")
		out += ellipse(0, -pr, pr*7/10, pr/4+1, "%23fff", ".9")
	case cosmos.Ocean:
		out += ellipse(at(0), at(1), pr/6+1, pr/8+1, "%233fa55a", ".9")
		out += ellipse(at(2), -pr/4, pr*6/10, pr/8+1, "%23fff", ".55")
		out += ellipse(at(3), pr/3, pr/2, pr/9+1, "%23fff", ".45")
	case cosmos.Frozen:
		out += ellipse(0, -pr, pr*9/10, pr*4/10, "%23fff", ".95") + ellipse(0, pr, pr*8/10, pr*3/10, "%23fff", ".9")
		out += ellipse(at(0), at(1), pr/4+1, pr/6+1, "%2380aac8", ".6")
	case cosmos.Desert:
		out += band(-pr/3, pr/7+1, "%23b0702e", ".5") + band(pr/5, pr/8+1, "%23b0702e", ".45")
		out += ellipse(at(0), at(1), pr/3+1, pr/4+1, "%23c08040", ".6")
	case cosmos.Molten:
		a, b := at(0), at(1)
		out += ellipse(0, 0, pr, pr, "%23ff5a1f", ".25")
		out += `%3Cpath fill='none' stroke='%23ff8a2a' stroke-width='1.3' stroke-linecap='round' d='M-` + n(pr) + ` ` + n(b) + `L` + n(a) + ` ` + n(b/2) + `L` + n(pr) + ` ` + n(-a/2) + `M` + n(a) + ` ` + n(b/2) + `L` + n(-a/2) + ` ` + n(pr) + `'/%3E`
	case cosmos.Greenhouse:
		out += band(-pr/2, pr/7+1, "%23fff3c0", ".5") + band(0, pr/6+1, "%23d09a30", ".4") + band(pr/2, pr/8+1, "%23fff3c0", ".4")
	default: // barren rock and dwarf planets: craters
		for i := uint(0); i < 3; i++ {
			out += `%3Ccircle cx='` + n(at(i*2)) + `' cy='` + n(at(i*2+1)) + `' r='` + n(pr/5+1) + `' fill='%23000' opacity='.25'/%3E`
		}
	}
	return out
}
