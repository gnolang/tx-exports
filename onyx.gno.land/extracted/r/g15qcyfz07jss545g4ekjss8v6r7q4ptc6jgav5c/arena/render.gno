package arena

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// ---------------------------------------------------------------- JSON API

// BoardJSON returns the board: the legends (1980 paper place and score, chain
// place and average) and the challengers ranked by the place they would have
// taken in 1980.
func BoardJSON() string {
	var sb strings.Builder
	sb.WriteString("{\"arena\":" + jstr(ArenaPath) + ",\"turns\":" + strconv.Itoa(Turns) + ",\"reps\":" + strconv.Itoa(Reps))
	sb.WriteString(",\"classic\":" + classicJSON())
	sb.WriteString(",\"legends\":[")
	ready := cl != nil && cl.done
	chainPlace := make([]int, NumLegends)
	if ready {
		for p, i := range cl.order {
			chainPlace[i] = p + 1
		}
	}
	var tot []int64
	if ready {
		tot = classicTotals(cl)
	}
	for k := 0; k < NumLegends; k++ {
		if k > 0 {
			sb.WriteString(",")
		}
		e := find(legends[k])
		sb.WriteString("{\"paperPlace\":" + strconv.Itoa(k+1) + ",\"paperName\":" + jstr(paperNames[k]) + ",\"paperScore\":" + fmtTenths(paperScores[k]))
		sb.WriteString(",\"path\":" + jstr(legends[k]))
		if e != nil {
			sb.WriteString(",\"name\":" + jstr(e.Name) + ",\"author\":" + jstr(e.Author) + ",\"height\":" + strconv.FormatInt(e.Height, 10))
		} else {
			sb.WriteString(",\"name\":null,\"author\":null,\"height\":null")
		}
		if ready {
			sb.WriteString(",\"chainPlace\":" + strconv.Itoa(chainPlace[k]) + ",\"avg\":" + fmtAvg(tot[k], NumLegends*cl.reps))
		} else {
			sb.WriteString(",\"chainPlace\":null,\"avg\":null")
		}
		sb.WriteString("}")
	}
	sb.WriteString("],\"challengers\":[")
	for n, e := range rankedChallengers() {
		if n > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(challengerJSON(e))
	}
	sb.WriteString("]}")
	return sb.String()
}

func classicJSON() string {
	if cl == nil {
		return "null"
	}
	per := NumLegends * (NumLegends + 1) / 2
	s := "{\"seed\":" + strconv.FormatUint(cl.seed, 10) + ",\"turns\":" + strconv.Itoa(cl.turns) + ",\"reps\":" + strconv.Itoa(cl.reps) +
		",\"played\":" + strconv.Itoa(cl.next) + ",\"total\":" + strconv.Itoa(per*cl.reps) + ",\"done\":" + strconv.FormatBool(cl.done) +
		",\"startHeight\":" + strconv.FormatInt(cl.startHeight, 10)
	if cl.done {
		s += ",\"doneHeight\":" + strconv.FormatInt(cl.doneHeight, 10)
	}
	return s + "}"
}

func challengerJSON(e *Entrant) string {
	s := "{\"name\":" + jstr(e.Name) + ",\"path\":" + jstr(e.Path) + ",\"author\":" + jstr(e.Author) + ",\"height\":" + strconv.FormatInt(e.Height, 10)
	if e.res == nil {
		return s + ",\"challenged\":false,\"place\":null,\"avg\":null}"
	}
	s += ",\"challenged\":true,\"challengeHeight\":" + strconv.FormatInt(e.res.height, 10)
	if classicReady() {
		p, _ := place(e.res)
		s += ",\"place\":" + strconv.Itoa(p)
	} else {
		s += ",\"place\":null"
	}
	return s + ",\"avg\":" + fmtAvg(sum(e.res.row), (NumLegends+1)*Reps) + "}"
}

// rankedChallengers returns the non-legend entrants: challenged ones by total
// points (so by place) then height, then the ones not yet challenged.
func rankedChallengers() []*Entrant {
	var done, wait []*Entrant
	for _, e := range entrants {
		if e.Legend != 0 {
			continue
		}
		if e.res != nil {
			done = append(done, e)
		} else {
			wait = append(wait, e)
		}
	}
	for a := 1; a < len(done); a++ {
		for b := a; b > 0 && better(done[b], done[b-1]); b-- {
			done[b], done[b-1] = done[b-1], done[b]
		}
	}
	return append(done, wait...)
}

