package sandiwara

// Rendering, part 1 of 3: the router and the small formatters shared by every
// page.
//
// The rendering code is split so each file stays small enough to review:
//
//	render.gno         router, Render, the honesty clause, shared formatters
//	render_pages.gno   the five pages, one handler each
//	render_cards.gno   the SVG table and the markdown seat grid
//
// None of these files contains game logic. Every number they print is read out
// of Game state; nothing is estimated, cached, or recomputed from anything but
// the struct.
//
// The five pages, all built with p/nt/mux:
//
//	/                        lobby list, one seat map per game
//	/game/{id}               the board for one game
//	/game/{id}/transcript    every commitment and reveal, phase by phase
//	/game/{id}/verify        the role root and the exact recomputation
//	/leaderboard             lifetime EXP, highest first
//
// Every user-supplied string that reaches markdown goes through
// sanitize.InlineText or sanitize.TableCell. Game titles are user input.

import (
	"strconv"
	"strings"

	"chain/runtime/unsafe"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

// Colour palette. Kept here so every surface agrees on what a colour means.
const (
	colBackground = "#12161f"
	colFelt       = "#14251d"
	colFeltEdge   = "#2c4a3a"
	colCardBack   = "#1a2333"
	colBand       = "#0e1420"
	colChipAlive  = "#1f4d3a"
	colChipDead   = "#4a2028"
	colChipWait   = "#232c3b"
	colChipOpen   = "#1b3a55"
	colChipAbsent = "#4a3618"
	colSeatAlive  = "#243447"
	colSeatDead   = "#3a2028"
	colStroke     = "#4a5b73"
	colText       = "#e6edf6"
	colMuted      = "#8b9bb4"
	colAccent     = "#63b3ed"
	colWarn       = "#f6ad55"
	colGood       = "#68d391"
	colBad        = "#fc8181"
)

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", lobbyHandler)
	router.HandleFunc("game/{id}", boardHandler)
	router.HandleFunc("game/{id}/transcript", transcriptHandler)
	router.HandleFunc("game/{id}/verify", verifyHandler)
	router.HandleFunc("leaderboard", leaderboardHandler)
}

// Render is the realm's entry point. path is attacker-controlled.
func Render(path string) string {
	return router.Render(path)
}

// honestyLine is the one sentence the brief requires, unhedged, in the UI.
const honestyLine = "This realm does not implement an autonomous referee that secretly " +
	"knows who the werewolf is — Gno.land state is public, so a contract cannot hold a " +
	"secret; secrecy during play depends on the dealer not leaking, and only " +
	"verifiability after play is total."

// --- small formatters ------------------------------------------------------

// selfPath is this realm's own package path, as the VM knows it.
//
// It used to be a constant, and that constant was the deployment bug: a realm
// deployed to any path other than the one baked into the source built every
// in-realm link against the OLD path, so a visitor on the new realm was one
// click from a realm that does not exist -- or worse, one that does and runs
// different code. Rewriting the constant at deploy time is not a fix either:
// it makes the served source differ from the audited source, which is exactly
// what scripts/e2e.sh refuses to accept.
//
// Reading it from the VM keeps the source byte-identical to the repository and
// makes the links correct wherever the realm is deployed.
//
// Why unsafe: chain/runtime exposes no CurrentRealm, and a threaded `cur realm`
// parameter is not available here because Render is not a crossing function --
// gnoweb calls it as a query, which carries no realm argument. So the stack walk
// is the only route to the current realm. It is safe for this use because it
// reads a path and nothing else: no caller authentication, no payment check, and
// no equality test that a borrow could fool. The value only ever lands in a
// markdown link.
//
// The fallback keeps Render total. A blank prefix would turn every link into a
// relative URL on gnoweb and silently point at the wrong page, so the old short
// path is returned instead -- wrong under a redeploy, but a link that at least
// resolves to a realm of this name.
func selfPath() string {
	if p := unsafe.CurrentRealm().PkgPath(); p != "" {
		return strings.TrimPrefix(p, "gno.land/r/")
	}
	return "g1xf93j69vmuav53rlshfd249yyehq9jedrkwteq/sandiwara"
}

// linkRow renders the three per-game navigation links.
func linkRow(g *Game) string {
	base := "/r/" + selfPath() + "/game/" + strconv.FormatInt(g.ID, 10)
	return "[board](" + base + ") · [transcript](" + base + "/transcript) · [verify](" + base + "/verify)"
}

// gameFromRequest resolves the {id} path variable, writing a 404 body when it
// does not name a game.
func gameFromRequest(res *mux.ResponseWriter, req *mux.Request) (*Game, bool) {
	id, ok := parseGameID(req.GetVar("id"))
	if !ok {
		res.Write("No such table.\n")
		return nil, false
	}
	return games[id], true
}

// hexOrDash renders a commitment as short hex, or a dash when absent.
func hexOrDash(b []byte) string {
	if len(b) == 0 {
		return "—"
	}
	return "`" + shortHex(b) + "…`"
}

// actionOrDash renders a revealed action, or a dash when absent.
func actionOrDash(s string) string {
	if s == "" {
		return "—"
	}
	if s == UnrevealedAction {
		return "_unrevealed_"
	}
	return sanitize.TableCell(s)
}

// parseGameID parses a game id from a render path segment.
func parseGameID(s string) (int64, bool) {
	if s == "" {
		return 0, false
	}
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n < 0 || n >= int64(len(games)) {
		return 0, false
	}
	return n, true
}
