// Package ninesquares is "House Gnome" — a 3x3 game where you play a
// perfect opponent that lives on-chain.
//
// The gnome is not a service and not an oracle. Its brain is the public
// package gno.land/p/g1yut75tquzzx2d53zx4l5l679quvcp8s7m8uzkl/engine/v1, imported here. Anyone can read it and
// verify it never cheats, because it *cannot* — it only ever sees the board,
// and it always picks its move with the same deterministic rule. The package
// is proved unbeatable by exhaustive test, and the same package powers the
// misere variant next door.
//
// Design notes worth knowing before reading the code:
//
//   - Every write path validates with assert* helpers that panic. A panic
//     aborts the transaction, so a bad move costs the caller nothing. Gno's
//     security model guarantees a cross-realm panic cannot be recovered, so
//     there is no half-applied state to clean up.
//   - Anything that can grow without bound (claims, ledgers) is capped or
//     pruned, so storage cost cannot be used to bloat the realm.
//   - Internal links are built from the realm's own pkgpath, never
//     hardcoded, so they survive a redeploy under a different address.
package ninesquares

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1yut75tquzzx2d53zx4l5l679quvcp8s7m8uzkl/engine/v1"
)

// rules is the game this realm plays: classic 3x3, three in a row wins.
var rules = engine.Classic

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

const (
	maxGames      = 2000 // hard cap: the realm stays bounded forever
	recentGames   = 12   // how many finished games the lobby lists
	// A player may be credited one trophy per finished game, up to this
	// many. Without a cap, one person replaying a solved line could fill
	// the wall on their own.
	maxTrophiesPerPlayer = 3

	// rankWindow is how many of the most recent finished games the
	// leaderboard scores. Scoring runs a search, so the window bounds the
	// cost of a read: without it, RankJSON grew linearly and would time out.
	rankWindow = 20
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
	games []*Game // every game ever played, newest last

	// The trophy wall. One entry per player, with a count. Capped, so it
	// can never be inflated into a storage attack.
	trophies []*Trophy

	houseWins int
	humanWins int
	drawCount int
	totalMoves int
)

// Game is one match.
type Game struct {
	ID     int
	Player address
	Board  [9]int
	Status int
	Moves  int

	// History is the move order, human and House interleaved. Without it a
	// finished game is just a final position and nothing can be explained.
	// At most nine entries; games are capped, so this cannot grow unbounded.
	History []int

}

// Trophy is one player's record on the wall.
type Trophy struct {
	Player address
	Draws  int
}

// ---------------------------------------------------------------- helpers

// self returns the path gnoweb serves this realm at, e.g.
// /r/g1abc.../ninesquares.
//
// PkgPath() reports gno.land/r/g1abc.../ninesquares, but gnoweb routes realms
// under /r/, not /gno.land/r/. Prepending a slash to the raw package path
// produces /gno.land/r/..., which 404s: every internal link on the realm is
// then dead. Caught by curling the generated links against a running gnoweb,
// which is the only way this shows up — tests that check strings still pass.
func self() string {
	return "/r/" + strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/r/")
}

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

// findTrophy returns the index of a player's trophy, or -1.
func findTrophy(who address) int {
	for i := 0; i < len(trophies); i++ {
		if trophies[i].Player == who {
			return i
		}
	}
	return -1
}

// creditDraw records a draw against the House.
//
// Capped per player: at maxTrophiesPerPlayer the count stops rising. The
// player is still recorded, they just cannot climb further. This is what
// stops one person filling the wall by repeating a known drawing line.
func creditDraw(who address) {
	i := findTrophy(who)
	if i < 0 {
		trophies = append(trophies, &Trophy{Player: who, Draws: 1})
		return
	}
	if trophies[i].Draws < maxTrophiesPerPlayer {
		trophies[i].Draws++
	}
}

// ---------------------------------------------------------------- the brain
//
// The search itself lives in gno.land/p/g1yut75tquzzx2d53zx4l5l679quvcp8s7m8uzkl/engine/v1, not here. That matters:
// the same proved-unbeatable code powers this realm and its misere sibling,
// and any other realm on Gno can import it rather than reimplement it badly.
//
// The package is deterministic — no randomness, no clock, no network — which
// is the whole reason it can live on a blockchain.

