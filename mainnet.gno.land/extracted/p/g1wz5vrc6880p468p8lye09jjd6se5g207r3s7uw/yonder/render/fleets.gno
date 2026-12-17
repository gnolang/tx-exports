package render

// FleetColors are the two fleets' colours: Amber, then Azure.
var FleetColors = [2]string{"#ffb020", "#3d9bff"}

// FleetRaceSVG draws the race between the two fleets: each side's points and
// pilots, and a bar split by their share of the points. standing is a short
// line such as "Azure leads by 12".
func FleetRaceSVG(amber, azure, amberPilots, azurePilots int64, standing string) string {
	a, z := hex(FleetColors[0]), hex(FleetColors[1])
	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='800' height='220' viewBox='0 0 800 220'%3E` + phoneStyle(800, 20, 44) + sceneDefs +
		`%3Crect width='800' height='220' rx='12' fill='%2303040b'/%3E` +
		nebulae(7, 11, 800, 220, 2) + farStars(7, 11, 800, 220, 50)

	out += cls("s", otext(40, 44, "17", a, "sans-serif", "start", "AMBER FLEET"))
	out += cls("s", otext(760, 44, "17", z, "sans-serif", "end", "AZURE FLEET"))
	out += cls("t", otext(40, 98, "46", "%23ffffff", "Georgia,serif", "start", n(amber)))
	out += cls("t", otext(760, 98, "46", "%23ffffff", "Georgia,serif", "end", n(azure)))

	// The bar: 720 wide, split by share, each side keeping at least a sliver.
	w := int64(360)
	if amber+azure > 0 {
		w = amber * 720 / (amber + azure)
	}
	if w < 12 {
		w = 12
	}
	if w > 708 {
		w = 708
	}
	out += `%3Crect x='40' y='120' width='720' height='30' rx='8' fill='` + z + `'/%3E`
	out += `%3Crect x='40' y='120' width='` + n(w) + `' height='30' rx='8' fill='` + a + `'/%3E`
	out += `%3Cpath d='M` + n(40+w) + ` 110v50' stroke='%23ffffff' stroke-width='3' stroke-linecap='round'%3E` +
		`%3Canimate attributeName='stroke-opacity' values='1;.35;1' dur='2s' repeatCount='indefinite'/%3E%3C/path%3E`
	out += `%3Cpath d='M400 156v8' stroke='%238a93a8' stroke-width='1.5'/%3E`

	out += cls("s", otext(40, 192, "15", "%23aab4c8", "sans-serif", "start", pilots(amberPilots)))
	out += cls("s", otext(760, 192, "15", "%23aab4c8", "sans-serif", "end", pilots(azurePilots)))
	out += cls("s", otext(400, 192, "16", "%23ffd479", "sans-serif", "middle", standing))
	return out + `%3Cpath d='M0 0h800v220h-800z' fill='url(%23vig)'/%3E%3C/svg%3E`
}

func pilots(k int64) string {
	if k == 1 {
		return "1 pilot"
	}
	return n(k) + " pilots"
}
