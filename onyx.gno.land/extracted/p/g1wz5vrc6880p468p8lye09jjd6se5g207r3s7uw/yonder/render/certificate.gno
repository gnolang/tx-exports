package render

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// Certificate is what a certificate of discovery records.
type Certificate struct {
	Star      cosmos.System
	By        string // the discoverer: "@ana", or a shortened address
	Nickname  string // the name the discoverer gave the star, if any
	Height    int64  // the block of the claim
	Points    int64
	Network   string // the chain, such as "onyx-1"
	Bounty    bool   // matched the day's bounty
	StarOfDay bool   // was the star of the day
	Found     string // what the discoverer found on arrival, such as "an ancient probe", or ""
}

// CertificateSVG draws a certificate of discovery: the star, its name, who
// found it and when, framed like a document worth keeping. Players can save
// it or share a screenshot; every word on it comes from the chain.
func CertificateSVG(c Certificate) string {
	s := c.Star
	cl := n(int64(s.Star.Class))
	seed := s.X*31 + s.Y
	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='800' height='540' viewBox='0 0 800 540'%3E` + phone(800) + sceneDefs +
		`%3Crect width='800' height='540' rx='14' fill='%2307060f'/%3E` +
		nebulae(seed, 17, 800, 540, 3) + farStars(seed, 17, 800, 540, 50)

	// The frame: two gold borders and a diamond at each corner.
	out += `%3Crect x='16' y='16' width='768' height='508' rx='12' fill='none' stroke='%23ffd479' stroke-opacity='.55' stroke-width='1.5'/%3E`
	out += `%3Crect x='26' y='26' width='748' height='488' rx='8' fill='none' stroke='%23ffd479' stroke-opacity='.22'/%3E`
	for _, p := range [4][2]int64{{26, 26}, {774, 26}, {26, 514}, {774, 514}} {
		out += `%3Cpath d='M` + n(p[0]) + ` ` + n(p[1]-7) + `l7 7-7 7-7-7z' fill='%23ffd479' fill-opacity='.8'/%3E`
	}

	out += spaced(400, 72, "14", "%23ffd479", "CERTIFICATE OF DISCOVERY")

	// The star, glowing, with four soft rays.
	out += `%3Ccircle cx='400' cy='160' r='78' fill='url(%23c` + cl + `)'%3E` +
		`%3Canimate attributeName='r' values='72;84;72' dur='6s' repeatCount='indefinite'/%3E%3C/circle%3E`
	out += `%3Cpath d='M400 92v136M332 160h136' stroke='%23fff' stroke-opacity='.25' stroke-width='1'/%3E`
	out += `%3Ccircle cx='400' cy='160' r='24' fill='url(%23s` + cl + `)'/%3E`

	out += cls("t", otext(400, 290, "56", "%23ffffff", "Georgia,serif", "middle", s.Name))
	y := int64(326)
	if c.Nickname != "" {
		out += cls("s", `%3Ctext x='400' y='`+n(y)+`' text-anchor='middle' fill='%23ffd479' font-size='20' font-style='italic' font-family='Georgia,serif'%3E%E2%80%9C`+
			c.Nickname+`%E2%80%9D%3C/text%3E`)
		y += 30
	}
	kind := s.Star.Spectral() + " " + s.Star.Kind() + " · "
	switch len(s.Planets) {
	case 0:
		kind += "no planets"
	case 1:
		kind += "1 world"
	default:
		kind += n(int64(len(s.Planets))) + " worlds"
	}
	out += cls("s", otext(400, y, "17", "%23aab4c8", "sans-serif", "middle", kind))

	// Who and when.
	out += `%3Cpath d='M360 ` + n(y+26) + `h80' stroke='%23ffd479' stroke-opacity='.5'/%3E`
	out += spaced(400, y+56, "12", "%238a93a8", "FIRST SEEN BY")
	out += cls("t", otext(400, y+96, "32", "%23ffd479", "Georgia,serif", "middle", c.By))
	foot := "Block " + grouped(c.Height) + " on " + c.Network + " · at " + grouped(s.X) + ", " + grouped(s.Y) + " · " + n(c.Points) + " points"
	if c.Bounty {
		foot += " · bounty"
	}
	out += cls("s", otext(400, 472, "13", "%238a93a8", "sans-serif", "middle", foot))
	honours := ""
	if c.StarOfDay {
		honours = "★ claimed as the star of the day"
	}
	if c.Found != "" {
		if honours != "" {
			honours += " · "
		}
		honours += "found " + c.Found + " on arrival"
	}
	if honours != "" {
		out += cls("s", otext(400, 502, "13", "%23ffd479", "sans-serif", "middle", honours))
	}

	// A seal in the corner.
	out += `%3Cg transform='translate(686 412) rotate(-12)'%3E` +
		`%3Ccircle r='44' fill='%23ffd479' fill-opacity='.08' stroke='%23ffd479' stroke-opacity='.7' stroke-width='1.5'/%3E` +
		`%3Ccircle r='36' fill='none' stroke='%23ffd479' stroke-opacity='.4' stroke-dasharray='2 3'/%3E` +
		`%3Ctext y='-4' text-anchor='middle' fill='%23ffd479' font-size='12' letter-spacing='3' font-family='sans-serif'%3EYONDER%3C/text%3E` +
		`%3Ctext y='13' text-anchor='middle' fill='%23ffd479' fill-opacity='.8' font-size='9' letter-spacing='2' font-family='sans-serif'%3EON CHAIN%3C/text%3E` +
		`%3C/g%3E`
	return out + `%3Cpath d='M0 0h800v540h-800z' fill='url(%23vig)'/%3E%3C/svg%3E`
}

// spaced is a centred line of small capitals with wide letter spacing.
func spaced(x, y int64, size, fill, s string) string {
	return cls("s", `%3Ctext x='`+n(x)+`' y='`+n(y)+`' text-anchor='middle' fill='`+fill+`' font-size='`+size+
		`' letter-spacing='4' font-family='sans-serif'%3E`+s+`%3C/text%3E`)
}

// grouped writes a number with thousands separators: 1,725,743.
func grouped(v int64) string {
	if v < 0 {
		return "-" + grouped(-v)
	}
	if v < 1000 {
		return n(v)
	}
	rest := n(v % 1000)
	for len(rest) < 3 {
		rest = "0" + rest
	}
	return grouped(v/1000) + "," + rest
}