// toEngine converts the realm's board to the package's representation.
func toEngine(b [9]int) []int {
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

// houseMove is the friendly entry point: where does the gnome play?
//
// board is converted to the slice the package expects; the package never
// mutates the caller's state.
func houseMove(b [9]int) int {
	cell := engine.BestMove(rules, toEngine(b), engine.O)
	if cell < 0 || cell > 8 {
		return -1
	}
	return cell
}

// ---------------------------------------------------------------- guards
// Every one of these panics on a bad call. A panic aborts the transaction,
// so the caller is not charged for a move that could never be legal.

func assertGameExists(id int) *Game {
	if id < 0 || id >= len(games) {
		panic("no game with that id")
	}
	return games[id]
}

func assertSeat(g *Game) {
	if g.Player != unsafe.PreviousRealm().Address() {
		panic("this is not your game")
	}
}

func assertPlaying(g *Game) {
	if g.Status != StatusPlaying {
		panic("this game is already over")
	}
}

// ---------------------------------------------------------------- actions

// NewGame starts a fresh match between you and the House. You always move
// first. Returns the game ID.
func NewGame(_ realm) int {
	if len(games) >= maxGames {
		panic("the tavern is full — no new games can be started")
	}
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
//
// An illegal move panics, which reverts the whole transaction.
func Move(_ realm, id int, cell int) string {
	g := assertGameExists(id)
	assertSeat(g)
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
	g.Status = judge(g.Board)

	// The autopsy is NOT computed here. Analysis inside the transaction was
	// measured at 1,394,509,801 gas on the final move alone — a player would
	// need a billion-gas budget to finish a game of noughts and crosses, and a
	// wallet's default would fail. Analysis costs the player nothing when it
	// runs as a read, so it runs in Render(), which is a query.

	// If the game is still alive, the House takes its turn at once.
	if g.Status == StatusPlaying {
		reply := houseMove(g.Board)
		if reply >= 0 {
			g.Board[reply] = House
			g.History = append(g.History, reply)
			g.Moves++
			totalMoves++
			g.Status = judge(g.Board)
		}
	}

	settle(g)
	return verdict(g)
}

// Resign gives up. Counts as a loss.
func Resign(_ realm, id int) string {
	g := assertGameExists(id)
	assertSeat(g)
	assertPlaying(g)
	g.Status = StatusLost
	settle(g)
	return "you gave up. " + verdict(g)
}

// settle updates the counters exactly once, the first time a game ends, and
// runs the autopsy.
func settle(g *Game) {
	switch g.Status {
	case StatusWon:
		humanWins++
	case StatusLost:
		houseWins++
	case StatusDrawn:
		drawCount++
		creditDraw(g.Player)
	default:
		return
	}
	// Nothing expensive happens here on purpose.
	//
	// Scoring the game in this transaction was tried and measured at
	// 1,394,789,465 gas on the closing move — the client budgets 50M for a
	// normal move, so the game would have failed at exactly the moment it
	// ended. Analysis belongs in a read, where it is free.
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

// ---------------------------------------------------------------- machine API
// Render() is for humans reading gnoweb; these are for the web client, which
// talks to the chain over vm/qeval and needs values, not Markdown.
//
// Every entry point returns either a JSON document (the client parses it) or a
// complete HTML page (the client injects it). That split is deliberate: the
// client never re-implements game rules. Logic stays on chain, where it is
// public and provable, and the browser is a view.

// MatchJSON returns everything the web client needs about one game, including
// its autopsy once it is over.
//
// The autopsy is computed here, at read time, for the same reason Render does
// it lazily: vm/qeval is a query, so it costs the player no gas.
func MatchJSON(id int) string {
	if id < 0 || id >= len(games) {
		return "{\"error\":\"no such game\"}"
	}
	g := games[id]

	var board, history strings.Builder
	for i, v := range g.Board {
		if i > 0 {
			board.WriteString(",")
		}
		board.WriteString(strconv.Itoa(v))
	}
	for i, v := range g.History {
		if i > 0 {
			history.WriteString(",")
		}
		history.WriteString(strconv.Itoa(v))
	}

	ply, played, better := analyse(g)

	var sb strings.Builder
	sb.WriteString("{\"id\":" + strconv.Itoa(g.ID))
	sb.WriteString(",\"player\":\"" + g.Player.String() + "\"")
	sb.WriteString(",\"status\":" + strconv.Itoa(g.Status))
	sb.WriteString(",\"moves\":" + strconv.Itoa(g.Moves))
	sb.WriteString(",\"board\":[" + board.String() + "]")
	sb.WriteString(",\"history\":[" + history.String() + "]")
	sb.WriteString(",\"autopsy\":{\"ply\":" + strconv.Itoa(ply) +
		",\"played\":" + strconv.Itoa(played) +
		",\"better\":" + strconv.Itoa(better) + "}")
	sb.WriteString("}")
	return sb.String()
}

// LastGameFor returns the newest game id belonging to an address, or -1.
//
// The client calls this after NewGame() so a player who returns later lands
// back in their own game instead of starting a new one by accident.
func LastGameFor(who string) int {
	a := address(who)
	for i := len(games) - 1; i >= 0; i-- {
		if games[i].Player == a {
			return games[i].ID
		}
	}
	return -1
}

// RankedGame pairs a game with how long its player held the draw.
type RankedGame struct {
	ID     int
	Player string
	Status int
	Held   int // human plies survived before the draw died; HeldFull for a draw
}

// HeldFull is the score given to a game where the draw never died. It is
// higher than any achievable Held, so a draw always outranks a loss.
const HeldFull = 99

// RankJSON returns the leaderboard: how long each player held the draw against
// a perfect opponent.
//
// Why this metric, and not "fewest mistakes": against perfect play every
// suboptimal move loses the game outright, so *any* mistake ends the draw. That
// means a draw is indistinguishable from perfect play — every drawn game scores
// the same — and the only thing left to measure is how long a player survived
// before the draw died. Holding it until ply 8 is a better game than losing it
// at ply 3, and this board says so.
func RankJSON() string {
	rows := []RankedGame{}
	// Only the most recent rankWindow finished games are scored.
	//
	// Scoring is a search. Doing it for every finished game made this read
	// grow without bound: measured at 506ms with one finished game and 1202ms
	// with ten. At the 2000-game cap that is minutes, and the client would
	// simply time out. A fixed window keeps the read flat forever, and the
	// board is twenty rows anyway.
	seen := 0
	for i := len(games) - 1; i >= 0 && seen < rankWindow; i-- {
		g := games[i]
		if g.Status == StatusPlaying || len(g.History) == 0 {
			continue
		}
		seen++
		rows = append(rows, RankedGame{ID: g.ID, Player: g.Player.String(), Status: g.Status, Held: heldFor(g)})
	}
	// Insertion sort: stable, obvious, and the board is tiny. Held descending,
	// then the earlier game first so an older record is not pushed below a
	// newer tie.
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0; j-- {
			better := rows[j].Held > rows[j-1].Held ||
				(rows[j].Held == rows[j-1].Held && rows[j].ID < rows[j-1].ID)
			if !better {
				break
			}
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) > 20 {
		rows = rows[:20]
	}

	var sb strings.Builder
	sb.WriteString("[")
	for i, r := range rows {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("{\"id\":" + strconv.Itoa(r.ID) +
			",\"player\":\"" + r.Player + "\"" +
			",\"held\":" + strconv.Itoa(r.Held) +
			",\"status\":" + strconv.Itoa(r.Status) + "}")
	}
	sb.WriteString("]")
	return sb.String()
}

// heldFor reports how long the human held the draw.
//
// A draw is HeldFull. A loss is the ply at which the draw died, or the number
// of human moves played if there was no single turning point (for example a
// resignation). Computed at read time: it costs the caller no gas.
func heldFor(g *Game) int {
	if g.Status == StatusDrawn {
		return HeldFull
	}
	ply, _, _ := analyse(g)
	if ply == 0 {
		// No turning point recorded: credit the moves actually survived,
		// never more than HeldFull-1 so a loss can never tie a draw.
		if n := (len(g.History) + 1) / 2; n < HeldFull {
			return n
		}
		return HeldFull - 1
	}
	return ply
}

// AutopsyHTML returns just the autopsy block for a game, or an empty string
// when there is nothing to report.
//
// This exists so the web client never has to parse HTML. A client that string-
// indexes into a rendered page is a bug factory; a client that asks for exactly
// what it needs is not. The analysis itself stays on chain either way.
func AutopsyHTML(id int) string {
	if id < 0 || id >= len(games) {
		return ""
	}
	g := games[id]
	if g.Status == StatusPlaying {
		return ""
	}
	ply, played, better := analyse(g)

	if ply == 0 {
		if g.Status == StatusDrawn {
			return "<div class=\"autopsy good\"><h3>No turning point</h3>" +
				"<p>You held a draw against perfect play from the first move to the last. " +
				"There is no stronger result in this game.</p></div>"
		}
		return ""
	}
	return "<div class=\"autopsy\"><h3>The autopsy</h3>" +
		"<p>You played <b>square " + strconv.Itoa(played) + "</b> at ply " +
		strconv.Itoa(ply) + ". That is where the draw died.</p>" +
		"<p><b>Square " + strconv.Itoa(better) + "</b> held it.</p>" +
		"<p class=\"muted\">Computed by the same search that played the House. " +
		"Runs as a read: free to you, nothing written to the chain.</p></div>"
}

// GamePageHTML returns a finished game as a standalone page the client injects
// into the page. Markdown from Render() is for gnoweb; a browser wants HTML.
func GamePageHTML(id int) string {
	if id < 0 || id >= len(games) {
		return "<p>No such game.</p>"
	}
	g := games[id]
	ply, played, better := analyse(g)

	var sb strings.Builder
	sb.WriteString("<div class=\"card\">")
	sb.WriteString("<h2>Game #" + strconv.Itoa(g.ID) + "</h2>")
	sb.WriteString("<p class=\"muted\">" + statusWord(g.Status) + " · " + strconv.Itoa(g.Moves) + " plies</p>")
	sb.WriteString("<div class=\"board\">")
	for i := 0; i < 9; i++ {
		mark := ""
		switch g.Board[i] {
		case Me:
			mark = "X"
		case House:
			mark = "O"
		}
		cls := "cell"
		if g.Board[i] != Empty {
			cls += " taken"
		}
		if ply > 0 && i == better {
			cls += " best"
		}
		if ply > 0 && i == played {
			cls += " played"
		}
		sb.WriteString("<div class=\"" + cls + "\">" + mark + "</div>")
	}
	sb.WriteString("</div>")
	if ply > 0 {
		sb.WriteString("<div class=\"autopsy\">")
		sb.WriteString("<h3>The autopsy</h3>")
		sb.WriteString("<p>You played <b>square " + strconv.Itoa(played) + "</b> at ply " +
			strconv.Itoa(ply) + ". That is where the draw died.</p>")
		sb.WriteString("<p><b>Square " + strconv.Itoa(better) + "</b> held it.</p>")
		sb.WriteString("<p class=\"muted\">Computed by the same search that played the House. Runs as a read: free to you, nothing written to the chain.</p>")
		sb.WriteString("</div>")
	} else if g.Status == StatusDrawn {
		sb.WriteString("<div class=\"autopsy good\"><h3>No turning point</h3><p>You held a draw against perfect play from first move to last. There is no stronger result in this game.</p></div>")
	}
	sb.WriteString("</div>")
	return sb.String()
}

// ---------------------------------------------------------------- rendering
// Render turns this realm into a website on gnoweb. The `path` is whatever
// comes after the realm address, so one realm serves many pages:
//
//	/                     the lobby: ledger, trophy wall, recent games
//	/game/3               one board
//	/player/g1abc...      a player's full record
//	/help                 the rules
//
// Render runs as a *query*, not a transaction, so gnoweb is asking "what
// does this page look like?" with nobody signed in. We therefore never guess
// who is reading; pages are addressed by URL instead.

func Render(path string) string {
	parts := strings.Split(path, "/")

	switch {
	case len(parts) >= 2 && parts[0] == "game":
		id, err := strconv.Atoi(parts[1])
		if err != nil || id < 0 || id >= len(games) {
			return "# No such game\n\nBack to the [lobby](" + self() + ")."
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

// short trims an address for table display: g1jg8m…vsqf5
func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:7] + "…" + s[len(s)-5:]
}

// analyse runs the replay lazily, at read time.
//
// Render is a query: it costs the reader no gas and writes nothing. That makes
// it the right place to do the one expensive computation in this realm. The
// result is deterministic and depend only on history already on chain, so
// anyone can reproduce it — but no player is charged for it.
func analyse(g *Game) (ply, played, better int) {
	if g.Status == StatusPlaying || g.Status == StatusWon || len(g.History) == 0 {
		return 0, 0, 0
	}
	m, ok := engine.Analyse(rules, g.History)
	if !ok {
		return 0, 0, 0
	}
	return m.Ply, m.Played, m.Best
}

// autopsyReport renders the turning point of a finished game, or explains why
// there isn't one. This is the part of the realm worth reading after a loss.
func autopsyReport(g *Game) string {
	if g.Status == StatusPlaying {
		return ""
	}
	if g.Status == StatusWon {
		return ""
	}
	ply, played, better := analyse(g)
	if ply == 0 {
		if g.Status == StatusDrawn {
			return "## The autopsy\n\nNo turning point. You held a draw against perfect play " +
				"from the first move to the last. There is no stronger result in this game.\n\n"
		}
		return "## The autopsy\n\nNo single move to blame — this loss was not decided by one " +
			"turn, so the engine will not invent a culprit.\n\n"
	}

	var sb strings.Builder
	sb.WriteString("## The autopsy\n\n")
	sb.WriteString("You played **square " + strconv.Itoa(played) + "** at ply " +
		strconv.Itoa(ply) + ". That is where the draw died.\n\n")
	sb.WriteString("**Square " + strconv.Itoa(better) + "** held it.\n\n")
	sb.WriteString("Not an opinion — the same search that plays the House replays your game and " +
		"proves the line. Play square " + strconv.Itoa(better) + " there and every reply the " +
		"House has still draws. This analysis runs as a read: it is free to you and writes " +
		"nothing to the chain.\n\n")
	return sb.String()
}

func renderGame(g *Game) string {
	var sb strings.Builder
	sb.WriteString("# 🍺 Game #" + strconv.Itoa(g.ID) + "\n\n")
	sb.WriteString("**" + statusWord(g.Status) + "**\n\n")
	sb.WriteString(board(g.Board) + "\n\n")
	sb.WriteString("Seat: [`" + g.Player.String() + "`](" + self() + ":player/" +
		g.Player.String() + ") · Moves: " + strconv.Itoa(g.Moves) + "\n\n")
	sb.WriteString(verdict(g) + "\n\n")
	sb.WriteString(autopsyReport(g))
	if g.Status == StatusPlaying {
		sb.WriteString("Play on with `Move(" + strconv.Itoa(g.ID) + ", cell)` from the Actions tab.\n")
	}
	sb.WriteString("\n[Back to the lobby](" + self() + ")\n")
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
		sb.WriteString("*No games under this address. [Start one](" + self() + ":help).*\n")
		return sb.String()
	}

	sb.WriteString("| | |\n|---|---|\n")
	sb.WriteString("| Games | " + strconv.Itoa(len(mine)) + " |\n")
	sb.WriteString("| Draws (trophies) | " + strconv.Itoa(draws) + " |\n")
	sb.WriteString("| Losses | " + strconv.Itoa(losses) + " |\n")
	sb.WriteString("| Wins | " + strconv.Itoa(wins) + " |\n\n")

	for i := len(mine) - 1; i >= 0; i-- {
		g := mine[i]
		sb.WriteString("#### [Game #" + strconv.Itoa(g.ID) + "](" + self() + ":game/" +
			strconv.Itoa(g.ID) + ") — " + statusWord(g.Status) + "\n\n")
		sb.WriteString(board(g.Board) + "\n\n")
	}
	sb.WriteString("[Back to the lobby](" + self() + ")\n")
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

	// The trophy wall.
	sb.WriteString("### Those who bled the House\n\n")
	if len(trophies) == 0 {
		sb.WriteString("*Nobody yet. Be the first.*\n\n")
	} else {
		sb.WriteString("| Player | Draws |\n|---|---|\n")
		for i := 0; i < len(trophies); i++ {
			t := trophies[i]
			sb.WriteString("| [`" + short(t.Player) + "`](" + self() + ":player/" +
				t.Player.String() + ") | " + strconv.Itoa(t.Draws) + " |\n")
		}
		sb.WriteString("\n")
		sb.WriteString("*A player may hold at most " + strconv.Itoa(maxTrophiesPerPlayer) +
			" trophies. The wall cannot be farmed.*\n\n")
	}

	// The most recent finished games, newest first. Anyone can open these
	// and read the board without a wallet — spectating costs nothing.
	sb.WriteString("### Recent games\n\n")
	shown := 0
	for i := len(games) - 1; i >= 0 && shown < recentGames; i-- {
		if games[i].Status == StatusPlaying {
			continue
		}
		shown++
	}
	// Two passes: build a header first, then rows, so an empty list reads
	// properly instead of leaving a dangling table.
	var rows strings.Builder
	n := 0
	for i := len(games) - 1; i >= 0 && n < recentGames; i-- {
		g := games[i]
		if g.Status == StatusPlaying {
			continue
		}
		n++
		rows.WriteString("| [#" + strconv.Itoa(g.ID) + "](" + self() + ":game/" +
			strconv.Itoa(g.ID) + ") | `" + short(g.Player) + "` | " +
			statusWord(g.Status) + " |\n")
	}
	if n == 0 {
		sb.WriteString("*No finished games yet. The trophy wall is waiting.*\n\n")
	} else {
		sb.WriteString("| Game | Seat | Result |\n|---|---|---|\n")
		sb.WriteString(rows.String() + "\n")
	}

	sb.WriteString("---\n\n[How to play](" + self() + ":help)\n")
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
	sb.WriteString("wall on the lobby page.\n\n")
	sb.WriteString("### Watching, without a wallet\n\n")
	sb.WriteString("You do not need a wallet to watch. Open the lobby and click any ")
	sb.WriteString("game under **Recent games** — the board renders straight from chain ")
	sb.WriteString("state, read-only.\n\n")
	sb.WriteString("[Back to the lobby](" + self() + ")\n")
	return sb.String()
}
