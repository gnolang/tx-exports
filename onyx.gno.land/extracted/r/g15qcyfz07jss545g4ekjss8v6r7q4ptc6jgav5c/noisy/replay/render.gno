package replay

import (
	"chain/runtime"
	"encoding/base64"
	"strings"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator"
	ecoleague "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

const realmPath = "/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/replay"

// Render: "" is the board of every entry's run; "entry/<id>" is one entry's run
// (id as the league gives it, a realm path).
func Render(path string) string {
	if strings.HasPrefix(path, "entry/") {
		return renderEntry(strings.TrimPrefix(path, "entry/"))
	}
	var b strings.Builder
	b.WriteString("# Your program in 1980 with noise: Axelrod's ecology, replayed for every entry\n\n")
	b.WriteString("For every entry of the [league](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league) this realm replays the experiment of Axelrod's *The Evolution of Cooperation* (1984): ")
	b.WriteString("the " + itoa(Legends) + " programs of 1980 and the entry start in equal shares (1/" + itoa(Size) + " each) and run " + itoa(Gens) + " generations of the discrete replicator rule, with the payoffs of their noisy league matches, where every move has a 1% chance of being misread by the opponent (Axelrod's own noise run, 1984, pp. 182-183). ")
	b.WriteString("The same replays without noise are [ecology/v2](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/v2). ")
	b.WriteString("Every entry starts from the same world, so the end shares rank the entries against each other. ")
	b.WriteString("Anyone can call Play to run the queue (" + itoa(Budget/(Size*Size)) + " generations per transaction at most); a program is extinct once its share is below " + replicator.Percent(ExtinctBelow, 4) + ". ")
	b.WriteString("The shared noisy population, where entries arrive with 1%, is [noisy/ecology](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/ecology).\n\n")
	if len(runs) == 0 && ecoleague.Done() <= Legends {
		b.WriteString("No entry has finished its league matches yet.\n")
		return b.String()
	}
	fin := 0
	for _, r := range runs {
		if r.gen == Gens {
			fin++
		}
	}
	b.WriteString(itoa(fin) + " runs finished")
	if l := Left(); l > 0 {
		b.WriteString(", " + itoa(l) + " generations queued (call Play)")
	}
	b.WriteString(".\n\n| | Entry | Ends | Share at gen " + itoa(Gens) + " | Peak (gen) | Extinct at gen | Tit for Tat ends |\n|---|---|---|---|---|---|---|\n")
	for p, r := range board() {
		ext := "-"
		if r.below[Legends] >= 0 {
			ext = itoa(r.below[Legends])
		}
		b.WriteString("| " + itoa(p+1) + " | [" + r.Name + "](" + entryURL(r) + ")" + label(r) + " | " + itoa(r.rank(Legends)) + " of " + itoa(Size) + " | " +
			replicator.Percent(r.shares[Legends], 2) + " | " + replicator.Percent(r.peak[Legends], 2) + " (" + itoa(r.peakGen[Legends]) + ") | " + ext + " | " +
			replicator.Percent(r.shares[TFT], 2) + " (" + ord(r.rank(TFT)) + ") |\n")
	}
	b.WriteString("\nThe charts record every " + itoa(Every) + "th generation, in 1/65535 of the population; the state keeps exact shares in 1/2^40.\n")
	return b.String()
}

// board is the finished runs, best first (as BoardJSON).
func board() []*run {
	var fin []*run
	for _, r := range runs {
		if r.gen == Gens {
			fin = append(fin, r)
		}
	}
	for i := 1; i < len(fin); i++ {
		for j := i; j > 0 && beats(fin[j], fin[j-1]); j-- {
			fin[j], fin[j-1] = fin[j-1], fin[j]
		}
	}
	return fin
}

func beats(a, b *run) bool {
	if a.shares[Legends] != b.shares[Legends] {
		return a.shares[Legends] > b.shares[Legends]
	}
	ea, eb := a.below[Legends], b.below[Legends]
	if ea != eb {
		return ea < 0 || (eb >= 0 && ea > eb)
	}
	return a.L < b.L
}

func renderEntry(id string) string {
	i, ok := index[id]
	if !ok {
		return "# No run yet\n\nNo run for " + q(id) + " yet: it is queued once the entry has played all its league matches, and runs when someone calls Play. [Back](" + realmPath + ")\n"
	}
	r := runs[i]
	var b strings.Builder
	b.WriteString("# " + r.Name + label(r) + " in 1980\n\n")
	b.WriteString("[" + r.ID + "](/" + strings.TrimPrefix(r.ID, "gno.land/") + ") against the " + itoa(Legends) + " programs of 1980, all starting at 1/" + itoa(Size) + ". [All entries](" + realmPath + ")\n\n")
	if r.gen < Gens {
		b.WriteString("Generation " + itoa(r.gen) + " of " + itoa(Gens) + " so far (call Play to run the rest).\n\n")
	}
	b.WriteString("**" + headline(r) + "**\n\n")
	b.WriteString(svgImage(r.Name+" and the 15 programs of 1980: shares over the generations", runSVG(r)) + "\n\n")
	b.WriteString("| Place | Program | Share at gen " + itoa(r.gen) + " | Peak (gen) | Extinct at gen |\n|---|---|---|---|---|\n")
	for p, k := range r.order() {
		name := r.Name
		if k < Legends {
			name = ecoleague.Get(k).Name
		}
		if k == Legends {
			name = "**" + name + "**"
		}
		ext := "-"
		if r.below[k] >= 0 {
			ext = itoa(r.below[k])
		}
		b.WriteString("| " + itoa(p+1) + " | " + name + " | " + replicator.Percent(r.shares[k], 2) + " | " + replicator.Percent(r.peak[k], 2) + " (" + itoa(r.peakGen[k]) + ") | " + ext + " |\n")
	}
	if runtime.ChainID() == "onyx-1" {
		b.WriteString("\nShare this page: https://onyx.testnets.gno.land" + entryURL(r) + "\n")
	}
	return b.String()
}

// headline is the run's result in one sentence.
func headline(r *run) string {
	s := r.Name + " ends " + ord(r.rank(Legends)) + " of " + itoa(Size) + " with " + replicator.Percent(r.shares[Legends], 2)
	if r.below[Legends] >= 0 {
		s += ", extinct at generation " + itoa(r.below[Legends])
		if r.peakGen[Legends] > 0 {
			s += " after a peak of " + replicator.Percent(r.peak[Legends], 2) + " at generation " + itoa(r.peakGen[Legends])
		}
	} else if r.peak[Legends] > r.shares[Legends] && r.peakGen[Legends] > 0 {
		s += " (peak " + replicator.Percent(r.peak[Legends], 2) + " at generation " + itoa(r.peakGen[Legends]) + ")"
	}
	return s + "; Tit for Tat ends " + ord(r.rank(TFT)) + " with " + replicator.Percent(r.shares[TFT], 2) + "."
}

func ord(n int) string {
	s := itoa(n)
	if n%100 >= 11 && n%100 <= 13 {
		return s + "th"
	}
	switch n % 10 {
	case 1:
		return s + "st"
	case 2:
		return s + "nd"
	case 3:
		return s + "rd"
	}
	return s + "th"
}

func entryURL(r *run) string { return realmPath + ":entry/" + r.ID }

func label(r *run) string {
	if ours(r) {
		return " (entered by this realm's builder)"
	}
	return ""
}

func svgImage(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

const (
	cw, ch = 600, 280 // plot area
	ml, mt = 44, 14   // margins left, top
	mr     = 16       // right margin
)

// runSVG draws the 16 programs' shares over the run: the entry thick and red,
// Tit for Tat blue, the other 14 grey; the entry's peak and extinction marked.
func runSVG(r *run) string {
	var top uint64 = 1
	for _, c := range r.hist {
		for k := 0; k < Size; k++ {
			if v := uint64(c[2*k])<<8 | uint64(c[2*k+1]); v > top {
				top = v
			}
		}
	}
	W, H := ml+cw+mr, mt+ch+40
	num := nums(W + H)
	n := len(r.hist)
	g1 := (n - 1) * Every
	if g1 < 1 {
		g1 = 1
	}
	xs := make([]string, n)
	for i := range xs {
		xs[i] = num[ml+i*Every*cw/g1]
	}
	var b strings.Builder
	b.WriteString("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"" + itoa(W) + "\" height=\"" + itoa(H) + "\" viewBox=\"0 0 " + itoa(W) + " " + itoa(H) + "\" font-family=\"sans-serif\" font-size=\"12\">")
	b.WriteString("<rect width=\"100%\" height=\"100%\" fill=\"#fff\"/>")
	line := func(k int, color, width string) {
		b.WriteString("<polyline fill=\"none\" stroke=\"" + color + "\" stroke-width=\"" + width + "\" points=\"")
		for i, c := range r.hist {
			v := uint64(c[2*k])<<8 | uint64(c[2*k+1])
			b.WriteString(xs[i] + "," + num[mt+ch-int(v*ch/top)] + " ")
		}
		b.WriteString("\"/>")
	}
	for k := 1; k < Legends; k++ {
		line(k, "#c8c8c8", "1")
	}
	line(TFT, "#4e79a7", "2")
	line(Legends, "#e15759", "3")
	if pg := r.peakGen[Legends]; pg > 0 && pg <= g1 {
		x := ml + pg*cw/g1
		y := mt + ch - int(q16(r.peak[Legends])*ch/top)
		b.WriteString("<circle cx=\"" + itoa(x) + "\" cy=\"" + itoa(y) + "\" r=\"4\" fill=\"#e15759\"/>")
	}
	if e := r.below[Legends]; e >= 0 && e <= g1 {
		x := ml + e*cw/g1
		b.WriteString("<line x1=\"" + itoa(x) + "\" y1=\"" + itoa(mt) + "\" x2=\"" + itoa(x) + "\" y2=\"" + itoa(mt+ch) + "\" stroke=\"#e15759\" stroke-dasharray=\"4 3\"/>")
	}
	b.WriteString("<g stroke=\"#333\"><line x1=\"" + itoa(ml) + "\" y1=\"" + itoa(mt+ch) + "\" x2=\"" + itoa(ml+cw) + "\" y2=\"" + itoa(mt+ch) + "\"/>")
	b.WriteString("<line x1=\"" + itoa(ml) + "\" y1=\"" + itoa(mt) + "\" x2=\"" + itoa(ml) + "\" y2=\"" + itoa(mt+ch) + "\"/></g>")
	b.WriteString("<text x=\"" + itoa(ml-4) + "\" y=\"" + itoa(mt+8) + "\" text-anchor=\"end\">" + replicator.Percent(top*(replicator.One/65535), 1) + "</text>")
	b.WriteString("<text x=\"" + itoa(ml-4) + "\" y=\"" + itoa(mt+ch) + "\" text-anchor=\"end\">0</text>")
	b.WriteString("<text x=\"" + itoa(ml) + "\" y=\"" + itoa(mt+ch+15) + "\">gen 0</text>")
	b.WriteString("<text x=\"" + itoa(ml+cw) + "\" y=\"" + itoa(mt+ch+15) + "\" text-anchor=\"end\">gen " + itoa(g1) + "</text>")
	ly := itoa(mt + ch + 34)
	b.WriteString("<rect x=\"" + itoa(ml) + "\" y=\"" + itoa(mt+ch+25) + "\" width=\"14\" height=\"4\" fill=\"#e15759\"/><text x=\"" + itoa(ml+18) + "\" y=\"" + ly + "\">" + xml(short(r.Name)) + "</text>")
	b.WriteString("<rect x=\"" + itoa(ml+230) + "\" y=\"" + itoa(mt+ch+25) + "\" width=\"14\" height=\"4\" fill=\"#4e79a7\"/><text x=\"" + itoa(ml+248) + "\" y=\"" + ly + "\">Tit for Tat</text>")
	b.WriteString("<rect x=\"" + itoa(ml+360) + "\" y=\"" + itoa(mt+ch+25) + "\" width=\"14\" height=\"4\" fill=\"#c8c8c8\"/><text x=\"" + itoa(ml+378) + "\" y=\"" + ly + "\">the other 14 of 1980</text>")
	b.WriteString("</svg>")
	return b.String()
}

// nums is a table of decimal strings 0..max: cheaper in gas than formatting each coordinate.
func nums(max int) []string {
	t := make([]string, max+1)
	for i := range t {
		t[i] = itoa(i)
	}
	return t
}

func short(s string) string {
	r := []rune(s)
	if len(r) > 28 {
		return string(r[:27]) + "."
	}
	return s
}

func xml(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	return strings.ReplaceAll(s, "\"", "&quot;")
}
