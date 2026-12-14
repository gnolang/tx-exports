// Package card draws Realm Wrapped's season card, the trading card on realmwrapped.wookjin.cloud, as
// an SVG that gnoweb shows in a realm's page. The art and the text outlines are generated from the
// site's own (gno/gen/card.py), so both cards look the same.
package card

import (
	"strconv"
	"strings"
)

// Rarity is how rare a persona or an achievement is in its season.
type Rarity string

const (
	Common    Rarity = "common"
	Rare      Rarity = "rare"
	Epic      Rarity = "epic"
	Legendary Rarity = "legendary"
)

// RarityOf is the rarity of something a share of the season's addresses have, in basis points
// (100 = 1%). A negative share is unknown: common.
func RarityOf(share int) Rarity {
	switch {
	case share < 0:
		return Common
	case share <= 100:
		return Legendary
	case share <= 500:
		return Epic
	case share <= 1500:
		return Rare
	}
	return Common
}

// Card is what a card shows.
type Card struct {
	Season  string // "s1"
	Persona string // an id, "realm-hopper"; "visitor" for the demo season
	Rarity  Rarity // the persona's
	Share   int    // of the season's addresses with the persona, in basis points; negative when unknown
	Top     int    // the rank within the persona, "Top 6%"; 0 for none
	Txs     int
	Days    int      // active days
	Arrived int      // mainnet day
	Earned  []Earned // in any order
	Block   int64    // of the signature, shown on a visitor's card
	AsOf    string   // the data's date
}

// Earned is an achievement on a card.
type Earned struct {
	ID     string
	Rarity Rarity
}

type palette struct{ hi, mid, dark, deep string }

type persona struct {
	n                   int // its place in the set
	title, plural, line string
}

// Title is a persona's name, "Realm Hopper" for "realm-hopper"; the id itself when it's unknown.
func Title(id string) string {
	if p, ok := personas[id]; ok {
		return p.title
	}
	return id
}

// Personas are the set's nine ids, in order.
func Personas() []string {
	out := make([]string, 9)
	for id, p := range personas {
		if p.n > 0 {
			out[p.n-1] = id
		}
	}
	return out
}

// Markdown is the card as an image, width pixels wide.
func (c Card) Markdown(width int) string {
	return "![" + Title(c.Persona) + " card](" + c.URL(width) + ")"
}

const ink = "141A33"

// the frames of rare cards, in bands
var metals = map[Rarity][]string{
	Legendary: {"FFF3C4", "FFD166", "D9A12A", "FFE7A0"},
	Epic:      {"FFD9EC", "D9C8FF", "BFE6FF", "C9F5DF"},
	Rare:      {"F7F8FB", "CDD3DF", "97A0B2", "E4E8F0"},
}

var rings = map[Rarity]string{Legendary: "FFD166", Epic: "B48CFF", Rare: "5AA2FF"}

// the set mark's gem: light, mid and dark facets
var gem = []string{"M3,0h1v1h-1zM2,1h2v1h-2zM1,2h2v1h-2zM0,3h1v1h-1z", "M4,1h1v1h-1zM3,2h3v1h-3zM1,3h5v1h-5zM1,4h4v1h-4zM2,5h1v1h-1z", "M6,3h1v1h-1zM5,4h1v1h-1zM3,5h2v1h-2zM3,6h1v1h-1z"}

var gemColors = map[Rarity][]string{
	Legendary: {"FFF3C4", "FFD166", "C98A12"},
	Epic:      {"EDE4FF", "B48CFF", "6B4DFF"},
	Rare:      {"EEF5FF", "5AA2FF", "2F5FB0"},
	Common:    {"FFFFFF", "8A95C2", "4C5584"},
}

var holo = []string{"FF5FA2", "FFD166", "5BD15B", "3DD6FF", "9B6BFF"}

