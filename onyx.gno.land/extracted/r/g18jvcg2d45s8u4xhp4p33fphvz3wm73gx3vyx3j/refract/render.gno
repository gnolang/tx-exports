package refract

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g18jvcg2d45s8u4xhp4p33fphvz3wm73gx3vyx3j/beam"
)

const appURL = "https://refract-puzzles.netlify.app"

// Render shows the puzzle shelf, a single puzzle, or a player.
//
//	""               home: puzzle of the day, every puzzle, leaderboard
//	"puzzle/<id>"    one puzzle with its board, record and results
//	"player/<addr>"  one player's totals
//	"make"           how to publish your own puzzle
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "puzzle/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "puzzle/"))
		if err != nil {
			return "# Not found\n\n[Back to Refract](:)"
		}
		return renderPuzzle(id)
	case strings.HasPrefix(path, "player/"):
		return renderPlayer(strings.TrimPrefix(path, "player/"))
	case path == "make":
		return renderMake()
	case strings.HasPrefix(path, "api/"):
		return renderAPI(strings.TrimPrefix(path, "api/"))
	}
	return "# Not found\n\n[Back to Refract](:)"
}

// renderAPI serves raw JSON for the web client: api/state, api/puzzle/<id>,
// api/solves/<id>, api/player/<addr>.
func renderAPI(p string) string {
	switch {
	case p == "state":
		return StateJSON()
	case strings.HasPrefix(p, "puzzle/"):
		id, _ := strconv.Atoi(strings.TrimPrefix(p, "puzzle/"))
		return PuzzleJSON(id)
	case strings.HasPrefix(p, "solves/"):
		id, _ := strconv.Atoi(strings.TrimPrefix(p, "solves/"))
		return SolvesJSON(id)
	case strings.HasPrefix(p, "player/"):
		return PlayerJSON(strings.TrimPrefix(p, "player/"))
	}
	return "null"
}

func solverCount() int {
	n := 0
	players.Iterate("", "", func(_ string, v any) bool {
		if v.(*Player).Solved > 0 {
			n++
		}
		return false
	})
	return n
}