func better(x, y *Entrant) bool {
	sx, sy := sum(x.res.row), sum(y.res.row)
	if sx != sy {
		return sx > sy
	}
	return x.res.height < y.res.height
}

// EntrantJSON returns one entrant: for a challenger, its average against each
// legend and itself both ways and the 200 moves of repetition 1 against each
// as C/D strings; for a legend, its row and column of the classic.
func EntrantJSON(path string) string {
	e := find(path)
	if e == nil {
		return "null"
	}
	var sb strings.Builder
	sb.WriteString("{\"name\":" + jstr(e.Name) + ",\"path\":" + jstr(e.Path) + ",\"author\":" + jstr(e.Author) + ",\"height\":" + strconv.FormatInt(e.Height, 10) + ",\"legend\":" + strconv.Itoa(e.Legend))
	if e.Legend != 0 {
		k := e.Legend - 1
		sb.WriteString(",\"paperName\":" + jstr(paperNames[k]) + ",\"paperScore\":" + fmtTenths(paperScores[k]))
		if cl == nil || !cl.done {
			sb.WriteString(",\"opponents\":null}")
			return sb.String()
		}
		tot := classicTotals(cl)
		for p, i := range cl.order {
			if i == k {
				sb.WriteString(",\"chainPlace\":" + strconv.Itoa(p+1))
			}
		}
		sb.WriteString(",\"avg\":" + fmtAvg(tot[k], NumLegends*cl.reps) + ",\"opponents\":[")
		ls := legendEntrants()
		for j := 0; j < NumLegends; j++ {
			if j > 0 {
				sb.WriteString(",")
			}
			sb.WriteString("{\"name\":" + jstr(ls[j].Name) + ",\"path\":" + jstr(ls[j].Path) + ",\"paperPlace\":" + strconv.Itoa(j+1) +
				",\"mine\":" + fmtAvg(cl.pay[k][j], cl.reps) + ",\"theirs\":" + fmtAvg(cl.pay[j][k], cl.reps) + "}")
		}
		sb.WriteString("]}")
		return sb.String()
	}
	if e.res == nil {
		sb.WriteString(",\"challenged\":false}")
		return sb.String()
	}
	r := e.res
	sb.WriteString(",\"challenged\":true,\"challengeHeight\":" + strconv.FormatInt(r.height, 10) + ",\"seed\":\"" + strconv.FormatUint(ChallengeSeed(e.Path), 10) + "\"")
	if classicReady() {
		p, _ := place(r)
		sb.WriteString(",\"place\":" + strconv.Itoa(p))
	} else {
		sb.WriteString(",\"place\":null")
	}
	sb.WriteString(",\"avg\":" + fmtAvg(sum(r.row), (NumLegends+1)*Reps) + ",\"fingerprint\":\"" + fingerprint(r) + "\",\"opponents\":[")
	ls := legendEntrants()
	nb := (Turns + 7) / 8
	for k := 0; k <= NumLegends; k++ {
		if k > 0 {
			sb.WriteString(",")
		}
		off := k * 2 * nb
		if k < NumLegends {
			sb.WriteString("{\"name\":" + jstr(ls[k].Name) + ",\"path\":" + jstr(ls[k].Path) + ",\"paperPlace\":" + strconv.Itoa(k+1) +
				",\"mine\":" + fmtAvg(r.row[k], Reps) + ",\"theirs\":" + fmtAvg(r.col[k], Reps))
		} else {
			sb.WriteString("{\"name\":" + jstr(e.Name) + ",\"path\":" + jstr(e.Path) + ",\"self\":true,\"mine\":" + fmtAvg(r.row[k], Reps) + ",\"theirs\":" + fmtAvg(r.row[k], Reps))
		}
		sb.WriteString(",\"moves\":\"" + moveString(r.moves, off+nb, Turns) + "\",\"theirMoves\":\"" + moveString(r.moves, off, Turns) + "\"}")
	}
	sb.WriteString("]}")
	return sb.String()
}