// URL is the card as a data: URL, width pixels wide. It's drawn on 992x1262, the site's card, and the
// coordinates below are that card's.
func (c Card) URL(width int) string {
	who, ok := personas[c.Persona]
	if !ok {
		c.Persona = "visitor"
		who = personas[c.Persona]
	}
	pal := palettes[c.Persona]
	dark := hex(pal.dark)
	_, shiny := metals[c.Rarity]
	s := &svg{}
	s.out = head
	s.open("svg", "xmlns", "http://www.w3.org/2000/svg", "width", strconv.Itoa(width), "height", strconv.Itoa(width*1262/992), "viewBox", "0,0,992,1262")

	// the frame and the stock
	c.frame(s, "f", pal, 0, 0, 992, 1262)
	s.open("linearGradient", "id", "s", "x1", ".45", "y1", "0", "x2", ".55", "y2", "1")
	s.fade(hex(mix(pal.hi, "FFFFFF", 55)), hex(mix(pal.hi, "FFFFFF", 25)))
	s.close("linearGradient")
	s.el("rect", "width", "992", "height", "1262", "rx", "44", "fill", "url(%23f)")
	s.el("rect", "x", "22", "y", "22", "width", "948", "height", "1218", "rx", "22", "fill", "url(%23s)")
	s.el("rect", "x", "23", "y", "23", "width", "946", "height", "1216", "rx", "21", "fill", "none", "stroke", hex(ink), "stroke-opacity", ".18", "stroke-width", "2")

	// the name, and the headline number
	style := "T"
	if len(who.title) > 14 {
		style = "t"
	}
	s.text(style, 56, 95, 'l', hex(ink), who.title)
	if c.Persona != "visitor" {
		w := s.text("H", 936, 95, 'r', hex(ink), thousands(c.Txs))
		s.text("L", 926-w, 95, 'r', dark, "Transactions")
	}

	c.window(s, pal, shiny)

	// the caption: the rank within the persona, or how many got it
	if line := c.caption(who); line != nil {
		c.frame(s, "c", pal, 94, 720, 804, 42)
		s.el("rect", "x", "94", "y", "720", "width", "804", "height", "42", "rx", "6", "fill", "url(%23c)")
		fill := hex("FFFFFF")
		if shiny {
			fill = hex(ink)
		}
		s.text("C", 496, 749, 'm', fill, line...)
	}

	// two numbers, or a visitor's block
	row := func(y int, label string, value ...string) {
		s.el("circle", "cx", "73", "cy", strconv.Itoa(y), "r", "9.5", "fill", hex(pal.mid), "stroke", dark, "stroke-width", "3")
		s.text("R", 98, y+11, 'l', hex(ink), label)
		s.text("V", 930, y+16, 'r', hex(ink), value...)
		rule(s, dark, y+42)
	}
	if c.Persona == "visitor" {
		row(821, "Signed at block", thousands(int(c.Block)))
	} else {
		row(821, "Active days", thousands(c.Days))
		row(905, "Arrived on mainnet", "Day ", thousands(c.Arrived))
		for i, a := range c.inOrder() {
			c.icon(s, a, i, len(c.Earned))
		}
		s.text("A", 930, 998, 'r', dark, strconv.Itoa(len(c.Earned)), " of 11 achievements")
		rule(s, dark, 1033)
	}

	// the flavour line, where it came from, and the set mark
	style = "F"
	if len(who.line) > 46 {
		style = "f"
	}
	y := 1081
	if c.Persona == "visitor" { // fewer rows above it
		y = 916
	}
	s.text(style, 62, y, 'l', hex(mix(ink, pal.dark, 35)), who.line)
	soft := hex(mix(ink, pal.dark, 50))
	s.text("M", 62, 1185, 'l', soft, "realmwrapped.wookjin.cloud")
	if c.AsOf != "" {
		s.text("S", 62, 1211, 'l', soft, "Data as of ", c.AsOf)
	}
	mark := []string{strings.ToUpper(c.Season)}
	if who.n > 0 {
		mark = append(mark, " · ", "00"+strconv.Itoa(who.n), "/009", " · "+strings.ToUpper(string(c.Rarity)))
	}
	w := s.text("m", 930, 1212, 'r', hex(ink), mark...)
	s.open("g", "transform", "translate("+strconv.Itoa(930-w-38)+",1190)scale(4)")
	for i, d := range gem {
		if facets, ok := gemColors[c.Rarity]; ok {
			s.el("path", "fill", hex(facets[i]), "d", d)
		}
	}
	s.close("g")
	s.close("svg")
	return s.out
}

