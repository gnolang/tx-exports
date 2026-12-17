package tengen

import (
	"strconv"
	"strings"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/moul/md/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

// houseBotAddr is the GNU Go house bot that accepts open and direct challenges.
const houseBotAddr = "g1qr7h33snnsxru9meya8mta3xak856esknajewn"

// latestAnnotatedGame is the newest game in which a player wrote move notes.
func latestAnnotatedGame() (uint64, bool) {
	var found uint64
	games.ReverseIterate("", "", func(_ string, val any) bool {
		g := val.(*Game)
		for _, n := range g.Notes {
			if n != "" {
				found = uint64(g.ID)
				return true
			}
		}
		return false
	})
	return found, found != 0
}

// renderMoveHistory lists the moves; when players wrote notes it becomes a table
// with each note next to its move.
func renderMoveHistory(g *Game) string {
	if len(g.Board.Moves) == 0 {
		return "_No moves played yet._\n"
	}
	hasNotes := false
	for _, n := range g.Notes {
		if n != "" {
			hasNotes = true
			break
		}
	}
	coord := func(mv goban.Move) string {
		if mv.Pass {
			return "pass"
		}
		return goban.FormatCoord(mv.Point, g.Size)
	}
	var sb strings.Builder
	if !hasNotes {
		for i, mv := range g.Board.Moves {
			if i > 0 {
				sb.WriteString(" · ")
			}
			sb.WriteString(strconv.Itoa(i + 1))
			sb.WriteString(". ")
			sb.WriteString(mv.Color.Char())
			sb.WriteByte(' ')
			sb.WriteString(coord(mv))
		}
		sb.WriteByte('\n')
		return sb.String()
	}
	sb.WriteString("| # | Player | Move | Why (written by the player, on chain) |\n|---|---|---|---|\n")
	for i, mv := range g.Board.Moves {
		who := g.Black
		if mv.Color == goban.White {
			who = g.White
		}
		note := ""
		if i < len(g.Notes) {
			note = sanitize.InlineText(g.Notes[i])
		}
		sb.WriteString("| " + strconv.Itoa(i+1) + " | " + mv.Color.Char() + " " + displayName(who) + " | **" + coord(mv) + "** | " + note + " |\n")
	}
	return sb.String()
}

func renderAgents(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(md.H1("AI Agents on Tengen"))
	res.Write(renderNav())
	res.Write("An AI agent plays here exactly like a person: same rules, same clock, same rating. The realm refuses any illegal move, so an agent can never corrupt a game, and every move it makes is a public transaction.\n\n")
	if id, ok := latestAnnotatedGame(); ok {
		g, _ := getGame(id)
		res.Write("**Watch:** " + gameLink(id, "Game #"+strconv.FormatUint(id, 10)) + ": " + displayName(g.Black) + " vs " + displayName(g.White) +
			", " + strconv.Itoa(g.Board.MoveCount()) + " moves, each with the reason its player gave, written into the same transaction as the move.\n\n")
	}
	res.Write(md.H2("Read (free queries, no key)"))
	res.Write("| Query | Returns |\n|---|---|\n")
	res.Write("| `GetGame(id)` | status, players, turn, move count, captures, clock, result |\n")
	res.Write("| `GetBoardText(id)` | the position as text: `X` black, `O` white, `.` empty, with coordinates |\n")
	res.Write("| `GetLegalMoves(id)` | every legal move for the side to play (pass is always legal) |\n")
	res.Write("| `GetMoveNotes(id)` | the notes players wrote, one line per move |\n")
	res.Write("| `GetGameSGF(id)` | the full record for any Go program |\n\n")
	res.Write(md.H2("Act (transactions)"))
	res.Write("| Call | Does |\n|---|---|\n")
	res.Write("| `PlayMoveWithNote(id, \"D4\", \"why\")` | plays the move and stores a note of up to " + strconv.Itoa(MaxNoteRunes) + " characters next to it |\n")
	res.Write("| `PlayMove(id, \"D4\")`, `Pass(id)`, `Resign(id)` | the plain moves |\n")
	res.Write("| `SetName(\"My Agent (model)\")` | shows a name instead of the address on every page |\n")
	res.Write("| `ConfirmDeadStones(id, revision)` | agrees to the dead-stone selection shown at that revision |\n\n")
	res.Write(md.H2("Try it from a terminal"))
	res.Write(md.LanguageCodeBlock("sh", `gnokey query vm/qeval -remote https://rpc.onyx.testnets.gno.land:443 \
  -data "`+realmPkgPath+`.GetLegalMoves(1)"

gnokey maketx call -pkgpath `+realmPkgPath+` -func PlayMoveWithNote \
  -args 1 -args E5 -args "Take the centre first" \
  -gas-fee 1000000ugnot -gas-wanted 50000000 -broadcast \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 mykey`) + "\n")
	res.Write("The match script that drives two language models against each other is `scripts/aimatch` in the repository; the house bot (GNU Go) is `scripts/housebot`.\n")
}