// MatrixJSON returns the classic's 15x15 matrix: avg[i][j] is the average
// points per match legend i (paper order) earned against legend j.
func MatrixJSON() string {
	var sb strings.Builder
	sb.WriteString("{\"classic\":" + classicJSON() + ",\"names\":[")
	for k := 0; k < NumLegends; k++ {
		if k > 0 {
			sb.WriteString(",")
		}
		if e := find(legends[k]); e != nil {
			sb.WriteString(jstr(e.Name))
		} else {
			sb.WriteString(jstr(paperNames[k]))
		}
	}
	sb.WriteString("],\"paths\":[")
	for k := 0; k < NumLegends; k++ {
		if k > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(jstr(legends[k]))
	}
	sb.WriteString("],\"avg\":")
	if cl == nil || cl.reps == 0 {
		sb.WriteString("null}")
		return sb.String()
	}
	sb.WriteString("[")
	for i := 0; i < NumLegends; i++ {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("[")
		for j := 0; j < NumLegends; j++ {
			if j > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(fmtAvg(cl.pay[i][j], cl.reps))
		}
		sb.WriteString("]")
	}
	sb.WriteString("]}")
	return sb.String()
}

func jstr(s string) string {
	var sb strings.Builder
	sb.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"':
			sb.WriteString("\\\"")
		case c == '\\':
			sb.WriteString("\\\\")
		case c < 0x20:
			sb.WriteString("\\u00")
			sb.WriteByte("0123456789abcdef"[c>>4])
			sb.WriteByte("0123456789abcdef"[c&15])
		default:
			sb.WriteByte(c)
		}
	}
	sb.WriteByte('"')
	return sb.String()
}

// ---------------------------------------------------------------- markdown

// Render serves gnoweb: "" is the board, ":e/<path>" an entrant's page,
// ":matrix" the classic matrix as a table.
func Render(path string) string {
	switch {
	case path == "":
		return renderBoard()
	case path == "matrix":
		return renderMatrix()
	case strings.HasPrefix(path, "e/"):
		return renderEntrant(strings.TrimPrefix(path, "e/"))
	}
	return "# Not found\n\n[Back to the board](" + webPath(ArenaPath) + ")\n"
}

