// Package rps runs two tiny populations under the discrete replicator rule
// of gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator, the package the ecology realm uses:
//
//   - Rock, paper, scissors with weak selection (a tie pays 1, a win 1.1,
//     a loss 0.9). The mixed point (1/3, 1/3, 1/3) is a fixed point, but the
//     discrete rule spirals away from it: the population cycles rock, paper,
//     scissors with a growing swing until one strategy is almost alone.
//   - Hawk and dove with V = 2 and C = 3, shifted by 2 so no payoff is
//     negative (hawk vs hawk 1.5, hawk vs dove 4, dove vs hawk 2, dove vs dove
//     3). The share of hawks settles at V/C = 2/3.
//
// Anyone may call Advance to run more generations. The realm has no admin.
package rps

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator"
)

const (
	// MaxGens is the most generations either game keeps; Advance stops there.
	MaxGens = 5000
	// PerCall is the most generations one Advance runs.
	PerCall = 1000
)

var (
	rpsPay = [][]uint64{
		{replicator.PayOne, replicator.PayOne * 9 / 10, replicator.PayOne * 11 / 10},
		{replicator.PayOne * 11 / 10, replicator.PayOne, replicator.PayOne * 9 / 10},
		{replicator.PayOne * 9 / 10, replicator.PayOne * 11 / 10, replicator.PayOne},
	}
	hdPay = [][]uint64{
		{replicator.PayOne * 3 / 2, replicator.PayOne * 4},
		{replicator.PayOne * 2, replicator.PayOne * 3},
	}
	rps    []uint64 // rock, paper, scissors
	hd     []uint64 // hawk, dove
	gens   int
	rpsLog string // every generation: 3 shares in 1/65535, 2 bytes each
	hdLog  string // every generation: the hawks' share in 1/65535
)

func init() {
	rps = []uint64{replicator.One * 2 / 5, replicator.One * 7 / 20, 0}
	rps[2] = replicator.One - rps[0] - rps[1]
	hd = []uint64{replicator.One / 10, replicator.One - replicator.One/10}
	replicator.Check(rps, rpsPay)
	replicator.Check(hd, hdPay)
	rpsLog, hdLog = rec(rps), rec(hd[:1])
	// no generations here: on onyx-1 init runs in the package approver's enable
	// transaction, so the first generations come from Advance
}

// Advance runs both games n more generations (at most PerCall, and no
// further than MaxGens) and returns the generation they reached.
func Advance(cur realm, n int) int {
	run(n)
	return gens
}

func run(n int) {
	if n > PerCall {
		n = PerCall
	}
	if gens+n > MaxGens {
		n = MaxGens - gens
	}
	var a, b strings.Builder
	for k := 0; k < n; k++ {
		replicator.Step(rps, rpsPay)
		replicator.Step(hd, hdPay)
		a.WriteString(rec(rps))
		b.WriteString(rec(hd[:1]))
	}
	gens += n
	rpsLog += a.String()
	hdLog += b.String()
}

func rec(s []uint64) string {
	b := make([]byte, 0, 2*len(s))
	for _, x := range s {
		v := (x*65535 + replicator.One/2) >> 40
		b = append(b, byte(v>>8), byte(v))
	}
	return string(b)
}

func at(log string, width, g, k int) int {
	i := 2 * (g*width + k)
	return int(log[i])<<8 | int(log[i+1])
}

// Shares returns the current shares, as decimal fractions: rock, paper,
// scissors, hawk, dove.
func Shares() string {
	out := []string{}
	for _, x := range rps {
		out = append(out, replicator.Fixed(x, 6))
	}
	for _, x := range hd {
		out = append(out, replicator.Fixed(x, 6))
	}
	return strings.Join(out, ",")
}

// Gens returns how many generations both games have run.
func Gens() int { return gens }

// Render draws both games.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Replicator demos\n\n")
	b.WriteString("Two small populations under the same integer replicator rule as the [ecology](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/v1), from [the replicator package](/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator), " + strconv.Itoa(gens) + " generations so far (call Advance for more).\n\n")
	b.WriteString("## Rock, paper, scissors\n\nStart: rock 40%, paper 35%, scissors 25%. Weak selection: a tie pays 1, a win 1.1, a loss 0.9. The orbit spirals outward from the centre of the triangle.\n\n")
	b.WriteString(img("rock paper scissors orbit", triangle()) + "\n\n")
	b.WriteString("Now: rock " + replicator.Percent(rps[0], 2) + ", paper " + replicator.Percent(rps[1], 2) + ", scissors " + replicator.Percent(rps[2], 2) + ".\n\n")
	b.WriteString("## Hawk and dove\n\nV = 2, C = 3. Start: 10% hawks. The hawks' share settles at V/C = 2/3 (dashed line).\n\n")
	b.WriteString(img("hawk share over generations", hawks()) + "\n\n")
	b.WriteString("Now: hawks " + replicator.Percent(hd[0], 3) + ".\n")
	return b.String()
}

