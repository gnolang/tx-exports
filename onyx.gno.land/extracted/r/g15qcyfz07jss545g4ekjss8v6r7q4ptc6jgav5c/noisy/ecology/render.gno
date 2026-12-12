package ecology

import (
	"chain/runtime"
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator"
	ecoleague "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

// MaxCols is the most generations a chart draws; with more records, the
// chart takes every k-th one (always the first and the last).
const MaxCols = 200

// palette: 12 hues that stay apart on white; programs past 12 reuse them.
var palette = []string{"#4e79a7", "#f28e2b", "#e15759", "#76b7b2", "#59a14f", "#edc948", "#b07aa1", "#ff9da7", "#9c755f", "#bab0ac", "#1f77b4", "#8c564b"}

const realmPath = "/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/ecology"

// Render draws the population. "" is the whole population over the
// generations; "prog/<id>" is one program (id as the league gives it, e.g.
// prog/1980/tit-for-tat).
func Render(path string) string {
	if strings.HasPrefix(path, "prog/") {
		return renderProg(strings.TrimPrefix(path, "prog/"))
	}
	var b strings.Builder
	b.WriteString("# The noisy world: Axelrod's ecological tournament with 1% misread moves, on chain\n\n")
	b.WriteString("Every program of the [noisy league](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league) lives in one population. ")
	b.WriteString("Its matches are the clean league's, except that every move has a 1% chance of being misread by the opponent, as in Axelrod's own noise run (1984, pp. 182-183): a misread starts an echo of retaliations between two Tit for Tats, which a more generous program ends (Molander 1985; Nowak and Sigmund 1992). ")
	b.WriteString("So programs that all cooperate no longer all score 3 points per move, and an entry that forgives better or worse than the population grows or shrinks. The clean world is [ecology/v1](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/v1). ")
	b.WriteString("Each generation each program's share is multiplied by its average score per move against the population (weighted by shares) and divided by the population's mean, the discrete replicator rule Axelrod used in 1984. ")
	b.WriteString("The founding population is the 15 programs of 1980 in equal shares, run " + itoa(FoundingGens) + " generations. ")
	b.WriteString("Then each program that finishes its league matches enters with " + replicator.Percent(EntryShare, 0) + " of the population and the population runs " + itoa(RunGens) + " more generations. ")
	b.WriteString("Anyone can call Play to run them; a program is extinct once its share is below " + replicator.Percent(ExtinctBelow, 4) + ".\n\n")
	if len(progs) == 0 {
		b.WriteString("The population starts once the 15 programs of 1980 have played all their league matches (" + itoa(minInt(15, leagueDone())) + " of 15 so far).\n")
		return b.String()
	}
	b.WriteString("Generation **" + itoa(gen) + "** of " + itoa(target))
	if gen < target {
		b.WriteString(" (" + itoa(target-gen) + " to run: call Play)")
	}
	b.WriteString(", " + itoa(len(progs)) + " programs.\n\n")
	b.WriteString(svgImage("Population shares over the generations", stackSVG()) + "\n\n")
	b.WriteString("| | Program | Entered (gen) | Start | Peak (gen) | Now | Extinct at gen | Who took its share |\n|---|---|---|---|---|---|---|---|\n")
	order := byShare()
	for _, k := range order {
		p := progs[k]
		ext := "-"
		if p.BenchedGen >= 0 {
			ext = "benched at " + itoa(p.BenchedGen)
		} else if p.Below >= 0 {
			ext = itoa(p.Below)
		}
		tk := "-"
		if p.Taker >= 0 {
			tk = progLink(p.Taker)
		}
		b.WriteString("| " + swatch(k) + " | " + progLink(k) + label(p) + " | " + itoa(p.StartGen) + " | " + replicator.Percent(p.StartShare, 2) +
			" | " + replicator.Percent(p.Peak, 2) + " (" + itoa(p.PeakGen) + ") | " + replicator.Percent(shares[k], 2) + " | " + ext + " | " + tk + " |\n")
	}
	b.WriteString("\nWho took its share: of the other programs, the one whose share grew the most between this program's peak generation and the generation it went extinct. ")
	b.WriteString("The chart and the curves record every " + itoa(Every) + "th generation, in 1/65535 of the population; the state keeps exact shares in 1/2^40.\n")
	return b.String()
}

func renderProg(id string) string {
	k := -1
	for i, p := range progs {
		if p.ID == id {
			k = i
		}
	}
	if k < 0 {
		return "# Not in the population\n\n" + "No program " + strconv.Quote(id) + " in the population yet. [Back](" + realmPath + ")\n"
	}
	p := progs[k]
	var b strings.Builder
	b.WriteString("# " + p.Name + label(p) + "\n\n")
	b.WriteString("[" + p.ID + "](" + progURL(k) + ") in the [ecology](" + realmPath + ").\n\n")
	b.WriteString(svgImage(p.Name+": share over the generations", lineSVG(k)) + "\n\n")
	b.WriteString("- Entered at generation " + itoa(p.StartGen) + " with " + replicator.Percent(p.StartShare, 3) + "\n")
	b.WriteString("- Peak " + replicator.Percent(p.Peak, 3) + " at generation " + itoa(p.PeakGen) + "\n")
	b.WriteString("- Now (generation " + itoa(gen) + ") " + replicator.Percent(shares[k], 3) + "\n")
	switch {
	case p.BenchedGen >= 0:
		b.WriteString("- Benched by the league; removed from the population at generation " + itoa(p.BenchedGen) + "\n")
	case p.Below >= 0:
		b.WriteString("- Extinct (below " + replicator.Percent(ExtinctBelow, 4) + ") from generation " + itoa(p.Below) + "\n")
	default:
		b.WriteString("- Not extinct\n")
	}
	if p.Taker >= 0 {
		b.WriteString("- Who took its share: " + progLink(p.Taker) + " (the program whose share grew the most from this one's peak to its extinction)\n")
	}
	if runtime.ChainID() == "onyx-1" {
		b.WriteString("\nShare this page: https://onyx.testnets.gno.land" + progURL(k) + "\n")
	} else {
		b.WriteString("\nShare this page: the path `" + progURL(k) + "` on a gnoweb of this chain.\n")
	}
	return b.String()
}

func progURL(k int) string { return realmPath + ":prog/" + progs[k].ID }

func progLink(k int) string { return "[" + progs[k].Name + "](" + progURL(k) + ")" }

func label(p *prog) string {
	if p.Legend > 0 {
		return " (1980, #" + itoa(p.Legend) + ")"
	}
	if ours(p) {
		return " (entered by this realm's builder)"
	}
	return ""
}

func swatch(k int) string {
	return svgImage("colour", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"12\" height=\"12\"><rect width=\"12\" height=\"12\" fill=\""+palette[k%len(palette)]+"\"/></svg>")
}

// byShare returns the population indexes, largest share first.
func byShare() []int {
	o := make([]int, len(progs))
	for i := range o {
		o[i] = i
	}
	for i := 1; i < len(o); i++ {
		for j := i; j > 0 && shares[o[j]] > shares[o[j-1]]; j-- {
			o[j], o[j-1] = o[j-1], o[j]
		}
	}
	return o
}

func svgImage(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

// pick returns at most MaxCols record indexes from lo to hi-1, evenly
// spread, always the first and the last.
func pick(lo, hi int) []int {
	n := hi - lo
	if n <= 0 {
		return nil
	}
	if n > MaxCols {
		n = MaxCols
	}
	idx := make([]int, n)
	for c := range idx {
		if n == 1 {
			idx[c] = lo
		} else {
			idx[c] = lo + c*(hi-1-lo)/(n-1)
		}
	}
	return idx
}

// nums is a table of decimal strings 0..max: much cheaper in gas than
// formatting each coordinate.
func nums(max int) []string {
	t := make([]string, max+1)
	for i := range t {
		t[i] = strconv.Itoa(i)
	}
	return t
}

const (
	cw, ch = 640, 300 // plot area
	ml, mt = 48, 12   // margins left, top
	mr     = 150      // right margin, for labels
)

func xOf(g, g0, g1 int) int {
	if g1 == g0 {
		return ml
	}
	return ml + (g-g0)*cw/(g1-g0)
}

// stackSVG is the stacked area chart of every program's share. Band k is
// drawn as the area under the sum of shares 0..k, from the last band to the
// first, so each band shows between its neighbours.
func stackSVG() string {
	idx := pick(0, nrec())
	n := len(progs)
	recs := make([]string, len(idx))
	gs := make([]int, len(idx))
	for c, i := range idx {
		recs[c], gs[c], _ = recAt(i)
	}
	g0, g1 := gs[0], gs[len(gs)-1]
	num := nums(ml + cw + mr)
	xs := make([]string, len(idx))
	for c := range idx {
		xs[c] = num[xOf(gs[c], g0, g1)]
	}
	rows := (n + 2) / 3
	H := mt + ch + 30 + rows*16 + 8
	W := ml + cw + mr
	base := num[mt+ch]
	cum := make([]uint64, len(idx))
	polys := make([]string, n)
	labels := make([]string, 0, n)
	for k := 0; k < n; k++ {
		shown := false
		lo := cum[len(cum)-1]
		for c := range idx {
			v := valAt(recs[c], k)
			if v > 0 {
				shown = true
			}
			cum[c] += v
		}
		if !shown {
			continue
		}
		var b strings.Builder
		b.Grow(len(idx)*8 + 120)
		b.WriteString("<polygon fill=\"" + palette[k%len(palette)] + "\" points=\"" + num[ml] + "," + base)
		for c := range idx {
			b.WriteString(" " + xs[c] + "," + num[yOf(cum[c])])
		}
		b.WriteString(" " + num[ml+cw] + "," + base + "\"><title>" + xml(progs[k].Name) + "</title></polygon>")
		polys[k] = b.String()
		if v := cum[len(cum)-1] - lo; v >= 65535/25 { // label bands of 4% or more at the right edge
			labels = append(labels, "<text x=\""+num[ml+cw+4]+"\" y=\""+num[(yOf(cum[len(cum)-1])+yOf(lo))/2+4]+"\">"+xml(short(progs[k].Name))+"</text>")
		}
	}
	var b strings.Builder
	b.WriteString("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"" + itoa(W) + "\" height=\"" + itoa(H) + "\" viewBox=\"0 0 " + itoa(W) + " " + itoa(H) + "\" font-family=\"sans-serif\" font-size=\"11\">")
	b.WriteString("<rect width=\"100%\" height=\"100%\" fill=\"#fff\"/>")
	for k := n - 1; k >= 0; k-- {
		b.WriteString(polys[k])
	}
	b.WriteString(strings.Join(labels, ""))
	axes(&b, g0, g1, "100%")
	for k, p := range progs {
		x := ml + (k%3)*(cw+mr-ml)/3
		y := mt + ch + 30 + (k/3)*16
		b.WriteString("<rect x=\"" + itoa(x) + "\" y=\"" + itoa(y) + "\" width=\"10\" height=\"10\" fill=\"" + palette[k%len(palette)] + "\"/>")
		b.WriteString("<text x=\"" + itoa(x+14) + "\" y=\"" + itoa(y+9) + "\">" + xml(short(p.Name)) + "</text>")
	}
	b.WriteString("</svg>")
	return b.String()
}

func yOf(v uint64) int {
	if v > 65535 {
		v = 65535
	}
	return mt + ch - int(v*ch/65535)
}

func axes(b *strings.Builder, g0, g1 int, top string) {
	b.WriteString("<g stroke=\"#333\"><line x1=\"" + itoa(ml) + "\" y1=\"" + itoa(mt+ch) + "\" x2=\"" + itoa(ml+cw) + "\" y2=\"" + itoa(mt+ch) + "\"/>")
	b.WriteString("<line x1=\"" + itoa(ml) + "\" y1=\"" + itoa(mt) + "\" x2=\"" + itoa(ml) + "\" y2=\"" + itoa(mt+ch) + "\"/></g>")
	b.WriteString("<text x=\"" + itoa(ml-4) + "\" y=\"" + itoa(mt+8) + "\" text-anchor=\"end\">" + top + "</text>")
	b.WriteString("<text x=\"" + itoa(ml-4) + "\" y=\"" + itoa(mt+ch) + "\" text-anchor=\"end\">0</text>")
	b.WriteString("<text x=\"" + itoa(ml) + "\" y=\"" + itoa(mt+ch+14) + "\">gen " + itoa(g0) + "</text>")
	b.WriteString("<text x=\"" + itoa(ml+cw) + "\" y=\"" + itoa(mt+ch+14) + "\" text-anchor=\"end\">gen " + itoa(g1) + "</text>")
}

// firstRec is the first record at or after generation g.
func firstRec(g int) int {
	lo, hi := 0, nrec()
	for lo < hi {
		m := (lo + hi) / 2
		if _, mg, _ := recAt(m); mg < g {
			lo = m + 1
		} else {
			hi = m
		}
	}
	return lo
}

// lineSVG is program k's share over the generations since it entered,
// scaled to its peak, with the peak and its extinction marked.
func lineSVG(k int) string {
	p := progs[k]
	idx := pick(firstRec(p.StartGen), nrec())
	W, H := ml+cw+mr, mt+ch+24
	var b strings.Builder
	b.WriteString("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"" + itoa(W) + "\" height=\"" + itoa(H) + "\" viewBox=\"0 0 " + itoa(W) + " " + itoa(H) + "\" font-family=\"sans-serif\" font-size=\"11\">")
	b.WriteString("<rect width=\"100%\" height=\"100%\" fill=\"#fff\"/>")
	if len(idx) == 0 {
		b.WriteString("<text x=\"" + itoa(ml) + "\" y=\"" + itoa(mt+20) + "\">no generations recorded yet</text></svg>")
		return b.String()
	}
	top := q16(p.Peak)
	if top == 0 {
		top = 1
	}
	_, g0, _ := recAt(idx[0])
	_, g1, _ := recAt(idx[len(idx)-1])
	num := nums(W)
	b.WriteString("<polyline fill=\"none\" stroke=\"" + palette[k%len(palette)] + "\" stroke-width=\"2\" points=\"")
	for _, i := range idx {
		c, g, _ := recAt(i)
		v := valAt(c, k)
		if v > top {
			v = top
		}
		b.WriteString(num[xOf(g, g0, g1)] + "," + num[mt+ch-int(v*ch/top)] + " ")
	}
	b.WriteString("\"/>")
	if p.PeakGen >= g0 && p.PeakGen <= g1 {
		px := xOf(p.PeakGen, g0, g1)
		b.WriteString("<circle cx=\"" + itoa(px) + "\" cy=\"" + itoa(mt) + "\" r=\"4\" fill=\"#e15759\"/>")
		b.WriteString("<text x=\"" + itoa(px+6) + "\" y=\"" + itoa(mt+12) + "\">peak " + replicator.Percent(p.Peak, 2) + ", gen " + itoa(p.PeakGen) + "</text>")
	}
	if p.Below >= 0 && p.Below >= g0 && p.Below <= g1 {
		ex := xOf(p.Below, g0, g1)
		b.WriteString("<line x1=\"" + itoa(ex) + "\" y1=\"" + itoa(mt) + "\" x2=\"" + itoa(ex) + "\" y2=\"" + itoa(mt+ch) + "\" stroke=\"#333\" stroke-dasharray=\"4 3\"/>")
		b.WriteString("<text x=\"" + itoa(ex+4) + "\" y=\"" + itoa(mt+ch-6) + "\">extinct, gen " + itoa(p.Below) + "</text>")
	}
	axes(&b, g0, g1, replicator.Percent(p.Peak, 1))
	b.WriteString("</svg>")
	return b.String()
}

func short(s string) string {
	r := []rune(s)
	if len(r) > 22 {
		return string(r[:21]) + "."
	}
	return s
}

func xml(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	return strings.ReplaceAll(s, "\"", "&quot;")
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func leagueDone() int { return ecoleague.Done() }
