package render

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// StarCard draws a star's facts as three small diagrams: its size next to
// our Sun, its temperature on a scale from red dwarfs to blue giants, and
// its habitable zone and frost line with the system's planets placed on it.
func StarCard(s cosmos.System) string {
	st := s.Star
	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='800' height='230' viewBox='0 0 800 230'%3E` + phoneStyle(800, 22, 30) + sceneDefs +
		`%3Crect width='800' height='230' rx='12' fill='%23070912'/%3E` +
		`%3Cpath stroke='%231c2436' d='M267 20V210M533 20V210'/%3E`
	out += cls("s", otext(20, 30, "13", "%238a93a8", "sans-serif", "start", "SIZE")+
		otext(287, 30, "13", "%238a93a8", "sans-serif", "start", "TEMPERATURE")+
		otext(553, 30, "13", "%238a93a8", "sans-serif", "start", "HABITABLE ZONE"))

	// Size: the Sun (radius 30 px) beside this star, to scale when it fits.
	r := 30 * st.RadiusMS / 1000
	note := ""
	if r > 70 {
		r = 70
		note = " (not to scale)"
	}
	if r < 2 {
		r = 2
	}
	sunX, starX := int64(60), int64(60+30+18)+r
	out += `%3Ccircle cx='` + n(sunX) + `' cy='125' r='30' fill='url(%23s4)'/%3E`
	out += `%3Ccircle cx='` + n(starX) + `' cy='125' r='` + n(r) + `' fill='url(%23s` + n(int64(st.Class)) + `)'/%3E`
	out += cls("s", ctext(sunX, 180, "13", "%238a93a8", "Sun")+ctext(starX, 180, "13", "%23dfe4ee", s.Name))
	out += cls("d", ctext(133, 206, "13", "%23aab4c8", fix3(st.RadiusMS)+" × the Sun's width"+note))
	out += cls("p", cls("s", ctext(133, 210, "13", "%23aab4c8", fix3(st.RadiusMS)+" × Sun")))

	// Temperature: a colour bar on a square-root scale, 2,000 K to 42,000 K.
	const barX, barW = 287, 226
	pos := func(t int64) int64 {
		if t < 2000 {
			t = 2000
		}
		lo, hi := cosmos.Isqrt(200_000), cosmos.Isqrt(4_200_000)
		return barX + (cosmos.Isqrt(uint64(t*100))-lo)*barW/(hi-lo)
	}
	out += `%3Crect x='` + n(barX) + `' y='70' width='` + n(barW) + `' height='10' rx='5' fill='url(%23temp)'/%3E`
	sun := pos(5772)
	out += `%3Cpath stroke='%238a93a8' d='M` + n(sun) + ` 84v6'/%3E` + cls("m", ctext(sun, 101, "11", "%236b7690", "Sun"))
	m := pos(st.TempK)
	out += `%3Cpath fill='%23eef1f8' d='M` + n(m) + ` 66l-6 -9h12z'/%3E` + cls("s", ctext(m, 56, "15", "%23eef1f8", n(st.TempK)+" K"))
	out += cls("m", otext(287, 126, "13", "%23aab4c8", "sans-serif", "start", "cooler, redder")+
		otext(513, 126, "13", "%23aab4c8", "sans-serif", "end", "hotter, bluer"))
	out += cls("s", otext(287, 160, "15", "%23dfe4ee", "sans-serif", "start", "Mass: "+fix3(st.MassMS)+" suns")+
		otext(287, 192, "15", "%23dfe4ee", "sans-serif", "start", "Light: "+fix3(st.LumMS)+" suns"))

	// Habitable zone: distances from the star on a square-root scale out to
	// a bit past the frost line (or the outermost planet), planets on top.
	aMax := s.FrostMAU * 13 / 10
	if k := len(s.Planets); k > 0 && s.Planets[k-1].OrbitMAU > aMax {
		aMax = s.Planets[k-1].OrbitMAU
	}
	const zx, zw, zy = 568, 212, 118
	at := func(a int64) int64 {
		if a > aMax {
			a = aMax
		}
		return zx + zw*cosmos.Isqrt(uint64(a)*1_000_000/uint64(aMax))/1000
	}
	hi, ho := at(s.HZInnerMAU), at(s.HZOuterMAU)
	out += `%3Crect x='` + n(hi) + `' y='` + n(zy-16) + `' width='` + n(ho-hi+1) + `' height='32' rx='4' fill='%233ddc84' fill-opacity='.18'/%3E`
	out += `%3Cpath stroke='%23455069' d='M` + n(zx) + ` ` + n(zy) + `H` + n(zx+zw) + `'/%3E`
	out += `%3Ccircle cx='` + n(zx) + `' cy='` + n(zy) + `' r='6' fill='url(%23s` + n(int64(st.Class)) + `)'/%3E`
	fl := at(s.FrostMAU)
	out += `%3Cpath stroke='%239fd8ff' stroke-dasharray='3 3' d='M` + n(fl) + ` ` + n(zy-34) + `V` + n(zy+26) + `'/%3E` + cls("m", ctext(fl, zy-40, "11", "%239fd8ff", "frost line"))
	if aMax >= 1000 {
		e := at(1000)
		out += `%3Cpath stroke='%236b7690' d='M` + n(e) + ` ` + n(zy+18) + `v8'/%3E` + cls("m", ctext(e, zy+38, "11", "%236b7690", "Earth's orbit"))
	}
	for _, p := range s.Planets {
		col := planetBase[p.Type]
		if p.Habitable() {
			out += `%3Ccircle cx='` + n(at(p.OrbitMAU)) + `' cy='` + n(zy) + `' r='7' fill='none' stroke='%233ddc84'/%3E`
		}
		out += `%3Ccircle cx='` + n(at(p.OrbitMAU)) + `' cy='` + n(zy) + `' r='3.5' fill='` + col + `'/%3E`
	}
	out += cls("m", ctext((hi+ho)/2, zy-22, "11", "%233ddc84", "habitable"))
	out += cls("s", otext(553, 192, "15", "%23dfe4ee", "sans-serif", "start", au(s.HZInnerMAU)+" – "+au(s.HZOuterMAU)+" AU"))
	return out + `%3C/svg%3E`
}

// fix3 formats thousandths with three decimals: 528 -> "0.528".
func fix3(v int64) string {
	frac := n(v % 1000)
	for len(frac) < 3 {
		frac = "0" + frac
	}
	return n(v/1000) + "." + frac
}
