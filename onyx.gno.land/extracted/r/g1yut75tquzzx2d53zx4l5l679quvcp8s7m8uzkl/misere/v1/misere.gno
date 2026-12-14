// Package misere is "House Gnome, Inverted" — the same proved-unbeatable
// opponent, playing misère rules: COMPLETING a line loses.
//
// This realm exists to answer one question about House Gnome: is the opponent
// a package, or is it one realm with a clever trick? It is a package. This
// file imports gno.land/p/g1yut75tquzzx2d53zx4l5l679quvcp8s7m8uzkl/engine/v1, passes engine.ClassicMisere instead of
// engine.Classic, and gets a completely different game out of it — one whose
// unbeatable-ness was proved by the same exhaustive test that proves the
// original.
//
// Misère is also the honest test of the autopsy. Under these rules the move
// that looks strong is usually the move that loses, so a player genuinely
// cannot tell where they went wrong. The realm tells them.
package misere

import (
	"strconv"
	"strings"

	"chain/runtime/unsafe"

	"gno.land/p/g1yut75tquzzx2d53zx4l5l679quvcp8s7m8uzkl/engine/v1"
)

// rules is the whole difference between this realm and House Gnome.
var rules = engine.ClassicMisere

const (
	Empty = 0
	Me    = 1 // the human
	House = 2 // the gnome
)

const (
	StatusPlaying = 1
	StatusOver    = 2 // someone was forced to complete a line
	StatusDrawn   = 3 // the board filled with nobody completing one
)

const (
	maxGames             = 2000
	maxTrophiesPerPlayer = 3
)

type Game struct {
	ID      int
	Player  address
	Board   [9]int
	Status  int
	Moves   int
	History []int
}

type Trophy struct {
	Player address
	Survived int // misère draws
}

var (
	games      []*Game
	trophies   []*Trophy
	houseWins  int
	humanWins  int
	draws      int
	totalMoves int
)

// ------------------------------------------------------------------ helpers

func houseMove(b [9]int) int {
	pos := make([]int, 9)
	for i, v := range b {
		switch v {
		case Me:
			pos[i] = engine.X
		case House:
			pos[i] = engine.O
		}
	}
	cell := engine.BestMove(rules, pos, engine.O)
	if cell < 0 || cell > 8 {
		return -1
	}
	return cell
}

// outcome maps the engine's verdict onto this realm's status codes.
//
// engine.Status already reports who WON under misère, not who completed a
// line, so no inversion happens here — doing it twice is the classic way to
// get this ruleset wrong.
func outcome(b [9]int) int {
	switch engine.Status(rules, toSlice(b)) {
	case engine.XWins:
		return StatusOver // the human won: the House was forced to complete a line
	case engine.OWins:
		return StatusOver // the House won: the human completed a line
	case engine.Drawn:
		return StatusDrawn
	}
	return StatusPlaying
}

func humanWon(b [9]int) bool {
	return engine.Status(rules, toSlice(b)) == engine.XWins
}

func toSlice(b [9]int) []int {
	pos := make([]int, 9)
	for i, v := range b {
		switch v {
		case Me:
			pos[i] = engine.X
		case House:
			pos[i] = engine.O
		}
	}
	return pos
}

func settle(g *Game) {
	switch g.Status {
	case StatusOver:
		if humanWon(g.Board) {
			humanWins++
		} else {
			houseWins++
		}
	case StatusDrawn:
		draws++
		creditSurvivor(g.Player)
	default:
		return
	}
}

func creditSurvivor(who address) {
	for _, t := range trophies {
		if t.Player == who {
			if t.Survived < maxTrophiesPerPlayer {
				t.Survived++
			}
			return
		}
	}
	trophies = append(trophies, &Trophy{Player: who, Survived: 1})
}