// frame defines the paint of a w x h box at (x, y): the rarity's bands, or the persona's colour.
func (c Card) frame(s *svg, id string, pal palette, x, y, w, h int) {
	cx, cy := x+w/2, y+h/2
	dx, dy := (w+h)/4, (w+h)/4 // 135 degrees
	bands := metals[c.Rarity]
	if bands == nil { // 160 degrees
		l := w*342 + h*940
		dx, dy = l*342/2000000, l*940/2000000
	}
	s.open("linearGradient", "id", id, "gradientUnits", "userSpaceOnUse", "x1", strconv.Itoa(cx-dx), "y1", strconv.Itoa(cy-dy), "x2", strconv.Itoa(cx+dx), "y2", strconv.Itoa(cy+dy))
	if bands != nil {
		s.stops(bands, 9)
	} else {
		s.fade(hex(pal.mid), hex(pal.dark))
	}
	s.close("linearGradient")
}

// window draws the art window: the persona's badge over rays, with a floor under it.
func (c Card) window(s *svg, pal palette, shiny bool) {
	hi, dark, deep := hex(pal.hi), hex(pal.dark), hex(pal.deep)
	s.open("linearGradient", "id", "w", "x2", "0", "y2", "1")
	s.fade(hex(pal.mid), dark)
	s.close("linearGradient")
	s.open("radialGradient", "id", "g", "gradientUnits", "userSpaceOnUse", "cx", "496", "cy", "386", "r", "227")
	s.el("stop", "stop-color", hi, "stop-opacity", ".8")
	s.el("stop", "offset", "1", "stop-color", hi, "stop-opacity", "0")
	s.close("radialGradient")
	s.open("clipPath", "id", "k")
	s.el("path", "d", "M60,136h872v568h-872z")
	s.close("clipPath")

	s.open("g", "clip-path", "url(%23k)")
	s.el("path", "fill", "url(%23w)", "d", "M60,136h872v568h-872z")
	s.el("path", "fill", hi, "fill-opacity", ".2", "d", rays)
	s.el("path", "fill", "url(%23g)", "d", "M60,136h872v568h-872z")
	s.el("rect", "x", "61.5", "y", "137.5", "width", "869", "height", "565", "fill", "none", "stroke", hex(mix(pal.hi, "FFFFFF", 50)), "stroke-width", "3")
	if shiny {
		s.open("linearGradient", "id", "h", "gradientUnits", "userSpaceOnUse", "spreadMethod", "repeat", "x1", "29.1", "y1", "202.3", "x2", "192.2", "y2", "278.4")
		s.stops(holo, 5)
		s.close("linearGradient")
		s.el("path", "fill", "url(%23h)", "opacity", ".22", "style", "mix-blend-mode:screen", "d", "M60,136h872v568h-872z")
	}
	s.el("path", "fill", deep, "fill-opacity", ".2", "d", "M60,596h872v108h-872z")
	stripes := ""
	for x := 60; x < 932; x += 48 {
		stripes += "M" + strconv.Itoa(x) + ",596h24v108h-24z"
	}
	s.el("path", "fill", deep, "fill-opacity", ".167", "d", stripes)
	s.el("path", "fill", deep, "fill-opacity", ".4", "d", "M60,596h872v6h-872z")
	s.el("path", "fill", deep, "fill-opacity", ".5", "d", "M370,610h252v9h54v9h-36v9h-288v-9h-36v-9h54z")
	s.close("g")

	s.open("g", "transform", "translate(280,190)scale(18)", "shape-rendering", "crispEdges")
	s.out += badges[c.Persona]
	s.close("g")
	s.el("rect", "x", "57", "y", "133", "width", "878", "height", "574", "fill", "none", "stroke", dark, "stroke-width", "6")
}