func renderBoard() string {
	var sb strings.Builder
	sb.WriteString("# Arena of Realms: Axelrod 1980, replayed by realms\n\n")
	sb.WriteString("In 1980 Robert Axelrod ran a computer tournament of the iterated Prisoner's Dilemma: 15 strategies, every pair playing 200 moves, five times over. ")
	sb.WriteString("Here each of the 15 is its own realm under its own address, the arena plays them through one Gno interface, and anyone can deploy a 16th and see where it would have placed.\n\n")
	if cl == nil {
		sb.WriteString("**Classic tournament:** not started.\n\n")
	} else {
		per := NumLegends * (NumLegends + 1) / 2
		sb.WriteString("**Classic tournament:** " + strconv.Itoa(cl.next) + " of " + strconv.Itoa(per*cl.reps) + " matches played on chain (" + strconv.Itoa(cl.turns) + " moves, " + strconv.Itoa(cl.reps) + " repetitions, seed " + strconv.FormatUint(cl.seed, 10) + ")")
		if cl.done {
			sb.WriteString(", finished at block " + strconv.FormatInt(cl.doneHeight, 10))
		}
		sb.WriteString(".\n\n")
	}
	sb.WriteString("## The 1980 table, replayed on chain\n\n")
	sb.WriteString("| Paper place | Strategy | Paper score | Chain place | Chain average |\n|---:|---|---:|---:|---:|\n")
	ready := cl != nil && cl.done
	chainPlace := make([]int, NumLegends)
	var tot []int64
	if ready {
		for p, i := range cl.order {
			chainPlace[i] = p + 1
		}
		tot = classicTotals(cl)
	}
	for k := 0; k < NumLegends; k++ {
		name := paperNames[k]
		cell := md(name)
		if e := find(legends[k]); e != nil {
			cell = "[" + md(e.Name) + "](" + webPath(e.Path) + "$source)"
		}
		cp, avg := "-", "-"
		if ready {
			cp = strconv.Itoa(chainPlace[k])
			avg = fmtAvg(tot[k], NumLegends*cl.reps)
		}
		sb.WriteString("| " + strconv.Itoa(k+1) + " | " + cell + " | " + fmtTenths(paperScores[k]) + " | " + cp + " | " + avg + " |\n")
	}
	sb.WriteString("\nPaper scores are from Axelrod (1980), Table 2. The chain replays the strategies as ported in the Axelrod Python library, whose own reproduction does not put Tit for Tat first either.\n\n")
	if ready && cl.reps > 0 {
		ls := legendEntrants()
		names := make([]string, NumLegends)
		for p, i := range cl.order {
			names[p] = strconv.Itoa(p+1) + ". " + ls[i].Name
		}
		pay := func(a, b int) int64 { return cl.pay[cl.order[a]][cl.order[b]] }
		sb.WriteString("### Who exploited whom\n\n")
		sb.WriteString("![Heat map of the classic tournament: rows and columns in chain order; each cell is the row's average points per match against the column, colored by the row's margin over the column](" + heatURI(names, pay, cl.reps) + ")\n\n")
		sb.WriteString("Red: the row outscored the column; blue: the column outscored the row; gray: even. [The same numbers as a table](" + webPath(ArenaPath) + ":matrix).\n\n")
	}
	sb.WriteString("## Challengers: where they would have placed in 1980\n\n")
	cs := rankedChallengers()
	if len(cs) == 0 {
		sb.WriteString("No challengers yet.\n\n")
	} else {
		sb.WriteString("| Place as 16th | Strategy | Author | Average | Entered at block | |\n|---:|---|---|---:|---:|---|\n")
		for _, e := range cs {
			p, avg := "not challenged", "-"
			if e.res != nil {
				avg = fmtAvg(sum(e.res.row), (NumLegends+1)*Reps)
				if classicReady() {
					pl, _ := place(e.res)
					p = strconv.Itoa(pl)
				} else {
					p = "pending"
				}
			}
			sb.WriteString("| " + p + " | [" + md(e.Name) + "](" + webPath(e.Path) + "$source) | " + md(short(e.Author)) + " | " + avg + " | " + strconv.FormatInt(e.Height, 10) + " | [details](" + webPath(ArenaPath) + ":e/" + e.Path + ") |\n")
		}
		sb.WriteString("\n")
	}
	sb.WriteString("## Enter your own\n\n")
	sb.WriteString("Deploy a realm under your address that implements `pd.Strategy` (or wraps one function with `pd.Simple`) and has `func Enter(cur realm) int { return arena.Enter(cross(cur), ...) }`. ")
	sb.WriteString("Call its `Enter`, then `Challenge(\"<your path>\")` here. A Challenge plays 80 matches (about 0.86B gas for Tit for Tat, 2.2B for a strategy that draws a random number every move); `Simulate(\"<path>\")` re-checks any result for free with vm/qeval.\n")
	return sb.String()
}

func renderMatrix() string {
	if cl == nil || !cl.done || cl.reps == 0 {
		return "# Classic matrix\n\nThe classic tournament has not finished.\n"
	}
	ls := legendEntrants()
	var sb strings.Builder
	sb.WriteString("# Classic matrix\n\nAverage points per match of the row against the column, rows and columns in chain order.\n\n| | ")
	for p := range cl.order {
		sb.WriteString(strconv.Itoa(p+1) + " | ")
	}
	sb.WriteString("\n|---|")
	for range cl.order {
		sb.WriteString("---:|")
	}
	sb.WriteString("\n")
	for p, i := range cl.order {
		sb.WriteString("| " + strconv.Itoa(p+1) + ". " + md(ls[i].Name) + " | ")
		for _, j := range cl.order {
			sb.WriteString(fmtAvg(cl.pay[i][j], cl.reps) + " | ")
		}
		sb.WriteString("\n")
	}
	sb.WriteString("\n[Back to the board](" + webPath(ArenaPath) + ")\n")
	return sb.String()
}