// analyse finds the turning point of a finished game, at read time.
//
// This realm used to run engine.Analyse() inside Move(), which meant the
// player paid for the whole analysis in gas on the move that ended the game
// (measured at ~211M extra gas). The classic realm deliberately does not do
// this: Render() is a query, so the same analysis is free there. Both realms
// now behave the same way, which is what the docs claim.
func analyse(g *Game) (ply, played, better int) {
	if len(g.History) == 0 || humanWon(g.Board) {
		return 0, 0, 0
	}
	m, ok := engine.Analyse(rules, g.History)
	if !ok {
		return 0, 0, 0
	}
	return m.Ply, m.Played, m.Best
}

// ------------------------------------------------------------------ guards

func assertGame(id int) *Game {
	if id < 0 || id >= len(games) {
		panic("no game with that id")
	}
	return games[id]
}

func assertMine(g *Game) {
	if g.Player != unsafe.PreviousRealm().Address() {
		panic("that is not your game")
	}
}

func assertPlaying(g *Game) {
	if g.Status != StatusPlaying {
		panic("that game is finished")
	}
}

// ------------------------------------------------------------------ actions

// NewGame starts a misère match. You move first.
func NewGame(_ realm) int {
	if len(games) >= maxGames {
		panic("the tavern is full — no new games can be started")
	}
	g := &Game{ID: len(games), Player: unsafe.PreviousRealm().Address(), Status: StatusPlaying}
	games = append(games, g)
	return g.ID
}

// Move plays your square, then the House answers in the same transaction.
//
// Remember the inversion: a line of three means you LOSE.
func Move(_ realm, id int, cell int) string {
	g := assertGame(id)
	assertMine(g)
	assertPlaying(g)
	if cell < 0 || cell > 8 {
		panic("square must be 0-8")
	}
	if g.Board[cell] != Empty {
		panic("that square is taken")
	}

	g.Board[cell] = Me
	g.History = append(g.History, cell)
	g.Moves++
	totalMoves++
	g.Status = outcome(g.Board)

	if g.Status == StatusPlaying {
		reply := houseMove(g.Board)
		if reply >= 0 {
			g.Board[reply] = House
			g.History = append(g.History, reply)
			g.Moves++
			totalMoves++
			g.Status = outcome(g.Board)
		}
	}

	settle(g)
	return verdict(g)
}

func verdict(g *Game) string {
	switch g.Status {
	case StatusOver:
		if humanWon(g.Board) {
			return "You forced the House to complete a line. Under these rules that is a win."
		}
		return "You completed a line. Under these rules that is a loss."
	case StatusDrawn:
		return "Neither of you completed a line. The board is full. A draw."
	}
	return "Your move. Do not complete a line."
}

// ------------------------------------------------------------------ rendering

// self returns the path gnoweb serves this realm at. PkgPath() includes the
// gno.land/r/ prefix; gnoweb routes under /r/ only, so the prefix is stripped
// or every internal link 404s.
func self() string {
	return "/r/" + strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/r/")
}

func square(b [9]int, i int) string {
	switch b[i] {
	case Me:
		return "X"
	case House:
		return "O"
	}
	return "_"
}

func row(b [9]int, a, c, z int) string {
	return square(b, a) + " | " + square(b, c) + " | " + square(b, z)
}

func board(b [9]int) string {
	return "```\n" + row(b, 0, 1, 2) + "\n" + row(b, 3, 4, 5) + "\n" + row(b, 6, 7, 8) + "\n```"
}

func autopsyReport(g *Game) string {
	if g.Status == StatusPlaying || humanWon(g.Board) {
		return ""
	}
	ply, played, better := analyse(g)
	if ply == 0 {
		if g.Status == StatusDrawn {
			return "## The autopsy\n\nYou survived the whole board without completing a line. " +
				"Under misère rules that is the strongest result available.\n\n"
		}
		return "## The autopsy\n\nNo single move to blame; the engine will not invent a culprit.\n\n"
	}
	return "## The autopsy\n\nYou played **square " + strconv.Itoa(played) + "** at ply " +
		strconv.Itoa(ply) + ". That is where you lost. **Square " +
		strconv.Itoa(better) + "** was the move.**\n\n" +
		"The same search that plays the House replays your game and proves it: play square " +
		strconv.Itoa(better) + " there and you survive the line. This analysis runs as a read: " +
		"free to you, nothing written to the chain.\n\n"
}