// achievements are the eleven ids, in the order the site shows them.
var achievements = []string{"early", "pioneer", "citizen", "streak", "regular", "triple-threat", "token-gardener", "century", "flawless", "validators-friend", "gas-saver"}

func (c Card) inOrder() []Earned {
	var out []Earned
	for _, id := range achievements {
		for _, a := range c.Earned {
			if a.ID == id {
				out = append(out, a)
			}
		}
	}
	return out
}

// Empty is a persona's card before anyone holds it: its outline, with the badge faint inside.
func Empty(id string, width int) string {
	p, ok := personas[id]
	if !ok {
		return ""
	}
	pal := palettes[id]
	s := &svg{out: head}
	s.open("svg", "xmlns", "http://www.w3.org/2000/svg", "width", strconv.Itoa(width), "height", strconv.Itoa(width*1262/992), "viewBox", "0,0,992,1262")
	s.el("rect", "x", "6", "y", "6", "width", "980", "height", "1250", "rx", "40", "fill", hex(pal.mid), "fill-opacity", ".06", "stroke", hex(pal.mid), "stroke-opacity", ".6", "stroke-width", "8", "stroke-dasharray", "28,22")
	s.open("g", "transform", "translate(280,300)scale(18)", "shape-rendering", "crispEdges", "opacity", ".28")
	s.out += badges[id]
	s.close("g")
	style := "T"
	if len(p.title) > 14 {
		style = "t"
	}
	s.text(style, 496, 900, 'm', hex(mix(pal.mid, "808080", 40)), p.title)
	s.close("svg")
	return "![" + p.title + ", an empty seat](" + s.out + ")"
}

// icon draws the i-th of n achievements in the row: 52 pixels each, or smaller so that all eleven fit
// beside their count.
func (c Card) icon(s *svg, a Earned, i, n int) {
	x, scale := 62+60*i, "1"
	if n > 9 {
		x, scale = 62+50*i, ".83"
	}
	s.open("g", "transform", "translate("+strconv.Itoa(x)+",964)scale("+scale+")")
	s.el("rect", "width", "52", "height", "52", "rx", "10", "fill", hex("0C1230"))
	if ring := rings[a.Rarity]; ring != "" {
		s.el("rect", "x", "1.5", "y", "1.5", "width", "49", "height", "49", "rx", "8.5", "fill", "none", "stroke", hex(ring), "stroke-width", "3")
	}
	s.open("g", "transform", "translate(6,6)scale(5)", "shape-rendering", "crispEdges")
	s.out += icons[a.ID]
	s.close("g")
	s.close("g")
}

func (c Card) caption(who persona) []string {
	switch {
	case c.Persona == "visitor":
		return []string{"Signed the demo yearbook"}
	case c.Top > 0 && who.plural != "":
		return []string{"Top " + strconv.Itoa(c.Top) + "% of " + who.plural}
	case c.Share >= 0:
		return []string{percent(c.Share) + "% of addresses got this persona"}
	}
	return nil
}

func rule(s *svg, fill string, y int) {
	s.el("rect", "x", "62", "y", strconv.Itoa(y-1), "width", "868", "height", "2", "fill", fill, "fill-opacity", ".2")
}

// percent writes basis points as a percentage: one decimal under 10%.
func percent(bp int) string {
	if bp >= 1000 {
		return strconv.Itoa((bp + 50) / 100)
	}
	n := (bp + 5) / 10
	return strconv.Itoa(n/10) + "." + strconv.Itoa(n%10)
}

// thousands writes 1284 as "1,284".
func thousands(n int) string {
	s := strconv.Itoa(n)
	for i := len(s) - 3; i > 0; i -= 3 {
		s = s[:i] + "," + s[i:]
	}
	return s
}
