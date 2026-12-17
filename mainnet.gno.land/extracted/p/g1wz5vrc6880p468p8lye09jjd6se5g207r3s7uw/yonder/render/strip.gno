package render

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// PlanetStrip draws every planet of s side by side as a close-up portrait,
// lit from the left (where its star is), with rings, moons, atmosphere and
// a caption: letter and type, size, and length of its year. It returns ""
// for a system without planets.
func PlanetStrip(s cosmos.System) string {
	k := int64(len(s.Planets))
	if k == 0 {
		return ""
	}
	cell := int64(800) / k
	if cell > 200 {
		cell = 200
	}
	w := cell * k
	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='` + n(w) + `' height='190' viewBox='0 0 ` + n(w) + ` 190'%3E` + phone(w) + sceneDefs +
		`%3Crect width='` + n(w) + `' height='190' rx='12' fill='%23070912'/%3E`
	for i, p := range s.Planets {
		cx := cell*int64(i) + cell/2
		pr := 10 + cosmos.Isqrt(uint64(p.RadiusCE))*8/10
		limit := cell * 42 / 100
		if p.Rings {
			limit = cell * 28 / 100
		}
		if limit > 44 {
			limit = 44
		}
		if pr > limit {
			pr = limit
		}
		rx, ry := n(pr*17/10), n(pr*45/100)

		out += `%3Cg transform='translate(` + n(cx) + ` 76)'%3E`
		if p.Habitable() {
			out += `%3Ccircle r='` + n(pr*13/10) + `' fill='url(%23atm)'/%3E`
		}
		if p.Rings {
			out += `%3Cellipse rx='` + rx + `' ry='` + ry + `' fill='none' stroke='%23e9dcc0' stroke-opacity='.5' stroke-width='3'/%3E`
		}
		// The surface turns: its features scroll across the disc, drawn twice
		// side by side so the loop is seamless. Giants spin fastest.
		v := cosmos.Noise(s.X, s.Y, 600+uint64(p.Index))
		feat := surfaceFeatures(p.Type, pr, v)
		spin := 14 + int64(v>>50)%16
		if p.Type == cosmos.GasGiant || p.Type == cosmos.IceGiant {
			spin = 8 + int64(v>>50)%6
		}
		id := "sp" + n(int64(i))
		out += `%3CclipPath id='` + id + `'%3E%3Ccircle r='` + n(pr) + `'/%3E%3C/clipPath%3E%3Cg clip-path='url(%23` + id + `)'%3E` +
			`%3Ccircle r='` + n(pr) + `' fill='` + planetBase[p.Type] + `'/%3E%3Cg%3E` + feat + `%3Cg transform='translate(` + n(2*pr) + ` 0)'%3E` + feat + `%3C/g%3E` +
			`%3CanimateTransform attributeName='transform' type='translate' from='0 0' to='-` + n(2*pr) + ` 0' dur='` + n(spin) + `s' repeatCount='indefinite'/%3E%3C/g%3E%3C/g%3E`
		out += `%3Ccircle r='` + n(pr) + `' fill='url(%23sh)' transform='rotate(-90)'/%3E` // light from the left
		if p.Rings {
			out += `%3Cpath fill='none' stroke='%23e9dcc0' stroke-opacity='.9' stroke-width='3' d='M-` + rx + ` 0A` + rx + ` ` + ry + ` 0 0 0 ` + rx + ` 0'/%3E`
		}
		// Moons in a short column beside the planet, as many as fit the cell.
		mx := pr + 7
		if p.Rings {
			mx = pr*17/10 + 6
		}
		for m := int64(0); m < p.Moons && m < 4 && mx+3 <= cell/2; m++ {
			out += `%3Ccircle cx='` + n(mx) + `' cy='` + n(-pr*6/10+m*pr*4/10) + `' r='2' fill='%23d5d9e0'/%3E`
		}
		out += `%3C/g%3E`

		col := "%23dfe4ee"
		if p.Habitable() {
			col = "%233ddc84"
		}
		out += cls("d", ctext(cx, 142, "12", col, p.Letter+" · "+typeLabels[p.Type]))
		out += cls("p", `%3Ctext x='`+n(cx)+`' y='`+n(158)+`' text-anchor='middle' fill='`+col+`' font-size='`+n(w*21/680+6)+`' font-weight='bold' font-family='sans-serif'%3E`+p.Letter+`%3C/text%3E`)
		out += cls("m", ctext(cx, 159, "10", "%238a93a8", au(p.RadiusCE*10)+" Earths"))
		year := au(p.PeriodMDays) + " days a year"
		if p.PeriodMDays >= 1_000_000 {
			year = au(p.PeriodMDays*1000/365_250) + " Earth years"
		}
		out += cls("m", ctext(cx, 174, "10", "%238a93a8", year))
	}
	return out + `%3C/svg%3E`
}

// ctext is a line of text centred on x.
func ctext(x, y int64, size, fill, s string) string {
	return `%3Ctext x='` + n(x) + `' y='` + n(y) + `' text-anchor='middle' fill='` + fill + `' font-size='` + size + `' font-family='sans-serif'%3E` + s + `%3C/text%3E`
}