func short(a address) string {
	s := a.String()
	if a == admin {
		return "Pixelcraft"
	}
	if len(s) < 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func starStr(n int) string {
	return strings.Repeat("★", n) + strings.Repeat("☆", 3-n)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Refract\n\n")
	b.WriteString("**Bend coloured light until every crystal glows.** Turn mirrors and lanterns, place half-mirrors, split white light with prisms and mix red, green and blue. Every solution is checked on-chain by the [beam](/p/g18jvcg2d45s8u4xhp4p33fphvz3wm73gx3vyx3j/beam) rules engine and priced in moves.\n\n")
	b.WriteString(ufmt.Sprintf("▶ **[Play in your browser](%s)** · [Make a puzzle](:make) · %d puzzles · %d players\n\n", appURL, len(puzzles), solverCount()))
	if id := dailyID(); id > 0 {
		p := puzzles[id-1]
		b.WriteString("## Puzzle of the day\n\n")
		b.WriteString(ufmt.Sprintf("### [#%d %s](:puzzle/%d)\n\n", p.ID, p.Name, p.ID))
		b.WriteString(boardImage(p, 300) + "\n\n")
		b.WriteString(ufmt.Sprintf("Par **%d** · record **%d** · %d solvers · [play it](%s/#/p/%d)\n\n", p.Par, p.Record, p.Solvers, appURL, p.ID))
	}
	b.WriteString("## Puzzles\n\n| # | Puzzle | By | Par | Record | Solvers |\n| --- | --- | --- | --- | --- | --- |\n")
	for _, p := range puzzles {
		if p.Hidden {
			continue
		}
		b.WriteString(ufmt.Sprintf("| %d | [%s](:puzzle/%d) | [%s](:player/%s) | %d | %d | %d |\n", p.ID, p.Name, p.ID, short(p.Creator), p.Creator.String(), p.Par, p.Record, p.Solvers))
	}
	b.WriteString("\n## Leaderboard\n\n")
	top := topPlayers(10)
	if len(top) == 0 {
		b.WriteString("Nobody has solved a puzzle yet. Be the first.\n")
	} else {
		b.WriteString("| Rank | Player | Stars | Solved | Records | Puzzles made |\n| --- | --- | --- | --- | --- | --- |\n")
		for i, p := range top {
			b.WriteString(ufmt.Sprintf("| %d | [%s](:player/%s) | %d | %d | %d | %d |\n", i+1, short(p.Addr), p.Addr.String(), p.Stars, p.Solved, p.Records, p.Created))
		}
	}
	b.WriteString("\n---\n\nStars: ★★★ at or under par, ★★ within two moves, ★ for any solve. Beat the record to take it. Made by Pixelcraft.\n")
	return b.String()
}

func renderPuzzle(id int) string {
	p, err := getPuzzle(id)
	if err != nil || p.Hidden {
		return "# Puzzle not found\n\n[Back to Refract](:)"
	}
	l, _ := beam.Parse(p.Level)
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# #%d %s\n\n", p.ID, p.Name))
	b.WriteString(ufmt.Sprintf("By [%s](:player/%s) · par **%d** · record **%d** by %s · %d solvers · %d submissions\n\n", short(p.Creator), p.Creator.String(), p.Par, p.Record, short(p.Holder), p.Solvers, p.Attempts))
	b.WriteString(boardImage(p, 420) + "\n\n")
	sat := ""
	if l.InvMirror > 0 {
		sat += ufmt.Sprintf("%d mirror(s) ", l.InvMirror)
	}
	if l.InvHalf > 0 {
		sat += ufmt.Sprintf("%d half-mirror(s)", l.InvHalf)
	}
	if sat != "" {
		b.WriteString("**Satchel:** " + sat + "\n\n")
	}
	b.WriteString(ufmt.Sprintf("▶ **[Play #%d in your browser](%s/#/p/%d)**, then submit with your wallet. Or submit a solution string directly: [Submit]($help&func=Submit&id=%d).\n\n", p.ID, appURL, p.ID, p.ID))
	b.WriteString("## Results\n\n")
	sols := sortedSolves(p, 25)
	if len(sols) == 0 {
		b.WriteString("No solves yet.\n")
	} else {
		b.WriteString("| Player | Moves | Stars |\n| --- | --- | --- |\n")
		for _, s := range sols {
			b.WriteString(ufmt.Sprintf("| [%s](:player/%s) | %d | %s |\n", short(s.Player), s.Player.String(), s.Cost, starStr(s.Stars)))
		}
	}
	b.WriteString("\n<details><summary>Level string</summary>\n\n```\n" + p.Level + "\n```\n\n</details>\n\n[Back to Refract](:)\n")
	return b.String()
}

func renderPlayer(addr string) string {
	v := players.Get(addr)
	if v == nil {
		return "# Unknown player\n\n[Back to Refract](:)"
	}
	p := v.(*Player)
	var b strings.Builder
	b.WriteString("# Player " + short(p.Addr) + "\n\n")
	b.WriteString(ufmt.Sprintf("`%s`\n\n**%d** stars · **%d** puzzles solved · **%d** records · **%d** puzzles made · **%d** fans\n\n", p.Addr.String(), p.Stars, p.Solved, p.Records, p.Created, p.Fans))
	b.WriteString("| Puzzle | Moves | Stars |\n| --- | --- | --- |\n")
	for _, pz := range puzzles {
		if s := pz.solves.Get(addr); s != nil {
			sv := s.(*Solve)
			b.WriteString(ufmt.Sprintf("| [#%d %s](:puzzle/%d) | %d | %s |\n", pz.ID, pz.Name, pz.ID, sv.Cost, starStr(sv.Stars)))
		}
	}
	b.WriteString("\n[Back to Refract](:)\n")
	return b.String()
}

func renderMake() string {
	return "# Make a puzzle\n\n" +
		"The easiest way is the editor at [" + appURL + "/#/make](" + appURL + "/#/make): paint the board, place pieces, solve it once, and publish with your wallet.\n\n" +
		"Under the hood, `CreatePuzzle(name, level, solution)` takes a level string and a solution that proves it can be solved. The solution's cost becomes the par. The [beam package](/p/g18jvcg2d45s8u4xhp4p33fphvz3wm73gx3vyx3j/beam) documents both formats.\n\n" +
		"Example level: `v1;5;3;...............;S01W1-,M310r,T32W-;m0h0` with solution `r311`.\n\n" +
		"[Publish a puzzle]($help&func=CreatePuzzle) · [Back to Refract](:)\n"
}

// ---- helpers

func topPlayers(n int) []*Player {
	all := []*Player{}
	players.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Player)
		if p.Solved > 0 {
			all = append(all, p)
		}
		return false
	})
	// insertion sort: stars desc, then records desc, then earliest last solve
	for i := 1; i < len(all); i++ {
		for j := i; j > 0 && better(all[j], all[j-1]); j-- {
			all[j], all[j-1] = all[j-1], all[j]
		}
	}
	if len(all) > n {
		all = all[:n]
	}
	return all
}

func better(a, b *Player) bool {
	if a.Stars != b.Stars {
		return a.Stars > b.Stars
	}
	if a.Records != b.Records {
		return a.Records > b.Records
	}
	return a.LastSeen < b.LastSeen
}

func sortedSolves(p *Puzzle, n int) []*Solve {
	all := []*Solve{}
	p.solves.Iterate("", "", func(_ string, v any) bool {
		all = append(all, v.(*Solve))
		return false
	})
	for i := 1; i < len(all); i++ {
		for j := i; j > 0 && (all[j].Cost < all[j-1].Cost || (all[j].Cost == all[j-1].Cost && all[j].Height < all[j-1].Height)); j-- {
			all[j], all[j-1] = all[j-1], all[j]
		}
	}
	if len(all) > n {
		all = all[:n]
	}
	return all
}

// ---- board picture

var hexColor = [8]string{"#555", "#ff4d5e", "#47ff8e", "#ffd93d", "#4f8dff", "#ff5cf4", "#3dfff0", "#fff4dc"}