func renderEntrant(path string) string {
	e := find(path)
	if e == nil {
		return "# Not entered\n\n" + md(path) + " has not entered the arena.\n\n[Back to the board](" + webPath(ArenaPath) + ")\n"
	}
	var sb strings.Builder
	sb.WriteString("# " + md(e.Name) + "\n\n")
	sb.WriteString("Realm [" + md(e.Path) + "](" + webPath(e.Path) + "$source), by " + md(e.Author) + ", entered at block " + strconv.FormatInt(e.Height, 10) + ".\n\n")
	if e.Legend != 0 {
		k := e.Legend - 1
		sb.WriteString("A legend: place " + strconv.Itoa(e.Legend) + " in the 1980 paper (" + md(paperNames[k]) + ", " + fmtTenths(paperScores[k]) + " per match).\n\n")
		sb.WriteString("[Back to the board](" + webPath(ArenaPath) + ")\n")
		return sb.String()
	}
	if e.res == nil {
		sb.WriteString("Not challenged yet: call `Challenge(\"" + e.Path + "\")`.\n\n[Back to the board](" + webPath(ArenaPath) + ")\n")
		return sb.String()
	}
	r := e.res
	sb.WriteString("**" + md(summary(e, r)) + "**\n\nChallenged at block " + strconv.FormatInt(r.height, 10) + ", seed " + strconv.FormatUint(ChallengeSeed(e.Path), 10) + " (FNV-1a of the path).\n\n")
	ls := legendEntrants()
	if classicReady() {
		_, tot := place(r)
		// 16x16 heat map: legends in chain order, then the challenger
		idx := append(append([]int{}, cl.order...), NumLegends)
		names := make([]string, 0, NumLegends+1)
		for p, i := range cl.order {
			names = append(names, strconv.Itoa(p+1)+". "+ls[i].Name)
		}
		names = append(names, "You: "+e.Name)
		pay := func(a, b int) int64 {
			i, j := idx[a], idx[b]
			switch {
			case i < NumLegends && j < NumLegends:
				return cl.pay[i][j]
			case i == NumLegends && j == NumLegends:
				return r.row[NumLegends]
			case i == NumLegends:
				return r.row[j]
			}
			return r.col[i]
		}
		sb.WriteString("![Heat map: the 15 legends in chain order and this challenger; each cell is the row's average points per match against the column, colored by the row's margin](" + heatURI(names, pay, Reps) + ")\n\n")
		_ = tot
	}
	sb.WriteString("| Opponent | Paper place | You per match | It per match |\n|---|---:|---:|---:|\n")
	for k := 0; k < NumLegends; k++ {
		sb.WriteString("| [" + md(ls[k].Name) + "](" + webPath(ls[k].Path) + "$source) | " + strconv.Itoa(k+1) + " | " + fmtAvg(r.row[k], Reps) + " | " + fmtAvg(r.col[k], Reps) + " |\n")
	}
	sb.WriteString("| Itself | | " + fmtAvg(r.row[NumLegends], Reps) + " | |\n\n")
	sb.WriteString("### Repetition 1, move by move\n\nFor each opponent, the first line is you, the second is it.\n\n```\n")
	nb := (Turns + 7) / 8
	for k := 0; k <= NumLegends; k++ {
		off := k * 2 * nb
		label := "itself"
		if k < NumLegends {
			label = ls[k].Name
		}
		sb.WriteString(label + "\n" + moveString(r.moves, off+nb, Turns) + "\n" + moveString(r.moves, off, Turns) + "\n")
	}
	sb.WriteString("```\n\n[Back to the board](" + webPath(ArenaPath) + ")\n")
	return sb.String()
}

// heatURI draws an n x n heat map as an SVG data URI (gnoweb renders
// data:image/svg+xml images and rejects every other data: URI).
func heatURI(names []string, pay func(i, j int) int64, reps int) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(heatSVG(names, pay, reps)))
}

var (
	blues = [5]string{"#c4d1e2", "#99b2d4", "#6d94c7", "#4275b9", "#1757ac"}
	reds  = [5]string{"#e7c9c9", "#dfa2a3", "#d67c7c", "#ce5556", "#c62f30"}
)

