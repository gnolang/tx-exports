package sente

import (
	"chain/runtime/unsafe"
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"

	goban "gno.land/p/g1uz2yjct5mm4p2tjq2pckn48h59lr5m28anmfer/goban/v0"
	"gno.land/p/g1uz2yjct5mm4p2tjq2pckn48h59lr5m28anmfer/gobansvg/v0"
)

// Render serves every page of the club. Paths: "" (home), game/<id>,
// game/<id>/sgf, challenges, ladder, player/<address>, puzzles,
// puzzle/<id>, puzzle/<id>/<address>, about. The curator's notice tops every page.
func Render(path string) string {
	banner := notice
	if retired {
		banner = strings.TrimSpace("This club is retired: running games go on, new games are refused. " + notice)
	}
	if banner == "" {
		return page(path)
	}
	return "> **Notice:** " + banner + "\n\n" + page(path)
}

func page(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	id := 0
	if len(parts) > 1 {
		id, _ = strconv.Atoi(parts[1])
	}
	switch parts[0] {
	case "":
		return renderHome()
	case "game":
		if len(parts) > 2 && parts[2] == "sgf" {
			return renderSGF(id)
		}
		return renderGame(id)
	case "challenges":
		return renderChallenges()
	case "ladder":
		return renderLadder()
	case "player":
		if len(parts) > 1 {
			return renderPlayer(parts[1])
		}
	case "puzzles":
		return renderPuzzles()
	case "puzzle":
		who := ""
		if len(parts) > 2 {
			who = parts[2]
		}
		return renderPuzzle(id, who)
	case "about":
		return renderAbout()
	}
	return "# Not found\n\n[Back to the club](" + base() + ")\n"
}

