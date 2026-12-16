package michihack

import (
	"encoding/base64"
	"strings"

	kit "gno.land/p/g1plfqzv45fsjy0dklunm8efmvr87afwtelg822v/michikit/v1"
)

// No two cats look alike. One bit per look is enough to check it.
var (
	taken     = make([]byte, kit.Looks/8)
	takenLook int
)

// uniqueLook returns the first free look from dna on and marks it as taken.
// Once all of them exist, which takes 9,216 cats, looks start to repeat and
// only the number tells two cats apart.
func uniqueLook(dna uint64) uint64 {
	if takenLook == kit.Looks {
		return dna
	}
	for {
		i := dna % kit.Looks
		if taken[i/8]&(1<<(i%8)) == 0 {
			taken[i/8] |= 1 << (i % 8)
			takenLook++
			return dna
		}
		dna++
	}
}

// The cat that wins a hackathon becomes a king: same cat, same number, but its
// fur turns to metal, light comes out from behind and it wears a crown. The
// metal tells which kind of hackathon it won, and the jewel keeps the color its
// fur had, so two kings never look the same either.
type metal struct{ name, base, shade, light string }

var metals = []metal{
	{name: "none"},
	{"bronze", "#c07a3e", "#6f3f17", "#ffd3a3"},
	{"silver", "#b4bfcc", "#66748a", "#f4f8fc"},
	{"gold", "#ecb52c", "#9a6a00", "#fff0a8"},
}

// crownOf is bronze for daily hackathons, silver for weekly ones and gold for
// the monthly and the special ones.
func crownOf(kind int) int {
	switch kind {
	case daily:
		return 1
	case weekly:
		return 2
	default:
		return 3
	}
}

const (
	moonWhite = 5 // the fur that is recolored into metal
	skyEnd    = `fill="url(#s)"/>`
	furStop   = `offset=".45" stop-color="`
)

func drawCat(c *cat) string {
	if c.crown == 0 {
		return kit.DrawCat(c.dna, false)
	}
	m := metals[c.crown]
	before := kit.DrawCat(c.dna, false)
	fur := before[strings.Index(before, furStop)+len(furStop):][:len("#rrggbb")]
	svg := kit.DrawCat(c.dna-c.dna%8+moonWhite, false)
	svg = strings.NewReplacer("#e9e6ef", m.base, "#a9a3ba", m.shade, "#ffffff", m.light).Replace(svg)
	at := strings.Index(svg, skyEnd) + len(skyEnd)
	return svg[:at] +
		`<path d="M200 200L170 0H230ZM200 200L400 10V80ZM200 200L400 170V230ZM200 200L400 320V390ZM200 200L230 400H170ZM200 200L0 390V320ZM200 200L0 230V170ZM200 200L0 80V10Z" fill="` + m.light + `" opacity=".28"/>` +
		`<circle cx="200" cy="200" r="168" fill="` + m.light + `" opacity=".2"/>` +
		strings.TrimSuffix(svg[at:], "</svg>") +
		`<path d="M146 118L138 62L172 88L200 48L228 88L262 62L254 118Z" fill="` + m.base + `" stroke="` + m.shade +
		`" stroke-width="5" stroke-linejoin="round"/><circle cx="200" cy="98" r="11" fill="` + fur + `" stroke="#14101f" stroke-width="3"/></svg>`
}

func catImage(c *cat) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(drawCat(c)))
}
