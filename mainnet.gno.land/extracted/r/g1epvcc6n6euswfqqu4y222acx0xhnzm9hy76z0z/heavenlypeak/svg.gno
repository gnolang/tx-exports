package heavenlypeak

import (
	"encoding/base64"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

const (
	ink   = "#101b21"
	panel = "#17252b"
	paper = "#f6ead3"
	soft  = "#b7c4bf"
	gilt  = "#f0bc70"
	risk  = "#ff9381"
)

func factionTone(s string) string {
	switch s {
	case SectHua:
		return "#ffb4c5"
	case SectTang:
		return "#a9dfb9"
	case SectDemon:
		return "#ff9884"
	}
	return gilt
}

func svgText(b *strings.Builder, x, y, size int, color, attrs, value string) {
	b.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" font-size="%d" fill="%s"%s>%s</text>`, x, y, size, color, attrs, xmlText(value)))
}

func xmlText(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	return s
}

func mark(b *strings.Builder, x, y int, d, color string) {
	b.WriteString(ufmt.Sprintf(`<g transform="translate(%d %d)" fill="none" stroke="%s" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><circle r="17" opacity=".5"/><path d="%s"/></g>`, x, y, color, d))
}

func seal(s string) string {
	switch s {
	case SectHua:
		return "M0 0Q-13 -8 -7 -11Q-4 -12 0 -5Q4 -12 7 -11Q13 -8 0 0Q14 3 10 8Q6 11 0 2Q-6 11 -10 8Q-14 3 0 0ZM0 2V12"
	case SectTang:
		return "M-11 8Q-9 -6 10 -11Q12 7 -7 10M-11 10L6 -6M-5 4L-5 -2M0 0L7 0"
	default:
		return "M0 -13Q1 -7 8 -1Q14 6 6 11Q0 15 -7 10Q-13 4 -6 -3Q-6 2 -3 4Q1 0 0 -13ZM1 4Q-5 8 1 12Q7 9 1 4Z"
	}
}

func artOpen(b *strings.Builder, h int, title, desc string) {
	b.WriteString(ufmt.Sprintf(`<svg xmlns="http://www.w3.org/2000/svg" width="900" height="%d" viewBox="0 0 900 %d" role="img"><title>%s</title><desc>%s</desc><g font-family="system-ui, sans-serif">`, h, h, xmlText(title), xmlText(desc)))
}

const serif = ` font-family="Georgia, serif"`
const caps = ` font-weight="700" letter-spacing="2"`
const end = ` text-anchor="end"`
const mid = ` text-anchor="middle"`

// mapSVG draws the world and live standings. Lanterns are sampled per sect;
// the exact counts and all available actions remain in the game tables.
func mapSVG(now int64) string {
	var b strings.Builder
	artOpen(&b, 586, "Heavenly Peak · The three sects", "A painted mountain atlas with the current summit holder, live seclusion lanterns, and three sect standings.")
	b.WriteString(`<defs>
<linearGradient id="sky" x2="0" y2="1"><stop stop-color="#111c27"/><stop offset=".62" stop-color="#375861"/><stop offset="1" stop-color="#83908a"/></linearGradient>
<linearGradient id="peak" x2="1" y2="1"><stop stop-color="#6f8480"/><stop offset=".42" stop-color="#344d52"/><stop offset="1" stop-color="#14282e"/></linearGradient>
<linearGradient id="dusk" x2="0" y2="1"><stop stop-color="#111c24" stop-opacity="0"/><stop offset="1" stop-color="#101b21"/></linearGradient>
<radialGradient id="moon"><stop stop-color="#ffdfa0" stop-opacity=".63"/><stop offset="1" stop-color="#ffdfa0" stop-opacity="0"/></radialGradient>
<clipPath id="world"><rect x="18" y="17" width="864" height="438" rx="12"/></clipPath>
<pattern id="ruling" patternUnits="userSpaceOnUse" width="24" height="24"><path d="M24 0H0V24" fill="none" stroke="#f1e3c0" opacity=".07"/></pattern>
</defs>
<rect width="900" height="586" rx="18" fill="#101b21"/>
<g clip-path="url(#world)">
<rect x="18" y="17" width="864" height="438" fill="url(#sky)"/>
<rect x="18" y="17" width="864" height="334" fill="url(#ruling)"/>
<circle cx="671" cy="148" r="123" fill="url(#moon)"/>
<circle cx="671" cy="148" r="56" fill="#f4cc93"/>
<circle cx="671" cy="148" r="64" fill="none" stroke="#f4cc93" opacity=".4"/>
<path d="M0 351L79 275l49 -17 31 -42 29 35 21 7 55 64 22 -29 45 -34 44 -59 31 35 35 28 39 45 46 -52 40 -21 45 -45 36 41 31 10 51 63 38 -34 38 -38 39 27 59 52v146H0Z" fill="#69807d"/>
<path d="M0 385l80 -53 34 -8 71 -60 49 50 45 29 45 -45 32 -18 54 -73 21 19 38 47 46 29 34 27 22 -11 68 -63 54 29 57 43 57 -60 34 18 81 63v106H0Z" fill="#3c5a5d"/>
<path d="M68 407l108 -42 61 -40 42 -61 17 -8 27 -47 28 -24 18 -33 23 -11 42 -64 15 31 22 18 33 60 25 22 38 61 60 59 62 26 120 55Z" fill="url(#peak)"/>
<path d="M433 80l-40 65 -25 12 -17 32 -37 31 -18 39 -20 12 -40 61 -68 38 111 -27 22 -22 22 -46 30 -23 7 -33 33 -42 19 -8 19 -41 29 19 42 61 20 11 -25 -44 -31 -50 -18 -15Z" fill="#a5ada0" opacity=".82"/>
<path d="M436 85l-6 44 -22 31 4 55 -29 54 17 29 -35 55 -82 50h318l45 -34 -68 -38 -64 -67 -35 -52 -12 -39 -21 -30Z" fill="#1c353d" opacity=".84"/>
<path d="M182 374l83 -40 45 -71 25 -20 28 -45 27 -24m-92 216 55 -39 31 -56m89 -124 16 48 34 35 48 58 54 33m-93 -58 -42 -30 -19 -38" fill="none" stroke="#b5c6b6" opacity=".31" stroke-width="1.7"/>
<path d="M-12 347C151 344 223 290 327 305S500 364 640 321S814 301 919 285M-14 375C135 369 225 332 318 342S514 400 642 356S812 341 918 317" fill="none" stroke="#d5e0cb" stroke-width="19" opacity=".19"/>
<path d="M0 418l24 -39 37 -16 34 -28 38 -5 25 -35 31 30 34 12 38 48 30 11 23 44H0Z" fill="#253b3f"/>
<path d="M595 440l35 -36 48 -23 37 -34 35 -4 38 -42 29 42 40 20 43 37v40Z" fill="#20363a"/>
<path d="M279 440l40 -31 36 -12 42 -40 46 -20 47 26 37 26 41 12 44 39Z" fill="#17262e"/>
<g fill="none" stroke="#e1d4b1" opacity=".29">
<path d="M117 376l41 -78 31 27 35 14 40 47m-116 -32 16 -26 13 13m12 -6 13 8 12 19m-122 11 32 -15"/>
<path d="M671 387l50 -38 31 -6 36 -41 29 42 38 20m-82 -11 16 -26 16 25m-54 23 24 -10"/>
<path d="M339 407l35 -13 32 -26 37 -30 46 25 34 24 44 15m-149 -30 24 -23 18 12"/>
</g>
<rect x="18" y="326" width="864" height="130" fill="url(#dusk)"/>
</g>
<path d="M18 61V29q0 -12 12 -12h39m762 0h39q12 0 12 12v32M18 411v32q0 12 12 12h39m762 0h39q12 0 12 -12v-32" fill="none" stroke="#d7b582" opacity=".65"/>
<g fill="#f6ead3" opacity=".66"><circle cx="522" cy="87" r="1.5"/><circle cx="568" cy="102" r="1"/><circle cx="754" cy="89" r="1.5"/><circle cx="810" cy="115" r="1"/><circle cx="310" cy="162" r="1.4"/></g>
<g fill="none" stroke="#e8c898" stroke-width="1.5" opacity=".58"><path d="M729 188q10 -8 20 0q7 -11 16 -10m-183 -32q6 -6 14 0q4 -7 12 -7"/></g>`)
	svgText(&b, 42, 50, 13, gilt, caps, "THE MURIM ATLAS  /  01")
	svgText(&b, 39, 105, 56, paper, serif, "Heavenly")
	svgText(&b, 39, 157, 56, paper, serif, "Peak")
	svgText(&b, 43, 184, 15, paper, "", "Three sects. One summit.")
	b.WriteString(`<rect x="723" y="32" width="136" height="30" rx="15" fill="#101b21" stroke="#6a8585"/>`)
	svgText(&b, 791, 52, 12, paper, mid+caps, ufmt.Sprintf("BLOCK %d", now))

	holder := peakHolder()
	holdName := "Unclaimed"
	if holder != "" {
		holdName = sectNames[holder]
	}
	color := factionTone(holder)
	b.WriteString(ufmt.Sprintf(`<path d="M436 86V38" stroke="#e9d7b6" stroke-width="2"/><path d="M436 39l39 4 -10 9 8 8 -37 -4Z" fill="%s"/><path d="M477 44h14" stroke="%s"/><rect x="491" y="30" width="205" height="49" rx="7" fill="#132329" stroke="#76908a"/>`, color, color))
	svgText(&b, 505, 48, 10, soft, caps, "SUMMIT CONTROL")
	svgText(&b, 505, 68, 17, color, serif, holdName)

	// Three silhouette landmarks and colored territory waypoints.
	b.WriteString(`<g fill="#16282c" stroke="#d3b4ac" stroke-width="1.2" stroke-linejoin="round" opacity=".85"><path d="M153 290l6 -13 6 13 7 3 -26 0ZM150 294h18v9h-18ZM146 304h26v5h-26Z"/><path d="M155 304v-7m8 7v-7"/></g>
<g fill="#16282c" stroke="#bbd3b8" stroke-width="1.2" stroke-linejoin="round" opacity=".85"><path d="M770 317l18 -12 18 12 -6 -1v12h-24v-12ZM781 328v-9h6v9m4 0v-9h5v9"/><path d="M765 326v-20m-5 8 5 -6 5 6m45 12v-19m-5 8 5 -6 5 6"/></g>
<g fill="#16282c" stroke="#e2aaa0" stroke-width="1.2" stroke-linejoin="round" opacity=".87"><path d="M427 357v-15l-5 -7 8 3h23l8 -3 -6 7v15ZM422 357h39m-26 0v-12h12v12"/></g>`)
	for _, s := range sectOrder {
		x, y, caption := 159, 395, "MOUNT HUA"
		if s == SectTang {
			x, y, caption = 788, 395, "TANG TERRITORY"
		}
		if s == SectDemon {
			x, y, caption = 443, 410, "DEMON CULT TERRITORY"
		}
		b.WriteString(ufmt.Sprintf(`<path d="M%d %dV%d" stroke="%s" stroke-opacity=".65"/>`, x, y-26, y-16, factionTone(s)))
		svgText(&b, x, y, 11, factionTone(s), mid+caps, caption)
	}

	counts := map[string]int{}
	overflow := map[string]int{}
	for _, c := range secludedList() {
		i := counts[c.Sect]
		counts[c.Sect] = i + 1
		_, dev := pendingQi(c, now)
		if dev {
			overflow[c.Sect]++
		}
		if i >= 8 {
			continue
		}
		x, y := 151, 325
		if c.Sect == SectTang {
			x, y = 750, 337
		}
		if c.Sect == SectDemon {
			x, y = 429, 365
		}
		x += (i%4)*17 - 24
		y += (i/4)*15 + (i%2)*5
		tone := gilt
		if dev {
			tone = risk
		}
		b.WriteString(ufmt.Sprintf(`<g transform="translate(%d %d)"><circle r="8" fill="%s" opacity=".23"/><path d="M0 -4L4 0 0 4 -4 0Z" fill="%s"/></g>`, x, y, tone, tone))
	}
	b.WriteString(`<rect x="39" y="420" width="291" height="26" rx="13" fill="#14252b" stroke="#58716f"/><circle cx="54" cy="433" r="3" fill="#f0bc70"/><circle cx="180" cy="433" r="3" fill="#ff9381"/>`)
	svgText(&b, 64, 437, 12, paper, "", "In seclusion")
	svgText(&b, 190, 437, 12, paper, "", "Qi deviation")
	for i, s := range sectOrder {
		x := 27 + i*286
		tone := factionTone(s)
		st, _, m := sectScore(s)
		b.WriteString(ufmt.Sprintf(`<rect x="%d" y="464" width="274" height="103" rx="10" fill="%s" stroke="%s" stroke-opacity=".47"/>`, x, panel, tone))
		mark(&b, x+32, 495, seal(s), tone)
		svgText(&b, x+59, 500, 19, paper, serif, sectNames[s])
		svgText(&b, x+16, 530, 14, soft, "", ufmt.Sprintf("Disciples: %d  ·  Total stages: %d", m, st))
		svgText(&b, x+16, 550, 13, tone, "", ufmt.Sprintf("%d in seclusion", counts[s]))
		if overflow[s] > 0 {
			svgText(&b, x+257, 550, 12, risk, end, ufmt.Sprintf("%d in deviation", overflow[s]))
		}
	}
	b.WriteString(`</g></svg>`)
	return img("Heavenly Peak live sect atlas", b.String())
}

func pathSVG(c *Cultivator, now int64) string {
	var b strings.Builder
	tone := factionTone(c.Sect)
	artOpen(&b, 374, c.Name+" · Cultivation path", "The seven cultivation stages, banked qi, and the seclusion limit.")
	b.WriteString(`<defs><linearGradient id="scroll" x2="0" y2="1"><stop stop-color="#263e42"/><stop offset="1" stop-color="#101b21"/></linearGradient></defs>
<rect width="900" height="374" rx="16" fill="url(#scroll)"/>
<path d="M0 247l111 -43 94 32 75 -23 119 -86 87 75 61 9 120 -94 79 66 54 14 100 41v112H0Z" fill="#69807d" opacity=".17"/>
<path d="M0 262l111 -43 94 32 75 -23 119 -86 87 75 61 9 120 -94 79 66 54 14 100 41" fill="none" stroke="#b2c6b7" opacity=".25"/>
<rect x="16" y="16" width="868" height="342" rx="10" fill="none" stroke="#728981" stroke-opacity=".56"/>
<path d="M32 114h836" stroke="#84968b" opacity=".45"/>`)
	mark(&b, 60, 64, seal(c.Sect), tone)
	svgText(&b, 92, 48, 12, tone, caps, sectNames[c.Sect])
	svgText(&b, 90, 87, 34, paper, serif, c.Name)
	svgText(&b, 854, 51, 12, soft, end+caps, "CULTIVATION PATH")
	svgText(&b, 854, 81, 21, paper, end+serif, stageNames[c.Stage])
	labels := [7][2]string{{"Mortal", ""}, {"Body", "Tempering"}, {"Qi", "Condensation"}, {"Foundation", "Establishment"}, {"Core", "Formation"}, {"Nascent", "Soul"}, {"Heavenly", "Ascension"}}
	for i := 0; i < 7; i++ {
		x, y := 83+i*122, 204-i*8
		if i < 6 {
			line := "#71827e"
			if i < c.Stage {
				line = tone
			}
			b.WriteString(ufmt.Sprintf(`<path d="M%d %dL%d %d" stroke="%s" stroke-width="3"/>`, x, y, x+122, y-8, line))
		}
		rim, fill := "#78928c", ink
		if i <= c.Stage {
			rim, fill = tone, tone
		}
		if i == c.Stage {
			b.WriteString(ufmt.Sprintf(`<circle cx="%d" cy="%d" r="18" fill="%s" opacity=".19"/><circle cx="%d" cy="%d" r="14" fill="none" stroke="%s"/>`, x, y, tone, x, y, tone))
		}
		b.WriteString(ufmt.Sprintf(`<circle cx="%d" cy="%d" r="8" fill="%s" stroke="%s" stroke-width="2"/>`, x, y, fill, rim))
		fg := soft
		if i <= c.Stage {
			fg = paper
		}
		svgText(&b, x, y+32, 14, fg, mid, labels[i][0])
		svgText(&b, x, y+49, 14, fg, mid, labels[i][1])
	}
	if c.Stage < ascensionStage {
		qi, dev := pendingQi(c, now)
		status, qiTone := "Qi gathered in seclusion", tone
		if dev {
			status, qiTone = "QI DEVIATION  /  past capacity", risk
		} else if c.SecludedSince == 0 {
			status = "Not currently in seclusion"
		}
		meter(&b, 37, "Banked qi toward breakthrough", c.Banked, breakthroughCost[c.Stage], gilt)
		meter(&b, 458, status, qi, capacity(c.Stage), qiTone)
	} else {
		b.WriteString(`<rect x="37" y="279" width="827" height="59" rx="8" fill="#17282e" stroke="#f0bc70" stroke-opacity=".65"/>`)
		svgText(&b, 450, 315, 18, gilt, mid+caps, "HEAVENLY ASCENSION")
	}
	b.WriteString(`</g></svg>`)
	return img(c.Name+"'s cultivation path", b.String())
}

func meter(b *strings.Builder, x int, label string, val, limit int64, tone string) {
	b.WriteString(ufmt.Sprintf(`<rect x="%d" y="277" width="406" height="62" rx="8" fill="%s" stroke="#5a7472"/>`, x, panel))
	svgText(b, x+14, 301, 14, tone, "", label)
	svgText(b, x+391, 301, 14, paper, end, ufmt.Sprintf("%d / %d", val, limit))
	b.WriteString(ufmt.Sprintf(`<rect x="%d" y="313" width="378" height="10" rx="5" fill="#0d171d"/>`, x+14))
	w := 0
	if limit > 0 && val > 0 {
		if val >= limit {
			w = 378
		} else {
			w = int(val * 378 / limit)
		}
	}
	if w > 0 {
		b.WriteString(ufmt.Sprintf(`<rect x="%d" y="313" width="%d" height="10" rx="5" fill="%s"/>`, x+14, w, tone))
	}
}

func img(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}