func boardImage(p *Puzzle, px int) string {
	l, err := beam.Parse(p.Level)
	if err != nil {
		return ""
	}
	const T = 40
	W, H := l.W*T, l.H*T
	var s strings.Builder
	s.WriteString(ufmt.Sprintf(`<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="-10 -10 %d %d">`, px, px*(H+20)/(W+20), W+20, H+20))
	s.WriteString(ufmt.Sprintf(`<rect x="-10" y="-10" width="%d" height="%d" rx="14" fill="#0d1b33"/>`, W+20, H+20))
	for y := 0; y < l.H; y++ {
		for x := 0; x < l.W; x++ {
			switch l.Tile(x, y) {
			case '.':
				s.WriteString(ufmt.Sprintf(`<rect x="%d" y="%d" width="38" height="38" rx="5" fill="#24365a"/>`, x*T+1, y*T+1))
			case '~':
				s.WriteString(ufmt.Sprintf(`<rect x="%d" y="%d" width="38" height="38" rx="5" fill="#123068"/><polyline points="%d,%d %d,%d %d,%d %d,%d %d,%d" stroke="#4f8dff" stroke-width="2" fill="none" stroke-opacity="0.7"/>`, x*T+1, y*T+1, x*T+7, y*T+20, x*T+13, y*T+16, x*T+20, y*T+20, x*T+27, y*T+16, x*T+33, y*T+20))
			case '#':
				s.WriteString(ufmt.Sprintf(`<rect x="%d" y="%d" width="38" height="38" rx="5" fill="#3b2f3a"/><circle cx="%d" cy="%d" r="11" fill="#6b5560"/>`, x*T+1, y*T+1, x*T+20, y*T+20))
			}
		}
	}
	res := beam.Trace(l, l.Pieces)
	for _, g := range res.Segs {
		c := hexColor[g.Color&7]
		s.WriteString(ufmt.Sprintf(`<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="%s" stroke-width="9" stroke-opacity="0.25" stroke-linecap="round"/><line x1="%d" y1="%d" x2="%d" y2="%d" stroke="%s" stroke-width="3" stroke-linecap="round"/>`,
			g.X0*T/2+20, g.Y0*T/2+20, g.X1*T/2+20, g.Y1*T/2+20, c, g.X0*T/2+20, g.Y0*T/2+20, g.X1*T/2+20, g.Y1*T/2+20, c))
	}
	for i, pc := range l.Pieces {
		cx, cy := pc.X*T+20, pc.Y*T+20
		ring := ""
		if pc.Turns {
			ring = ufmt.Sprintf(`<circle cx="%d" cy="%d" r="17" fill="none" stroke="#ffd27a" stroke-width="2" stroke-opacity="0.8"/>`, cx, cy)
		}
		s.WriteString(ring)
		switch pc.Kind {
		case beam.Source:
			ddx := [4]int{0, 1, 0, -1}
			ddy := [4]int{-1, 0, 1, 0}
			s.WriteString(ufmt.Sprintf(`<circle cx="%d" cy="%d" r="10" fill="%s"/><line x1="%d" y1="%d" x2="%d" y2="%d" stroke="#e8c27a" stroke-width="5" stroke-linecap="round"/>`, cx, cy, hexColor[pc.Color], cx, cy, cx+ddx[pc.State]*15, cy+ddy[pc.State]*15))
		case beam.Mirror, beam.Half:
			col := "#e8f0f8"
			if pc.Kind == beam.Half {
				col = "#8fe6ff"
			}
			if pc.State == 0 {
				s.WriteString(ufmt.Sprintf(`<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="%s" stroke-width="5" stroke-linecap="round"/>`, cx-12, cy+12, cx+12, cy-12, col))
			} else {
				s.WriteString(ufmt.Sprintf(`<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="%s" stroke-width="5" stroke-linecap="round"/>`, cx-12, cy-12, cx+12, cy+12, col))
			}
		case beam.Filter:
			s.WriteString(ufmt.Sprintf(`<rect x="%d" y="%d" width="22" height="22" rx="4" fill="%s" fill-opacity="0.55" stroke="%s"/>`, cx-11, cy-11, hexColor[pc.Color], hexColor[pc.Color]))
		case beam.Prism:
			s.WriteString(ufmt.Sprintf(`<polygon points="%d,%d %d,%d %d,%d" fill="#cbb8ff" fill-opacity="0.7" stroke="#fff"/>`, cx, cy-13, cx+12, cy+9, cx-12, cy+9))
		case beam.Target:
			op := "0.25"
			if res.Hits[i] == pc.Color {
				op = "1"
			}
			s.WriteString(ufmt.Sprintf(`<polygon points="%d,%d %d,%d %d,%d %d,%d" fill="%s" fill-opacity="%s" stroke="%s" stroke-width="2"/>`, cx, cy-14, cx+10, cy, cx, cy+14, cx-10, cy, hexColor[pc.Color], op, hexColor[pc.Color]))
		}
	}
	s.WriteString("</svg>")
	return "![Puzzle " + strconv.Itoa(p.ID) + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(s.String())) + ")"
}