func heatSVG(names []string, pay func(i, j int) int64, reps int) string {
	n := len(names)
	const cell, left, top = 30, 190, 34
	w := left + n*cell + 10
	h := top + n*cell + 58
	var sb strings.Builder
	sb.WriteString("<svg xmlns='http://www.w3.org/2000/svg' width='" + strconv.Itoa(w) + "' height='" + strconv.Itoa(h) + "' font-family='Helvetica,Arial,sans-serif' font-size='10'>")
	sb.WriteString("<rect width='100%' height='100%' fill='#ffffff'/>")
	for j := 0; j < n; j++ {
		x := left + j*cell + cell/2
		sb.WriteString("<text x='" + strconv.Itoa(x) + "' y='" + strconv.Itoa(top-8) + "' text-anchor='middle' fill='#555'>" + strconv.Itoa(j+1) + "</text>")
	}
	for i := 0; i < n; i++ {
		y := top + i*cell
		sb.WriteString("<text x='" + strconv.Itoa(left-6) + "' y='" + strconv.Itoa(y+cell/2+4) + "' text-anchor='end' fill='#222'>" + xml(names[i]) + "</text>")
		for j := 0; j < n; j++ {
			x := left + j*cell
			v := pay(i, j) / int64(reps)
			d := (pay(i, j) - pay(j, i)) / int64(reps)
			fill, ink := "#efefef", "#222"
			if i != j {
				s := step(d)
				if s > 0 {
					fill = reds[s-1]
				} else if s < 0 {
					fill = blues[-s-1]
				}
				if s >= 4 || s <= -4 {
					ink = "#ffffff"
				}
			}
			sb.WriteString("<rect x='" + strconv.Itoa(x+1) + "' y='" + strconv.Itoa(y+1) + "' width='" + strconv.Itoa(cell-2) + "' height='" + strconv.Itoa(cell-2) + "' rx='2' fill='" + fill + "'/>")
			sb.WriteString("<text x='" + strconv.Itoa(x+cell/2) + "' y='" + strconv.Itoa(y+cell/2+3) + "' text-anchor='middle' font-size='9' fill='" + ink + "'>" + strconv.FormatInt(v, 10) + "</text>")
		}
	}
	ly := top + n*cell + 18
	sb.WriteString("<text x='" + strconv.Itoa(left) + "' y='" + strconv.Itoa(ly) + "' fill='#444'>Cell: row's points per match against the column. Margin row minus column:</text>")
	lx := left
	labels := [11]string{"-250", "", "", "", "", "0", "", "", "", "", "+250"}
	for s := -5; s <= 5; s++ {
		fill := "#efefef"
		if s > 0 {
			fill = reds[s-1]
		} else if s < 0 {
			fill = blues[-s-1]
		}
		sb.WriteString("<rect x='" + strconv.Itoa(lx) + "' y='" + strconv.Itoa(ly+8) + "' width='22' height='10' fill='" + fill + "'/>")
		if labels[s+5] != "" {
			sb.WriteString("<text x='" + strconv.Itoa(lx+11) + "' y='" + strconv.Itoa(ly+30) + "' text-anchor='middle' fill='#555' font-size='9'>" + labels[s+5] + "</text>")
		}
		lx += 24
	}
	sb.WriteString("</svg>")
	return sb.String()
}

// step buckets a per-match margin into -5..5.
func step(d int64) int {
	a := d
	if a < 0 {
		a = -a
	}
	s := 0
	switch {
	case a < 5:
		s = 0
	case a < 50:
		s = 1
	case a < 100:
		s = 2
	case a < 175:
		s = 3
	case a < 250:
		s = 4
	default:
		s = 5
	}
	if d < 0 {
		return -s
	}
	return s
}

func webPath(pkg string) string { return strings.TrimPrefix(pkg, "gno.land") }

func short(addr string) string {
	if len(addr) > 16 {
		return addr[:10] + "..." + addr[len(addr)-4:]
	}
	return addr
}

// md escapes text for a markdown table cell or link label.
func md(s string) string {
	var sb strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '#', '|', '<', '>', '!', '~':
			sb.WriteRune('\\')
		}
		sb.WriteRune(r)
	}
	return sb.String()
}

func xml(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", "'", "&apos;", "\"", "&quot;")
	return r.Replace(s)
}
