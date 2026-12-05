// Package ninesquares is "House Gnome" — a 3x3 game where you play a
// perfect opponent that lives on-chain.
//
// The gnome is not a service and not an oracle. Its whole brain is the
// search() function below, in this file, on the chain. Anyone can read it
// and verify it never cheats, because it *cannot* — it only ever sees the
// board, and it always picks its move with the same deterministic rule.
package ninesquares

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// ---------------------------------------------------------------- constants

const (
	Empty = 0 // unplayed square
	Me    = 1 // the human
	House = 2 // the gnome
)

const (
	StatusPlaying = 1 // game still going
	StatusWon     = 2 // human beat the House
	StatusLost    = 3 // the House won
	StatusDrawn   = 4 // a draw — against a perfect opponent, this is the win
)

// The eight lines that win a 3x3 board.
var lines = [8][3]int{
	{0, 1, 2}, {3, 4, 5}, {6, 7, 8}, // rows
	{0, 3, 6}, {1, 4, 7}, {2, 5, 8}, // columns
	{0, 4, 8}, {2, 4, 6}, // diagonals
}

// ---------------------------------------------------------------- state
// In Gno, anything declared out here is saved on the chain automatically.
// You never write save/load code. It just persists.

var (
	games []*Game // every game ever played

	// Humans who have drawn against the House. Drawing is the best a
	// person can do against perfect play, so this list is the trophy wall.
	bled []address

	totalMoves int
	houseWins  int
	humanWins  int
	drawCount  int
)

// Game is one match.
type Game struct {
	ID     int
	Player address // who is playing the House
	Board  [9]int
	Status int
	Moves  int
}

// ---------------------------------------------------------------- read-only helpers

func other(mark int) int {
	if mark == House {
		return Me
	}
	return House
}

// winnerOf reports whether `mark` occupies any winning line.
func winnerOf(b [9]int, mark int) bool {
	for _, l := range lines {
		if b[l[0]] == mark && b[l[1]] == mark && b[l[2]] == mark {
			return true
		}
	}
	return false
}

