package tavernbrawl

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// All artwork is generated SVG, embedded as data:image/svg+xml;base64 images.
// gnoweb's image policy allows exactly this data: type (no PNG/JPEG data URIs,
// no raw HTML). SVG loaded as an <img> cannot run scripts, but declarative
// SMIL <animate> and CSS keyframes inside the SVG still play, which is how
// the bars "fill" smoothly.

// classPalette returns [dark, mid, light] colours for a hero class.
func classPalette(class string) [3]string {
	switch class {
	case "Warrior":
		return [3]string{"#3b0d0d", "#b3261e", "#ff8a65"}
	case "Rogue":
		return [3]string{"#0d2a1f", "#1e7d4f", "#7ee2a8"}
	case "Mage":
		return [3]string{"#1a1040", "#5b3fd1", "#b9a6ff"}
	default: // Brewer
		return [3]string{"#3a2306", "#c27c0e", "#ffd27f"}
	}
}

func svgImage(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func itoa(i int) string { return strconv.Itoa(i) }

// statBar draws one labelled, animated stat bar. max is the stat's top roll.
func statBar(y int, label string, val, max int, color string) string {
	w := val * 160 / max
	if w > 160 {
		w = 160
	}
	return `<text x="24" y="` + itoa(y+11) + `" class="lbl">` + label + `</text>` +
		`<rect x="90" y="` + itoa(y) + `" width="160" height="14" rx="7" fill="#00000055"/>` +
		`<rect x="90" y="` + itoa(y) + `" width="` + itoa(w) + `" height="14" rx="7" fill="` + color + `">` +
		`<animate attributeName="width" from="0" to="` + itoa(w) + `" dur="0.9s" fill="freeze" calcMode="spline" keySplines="0.2 0.8 0.2 1" keyTimes="0;1"/></rect>` +
		`<text x="286" y="` + itoa(y+11) + `" class="val" text-anchor="end">` + itoa(val) + `</text>`
}

// heroCardSVG renders a 300x420 collectible card for a hero.
func heroCardSVG(h *Hero) string {
	p := classPalette(h.Class)
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="300" height="420" viewBox="0 0 300 420">`)
	b.WriteString(`<defs>` +
		`<linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="` + p[1] + `"/><stop offset="1" stop-color="` + p[0] + `"/></linearGradient>` +
		`<radialGradient id="glow" cx="0.5" cy="0.4" r="0.5"><stop offset="0" stop-color="` + p[2] + `" stop-opacity="0.55"/><stop offset="1" stop-color="` + p[2] + `" stop-opacity="0"/></radialGradient>` +
		`<style>.t{font:700 22px sans-serif;fill:#fff}.s{font:600 12px sans-serif;fill:#ffffffcc}.lbl{font:700 11px sans-serif;fill:#fff}.val{font:700 11px monospace;fill:#fff}` +
		`.bob{animation:bob 2.4s ease-in-out infinite}@keyframes bob{0%,100%{transform:translateY(0)}50%{transform:translateY(-5px)}}</style>` +
		`</defs>`)
	// frame
	b.WriteString(`<rect x="4" y="4" width="292" height="412" rx="18" fill="url(#bg)" stroke="#ffb74d" stroke-width="4"/>`)
	b.WriteString(`<circle cx="150" cy="140" r="110" fill="url(#glow)"/>`)
	// gnome figure (hat, face, beard, eyes), gently bobbing
	b.WriteString(`<g class="bob">` +
		`<polygon points="150,40 105,130 195,130" fill="` + p[1] + `" stroke="#00000066" stroke-width="2"/>` +
		`<circle cx="150" cy="148" r="30" fill="#f6c9a0"/>` +
		`<path d="M118 152 Q150 235 182 152 Q166 172 150 168 Q134 172 118 152 Z" fill="#f2f2f2"/>` +
		`<circle cx="139" cy="144" r="3.5" fill="#222"/><circle cx="161" cy="144" r="3.5" fill="#222"/>` +
		`<circle cx="150" cy="154" r="6" fill="#e89c7a"/>` +
		`</g>`)
	// name + class
	b.WriteString(`<text x="150" y="252" text-anchor="middle" class="t">` + h.Name + `</text>`)
	b.WriteString(`<text x="150" y="272" text-anchor="middle" class="s">#` + itoa(h.ID) + ` · ` + h.Class + ` · ` + itoa(h.Wins) + `W ` + itoa(h.Losses) + `L · ★` + itoa(h.Rating) + `</text>`)
	// stats
	b.WriteString(statBar(292, "HP", h.Stats.HP, 120, "#ef5350"))
	b.WriteString(statBar(318, "ATK", h.Stats.Attack, 20, "#ffa726"))
	b.WriteString(statBar(344, "DEF", h.Stats.Defense, 15, "#42a5f5"))
	b.WriteString(statBar(370, "SPD", h.Stats.Speed, 10, "#66bb6a"))
	b.WriteString(`</svg>`)
	return b.String()
}

// battleSVG draws both fighters' HP bars draining to their final value plus
// an HP-over-rounds chart, 600x260.
func battleSVG(b *Battle, a, d *Hero) string {
	var s strings.Builder
	s.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="600" height="260" viewBox="0 0 600 260">`)
	s.WriteString(`<style>.n{font:700 16px sans-serif;fill:#fff}.k{font:600 11px sans-serif;fill:#ffffffaa}</style>`)
	s.WriteString(`<rect width="600" height="260" rx="16" fill="#1b1410"/>`)

	finalA, finalD := b.Snapshot[0].HP, b.Snapshot[1].HP
	if n := len(b.Rounds); n > 0 {
		finalA, finalD = b.Rounds[n-1].HPLeft[0], b.Rounds[n-1].HPLeft[1]
	}
	s.WriteString(hpBar(20, a.Name, finalA, b.Snapshot[0].HP, "#ff7043", b.WinnerID == a.ID))
	s.WriteString(hpBar(320, d.Name, finalD, b.Snapshot[1].HP, "#42a5f5", b.WinnerID == d.ID))

	// chart area: x = round, y = HP share
	const cx, cy, cw, ch = 30, 100, 540, 130
	s.WriteString(`<rect x="` + itoa(cx) + `" y="` + itoa(cy) + `" width="` + itoa(cw) + `" height="` + itoa(ch) + `" fill="#00000040" rx="8"/>`)
	n := len(b.Rounds)
	if n > 0 {
		for side := 0; side < 2; side++ {
			max := b.Snapshot[side].HP
			pts := itoa(cx) + "," + itoa(cy)
			for i, r := range b.Rounds {
				x := cx + (i+1)*cw/n
				y := cy + ch - r.HPLeft[side]*ch/max
				pts += " " + itoa(x) + "," + itoa(y)
			}
			color := "#ff7043"
			if side == 1 {
				color = "#42a5f5"
			}
			s.WriteString(`<polyline points="` + pts + `" fill="none" stroke="` + color + `" stroke-width="3" stroke-linejoin="round" stroke-dasharray="2000" stroke-dashoffset="2000">` +
				`<animate attributeName="stroke-dashoffset" from="2000" to="0" dur="1.6s" fill="freeze"/></polyline>`)
		}
	}
	s.WriteString(`<text x="300" y="250" text-anchor="middle" class="k">HP over ` + itoa(n) + ` swings</text>`)
	s.WriteString(`</svg>`)
	return s.String()
}

func hpBar(x int, name string, hp, max int, color string, won bool) string {
	w := 0
	if max > 0 {
		w = hp * 260 / max
	}
	tag := ""
	if won {
		tag = " 🏆"
	}
	return `<text x="` + itoa(x) + `" y="34" class="n">` + name + tag + `</text>` +
		`<rect x="` + itoa(x) + `" y="46" width="260" height="18" rx="9" fill="#ffffff22"/>` +
		`<rect x="` + itoa(x) + `" y="46" width="` + itoa(w) + `" height="18" rx="9" fill="` + color + `">` +
		`<animate attributeName="width" from="260" to="` + itoa(w) + `" dur="1.6s" fill="freeze"/></rect>` +
		`<text x="` + itoa(x) + `" y="84" class="k">` + itoa(hp) + ` / ` + itoa(max) + ` HP</text>`
}

// bannerSVG is the title banner on the home page.
func bannerSVG() string {
	return `<svg xmlns="http://www.w3.org/2000/svg" width="720" height="140" viewBox="0 0 720 140">` +
		`<defs><linearGradient id="g" x1="0" x2="1"><stop offset="0" stop-color="#3a2306"/><stop offset="1" stop-color="#7a1f0f"/></linearGradient>` +
		`<style>.h{font:900 54px sans-serif;fill:#ffb74d;letter-spacing:4px}.sub{font:600 15px sans-serif;fill:#ffe0b2}` +
		`.f{animation:fl 1.8s ease-in-out infinite alternate}@keyframes fl{from{opacity:.55}to{opacity:1}}</style></defs>` +
		`<rect width="720" height="140" rx="18" fill="url(#g)"/>` +
		`<circle class="f" cx="60" cy="70" r="22" fill="#ff9800"/><circle class="f" cx="660" cy="70" r="22" fill="#ff9800"/>` +
		`<text x="360" y="82" text-anchor="middle" class="h">TAVERN BRAWL</text>` +
		`<text x="360" y="112" text-anchor="middle" class="sub">Mint a hero · pick a fight · climb the board</text>` +
		`</svg>`
}
