// Package michikit holds the pure pieces of Michi Hack: the drawing of the
// cats, the draw that spreads projects among judges, and text checks. It keeps
// no state, so any realm can import it.
package michikit

import (
	"strconv"
	"strings"
)

// Every cat is drawn by the contract from its dna. Traits are looks only:
// no trait gives an advantage when judging.

// Traits describes how a cat looks.
type Traits struct {
	Fur, Eyes, Iris, Antennae, Horns, Tentacles, Sky int
}

type fur struct{ name, base, shade, light string }

var (
	furs = []fur{
		{"Martian green", "#6fbf4b", "#3f7f2c", "#b6e58f"},
		{"Nebula pink", "#f07fb0", "#b04a7c", "#ffc4dc"},
		{"Void purple", "#8a63d2", "#55379a", "#c9b1f5"},
		{"Comet blue", "#4fa3d9", "#276d9c", "#a9dbf7"},
		{"Solar orange", "#f08a3c", "#b0571a", "#ffc794"},
		{"Moon white", "#e9e6ef", "#a9a3ba", "#ffffff"},
		{"Black hole", "#3a3744", "#1d1b25", "#6d6880"},
		{"Acid yellow", "#dcd03a", "#998f16", "#f8f19a"},
	}
	irises       = []string{"#f7d53b", "#57e0c4", "#ff6f61", "#7ec8ff", "#c9f24b", "#ff9ff3"}
	irisNames    = []string{"gold", "teal", "coral", "ice", "lime", "bubblegum"}
	antennaNames = []string{"none", "golden", "glowing", "rosy"}
	hornNames    = []string{"none", "ram", "obsidian", "golden"}
	tentNames    = []string{"none", "beard", "side", "crown"}
	skyNames     = []string{"deep space", "violet nebula", "teal nebula", "red dwarf"}

	antennaFill = []string{"", "#e8c33a", "#57e0c4", "#ff7fb5"}
	antennaLine = []string{"", "#8f6f0c", "#1a8d78", "#a8336a"}
	hornFill    = []string{"", "#a08c6c", "#35303f", "#e9b53a"}
	hornLine    = []string{"", "#5e4d35", "#100d17", "#8f6410"}
	skyCenter   = []string{"#2b2350", "#5b2a78", "#12566b", "#7a2638"}
)

// TraitsOf reads the traits from a dna.
func TraitsOf(dna uint64) Traits {
	pick := func(n int) int {
		v := int(dna % uint64(n))
		dna /= uint64(n)
		return v
	}
	return Traits{
		Fur: pick(8), Eyes: 1 + pick(3), Iris: pick(6), Antennae: pick(4),
		Horns: pick(4), Tentacles: pick(4), Sky: pick(4),
	}
}