func boardFull(b [9]int) bool {
	for i := 0; i < 9; i++ {
		if b[i] == Empty {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------- the brain

// search walks every possible continuation of the board and returns the
// score of the best line plus the cell to play to reach it.
//
// Scoring: the House wants a big positive number, the human wants a big
// negative one. We subtract `depth` from a House win so that a fast win
// scores higher than a slow one — that is what makes the gnome finish you
// off instead of toying with you.
//
// This function is deterministic. Same board in, same move out, for every
// node on the network, forever. That is the whole reason it can live on a
// blockchain: no randomness, no clock, no network.
//
// alpha-beta pruning: `alpha` is the best score the House has already
// secured, `beta` the best the human has secured. The moment a branch
// proves better-for-them-than-beta or worse-for-them-than-alpha, we stop
// searching it — it can never change the final answer. Same result, far
// fewer nodes, and far less gas.
func search(b [9]int, turn int, depth int, alpha int, beta int) (score int, cell int) {
	if winnerOf(b, House) {
		return 10 - depth, -1
	}
	if winnerOf(b, Me) {
		return depth - 10, -1
	}
	if boardFull(b) {
		return 0, -1
	}

	// Try the strong squares first (centre, corners, then edges). Good
	// move ordering is what makes pruning bite.
	order := [9]int{4, 0, 2, 6, 8, 1, 3, 5, 7}

	best := -100 // House maximises
	if turn == Me {
		best = 100 // human minimises
	}
	bestCell := -1

	for _, i := range order {
		if b[i] != Empty {
			continue
		}
		b[i] = turn // try the move
		s, _ := search(b, other(turn), depth+1, alpha, beta)
		b[i] = Empty // take it back

		if turn == House {
			if s > best {
				best, bestCell = s, i
			}
			if best > alpha {
				alpha = best
			}
		} else {
			if s < best {
				best, bestCell = s, i
			}
			if best < beta {
				beta = best
			}
		}

		// This branch cannot affect the move above us. Abandon it.
		if beta <= alpha {
			break
		}
	}
	return best, bestCell
}

// houseMove is the friendly entry point: where does the gnome play?
func houseMove(b [9]int) int {
	_, cell := search(b, House, 0, -100, 100)
	return cell
}

// ---------------------------------------------------------------- actions

// NewGame starts a fresh match between you and the House. You always move
// first. Returns the game ID.
func NewGame(_ realm) int {
	g := &Game{
		ID:     len(games),
		Player: unsafe.PreviousRealm().Address(),
		Status: StatusPlaying,
	}
	games = append(games, g)
	return g.ID
}

// Move plays your move on `cell` (0-8, left-to-right, top-to-bottom) and
// then the House answers immediately, inside the same transaction.
func Move(_ realm, id int, cell int) string {
	if id < 0 || id >= len(games) {
		return "no such game"
	}
	g := games[id]

	if g.Player != unsafe.PreviousRealm().Address() {
		return "this is not your game"
	}
	if g.Status != StatusPlaying {
		return "this game is already over"
	}
	if cell < 0 || cell > 8 {
		return "square must be 0-8"
	}
	if g.Board[cell] != Empty {
		return "that square is taken"
	}

	g.Board[cell] = Me
	g.Moves++
	totalMoves++
	g.Status = judge(g.Board)

	// If the game is still alive, the House takes its turn at once.
	if g.Status == StatusPlaying {
		reply := houseMove(g.Board)
		if reply >= 0 {
			g.Board[reply] = House
			g.Moves++
			totalMoves++
			g.Status = judge(g.Board)
		}
	}

	tally(g)
	return verdict(g)
}

// Resign gives up, counts as a loss, and clears the board for the next go.
func Resign(_ realm, id int) string {
	if id < 0 || id >= len(games) {
		return "no such game"
	}
	g := games[id]
	if g.Player != unsafe.PreviousRealm().Address() {
		return "this is not your game"
	}
	if g.Status != StatusPlaying {
		return "this game is already over"
	}
	g.Status = StatusLost
	tally(g)
	return "you gave up. " + verdict(g)
}

// ---------------------------------------------------------------- judging / bookkeeping

func judge(b [9]int) int {
	if winnerOf(b, Me) {
		return StatusWon
	}
	if winnerOf(b, House) {
		return StatusLost
	}
	if boardFull(b) {
		return StatusDrawn
	}
	return StatusPlaying
}

// tally updates the global counters the first time a game ends. Because
// Resign and Move can both end a game, we only count when the game was
// still marked playing by the caller — so this is called exactly once.
func tally(g *Game) {
	switch g.Status {
	case StatusWon:
		humanWins++
	case StatusLost:
		houseWins++
	case StatusDrawn:
		drawCount++
		bled = append(bled, g.Player)
	}
}

func verdict(g *Game) string {
	switch g.Status {
	case StatusWon:
		return "You beat the House. The tavern goes quiet. (This should be impossible. Screenshot it.)"
	case StatusLost:
		return "The House wins. It saw it coming six moves ago."
	case StatusDrawn:
		return "DRAW. Against a perfect opponent this is the best result that exists. You have bled the House."
	}
	return "your move"
}

// ---------------------------------------------------------------- rendering
// Render is what turns this realm into a web page on gnoweb. Whatever
// Markdown you return here is what people see. No hosting, no server.

func square(b [9]int, i int) string {
	switch b[i] {
	case Me:
		return "🧑"
	case House:
		return "🧙"
	}
	return "·"
}

func row(b [9]int, a, c, z int) string {
	return "| " + square(b, a) + " | " + square(b, c) + " | " + square(b, z) + " |"
}

// board draws the grid as a Markdown table.
//
// The first line must be a column header (Goldmark needs one, even an empty
// one) and the second the alignment row. Skip the header and gnoweb prints
// your pipes as plain text instead of building a table.
func board(b [9]int) string {
	out := "| | | |\n"
	out += "| :---: | :---: | :---: |\n"
	out += row(b, 0, 1, 2) + "\n" + row(b, 3, 4, 5) + "\n" + row(b, 6, 7, 8) + "\n"
	return out
}

// Render is what turns this realm into a website on gnoweb. The `path` is
// whatever comes after the realm address in the URL, so one realm can serve
// many pages:
//
//	/                     the lobby: ledger, trophy wall, recent games
//	/game/3               one board
//	/player/g1abc...      every game a given address has played
//	/help                 the rules
//
// Note that Render runs as a *query*, not a transaction — gnoweb is asking
// "what does this page look like?" with no signed-in user. So we cannot
// guess who is reading. That is why pages are addressed by URL instead.
func Render(path string) string {
	parts := strings.Split(path, "/")

	switch {
	case len(parts) >= 2 && parts[0] == "game":
		id, err := strconv.Atoi(parts[1])
		if err != nil || id < 0 || id >= len(games) {
			return "# No such game\n\nBack to the [lobby](/r/housegnome/ninesquares)."
		}
		return renderGame(games[id])

	case len(parts) >= 2 && parts[0] == "player":
		return renderPlayer(address(parts[1]))

	case parts[0] == "help":
		return renderHelp()

	default:
		return renderLobby()
	}
}

func renderGame(g *Game) string {
	var sb strings.Builder
	sb.WriteString("# 🍺 Game #" + strconv.Itoa(g.ID) + "\n\n")
	sb.WriteString("**" + statusWord(g.Status) + "**\n\n")
	sb.WriteString(board(g.Board) + "\n\n")
	sb.WriteString("Seat: `" + g.Player.String() + "` · Moves: " + strconv.Itoa(g.Moves) + "\n\n")
	sb.WriteString(verdict(g) + "\n\n")
	if g.Status == StatusPlaying {
		sb.WriteString("Play on with `Move(" + strconv.Itoa(g.ID) + ", cell)` from the Actions tab.\n")
	}
	sb.WriteString("\n[Back to the lobby](/r/housegnome/ninesquares)\n")
	return sb.String()
}

func renderPlayer(who address) string {
	var sb strings.Builder
	sb.WriteString("# 🍺 A player's record\n\n")
	sb.WriteString("`" + who.String() + "`\n\n")

	var mine []*Game
	wins, draws, losses := 0, 0, 0
	for i := 0; i < len(games); i++ {
		if games[i].Player != who {
			continue
		}
		mine = append(mine, games[i])
		switch games[i].Status {
		case StatusWon:
			wins++
		case StatusDrawn:
			draws++
		case StatusLost:
			losses++
		}
	}
	if len(mine) == 0 {
		sb.WriteString("*No games under this address. [Start one](/r/housegnome/ninesquares:help).*\n")
		return sb.String()
	}

	sb.WriteString("| | |\n|---|---|\n")
	sb.WriteString("| Games | " + strconv.Itoa(len(mine)) + " |\n")
	sb.WriteString("| Draws (trophies) | " + strconv.Itoa(draws) + " |\n")
	sb.WriteString("| Losses | " + strconv.Itoa(losses) + " |\n")
	sb.WriteString("| Wins | " + strconv.Itoa(wins) + " |\n\n")

	for i := len(mine) - 1; i >= 0; i-- {
		g := mine[i]
		sb.WriteString("#### [Game #" + strconv.Itoa(g.ID) + "](/r/housegnome/ninesquares:game/" +
			strconv.Itoa(g.ID) + ") — " + statusWord(g.Status) + "\n\n")
		sb.WriteString(board(g.Board) + "\n\n")
	}
	sb.WriteString("[Back to the lobby](/r/housegnome/ninesquares)\n")
	return sb.String()
}

func renderLobby() string {
	var sb strings.Builder

	sb.WriteString("# 🍺 House Gnome\n\n")
	sb.WriteString("Nine squares. You move first. The gnome across the table plays ")
	sb.WriteString("**perfectly** — and it cannot cheat, because its whole brain is a few ")
	sb.WriteString("lines of public code. Read it in the *Source* tab.\n\n")
	sb.WriteString("You cannot win. You can only **draw**. Drawing is the trophy.\n\n")

	sb.WriteString("---\n\n## The tavern ledger\n\n| | |\n|---|---|\n")
	sb.WriteString("| Games started | " + strconv.Itoa(len(games)) + " |\n")
	sb.WriteString("| Moves played | " + strconv.Itoa(totalMoves) + " |\n")
	sb.WriteString("| The House has won | " + strconv.Itoa(houseWins) + " |\n")
	sb.WriteString("| Humans have won | " + strconv.Itoa(humanWins) + " |\n")
	sb.WriteString("| Draws | " + strconv.Itoa(drawCount) + " |\n\n")

	// The trophy wall: everyone who has ever drawn against the House.
	sb.WriteString("### Those who bled the House\n\n")
	if len(bled) == 0 {
		sb.WriteString("*Nobody yet. Be the first.*\n\n")
	} else {
		for i := 0; i < len(bled); i++ {
			sb.WriteString("- [`" + bled[i].String() + "`](/r/housegnome/ninesquares:player/" +
				bled[i].String() + ")\n")
		}
		sb.WriteString("\n")
	}

	// The ten most recent games, newest first.
	sb.WriteString("### Recent games\n\n")
	if len(games) == 0 {
		sb.WriteString("*The tavern is empty. Be the first to sit down.*\n\n")
	} else {
		sb.WriteString("| Game | Seat | Result |\n|---|---|---|\n")
		shown := 0
		for i := len(games) - 1; i >= 0 && shown < 10; i-- {
			g := games[i]
			sb.WriteString("| [#" + strconv.Itoa(g.ID) + "](/r/housegnome/ninesquares:game/" +
				strconv.Itoa(g.ID) + ") | `" + short(g.Player) + "` | " +
				statusWord(g.Status) + " |\n")
			shown++
		}
		sb.WriteString("\n")
	}

	sb.WriteString("---\n\n[How to play](/r/housegnome/ninesquares:help)\n")
	return sb.String()
}

func renderHelp() string {
	var sb strings.Builder
	sb.WriteString("# 🍺 How to play\n\n")
	sb.WriteString("1. Open **Actions** in the tabs at the top of this page.\n")
	sb.WriteString("2. Call `NewGame()` — you get a game ID back.\n")
	sb.WriteString("3. Call `Move(id, cell)` where `cell` is 0–8, counting left to right, ")
	sb.WriteString("top to bottom. The gnome replies in the same transaction.\n\n")
	sb.WriteString("```\n0 | 1 | 2\n3 | 4 | 5\n6 | 7 | 8\n```\n\n")
	sb.WriteString("🧑 = you · 🧙 = the House · · = empty\n\n")
	sb.WriteString("Draw against the House and your address is carved into the trophy ")
	sb.WriteString("wall on the lobby page forever.\n\n")
	sb.WriteString("[Back to the lobby](/r/housegnome/ninesquares)\n")
	return sb.String()
}

// short trims an address for table display: g1jg8m…vsqf5
func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:7] + "…" + s[len(s)-5:]
}

func statusWord(s int) string {
	switch s {
	case StatusWon:
		return "WON (?!), the House is confused"
	case StatusLost:
		return "the House won"
	case StatusDrawn:
		return "DRAWN — trophy earned"
	}
	return "in progress"
}
