package yonderpost

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
	yonder "gno.land/r/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder"
	users "gno.land/r/sys/users"
)

// The postcard is drawn here, in this realm, from cosmos data alone: any
// app can picture Yonder's stars its own way. Like Yonder's pictures, the
// SVG is written URL-safe from the start (%3C for <, %23 for #) so it can go
// straight into a data URI.

var (
	starColours   = [7]string{"8fa8ff", "a9c2ff", "e2eaff", "fff6e0", "ffe08f", "ffb066", "ff7a4a"}
	planetColours = [10]string{"d0502a", "a09a94", "f0c050", "e0a050", "3f86e0", "2f6fe0", "bfe0f0", "e0b07a", "6fd8ee", "b8aca0"}
	classLetters  = "OBAFGKM"
)

// phoneCSS keeps the card readable when it is shown small, as on a phone:
// small text grows, the facts line hides, and the discovery note shortens.
// Media queries inside an SVG image measure the image itself.
const phoneCSS = `%3Cstyle%3E.p{display:none}@media (max-width:448px){text.s{font-size:20px}.m,.d{display:none}.p{display:inline}}%3C/style%3E`

// cardSVG draws a postcard from star system s. With a nil card it is a
// preview: "a friend" and "you" stand in for the addresses, and msg picks
// the message shown.
func cardSVG(s cosmos.System, c *Postcard, msg int) string {
	col := starColours[s.Star.Class]
	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='640' height='400' viewBox='0 0 640 400'%3E` + phoneCSS + `%3Cdefs%3E` +
		`%3CradialGradient id='glow'%3E%3Cstop offset='0' stop-color='%23` + col + `' stop-opacity='.75'/%3E%3Cstop offset='.35' stop-color='%23` + col + `' stop-opacity='.22'/%3E%3Cstop offset='1' stop-color='%23` + col + `' stop-opacity='0'/%3E%3C/radialGradient%3E` +
		`%3CradialGradient id='disc' fx='.38' fy='.38'%3E%3Cstop offset='0' stop-color='%23fff'/%3E%3Cstop offset='.55' stop-color='%23` + col + `'/%3E%3Cstop offset='1' stop-color='%23` + col + `' stop-opacity='.85'/%3E%3C/radialGradient%3E` +
		`%3ClinearGradient id='sky' x1='0' y1='0' x2='.4' y2='1'%3E%3Cstop offset='0' stop-color='%23070b1e'/%3E%3Cstop offset='.6' stop-color='%23161036'/%3E%3Cstop offset='1' stop-color='%23331447'/%3E%3C/linearGradient%3E` +
		`%3ClinearGradient id='paper' x1='0' y1='0' x2='1' y2='1'%3E%3Cstop offset='0' stop-color='%23f6eedb'/%3E%3Cstop offset='1' stop-color='%23e9dcc0'/%3E%3C/linearGradient%3E` +
		`%3CradialGradient id='shade' cx='.3' cy='.3' r='.8'%3E%3Cstop offset='.5' stop-color='%23000' stop-opacity='0'/%3E%3Cstop offset='1' stop-color='%23000' stop-opacity='.6'/%3E%3C/radialGradient%3E` +
		`%3CclipPath id='pic'%3E%3Crect x='18' y='18' width='304' height='364' rx='8'/%3E%3C/clipPath%3E%3C/defs%3E`

	// Paper.
	out += `%3Crect x='1' y='1' width='638' height='398' rx='14' fill='url(%23paper)' stroke='%23cdbf9f' stroke-width='2'/%3E`

	// The picture side: the star and its worlds against the sky.
	out += `%3Cg clip-path='url(%23pic)'%3E%3Crect x='18' y='18' width='304' height='364' fill='url(%23sky)'/%3E`
	dust := ""
	for i := uint64(0); i < 46; i++ {
		v := cosmos.Noise(s.X, s.Y, 900+i)
		dust += "M" + itoa(18+int64(v%304)) + " " + itoa(18+int64((v>>16)%364)) + "h0"
	}
	out += `%3Cpath d='` + dust + `' stroke='%23fff' stroke-opacity='.55' stroke-width='1.6' stroke-linecap='round'/%3E`
	r := int64(22 + 3*(6-int64(s.Star.Class)))
	out += `%3Ccircle cx='108' cy='128' r='` + itoa(r*5) + `' fill='url(%23glow)'/%3E%3Ccircle cx='108' cy='128' r='` + itoa(r) + `' fill='url(%23disc)'/%3E`
	// Worlds on a gentle arc down to the right, sized by their radius.
	k := len(s.Planets)
	if k > 6 {
		k = 6
	}
	for i := 0; i < k; i++ {
		p := s.Planets[i]
		px := int64(150 + i*28)
		py := int64(150 + i*i*3 + i*12)
		pr := 3 + cosmos.Isqrt(uint64(p.RadiusCE))*4/10
		if pr > 13 {
			pr = 13
		}
		if p.Rings {
			out += `%3Cellipse cx='` + itoa(px) + `' cy='` + itoa(py) + `' rx='` + itoa(pr*17/10) + `' ry='` + itoa(pr*4/10+1) + `' fill='none' stroke='%23e9dcc0' stroke-opacity='.8' stroke-width='1.5'/%3E`
		}
		out += `%3Ccircle cx='` + itoa(px) + `' cy='` + itoa(py) + `' r='` + itoa(pr) + `' fill='%23` + planetColours[p.Type] + `'/%3E` +
			`%3Ccircle cx='` + itoa(px) + `' cy='` + itoa(py) + `' r='` + itoa(pr) + `' fill='url(%23shade)'/%3E`
		if p.Habitable() {
			out += `%3Ccircle cx='` + itoa(px) + `' cy='` + itoa(py) + `' r='` + itoa(pr+4) + `' fill='none' stroke='%233ddc84' stroke-width='1.2'/%3E`
		}
	}
	out += `%3Ctext class='s' x='170' y='300' text-anchor='middle' fill='%23f3e2b8' font-size='13' letter-spacing='5' font-family='Georgia,serif'%3EGREETINGS FROM%3C/text%3E`
	size := "44"
	if len(s.Name) > 7 {
		size = "36"
	}
	out += `%3Ctext x='170' y='348' text-anchor='middle' fill='%23ffd479' font-size='` + size + `' font-weight='bold' font-style='italic' font-family='Georgia,serif' stroke='%233a1d0b' stroke-width='4' paint-order='stroke'%3E` + s.Name + `%3C/text%3E`
	if nick := yonder.StarNickname(s.X, s.Y); nick != "" {
		out += `%3Ctext class='s' x='170' y='372' text-anchor='middle' fill='%23f3e2b8' font-size='14' font-style='italic' letter-spacing='1' font-family='Georgia,serif'%3E` + nick + `%3C/text%3E`
	}
	out += `%3C/g%3E%3Crect x='18' y='18' width='304' height='364' rx='8' fill='none' stroke='%23fff' stroke-opacity='.6' stroke-width='3'/%3E`

	// The writing side: a dividing line, the stamp and postmark, the message,
	// the facts, the addresses, and the discovery note.
	out += `%3Cpath d='M346 40V360' stroke='%23c9bb9c' stroke-width='1.5'/%3E`
	out += `%3Crect x='532' y='30' width='82' height='98' fill='%23fff9ec' stroke='%23b9a986' stroke-width='3' stroke-dasharray='2 4'/%3E` +
		`%3Crect x='540' y='38' width='66' height='66' fill='url(%23sky)'/%3E` +
		`%3Ccircle cx='573' cy='71' r='22' fill='url(%23glow)'/%3E%3Ccircle cx='573' cy='71' r='9' fill='url(%23disc)'/%3E` +
		`%3Ctext x='573' y='119' text-anchor='middle' fill='%235a4a35' font-size='9' letter-spacing='2' font-family='Georgia,serif'%3EYONDER · ` + classLetters[s.Star.Class:s.Star.Class+1] + `%3C/text%3E`
	block := "PREVIEW"
	if c != nil {
		block = "BLOCK " + itoa(c.Height)
	}
	out += `%3Cg fill='none' stroke='%237a2e2e' stroke-opacity='.55' stroke-width='1.6'%3E%3Ccircle cx='494' cy='92' r='38'/%3E%3Ccircle cx='494' cy='92' r='32'/%3E` +
		`%3Cpath d='M528 80q12 -8 24 0t24 0t24 0M528 92q12 -8 24 0t24 0t24 0M528 104q12 -8 24 0t24 0t24 0'/%3E%3C/g%3E` +
		`%3Ctext x='494' y='89' text-anchor='middle' fill='%237a2e2e' fill-opacity='.75' font-size='8' font-weight='bold' font-family='monospace'%3EYONDER POST%3C/text%3E` +
		`%3Ctext x='494' y='101' text-anchor='middle' fill='%237a2e2e' fill-opacity='.75' font-size='7.5' font-family='monospace'%3E` + block + `%3C/text%3E`

	m := msg
	if c != nil {
		m = c.Message
	}
	hand := `' fill='%23253a78' font-size='21' font-family='Segoe Print,Bradley Hand,Comic Sans MS,cursive'%3E`
	out += `%3Ctext x='364' y='176` + hand + messages[m][0] + `%3C/text%3E%3Ctext x='364' y='206` + hand + messages[m][1] + `%3C/text%3E`
	out += `%3Ctext class='m' x='364' y='242' fill='%236b5d48' font-size='12' font-family='sans-serif'%3E` + facts(s) + `%3C/text%3E`

	to, from := "a friend", "you"
	if c != nil {
		to, from = cardName(c.To), cardName(c.From)
	}
	out += `%3Cpath d='M392 290H614M392 324H614' stroke='%23b9a986'/%3E` +
		`%3Ctext class='s' x='364' y='286' fill='%235a4a35' font-size='12' font-family='Georgia,serif'%3ETo%3C/text%3E` +
		`%3Ctext class='s' x='398' y='285' fill='%23253a78' font-size='15' font-family='monospace'%3E` + to + `%3C/text%3E` +
		`%3Ctext class='s' x='364' y='320' fill='%235a4a35' font-size='12' font-family='Georgia,serif'%3EFrom%3C/text%3E` +
		`%3Ctext class='s' x='420' y='319' fill='%23253a78' font-size='15' font-family='monospace'%3E` + from + `%3C/text%3E`

	note, short := "Undiscovered. Claim it on Yonder!", "Undiscovered"
	if by, h, ok := yonder.DiscoveredBy(s.X, s.Y); ok {
		note, short = "Discovered by "+cardName(by)+" at block "+itoa(h), "Found by "+cardName(by)
	}
	italic := `' fill='%238a7a60' font-size='11' font-style='italic' font-family='Georgia,serif'%3E`
	out += `%3Ctext class='d' x='364' y='362` + italic + note + `%3C/text%3E%3Ctext class='p s' x='364' y='366` + italic + short + `%3C/text%3E`
	return out + `%3C/svg%3E`
}

// facts is a one-line summary of a system for the back of a card.
func facts(s cosmos.System) string {
	out := s.Star.Spectral() + " " + s.Star.Kind() + " · " + worlds(len(s.Planets))
	hab := 0
	for _, p := range s.Planets {
		if p.Habitable() {
			hab++
		}
	}
	if hab > 0 {
		out += " · " + itoa(int64(hab)) + " habitable"
	}
	return out
}

func worlds(k int) string {
	if k == 1 {
		return "1 world"
	}
	return itoa(int64(k)) + " worlds"
}

// image embeds an SVG written URL-safe as a Markdown image.
func image(alt, svg string) string {
	return "![" + alt + "](<data:image/svg+xml;utf8," + svg + ">)"
}

// cardName is how an address is written on a card: its gno.land username
// if it has one, cut to fit, or the address shortened.
func cardName(a address) string {
	if u := users.ResolveAddress(a); u != nil {
		name := "@" + u.Name()
		if len(name) > 16 {
			name = name[:15] + "…"
		}
		return name
	}
	return shortAddr(a)
}