func img(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

// step returns the stride that keeps a chart within 400 points.
func step() int {
	s := (gens + 1 + 399) / 400
	if s < 1 {
		s = 1
	}
	return s
}

func triangle() string {
	// corners: rock at the top, paper bottom left, scissors bottom right
	const W, H = 360, 320
	px := func(r, p, s int) (int, int) {
		x := (180*65535 + (20-180)*p + (340-180)*s) / 65535
		y := (20*r + 300*p + 300*s) / 65535
		return x, y
	}
	var b strings.Builder
	b.WriteString("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"" + strconv.Itoa(W) + "\" height=\"" + strconv.Itoa(H+20) + "\" font-family=\"sans-serif\" font-size=\"12\"><rect width=\"100%\" height=\"100%\" fill=\"#fff\"/>")
	b.WriteString("<polygon points=\"180,20 20,300 340,300\" fill=\"none\" stroke=\"#999\"/>")
	b.WriteString("<text x=\"180\" y=\"14\" text-anchor=\"middle\">rock</text><text x=\"20\" y=\"316\">paper</text><text x=\"340\" y=\"316\" text-anchor=\"end\">scissors</text>")
	b.WriteString("<polyline fill=\"none\" stroke=\"#4e79a7\" stroke-width=\"1.5\" points=\"")
	st := step()
	for g := 0; g <= gens; g += st {
		x, y := px(at(rpsLog, 3, g, 0), at(rpsLog, 3, g, 1), at(rpsLog, 3, g, 2))
		b.WriteString(strconv.Itoa(x) + "," + strconv.Itoa(y) + " ")
	}
	x, y := px(at(rpsLog, 3, gens, 0), at(rpsLog, 3, gens, 1), at(rpsLog, 3, gens, 2))
	b.WriteString(strconv.Itoa(x) + "," + strconv.Itoa(y) + "\"/>")
	b.WriteString("<circle cx=\"" + strconv.Itoa(x) + "\" cy=\"" + strconv.Itoa(y) + "\" r=\"4\" fill=\"#e15759\"/>")
	return b.String() + "</svg>"
}

func hawks() string {
	const W, H, L, T = 640, 200, 40, 10
	var b strings.Builder
	b.WriteString("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"" + strconv.Itoa(W+20) + "\" height=\"" + strconv.Itoa(H+40) + "\" font-family=\"sans-serif\" font-size=\"11\"><rect width=\"100%\" height=\"100%\" fill=\"#fff\"/>")
	y := func(v int) int { return T + H - v*H/65535 }
	b.WriteString("<line x1=\"" + strconv.Itoa(L) + "\" x2=\"" + strconv.Itoa(L+W-40) + "\" y1=\"" + strconv.Itoa(y(43690)) + "\" y2=\"" + strconv.Itoa(y(43690)) + "\" stroke=\"#999\" stroke-dasharray=\"4 3\"/>")
	b.WriteString("<text x=\"4\" y=\"" + strconv.Itoa(T+8) + "\">100%</text><text x=\"4\" y=\"" + strconv.Itoa(T+H) + "\">0</text><text x=\"" + strconv.Itoa(L) + "\" y=\"" + strconv.Itoa(T+H+16) + "\">gen 0</text><text x=\"" + strconv.Itoa(L+W-40) + "\" y=\"" + strconv.Itoa(T+H+16) + "\" text-anchor=\"end\">gen " + strconv.Itoa(gens) + "</text>")
	b.WriteString("<polyline fill=\"none\" stroke=\"#e15759\" stroke-width=\"2\" points=\"")
	st := step()
	for g := 0; g <= gens; g += st {
		b.WriteString(strconv.Itoa(L+g*(W-40)/maxInt(gens, 1)) + "," + strconv.Itoa(y(at(hdLog, 1, g, 0))) + " ")
	}
	b.WriteString("\"/>")
	return b.String() + "</svg>"
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}