func base() string { return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land") }

func link(sub string) string { return base() + ":" + sub }

func nav() string {
	return "[Club](" + base() + ") · [Challenges](" + link("challenges") + ") · [Puzzles](" + link("puzzles") +
		") · [Ladder](" + link("ladder") + ") · [Rules](" + link("about") + ")\n\n"
}

// --- home ---

func renderHome() string {
	var s strings.Builder
	s.WriteString("# Sente\n\n")
	s.WriteString("**Go (baduk, weiqi) on gno.land.** This realm enforces every rule, every move is a transaction, and every board you see is drawn by the chain.\n\n")
	s.WriteString(nav())
	s.WriteString("<gno-columns>\n")
	if n := puzzles.Size(); n > 0 {
		pid := int(time.Now().Unix()/86400)%n + 1
		pz := mustPuzzle(pid)
		s.WriteString("## Daily puzzle\n\n**" + pz.title + "**: " + pz.goal + "\n\n")
		s.WriteString(img(view{pz.start()}, gobansvg.Options{Pixels: 260, Last: [2]int{-1, -1}, Highlight: pz.target}) + "\n\n")
		s.WriteString("[Solve it](" + link("puzzle/"+strconv.Itoa(pid)) + "), the realm answers your moves.\n\n")
	}
	s.WriteString("<gno-columns-sep>\n")
	s.WriteString("## Open challenges\n\n")
	open := 0
	games.ReverseIterate("", "", func(_ string, v any) bool {
		gm := v.(*game)
		if gm.phase == phaseOpen {
			s.WriteString("- " + challengeLine(gm) + "\n")
			open++
		}
		return open >= 8
	})
	if open == 0 {
		s.WriteString("No open challenges.\n")
	}
	s.WriteString("\n[Open a challenge](" + link("challenges") + ")\n\n## Live games\n\n")
	live := 0
	games.ReverseIterate("", "", func(_ string, v any) bool {
		gm := v.(*game)
		if gm.phase == phasePlay || gm.phase == phaseScoring {
			s.WriteString("- [Game " + strconv.Itoa(gm.id) + "](" + link("game/"+strconv.Itoa(gm.id)) + ") " +
				strconv.Itoa(gm.g.Size()) + "x" + strconv.Itoa(gm.g.Size()) + ", " + short(gm.black) + " vs " + short(gm.white) +
				", move " + strconv.Itoa(gm.moves) + " (" + gm.phase.String() + ")\n")
			live++
		}
		return live >= 8
	})
	if live == 0 {
		s.WriteString("No games in progress.\n")
	}
	s.WriteString("</gno-columns>\n\n## Ladder\n\n" + ladderTable(5) + "\n[Full ladder](" + link("ladder") + ")\n")
	return s.String()
}

func challengeLine(gm *game) string {
	n := strconv.Itoa(gm.g.Size())
	return "[Game " + strconv.Itoa(gm.id) + "](" + link("game/"+strconv.Itoa(gm.id)) + "): " + n + "x" + n +
		", komi " + halves(gm.g.KomiHalves()) + ", " + strconv.Itoa(gm.moveHours) + " h per move, " + short(gm.creator) +
		" plays " + gm.creatorColor.String() + " · [Accept](" + txlink.Call("AcceptChallenge", "id", strconv.Itoa(gm.id)) + ")"
}

// --- games ---

func renderGame(id int) string {
	gm, ok := games.Get(key(id)).(*game)
	if !ok {
		return "# No game " + strconv.Itoa(id) + "\n\n" + nav()
	}
	g := gm.g
	n := g.Size()
	ids := strconv.Itoa(id)
	var s strings.Builder
	s.WriteString("# Game " + ids + "\n\n" + nav())
	black, white := "(open seat)", "(open seat)"
	if gm.phase == phaseOver {
		black, white = "(nobody)", "(nobody)" // a cancelled challenge
	}
	if gm.black == "" { // seats not taken: open or cancelled challenge
		if gm.creatorColor == goban.Black {
			black = playerLink(gm.creator)
		} else {
			white = playerLink(gm.creator)
		}
	} else {
		black, white = playerLink(gm.black), playerLink(gm.white)
	}
	s.WriteString("**Black** " + black + " · **White** " + white + " · " + strconv.Itoa(n) + "x" + strconv.Itoa(n) + " · komi " +
		halves(g.KomiHalves()) + " · " + strconv.Itoa(gm.moveHours) + " h per move\n\n**Status:** " + status(gm) + "\n\n")

	opts := gobansvg.Options{Pixels: 420, Last: lastMove(g)}
	if gm.phase == phaseScoring || (gm.phase == phaseOver && isScore(gm.result)) {
		sc := g.AreaScore(gm.deadList())
		opts.Dead = gm.deadList()
		opts.Owner = owners(sc.Owner)
		if gm.phase == phaseScoring {
			label := "Score with the current marks"
			if gm.scoringClosed() {
				label = "Score with the marks both players accepted"
			}
			s.WriteString("**" + label + ":** Black " + halves(sc.Black) + ", White " + halves(sc.White) +
				" (komi included), " + sc.Result() + ", marks revision " + strconv.Itoa(gm.rev) + ". Accepted by: " + acceptedBy(gm) + "\n\n")
		}
	}
	s.WriteString(img(view{g}, opts) + "\n\n")
	s.WriteString("Captured stones: Black took " + strconv.Itoa(g.Captures(goban.Black)) + ", White took " + strconv.Itoa(g.Captures(goban.White)) + ".\n\n")

	switch gm.phase {
	case phaseOpen:
		s.WriteString("[Accept this challenge](" + txlink.Call("AcceptChallenge", "id", ids) + ") · [Cancel it (creator only)](" + txlink.Call("CancelChallenge", "id", ids) + ")\n\n")
	case phasePlay:
		s.WriteString("## Your move\n\n<gno-form exec=\"Play\">\n<gno-input name=\"id\" type=\"number\" value=\"" + ids + "\" description=\"Game id\" />\n<gno-input name=\"vertex\" placeholder=\"D4 or pass\" description=\"Your move\" />\n</gno-form>\n\n")
		s.WriteString("[Pass](" + txlink.Call("Play", "id", ids, "vertex", "pass") + ") · [Resign](" + txlink.Call("Resign", "id", ids) + ")")
		if !gm.practice() && now() > gm.deadline() {
			s.WriteString(" · [Claim timeout](" + txlink.Call("ClaimTimeout", "id", ids) + ")")
		}
		s.WriteString("\n\n")
		if n == 9 {
			s.WriteString("Or click a point (" + g.ToMove().String() + " to play):\n\n" + clickGrid(gm) + "\n")
		}
	case phaseScoring:
		if gm.scoringClosed() {
			s.WriteString("## Scoring window closed\n\nOnly the dead marks both players accepted count; if there are none, the board counts as it stands. Either player may [finalise the score](" + txlink.Call("ClaimTimeout", "id", ids) + ").\n\n")
			break
		}
		intro := "Both players passed."
		if gm.moves >= maxMoves {
			intro = "The game reached the " + strconv.Itoa(maxMoves) + "-move cap; play cannot resume."
		}
		s.WriteString("## Scoring\n\n" + intro + " Mark dead groups (one stone marks its whole group, again unmarks), then both accept. Any new mark clears the acceptances. The scoring window does not move: when it closes, only the marks both players accepted count.\n\n")
		s.WriteString("<gno-form exec=\"ToggleDead\">\n<gno-input name=\"id\" type=\"number\" value=\"" + ids + "\" description=\"Game id\" />\n<gno-input name=\"vertex\" placeholder=\"a stone of the dead group, e.g. C3\" description=\"Dead group\" />\n</gno-form>\n\n")
		s.WriteString("[Accept the score](" + txlink.Call("AcceptScore", "id", ids, "rev", strconv.Itoa(gm.rev)) + ")")
		if gm.moves < maxMoves {
			s.WriteString(" · [Resume play](" + txlink.Call("ResumePlay", "id", ids) + ")")
		}
		s.WriteString(" · [Resign](" + txlink.Call("Resign", "id", ids) + ")\n\n")
	case phaseOver:
		s.WriteString("## Result: " + resultText(gm) + "\n\n")
	}
	s.WriteString("## Moves\n\n" + moveList(g) + "\n\n[Game record (SGF)](" + link("game/"+ids+"/sgf") + ")\n")
	return s.String()
}

func renderSGF(id int) string {
	gm, ok := games.Get(key(id)).(*game)
	if !ok {
		return "# No game " + strconv.Itoa(id) + "\n"
	}
	res := gm.result
	if res == "Cancelled" {
		res = ""
	}
	return "# Game " + strconv.Itoa(id) + ": SGF\n\nCopy this record into any Go program (Sabaki, KaTrain, OGS).\n\n```\n" +
		gm.g.SGF(gm.black.String(), gm.white.String(), res) + "\n```\n\n[Back to the game](" + link("game/"+strconv.Itoa(id)) + ")\n"
}

func status(gm *game) string {
	switch gm.phase {
	case phaseOpen:
		return "waiting for an opponent"
	case phasePlay:
		st := gm.g.ToMove().String() + " to move"
		if gm.practice() {
			return st + " (practice, no clock)"
		}
		return st + ", deadline " + utc(gm.deadline())
	case phaseScoring:
		if gm.practice() {
			return "scoring (practice)"
		}
		if gm.scoringClosed() {
			return "scoring window closed, either player may finalise"
		}
		return "scoring, window closes " + utc(gm.deadline())
	}
	return resultText(gm)
}

func resultText(gm *game) string {
	switch {
	case gm.result == "Cancelled":
		return "cancelled"
	case gm.result == "0":
		return "draw"
	case strings.HasSuffix(gm.result, "+R"):
		return gm.winner.String() + " wins by resignation"
	case strings.HasSuffix(gm.result, "+T") && !gm.rated(): // practice games have no clock
		return gm.winner.String() + " wins on time (unrated: the game ended before both sides moved)"
	case strings.HasSuffix(gm.result, "+T"):
		return gm.winner.String() + " wins on time"
	}
	return gm.winner.String() + " wins by " + gm.result[2:] + " points (" + gm.result + ")"
}

func isScore(result string) bool {
	return result == "0" || (len(result) > 2 && result[1] == '+' && result[2] >= '0' && result[2] <= '9')
}

func acceptedBy(gm *game) string {
	out := []string{}
	if gm.accepted[goban.Black] {
		out = append(out, "black")
	}
	if gm.accepted[goban.White] {
		out = append(out, "white")
	}
	if len(out) == 0 {
		return "nobody yet."
	}
	return strings.Join(out, " and ") + "."
}

func moveList(g *goban.Game) string {
	mv := g.Moves()
	if len(mv) == 0 {
		return "No moves yet."
	}
	out := make([]string, len(mv))
	for i, m := range mv {
		v := "pass"
		if !m.Pass {
			v = goban.Vertex(m.X, m.Y, g.Size())
		}
		out[i] = strconv.Itoa(i+1) + "." + colorLetter(m.Color) + " " + v
	}
	return strings.Join(out, " · ")
}

// clickGrid is a 9x9 table in which each empty point is a ready-made transaction link.
func clickGrid(gm *game) string {
	n := gm.g.Size()
	ids := strconv.Itoa(gm.id)
	var s strings.Builder
	s.WriteString("|   |")
	for x := 0; x < n; x++ {
		s.WriteString(" " + string("ABCDEFGHJ"[x]) + " |")
	}
	s.WriteString("\n|---|" + strings.Repeat(":-:|", n) + "\n")
	for y := 0; y < n; y++ {
		s.WriteString("| " + strconv.Itoa(n-y) + " |")
		for x := 0; x < n; x++ {
			switch gm.g.At(x, y) {
			case goban.Black:
				s.WriteString(" ● |")
			case goban.White:
				s.WriteString(" ○ |")
			default:
				s.WriteString(" [+](" + txlink.Call("Play", "id", ids, "vertex", goban.Vertex(x, y, n)) + ") |")
			}
		}
		s.WriteString("\n")
	}
	return s.String()
}

// --- challenges, ladder, players ---

func renderChallenges() string {
	var s strings.Builder
	s.WriteString("# Challenges\n\n" + nav())
	s.WriteString("## Open a challenge\n\nBoard size 9, 13 or 19. Komi in half points (13 = 6.5). Your colour: black or white. Hours per move: the clock for every move (1 to 720). Accept your own challenge for a practice game.\n\n")
	s.WriteString("<gno-form exec=\"OpenChallenge\">\n<gno-input name=\"size\" type=\"number\" value=\"9\" />\n<gno-input name=\"komiHalves\" type=\"number\" value=\"13\" />\n<gno-input name=\"color\" value=\"black\" />\n<gno-input name=\"moveHours\" type=\"number\" value=\"72\" />\n</gno-form>\n\n")
	s.WriteString("## Waiting for an opponent\n\n")
	count := 0
	games.ReverseIterate("", "", func(_ string, v any) bool {
		if gm := v.(*game); gm.phase == phaseOpen {
			s.WriteString("- " + challengeLine(gm) + "\n")
			count++
		}
		return false
	})
	if count == 0 {
		s.WriteString("None right now. Open one above.\n")
	}
	return s.String()
}

type byRating []*player

func (b byRating) Len() int      { return len(b) }
func (b byRating) Swap(i, j int) { b[i], b[j] = b[j], b[i] }
func (b byRating) Less(i, j int) bool {
	if b[i].rating != b[j].rating {
		return b[i].rating > b[j].rating
	}
	return b[i].addr.String() < b[j].addr.String()
}

func ladderTable(limit int) string {
	all := byRating{}
	players.Iterate("", "", func(_ string, v any) bool {
		all = append(all, v.(*player))
		return false
	})
	if len(all) == 0 {
		return "No players yet.\n"
	}
	sort.Sort(all)
	var s strings.Builder
	s.WriteString("| # | Player | Rating | W | L | D | Puzzles |\n|---|---|---|---|---|---|---|\n")
	for i, p := range all {
		if limit > 0 && i >= limit {
			break
		}
		s.WriteString("| " + strconv.Itoa(i+1) + " | " + playerLink(p.addr) + " | " + strconv.Itoa(p.rating) + " | " + strconv.Itoa(p.wins) +
			" | " + strconv.Itoa(p.losses) + " | " + strconv.Itoa(p.draws) + " | " + strconv.Itoa(len(p.solved)) + " |\n")
	}
	return s.String()
}

func renderLadder() string {
	return "# Ladder\n\n" + nav() + "Elo ratings from rated games (practice games and games lost on time before both sides moved do not count). Everyone starts at 1500.\n\n" + ladderTable(0)
}

func renderPlayer(a string) string {
	p, ok := players.Get(a).(*player)
	if !ok {
		return "# Unknown player\n\n" + nav()
	}
	var s strings.Builder
	s.WriteString("# Player " + short(p.addr) + "\n\n" + nav())
	s.WriteString("`" + p.addr.String() + "`\n\nRating **" + strconv.Itoa(p.rating) + "** · " + strconv.Itoa(p.wins) + " wins, " +
		strconv.Itoa(p.losses) + " losses, " + strconv.Itoa(p.draws) + " draws · " + strconv.Itoa(len(p.solved)) + " puzzles solved\n\n## Games\n\n")
	games.ReverseIterate("", "", func(_ string, v any) bool {
		gm := v.(*game)
		if gm.black == p.addr || gm.white == p.addr {
			s.WriteString("- [Game " + strconv.Itoa(gm.id) + "](" + link("game/"+strconv.Itoa(gm.id)) + "): " + short(gm.black) + " (B) vs " + short(gm.white) + " (W), " + status(gm) + "\n")
		}
		return false
	})
	return s.String()
}

// --- puzzles ---

func renderPuzzles() string {
	var s strings.Builder
	s.WriteString("# Puzzles\n\n" + nav() + "Black to play and capture. The realm plays White's answers in the same transaction.\n\n| # | Puzzle | Goal | Solved by |\n|---|---|---|---|\n")
	puzzles.Iterate("", "", func(_ string, v any) bool {
		pz := v.(*puzzle)
		s.WriteString("| " + strconv.Itoa(pz.id) + " | [" + pz.title + "](" + link("puzzle/"+strconv.Itoa(pz.id)) + ") | " + pz.goal + " | " + strconv.Itoa(pz.solvers) + " |\n")
		return false
	})
	return s.String()
}

func renderPuzzle(id int, who string) string {
	pz, ok := puzzles.Get(key(id)).(*puzzle)
	if !ok {
		return "# No puzzle " + strconv.Itoa(id) + "\n\n" + nav()
	}
	ids := strconv.Itoa(id)
	g, note := pz.start(), "Starting position. Black to play."
	if who != "" && !address(who).IsValid() {
		note = "That is not an address. Starting position. Black to play." // never echo the path text
	} else if who != "" {
		if a, ok := attempts.Get(key(id) + "/" + who).(*attempt); ok {
			g = a.g
			note = "Board of " + short(address(who)) + ": " + []string{"in progress, your move.", "**solved!**", "not solved: White escaped. Your next move starts a fresh attempt."}[a.state] +
				" Your moves: " + strings.Join(a.played, ", ") + "."
		} else {
			note = "No attempt yet by " + short(address(who)) + "."
		}
	}
	var s strings.Builder
	s.WriteString("# Puzzle " + ids + ": " + pz.title + "\n\n" + nav() + "**" + pz.goal + "** Marked stones are the targets.\n\n" + note + "\n\n")
	s.WriteString(img(view{g}, gobansvg.Options{Pixels: 360, Last: lastMove(g), Highlight: pz.target}) + "\n\n")
	s.WriteString("<gno-form exec=\"SolvePuzzle\">\n<gno-input name=\"puzzleID\" type=\"number\" value=\"" + ids + "\" description=\"Puzzle id\" />\n<gno-input name=\"vertex\" placeholder=\"your move, e.g. E4 (or restart)\" description=\"Your move\" />\n</gno-form>\n\n")
	s.WriteString("Each answer from the realm links your own board: `" + link("puzzle/"+ids+"/") + "` followed by your address. Solved by " + strconv.Itoa(pz.solvers) + " players so far.\n")
	return s.String()
}

func renderAbout() string {
	return "# Rules\n\n" + nav() +
		"- **Captures:** a group with no liberties is removed. Captured stones are shown on the game page.\n" +
		"- **Suicide** is not allowed: a move that leaves its own group without liberties and captures nothing is refused.\n" +
		"- **Ko:** simple ko. You may not retake a single stone at once; play elsewhere first. (Positional superko would mean storing every past position on chain.)\n" +
		"- **End of the game:** two passes in a row start scoring. Players mark dead groups and both accept; any new mark clears the acceptances. Either player may resume play instead, inside the scoring window; the other player then moves first.\n" +
		"- **Length:** a game stops at 1,000 moves (passes included): it goes to scoring, and play cannot resume.\n" +
		"- **Scoring:** area scoring. Stones on the board plus empty points surrounded by one colour, with komi for White.\n" +
		"- **Clock:** every move must come within the game's hours per move, measured in block time. After that the opponent may claim the game. Scoring gets one window of the same length from the second pass; marking does not extend it. When it closes, only the dead marks both players accepted count (none: the board as it stands), and either player may finalise.\n" +
		"- **Ladder:** Elo with K = 32, integer arithmetic. Practice games (you against yourself) are unrated and have no clock. A game lost on time before both sides moved is unrated too.\n\n" +
		"The rules engine is a separate package anyone can import: `gno.land/p/g1uz2yjct5mm4p2tjq2pckn48h59lr5m28anmfer/goban/v0`; the board drawing is `.../gobansvg/v0`.\n"
}

// --- helpers ---

// view adapts a goban.Game to the renderer's three-method interface.
type view struct{ g *goban.Game }

func (v view) Size() int         { return v.g.Size() }
func (v view) At(x, y int) uint8 { return uint8(v.g.At(x, y)) }

func img(b gobansvg.Board, o gobansvg.Options) string {
	return "![Go board](" + gobansvg.DataURL(gobansvg.SVG(b, o)) + ")"
}

func lastMove(g *goban.Game) [2]int {
	mv := g.Moves()
	if len(mv) == 0 || mv[len(mv)-1].Pass {
		return [2]int{-1, -1}
	}
	m := mv[len(mv)-1]
	return [2]int{m.X, m.Y}
}

func owners(o []goban.Color) []uint8 {
	out := make([]uint8, len(o))
	for i, c := range o {
		out[i] = uint8(c)
	}
	return out
}

func short(a address) string {
	s := a.String()
	if len(s) < 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func playerLink(a address) string { return "[" + short(a) + "](" + link("player/"+a.String()) + ")" }

func utc(unix int64) string { return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04") + " UTC" }

func halves(h int) string {
	out := strconv.Itoa(h / 2)
	if h%2 == 1 {
		out += ".5"
	}
	return out
}
