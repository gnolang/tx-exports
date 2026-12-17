package render

// BadgesSVG is a shelf of an explorer's badges: one medal per badge, lit
// when earned, dim with a dashed rim when still to find. names holds up to
// ten badge names in Yonder's order (see badgeIcons); bit i of earned marks
// badge i as earned.
func BadgesSVG(names []string, earned uint16, seed int64) string {
	if len(names) > len(badgeIcons) {
		names = names[:len(badgeIcons)]
	}
	got := int64(0)
	for i := range names {
		if earned&(1<<uint(i)) != 0 {
			got++
		}
	}
	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='800' height='330' viewBox='0 0 800 330'%3E` + phoneStyle(800, 18, 40) + sceneDefs +
		`%3Crect width='800' height='330' rx='12' fill='%2303040b'/%3E` +
		nebulae(seed, 19, 800, 330, 2) + farStars(seed, 19, 800, 330, 40)
	out += cls("m", otext(40, 40, "12", "%238a93a8", "sans-serif", "start", "BADGES: "+n(got)+" OF "+n(int64(len(names)))))

	for i, name := range names {
		cx := int64(100 + (i%5)*150)
		cy := int64(110 + (i/5)*130)
		on := earned&(1<<uint(i)) != 0
		g := `%3Cg transform='translate(` + n(cx) + ` ` + n(cy) + `)'%3E`
		if on {
			g += `%3Ccircle r='40' fill='%23ffd479' fill-opacity='.09' stroke='%23ffd479' stroke-opacity='.8' stroke-width='2'/%3E` +
				`%3Ccircle r='33' fill='none' stroke='%23ffd479' stroke-opacity='.25'/%3E` + badgeIcons[i]
		} else {
			g += `%3Ccircle r='40' fill='none' stroke='%2330405e' stroke-width='1.5' stroke-dasharray='4 5'/%3E` +
				`%3Cg opacity='.22'%3E` + badgeIcons[i] + `%3C/g%3E`
		}
		out += g + `%3C/g%3E`
		fill := "%23eef1f8"
		if !on {
			fill = "%235d6a85"
		}
		out += cls("s", otext(cx, cy+62, "14", fill, "sans-serif", "middle", name))
	}
	return out + `%3Cpath d='M0 0h800v330h-800z' fill='url(%23vig)'/%3E%3C/svg%3E`
}

// badgeIcons are drawn around (0, 0), about 40 units across, in Yonder's
// badge order: First light, Life finder, Giant hunter, Ring spotter, Comet
// chaser, Bounty hunter, Star of the day, Full spectrum, Star namer, Regular.
var badgeIcons = [10]string{
	// First light: a small sun with rays.
	`%3Cpath d='M0-20v9M0 11v9M-20 0h9M11 0h9M-14-14l6 6M8 8l6 6M14-14l-6 6M-8 8l-6 6' stroke='%23ffe9a8' stroke-width='2.5' stroke-linecap='round'/%3E` +
		`%3Ccircle r='7' fill='%23fff4c2'/%3E`,
	// Life finder: a blue world with green land.
	`%3Ccircle r='16' fill='%232a6fd6'/%3E%3Cpath d='M-12-4c4-6 10-6 12-2s-2 8 2 10 4 6 0 8c-6-2-10-6-14-6s-4-6 0-10z' fill='%2345c46b'/%3E`,
	// Giant hunter: a big blue-white star.
	`%3Ccircle r='20' fill='url(%23c0)'/%3E%3Ccircle r='11' fill='url(%23s0)'/%3E`,
	// Ring spotter: a ringed planet.
	`%3Cellipse rx='22' ry='7' fill='none' stroke='%23e8d3a0' stroke-width='2.5' transform='rotate(-18)'/%3E%3Ccircle r='11' fill='%23d8b48a'/%3E` +
		`%3Cpath d='M-21 2a22 7-18 0 0 42-12' fill='none' stroke='%23e8d3a0' stroke-width='2.5' transform='rotate(-4)'/%3E`,
	// Comet chaser: a comet and its tail.
	`%3Cpath d='M9-9L-18 16l6-10-8 2z' fill='%23bfe8ff' fill-opacity='.7'/%3E%3Ccircle cx='9' cy='-9' r='6' fill='%23ffffff'/%3E`,
	// Bounty hunter: a target.
	`%3Ccircle r='17' fill='none' stroke='%23ff6a5c' stroke-width='3'/%3E%3Ccircle r='10' fill='none' stroke='%23ffd479' stroke-width='3'/%3E%3Ccircle r='4' fill='%23ff6a5c'/%3E`,
	// Star of the day: a gold five-pointed star.
	`%3Cpath d='M0-19l5.6 11.4 12.5 1.8-9 8.8 2.1 12.5L0 9.6l-11.2 5.9 2.1-12.5-9-8.8 12.5-1.8z' fill='%23ffd479'/%3E`,
	// Full spectrum: the seven star colours in an arc.
	`%3Ccircle cx='-18' cy='6' r='4' fill='%239bb0ff'/%3E%3Ccircle cx='-13' cy='-6' r='4' fill='%23aabfff'/%3E%3Ccircle cx='-5' cy='-14' r='4' fill='%23cad7ff'/%3E` +
		`%3Ccircle cx='5' cy='-14' r='4' fill='%23f8f7ff'/%3E%3Ccircle cx='13' cy='-6' r='4' fill='%23fff4ea'/%3E%3Ccircle cx='18' cy='6' r='4' fill='%23ffd2a1'/%3E` +
		`%3Ccircle cx='0' cy='12' r='5' fill='%23ffb07a'/%3E`,
	// Star namer: a quill.
	`%3Cpath d='M14-18C2-14-8-2-12 14l4-2C-4 0 4-8 14-18z' fill='%23eef1f8'/%3E%3Cpath d='M-12 14l-4 6' stroke='%23eef1f8' stroke-width='2' stroke-linecap='round'/%3E`,
	// Regular: a flame.
	`%3Cpath d='M0-20C4-10 14-6 12 6 10 16 2 20 0 20S-12 16-12 6C-12-2-4-2-4-10 0-6 2-8 0-20z' fill='%23ff8a3d'/%3E` +
		`%3Cpath d='M0 2c2 4 6 6 4 11-1 4-7 4-8 0-1-4 3-6 4-11z' fill='%23ffd479'/%3E`,
}
