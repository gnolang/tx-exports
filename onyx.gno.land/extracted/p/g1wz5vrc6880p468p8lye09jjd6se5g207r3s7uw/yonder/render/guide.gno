package render

// GuideSVG is the picture at the top of the How to play page: the four
// steps of a discovery (wallet, fuel, find, claim) as lit badges joined by
// a flight path, with a ship light travelling from one to the next.
func GuideSVG() string {
	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='800' height='230' viewBox='0 0 800 230'%3E` + phone(800) + sceneDefs +
		`%3ClinearGradient id='fuel' x1='0' y1='0' x2='0' y2='1'%3E` + stop("0", "%239fd8ff", "1") + stop("1", "%233a6bd8", "1") + `%3C/linearGradient%3E` +
		`%3Crect width='800' height='230' rx='12' fill='%2303040b'/%3E` +
		nebulae(41, 5, 800, 230, 3) + farStars(41, 5, 800, 230, 70)

	// The flight path between the badges, and a light flying along it.
	out += `%3Cpath d='M146 86H654' stroke='%233ddc84' stroke-opacity='.45' stroke-width='1.5' stroke-dasharray='2 7' stroke-linecap='round'/%3E` +
		`%3Ccircle r='9' fill='url(%23c4)'%3E%3CanimateMotion path='M146 86H654' dur='7s' repeatCount='indefinite'/%3E%3C/circle%3E` +
		`%3Ccircle r='2.5' fill='%23fff'%3E%3CanimateMotion path='M146 86H654' dur='7s' repeatCount='indefinite'/%3E%3C/circle%3E`

	titles := [4]string{"Get a wallet", "Get test GNOT", "Find a star", "Claim it"}
	notes := [4]string{"Adena, on the testnet", "free from a faucet", "nobody has claimed", "your name, on chain"}
	for i := int64(0); i < 4; i++ {
		cx := 100 + i*200
		// Each badge lights up as the ship light reaches it: the light covers
		// the 508 px from x=146 to x=654 in 7 s.
		reach := cx - 46 - 146
		if reach < 0 {
			reach = 0
		}
		begin := seconds(reach * 70 / 508)
		out += `%3Cg transform='translate(` + n(cx) + ` 86)'%3E` +
			`%3Ccircle r='46' fill='%230a1220' stroke='%233ddc84' stroke-opacity='.35' stroke-width='1.5'/%3E` +
			`%3Ccircle r='46' fill='none' stroke='%233ddc84' stroke-width='2' opacity='0'%3E` +
			`%3Canimate attributeName='opacity' values='0;.9;0' keyTimes='0;0.06;0.3' dur='7s' begin='` + begin + `s' repeatCount='indefinite'/%3E%3C/circle%3E` +
			guideIcon(i) +
			`%3Ccircle cx='-34' cy='-34' r='12' fill='%233ddc84'/%3E` +
			`%3Ctext x='-34' y='-29.5' text-anchor='middle' fill='%2303040b' font-size='13' font-weight='bold' font-family='sans-serif'%3E` + n(i+1) + `%3C/text%3E` +
			`%3C/g%3E`
		out += cls("s", otext(cx, 170, "16", "%23eef1f8", "sans-serif", "middle", titles[i]))
		out += cls("m", otext(cx, 196, "12", "%238a93a8", "sans-serif", "middle", notes[i]))
	}
	return out + `%3Cpath d='M0 0h800v230h-800z' fill='url(%23vig)'/%3E%3C/svg%3E`
}

// guideIcon draws step i's icon, centred on the origin, about 50 px wide.
func guideIcon(i int64) string {
	switch i {
	case 0: // a wallet with its flap and clasp
		return `%3Crect x='-24' y='-16' width='48' height='34' rx='6' fill='%23202a3e' stroke='%23c9ced8' stroke-width='2'/%3E` +
			`%3Cpath d='M-24 -6H18a6 6 0 0 1 6 6v6' fill='none' stroke='%23c9ced8' stroke-width='2'/%3E` +
			`%3Crect x='6' y='-2' width='20' height='13' rx='4' fill='%23131a29' stroke='%23c9ced8' stroke-width='2'/%3E` +
			`%3Ccircle cx='13' cy='4.5' r='2.5' fill='%233ddc84'/%3E`
	case 1: // a fuel drop, gently bobbing
		return `%3Cg%3E%3Cpath d='M0 -24C8 -12 17 -2 17 8a17 17 0 0 1 -34 0C-17 -2 -8 -12 0 -24Z' fill='url(%23fuel)'/%3E` +
			`%3Cpath d='M-8 6a8 8 0 0 0 6 9' fill='none' stroke='%23fff' stroke-opacity='.7' stroke-width='2.5' stroke-linecap='round'/%3E` +
			`%3CanimateTransform attributeName='transform' type='translate' values='0 -2;0 2;0 -2' dur='3s' repeatCount='indefinite'/%3E%3C/g%3E`
	case 2: // a scanner: rings, crosshair, a turning sweep and a blip
		return `%3Ccircle r='26' fill='none' stroke='%233ddc84' stroke-opacity='.6' stroke-width='1.5'/%3E` +
			`%3Ccircle r='14' fill='none' stroke='%233ddc84' stroke-opacity='.35'/%3E` +
			`%3Cpath d='M-26 0H26M0 -26V26' stroke='%233ddc84' stroke-opacity='.3'/%3E` +
			`%3Cg%3E%3Cpath d='M0 0L-13 -22.5A26 26 0 0 1 0 -26Z' fill='%233ddc84' fill-opacity='.35'/%3E%3Cpath d='M0 0V-26' stroke='%233ddc84' stroke-width='2'/%3E` +
			`%3CanimateTransform attributeName='transform' type='rotate' from='0' to='360' dur='3s' repeatCount='indefinite'/%3E%3C/g%3E` +
			`%3Ccircle cx='11' cy='-9' r='3.5' fill='url(%23s1)'/%3E`
	}
	// a star with a flag planted beside it, the flag fluttering
	return `%3Ccircle cx='-8' cy='8' r='22' fill='url(%23c4)'/%3E%3Ccircle cx='-8' cy='8' r='13' fill='url(%23s4)'/%3E` +
		`%3Cpath d='M10 22V-24' stroke='%23e6e9f0' stroke-width='2.5' stroke-linecap='round'/%3E` +
		`%3Cpath fill='%233ddc84' d='M11 -24C17 -27 22 -21 30 -24V-10C22 -7 17 -13 11 -10Z'%3E` +
		`%3Canimate attributeName='d' values='M11 -24C17 -27 22 -21 30 -24V-10C22 -7 17 -13 11 -10Z;M11 -24C17 -21 22 -27 30 -24V-10C22 -13 17 -7 11 -10Z;M11 -24C17 -27 22 -21 30 -24V-10C22 -7 17 -13 11 -10Z' dur='1.6s' repeatCount='indefinite'/%3E%3C/path%3E`
}