// DrawCat returns the cat as an SVG.
func DrawCat(dna uint64, crown bool) string {
	t := TraitsOf(dna)
	f := furs[t.Fur]
	var b strings.Builder
	w := func(parts ...string) {
		for _, p := range parts {
			b.WriteString(p)
		}
	}
	path := func(d, fill, stroke string, width int) {
		w(`<path d="`, d, `" fill="`, fill, `" stroke="`, stroke, `" stroke-width="`, strconv.Itoa(width), `" stroke-linecap="round" stroke-linejoin="round"/>`)
	}
	oval := func(x, y, rx, ry int, fill string) {
		w(`<ellipse cx="`, strconv.Itoa(x), `" cy="`, strconv.Itoa(y), `" rx="`, strconv.Itoa(rx), `" ry="`, strconv.Itoa(ry), `" fill="`, fill, `"/>`)
	}

	w(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 400" width="400" height="400">`,
		`<defs><radialGradient id="f" cx=".42" cy=".3" r=".8"><stop offset="0" stop-color="`, f.light,
		`"/><stop offset=".45" stop-color="`, f.base, `"/><stop offset="1" stop-color="`, f.shade,
		`"/></radialGradient><radialGradient id="s"><stop offset="0" stop-color="`, skyCenter[t.Sky], `"/><stop offset="1" stop-color="#0e0b1f"/></radialGradient></defs>`,
		`<rect width="400" height="400" fill="url(#s)"/>`)
	for i := 0; i < 14; i++ {
		v := Mix(dna + uint64(i))
		oval(int(v%400), int((v>>16)%400), 1+int((v>>32)%2), 1+int((v>>32)%2), "#ffffff99")
	}

	// behind the head
	if n := t.Antennae; n > 0 {
		path("M168 128Q176 70 128 22Q110 74 168 128ZM232 128Q224 70 272 22Q290 74 232 128Z", antennaFill[n], antennaLine[n], 3)
		path("M168 128Q162 70 128 22M232 128Q238 70 272 22M156 84L130 72M162 100L138 92M244 84L270 72M238 100L262 92", "none", antennaLine[n], 3)
	}
	if t.Tentacles == 2 {
		path("M92 250Q40 240 44 190M96 280Q36 290 26 250M308 250Q360 240 356 190M304 280Q364 290 374 250", "none", f.base, 16)
	}

	// body, ears and head
	path("M104 400Q110 318 200 314Q290 318 296 400Z", "url(#f)", f.shade, 4)
	path("M100 190L92 84Q96 72 108 80L180 130Z", "url(#f)", f.shade, 4)
	path("M300 190L308 84Q304 72 292 80L220 130Z", "url(#f)", f.shade, 4)
	path("M112 160L108 104L150 134Z", "#f7a8b8", "none", 0)
	path("M288 160L292 104L250 134Z", "#f7a8b8", "none", 0)
	w(`<ellipse cx="200" cy="222" rx="120" ry="104" fill="url(#f)" stroke="`, f.shade, `" stroke-width="4"/>`)

	path("M200 124V152M178 128L182 150M222 128L218 150M84 218H108M86 238H108M316 218H292M314 238H292", "none", f.shade, 7)
	if n := t.Horns; n > 0 {
		path("M172 138Q120 70 78 106Q52 134 74 178Q78 132 104 126Q128 124 150 152Z", hornFill[n], hornLine[n], 4)
		path("M228 138Q280 70 322 106Q348 134 326 178Q322 132 296 126Q272 124 250 152Z", hornFill[n], hornLine[n], 4)
		path("M146 110L134 130M120 96L112 122M92 100L94 128M254 110L266 130M280 96L288 122M308 100L306 128", "none", hornLine[n], 3)
	}
	if t.Tentacles == 3 {
		path("M160 130Q150 96 128 100M184 122Q182 84 160 78M216 122Q218 84 240 78M240 130Q250 96 272 100", "none", f.base, 13)
	}

	eye := func(x, y, r int) {
		oval(x, y, r, r+2, "#fffdf5")
		oval(x, y, r-5, r-3, irises[t.Iris])
		oval(x, y, r/4, r-7, "#14101f")
		oval(x-r/3, y-r/3, r/6+1, r/6+1, "#fff")
	}
	switch t.Eyes {
	case 1:
		eye(200, 212, 40)
	case 2:
		eye(152, 214, 30)
		eye(248, 214, 30)
	default:
		eye(146, 220, 27)
		eye(254, 220, 27)
		eye(200, 178, 24)
	}

	path("M190 258H210L200 270Z", "#e8657f", "#a53a53", 2)
	path("M200 270Q196 290 174 284M200 270Q204 290 226 284", "none", "#14101f", 5)
	w(`<path d="M120 262L58 250M120 274L56 278M280 262L342 250M280 274L344 278" stroke="#fff" stroke-width="2.5" opacity=".8"/>`)
	if t.Tentacles == 1 {
		path("M156 300Q150 340 130 346M180 312Q178 356 162 368M200 314Q204 360 196 376M220 312Q224 356 240 368M244 300Q250 340 270 346", "none", f.base, 14)
	}
	if crown {
		path("M146 118L138 62L172 88L200 48L228 88L262 62L254 118Z", "#ffd23f", "#a87800", 5)
		oval(200, 100, 7, 7, "#e5383b")
	}
	w(`</svg>`)
	return b.String()
}

// Looks is how many cats can be told apart without their sky: fur, eyes, iris,
// antennae, horns and tentacles. Those traits depend only on dna % Looks.
const Looks = 8 * 3 * 6 * 4 * 4 * 4

// Table describes the traits in Markdown.
func (t Traits) Table() string {
	return "| Trait | |\n|---|---|\n| Fur | " + furs[t.Fur].name + " |\n| Eyes | " + strconv.Itoa(t.Eyes) + ", " + irisNames[t.Iris] +
		" |\n| Antennae | " + antennaNames[t.Antennae] + " |\n| Horns | " + hornNames[t.Horns] +
		" |\n| Tentacles | " + tentNames[t.Tentacles] + " |\n| Sky | " + skyNames[t.Sky] + " |\n"
}
