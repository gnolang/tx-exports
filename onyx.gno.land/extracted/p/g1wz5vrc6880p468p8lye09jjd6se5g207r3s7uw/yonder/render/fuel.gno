package render

// FuelSVG is the top of an explorer's cockpit: a fuel gauge with one cell
// per unit of fuel the tank holds, lit for the fuel on board, and the next
// cell pulsing while it refills. ship is where the ship is parked, note a
// short line under the gauge such as "+1 fuel in about 4 minutes".
func FuelSVG(ship string, fuel, tank int64, note string, seed int64) string {
	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='800' height='170' viewBox='0 0 800 170'%3E` + phone(800) + sceneDefs +
		`%3Crect width='800' height='170' rx='12' fill='%2303040b'/%3E` +
		nebulae(seed, 13, 800, 170, 2) + farStars(seed, 13, 800, 170, 40)

	if tank < 1 {
		tank = 1
	}
	if fuel < 0 {
		fuel = 0
	}
	if fuel > tank {
		fuel = tank
	}
	out += cls("t", otext(40, 54, "28", "%23ffd479", "Georgia,serif", "start", "Fuel "+n(fuel)+" of "+n(tank)))
	out += cls("s", otext(760, 54, "15", "%23aab4c8", "sans-serif", "end", "Parked at "+ship))

	// The cells: 720 units wide in all, 6 between cells.
	gap := int64(6)
	w := (720 - gap*(tank-1)) / tank
	for i := int64(0); i < tank; i++ {
		x := 40 + i*(w+gap)
		cell := `%3Crect x='` + n(x) + `' y='76' width='` + n(w) + `' height='34' rx='4'`
		switch {
		case i < fuel:
			out += cell + ` fill='%233ddc84' fill-opacity='.9'/%3E`
		case i == fuel:
			out += cell + ` fill='%233ddc84' stroke='%233ddc84' stroke-width='1.5'%3E` +
				`%3Canimate attributeName='fill-opacity' values='.05;.35;.05' dur='2.4s' repeatCount='indefinite'/%3E%3C/rect%3E`
		default:
			out += cell + ` fill='%231a2236' stroke='%2330405e' stroke-width='1'/%3E`
		}
	}
	out += cls("s", otext(40, 146, "15", "%23aab4c8", "sans-serif", "start", note))
	return out + `%3Cpath d='M0 0h800v170h-800z' fill='url(%23vig)'/%3E%3C/svg%3E`
}