func renderGame(g *Game) string {
	var sb strings.Builder
	sb.WriteString("# 🔄 Misère Game #" + strconv.Itoa(g.ID) + "\n\n")
	sb.WriteString(board(g.Board) + "\n\n")
	sb.WriteString("Seat: `" + g.Player.String() + "` · Moves: " + strconv.Itoa(g.Moves) + "\n\n")
	sb.WriteString(verdict(g) + "\n\n")
	sb.WriteString(autopsyReport(g))
	sb.WriteString("\n[Back to the lobby](" + self() + ")\n")
	return sb.String()
}

func renderLobby() string {
	var sb strings.Builder
	sb.WriteString("# 🔄 House Gnome — Misère\n\n")
	sb.WriteString("The same proved-unbeatable opponent as House Gnome, with the rules turned " +
		"inside out: **a line of three loses.** The classic game is a sibling realm, not a " +
		"parent path — see the `ninesquares` realm in the same package set.\n\n")
	sb.WriteString("It is the same imported package — `gno.land/p/g1yut75tquzzx2d53zx4l5l679quvcp8s7m8uzkl/engine/v1` with " +
		"`engine.ClassicMisere` instead of `engine.Classic`. The unbeatable-ness is the same " +
		"exhaustive proof; only the win condition changed.\n\n")

	sb.WriteString("## The ledger\n\n| | |\n|---|---|\n")
	sb.WriteString("| Games started | " + strconv.Itoa(len(games)) + " |\n")
	sb.WriteString("| Moves played | " + strconv.Itoa(totalMoves) + " |\n")
	sb.WriteString("| The House has won | " + strconv.Itoa(houseWins) + " |\n")
	sb.WriteString("| Humans have won | " + strconv.Itoa(humanWins) + " |\n")
	sb.WriteString("| Draws (survived) | " + strconv.Itoa(draws) + " |\n\n")

	sb.WriteString("### Recent games\n\n| Game | Seat | Result |\n|---|---|---|\n")
	shown := 0
	for i := len(games) - 1; i >= 0 && shown < 12; i-- {
		g := games[i]
		result := "in progress"
		switch {
		case g.Status == StatusDrawn:
			result = "survived"
		case humanWon(g.Board):
			result = "human won"
		case g.Status == StatusOver:
			result = "house won"
		}
		sb.WriteString("| [#" + strconv.Itoa(g.ID) + "](" + self() + ":game/" +
			strconv.Itoa(g.ID) + ") | `" + g.Player.String() + "` | " + result + " |\n")
		shown++
	}
	if shown == 0 {
		sb.WriteString("| _no games yet_ | | |\n")
	}
	sb.WriteString("\n")
	return sb.String()
}

func renderHelp() string {
	var sb strings.Builder
	sb.WriteString("# How to play misère\n\n")
	sb.WriteString("1. Call `NewGame()` to start a match.\n")
	sb.WriteString("2. Call `Move(id, cell)` with a square from 0 to 8.\n\n")
	sb.WriteString("```\n0 | 1 | 2\n3 | 4 | 5\n6 | 7 | 8\n```\n\n")
	sb.WriteString("**You lose if you complete three in a row.** Force the House to complete " +
		"one and you win. If the board fills with nobody completing a line, that is a draw — " +
		"and against perfect play, a draw is what you are aiming for.\n\n")
	sb.WriteString("You move first. The House answers inside the same transaction.\n")
	return sb.String()
}

// Render serves the realm as a website on gnoweb.
//
//	/            the lobby
//	/game/N      one board, with its autopsy once finished
//	/help        the rules
func Render(path string) string {
	if path == "" {
		return renderLobby()
	}
	if path == "help" {
		return renderHelp()
	}
	if strings.HasPrefix(path, "game/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "game/"))
		if err != nil || id < 0 || id >= len(games) {
			return "# No such game\n\nBack to the [lobby](" + self() + ")."
		}
		return renderGame(games[id])
	}
	return "# Not found\n\nBack to the [lobby](" + self() + ")."
}
