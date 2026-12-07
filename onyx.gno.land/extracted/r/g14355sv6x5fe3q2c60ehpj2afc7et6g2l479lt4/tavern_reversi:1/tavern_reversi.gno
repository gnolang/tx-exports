// Package tavern_reversi implements on-chain Reversi (Othello) duels for the
// Gnome Tavern Hackathon.
//
// Two players play a full game of Reversi on an 8x8 board: legal-move
// validation, flipping in all 8 directions, automatic and explicit passes,
// resignation, endgame scoring, an Elo leaderboard, and an optional GNOT
// wager held in escrow by the realm.
//
// Wager safety: the creator stakes `wager` ugnot when creating a game and the
// joiner must match it exactly. Coins only ever leave the realm in two
// places — the game-end payout (winner takes the pot, a draw splits it
// 50/50) and the creator's refund when cancelling an open game — and always
// for exactly the amounts that game escrowed, so no game can ever drain
// another game's pot.
//
// Payment verification follows the effective-gno rule: every function that
// accepts coins requires the caller to be a direct EOA call
// (cur.Previous().IsUserCall()) AND checks unsafe.OriginSend() against the
// exact expected amount. The two checks stay paired: OriginSend alone can
// describe coins an intermediate realm already spent.
package tavern_reversi

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"strings"
)

// Cell values.
const (
	Empty = 0
	Black = 1
	White = 2
)

// Game statuses.
const (
	StatusOpen      = 0 // waiting for an opponent
	StatusActive    = 1 // both players joined, game in progress
	StatusFinished  = 2 // ended: win, draw, or resignation
	StatusCancelled = 3 // creator cancelled before anyone joined
)

// Elo parameters: every player starts at 1000, K-factor 32.
const (
	initialElo = 1000
	eloK       = 32
)

// denom is the only coin this realm accepts or pays out.
const denom = "ugnot"

// realmWebPath is this realm's gnoweb path, used to build links between
// Render pages. Per-game pages use gnoweb's ":args" syntax, e.g.
// /r/<addr>/tavern_reversi:4 renders game 4 (a "/4" suffix would be
// treated as a subpackage, not a Render argument).
const realmWebPath = "/r/g14355sv6x5fe3q2c60ehpj2afc7et6g2l479lt4/tavern_reversi"

// files are the column letters a-h, used to render coordinates like "d3".
var files = [8]string{"a", "b", "c", "d", "e", "f", "g", "h"}

// directions are the 8 lines a disc can flip along.
var directions = [8][2]int{
	{-1, -1}, {0, -1}, {1, -1},
	{-1, 0}, {1, 0},
	{-1, 1}, {0, 1}, {1, 1},
}

// Game is one Reversi duel. Board is row-major: index y*8+x, x = file 0..7
// (a..h), y = rank 0..7 (1..8). The creator plays Black and moves first;
// the joiner plays White.
type Game struct {
	ID        int
	Creator   address
	Opponent  address
	Wager     int64 // ugnot staked per player (0 = free game)
	Status    int
	Board     []int
	Turn      int // Black or White
	Winner    address // zero address when the game is a draw
	IsDraw    bool
	Moves     int
	PassCount int     // consecutive passes (resets on any successful move)
	LastPass  address // who passed most recently (zero address if none)
	LastMove  string  // coordinate of the last move, e.g. "d3"
}

// Player is one address's record on the leaderboard.
type Player struct {
	Addr   address
	Elo    int
	Wins   int
	Losses int
	Draws  int
	Games  int
}

var games []*Game
var players map[address]*Player

func ensureState() {
	if players == nil {
		players = make(map[address]*Player)
	}
}

func getGame(gameID int) *Game {
	if gameID < 1 || gameID > len(games) {
		panic("game not found")
	}
	return games[gameID-1]
}

// ---------------------------------------------------------------------------
// Board helpers (pure functions, no realm state)
// ---------------------------------------------------------------------------

func cellIndex(x, y int) int { return y*8 + x }

func onBoard(x, y int) bool { return x >= 0 && x < 8 && y >= 0 && y < 8 }

func otherColor(color int) int {
	if color == Black {
		return White
	}
	return Black
}

func colorName(color int) string {
	if color == Black {
		return "Black"
	}
	return "White"
}

func coordName(x, y int) string {
	return files[x] + strconv.Itoa(y+1)
}

// newBoard returns the standard initial position: White on d4 and e5,
// Black on d5 and e4.
func newBoard() []int {
	b := make([]int, 64)
	b[cellIndex(3, 3)] = White // d4
	b[cellIndex(4, 3)] = Black // e4
	b[cellIndex(3, 4)] = Black // d5
	b[cellIndex(4, 4)] = White // e5
	return b
}

// canFlip reports whether playing at (x, y) flips at least one disc along
// a single direction. Unlike flipsInDirection it allocates nothing, so the
// hot paths (hasLegalMove, board hints) stay cheap in gas.
func canFlip(b []int, x, y, dx, dy, color int) bool {
	opp := otherColor(color)
	cx, cy := x+dx, y+dy
	seen := false
	for onBoard(cx, cy) && b[cellIndex(cx, cy)] == opp {
		seen = true
		cx += dx
		cy += dy
	}
	return seen && onBoard(cx, cy) && b[cellIndex(cx, cy)] == color
}

// isLegalMove reports whether (x, y) is a legal move for `color`.
func isLegalMove(b []int, x, y, color int) bool {
	if !onBoard(x, y) || b[cellIndex(x, y)] != Empty {
		return false
	}
	for _, d := range directions {
		if canFlip(b, x, y, d[0], d[1], color) {
			return true
		}
	}
	return false
}

// flipsInDirection returns the opponent discs that would flip if `color`
// played at (x, y) along one direction, or nil when the line does not end
// in one of `color`'s own discs.
func flipsInDirection(b []int, x, y, dx, dy, color int) [][2]int {
	var flipped [][2]int
	opp := otherColor(color)
	cx, cy := x+dx, y+dy
	for onBoard(cx, cy) && b[cellIndex(cx, cy)] == opp {
		flipped = append(flipped, [2]int{cx, cy})
		cx += dx
		cy += dy
	}
	if len(flipped) > 0 && onBoard(cx, cy) && b[cellIndex(cx, cy)] == color {
		return flipped
	}
	return nil
}

// flipsFor returns every disc a move at (x, y) would flip, across all 8
// directions. It is empty for an occupied or off-board square, or when the
// move flips nothing (i.e. the move is illegal).
func flipsFor(b []int, x, y, color int) [][2]int {
	if !onBoard(x, y) || b[cellIndex(x, y)] != Empty {
		return nil
	}
	var all [][2]int
	for _, d := range directions {
		all = append(all, flipsInDirection(b, x, y, d[0], d[1], color)...)
	}
	return all
}

// legalMoves returns every legal move for `color`, in row-major order.
func legalMoves(b []int, color int) [][2]int {
	var moves [][2]int
	for y := 0; y < 8; y++ {
		for x := 0; x < 8; x++ {
			if len(flipsFor(b, x, y, color)) > 0 {
				moves = append(moves, [2]int{x, y})
			}
		}
	}
	return moves
}

// hasLegalMove short-circuits on the first legal move instead of
// enumerating them all (legalMoves is only for display / queries).
func hasLegalMove(b []int, color int) bool {
	for y := 0; y < 8; y++ {
		for x := 0; x < 8; x++ {
			if isLegalMove(b, x, y, color) {
				return true
			}
		}
	}
	return false
}

func countDiscs(b []int, color int) int {
	n := 0
	for _, c := range b {
		if c == color {
			n++
		}
	}
	return n
}

func isBoardFull(b []int) bool {
	for _, c := range b {
		if c == Empty {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// Player helpers
// ---------------------------------------------------------------------------

func getOrCreatePlayer(addr address) *Player {
	ensureState()
	p, ok := players[addr]
	if !ok {
		p = &Player{Addr: addr, Elo: initialElo}
		players[addr] = p
	}
	return p
}

func playerOf(addr address) *Player {
	ensureState()
	return players[addr]
}

// colorOf returns Black for the creator, White for the opponent, and Empty
// for anyone else.
func (g *Game) colorOf(addr address) int {
	if addr == g.Creator {
		return Black
	}
	if addr == g.Opponent {
		return White
	}
	return Empty
}

func (g *Game) addrOf(color int) address {
	if color == Black {
		return g.Creator
	}
	return g.Opponent
}

// ---------------------------------------------------------------------------
// Payments
// ---------------------------------------------------------------------------

// requireExactSend verifies the caller is a direct EOA call and that the
// coins attached to the transaction are exactly `amount` ugnot — or nothing
// at all when amount is 0. The IsUserCall guard and the OriginSend amount
// check must stay paired (see the package comment).
func requireExactSend(cur realm, amount int64) {
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user (maketx call)")
	}
	sent := unsafe.OriginSend()
	if amount == 0 {
		if len(sent) != 0 {
			panic("free game: do not send coins")
		}
		return
	}
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != amount {
		panic("must send exactly the wager in ugnot")
	}
}

// payOut sends `amount` ugnot from this realm to `to`. It is only ever
// called with amounts a game has escrowed (a game-end payout or a
// cancellation refund), never with an arbitrary amount.
func payOut(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// splitPot divides a pot between creator and opponent 50/50. When the pot
// is odd, the 1 ugnot remainder goes to the creator. (With matched stakes
// the pot is always even, so the remainder rule is defensive — but it is
// implemented and tested anyway.)
func splitPot(pot int64) (creatorShare, opponentShare int64) {
	half := pot / 2
	return half + pot%2, half
}

// ---------------------------------------------------------------------------
// Game lifecycle
// ---------------------------------------------------------------------------

// CreateGame opens a new game. `wager` is the stake in ugnot per player;
// 0 means a free game. With wager > 0 the creator must attach exactly that
// amount to the call. Returns the new game's ID.
func CreateGame(cur realm, wager int64) int {
	ensureState()
	if wager < 0 {
		panic("wager cannot be negative")
	}
	requireExactSend(cur, wager)
	creator := cur.Previous().Address()
	getOrCreatePlayer(creator)
	g := &Game{
		ID:      len(games) + 1,
		Creator: creator,
		Wager:   wager,
		Status:  StatusOpen,
		Board:   newBoard(),
		Turn:    Black,
	}
	games = append(games, g)
	return g.ID
}

// JoinGame joins an open game as White. The joiner must match the creator's
// wager exactly (or send nothing for a free game). The game starts with
// Black (the creator) to move.
func JoinGame(cur realm, gameID int) {
	ensureState()
	g := getGame(gameID)
	if g.Status != StatusOpen {
		panic("game is not open")
	}
	caller := cur.Previous().Address()
	if caller == g.Creator {
		panic("creator cannot join their own game")
	}
	requireExactSend(cur, g.Wager)
	getOrCreatePlayer(caller)
	g.Opponent = caller
	g.Status = StatusActive
	g.Turn = Black
}

// MakeMove plays a disc at (x, y) for the player whose turn it is. It
// panics unless the move is legal (flips at least one opponent disc).
// Returns the number of discs flipped. After the move, if the next player
// has no legal move they pass automatically; if neither player can move,
// the game ends.
func MakeMove(cur realm, gameID int, x, y int) int {
	ensureState()
	g := getGame(gameID)
	if g.Status != StatusActive {
		panic("game is not active")
	}
	caller := cur.Previous().Address()
	color := g.colorOf(caller)
	if color == Empty {
		panic("only the two players can move in this game")
	}
	if color != g.Turn {
		panic("not your turn")
	}
	if !onBoard(x, y) {
		panic("move is off the board")
	}
	flips := flipsFor(g.Board, x, y, color)
	if len(flips) == 0 {
		panic("illegal move: must flip at least one disc")
	}
	applyMove(g, x, y, color, flips)
	advanceTurn(cur, g)
	return len(flips)
}

func applyMove(g *Game, x, y, color int, flips [][2]int) {
	g.Board[cellIndex(x, y)] = color
	for _, f := range flips {
		g.Board[cellIndex(f[0], f[1])] = color
	}
	g.Moves++
	g.LastMove = coordName(x, y)
	g.PassCount = 0
}

// advanceTurn moves play to the next player after a successful move. A
// player with no legal move passes automatically; if neither player can
// move, the game ends.
func advanceTurn(cur realm, g *Game) {
	if isBoardFull(g.Board) {
		endGame(cur, g)
		return
	}
	next := otherColor(g.Turn)
	g.Turn = next
	if hasLegalMove(g.Board, next) {
		return
	}
	// Next player has no legal move: automatic pass.
	g.LastPass = g.addrOf(next)
	g.PassCount++
	g.Turn = otherColor(next)
	if hasLegalMove(g.Board, g.Turn) {
		return
	}
	// Neither player can move: game over.
	g.LastPass = g.addrOf(g.Turn)
	g.PassCount++
	endGame(cur, g)
}

// Pass explicitly passes the turn. It is only allowed when the player whose
// turn it is has no legal moves; otherwise it panics.
func Pass(cur realm, gameID int) {
	ensureState()
	g := getGame(gameID)
	if g.Status != StatusActive {
		panic("game is not active")
	}
	caller := cur.Previous().Address()
	color := g.colorOf(caller)
	if color == Empty {
		panic("only the two players can pass in this game")
	}
	if color != g.Turn {
		panic("not your turn")
	}
	if hasLegalMove(g.Board, color) {
		panic("you have legal moves; pass is not allowed")
	}
	g.LastPass = caller
	g.PassCount++
	other := otherColor(g.Turn)
	g.Turn = other
	if hasLegalMove(g.Board, other) {
		return
	}
	g.LastPass = g.addrOf(other)
	g.PassCount++
	endGame(cur, g)
}

// Resign forfeits the game; the opponent wins.
func Resign(cur realm, gameID int) {
	ensureState()
	g := getGame(gameID)
	if g.Status != StatusActive {
		panic("game is not active")
	}
	caller := cur.Previous().Address()
	color := g.colorOf(caller)
	if color == Empty {
		panic("only the two players can resign this game")
	}
	endGameWithWinner(cur, g, g.addrOf(otherColor(color)))
}

// CancelGame cancels an open (not yet joined) game. A wagered game's stake
// is refunded to the creator in full. An active or finished game cannot be
// cancelled.
func CancelGame(cur realm, gameID int) {
	ensureState()
	g := getGame(gameID)
	if g.Status != StatusOpen {
		panic("only an open game can be cancelled")
	}
	caller := cur.Previous().Address()
	if caller != g.Creator {
		panic("only the creator can cancel this game")
	}
	if g.Wager > 0 {
		payOut(cur, g.Creator, g.Wager)
	}
	g.Status = StatusCancelled
}

// endGame finishes a game by disc count: most discs wins, equal is a draw.
func endGame(cur realm, g *Game) {
	black := countDiscs(g.Board, Black)
	white := countDiscs(g.Board, White)
	if black == white {
		endGameWithWinner(cur, g, address(""))
		return
	}
	if black > white {
		endGameWithWinner(cur, g, g.Creator)
		return
	}
	endGameWithWinner(cur, g, g.Opponent)
}

// endGameWithWinner finalizes a game: records the result, updates Elo, and
// pays out the pot. `winner` is the zero address for a draw.
func endGameWithWinner(cur realm, g *Game, winner address) {
	if g.Status != StatusActive {
		panic("game is not active")
	}
	g.Status = StatusFinished
	if winner == address("") {
		g.IsDraw = true
	} else {
		g.Winner = winner
	}
	applyElo(g)
	payOutWinnings(cur, g)
}

// payOutWinnings settles the pot: the winner takes all, a draw splits it
// 50/50 (odd remainder to the creator). Free games pay nothing.
func payOutWinnings(cur realm, g *Game) {
	if g.Wager <= 0 {
		return
	}
	pot := 2 * g.Wager
	if g.IsDraw {
		creatorShare, opponentShare := splitPot(pot)
		payOut(cur, g.Creator, creatorShare)
		payOut(cur, g.Opponent, opponentShare)
		return
	}
	payOut(cur, g.Winner, pot)
}

// ---------------------------------------------------------------------------
// Elo
// ---------------------------------------------------------------------------

func expectedScore(ra, rb int) float64 {
	return 1.0 / (1.0 + math.Pow(10, float64(rb-ra)/400.0))
}

// applyElo updates both players' ratings (K=32) and W/L/D records for a
// finished game.
func applyElo(g *Game) {
	black := getOrCreatePlayer(g.Creator)
	white := getOrCreatePlayer(g.Opponent)
	var result float64 // from Black's perspective: 1 win, 0.5 draw, 0 loss
	if g.IsDraw {
		result = 0.5
	} else if g.Winner == g.Creator {
		result = 1.0
	} else {
		result = 0.0
	}
	eb := expectedScore(black.Elo, white.Elo)
	ew := expectedScore(white.Elo, black.Elo)
	black.Elo += int(math.Floor(eloK*(result-eb) + 0.5))
	white.Elo += int(math.Floor(eloK*((1.0-result)-ew) + 0.5))
	if g.IsDraw {
		black.Draws++
		white.Draws++
	} else if g.Winner == g.Creator {
		black.Wins++
		white.Losses++
	} else {
		white.Wins++
		black.Losses++
	}
	black.Games++
	white.Games++
}

// ---------------------------------------------------------------------------
// Queries (read-only; safe to call via vm/qeval or gnoweb)
// ---------------------------------------------------------------------------

// GameCount returns the number of games ever created.
func GameCount() int { return len(games) }

// PlayerCount returns the number of distinct players seen.
func PlayerCount() int {
	ensureState()
	return len(players)
}

func GameCreator(gameID int) address  { return getGame(gameID).Creator }
func GameOpponent(gameID int) address { return getGame(gameID).Opponent }
func GameWager(gameID int) int64      { return getGame(gameID).Wager }
func GameStatus(gameID int) int       { return getGame(gameID).Status }
func GameTurn(gameID int) int         { return getGame(gameID).Turn }
func GameWinner(gameID int) address   { return getGame(gameID).Winner }
func GameIsDraw(gameID int) bool      { return getGame(gameID).IsDraw }
func GameMoves(gameID int) int        { return getGame(gameID).Moves }
func GamePassCount(gameID int) int    { return getGame(gameID).PassCount }
func GameLastPass(gameID int) address { return getGame(gameID).LastPass }
func GameLastMove(gameID int) string  { return getGame(gameID).LastMove }

// GameStatusString returns "open", "active", "finished", or "cancelled".
func GameStatusString(gameID int) string {
	switch getGame(gameID).Status {
	case StatusOpen:
		return "open"
	case StatusActive:
		return "active"
	case StatusFinished:
		return "finished"
	case StatusCancelled:
		return "cancelled"
	}
	return "unknown"
}

// GameTurnColor returns "black" or "white" for the player to move.
func GameTurnColor(gameID int) string {
	return colorName(getGame(gameID).Turn)
}

// GameBoard returns the board as a 64-character string of '0' (empty), '1'
// (black), '2' (white), in row-major order (a1 first, h8 last).
func GameBoard(gameID int) string {
	g := getGame(gameID)
	out := ""
	for _, c := range g.Board {
		out += strconv.Itoa(c)
	}
	return out
}

// GameDiscCount returns how many discs of `color` (Black=1, White=2) are
// on the board.
func GameDiscCount(gameID int, color int) int {
	return countDiscs(getGame(gameID).Board, color)
}

// LegalMoves returns the legal moves for `color` (Black=1, White=2) as a
// comma-separated list of coordinates ("d3,f5"), or "" when there are none.
func LegalMoves(gameID int, color int) string {
	g := getGame(gameID)
	moves := legalMoves(g.Board, color)
	parts := make([]string, len(moves))
	for i, m := range moves {
		parts[i] = coordName(m[0], m[1])
	}
	return strings.Join(parts, ",")
}

// PlayerElo returns the Elo of `addr`, or 1000 for an address that has
// never played.
func PlayerElo(addr address) int {
	if p := playerOf(addr); p != nil {
		return p.Elo
	}
	return initialElo
}

func PlayerWins(addr address) int {
	if p := playerOf(addr); p != nil {
		return p.Wins
	}
	return 0
}

func PlayerLosses(addr address) int {
	if p := playerOf(addr); p != nil {
		return p.Losses
	}
	return 0
}

func PlayerDraws(addr address) int {
	if p := playerOf(addr); p != nil {
		return p.Draws
	}
	return 0
}

func PlayerGames(addr address) int {
	if p := playerOf(addr); p != nil {
		return p.Games
	}
	return 0
}

func PlayerExists(addr address) bool { return playerOf(addr) != nil }

// playerLess orders players for the leaderboard: Elo desc, then wins desc,
// then losses asc, then address asc (deterministic tiebreak).
func playerLess(a, b *Player) bool {
	if a.Elo != b.Elo {
		return a.Elo > b.Elo
	}
	if a.Wins != b.Wins {
		return a.Wins > b.Wins
	}
	if a.Losses != b.Losses {
		return a.Losses < b.Losses
	}
	return a.Addr < b.Addr
}

func sortedPlayers() []*Player {
	list := make([]*Player, 0, len(players))
	for _, p := range players {
		list = append(list, p)
	}
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && playerLess(list[j], list[j-1]); j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
	return list
}

// Leaderboard returns the top `top` players as
// "address:elo:wins-losses-draws;..." ordered by Elo descending. Pass 0
// (or a number larger than the player count) for the full list.
func Leaderboard(top int) string {
	ensureState()
	list := sortedPlayers()
	if top <= 0 || top > len(list) {
		top = len(list)
	}
	parts := make([]string, top)
	for i := 0; i < top; i++ {
		p := list[i]
		parts[i] = string(p.Addr) + ":" + strconv.Itoa(p.Elo) + ":" +
			strconv.Itoa(p.Wins) + "-" + strconv.Itoa(p.Losses) + "-" + strconv.Itoa(p.Draws)
	}
	return strings.Join(parts, ";")
}

func gamesByStatus(status int) string {
	ids := []string{}
	for _, g := range games {
		if g.Status == status {
			ids = append(ids, strconv.Itoa(g.ID))
		}
	}
	return strings.Join(ids, ",")
}

// OpenGames returns the IDs of games waiting for an opponent, comma-separated.
func OpenGames() string { return gamesByStatus(StatusOpen) }

// ActiveGames returns the IDs of games in progress, comma-separated.
func ActiveGames() string { return gamesByStatus(StatusActive) }

// FinishedGames returns the IDs of finished games, comma-separated.
func FinishedGames() string { return gamesByStatus(StatusFinished) }

// GamesOf returns the IDs of all games (any status) involving `addr`,
// comma-separated.
func GamesOf(addr address) string {
	ids := []string{}
	for _, g := range games {
		if g.Creator == addr || g.Opponent == addr {
			ids = append(ids, strconv.Itoa(g.ID))
		}
	}
	return strings.Join(ids, ",")
}

// ---------------------------------------------------------------------------
// Render (gnoweb)
// ---------------------------------------------------------------------------

// Render returns the realm's markdown page. With no path (or a path that is
// not a game ID) it renders the tavern overview: open challenges, active
// games, and the leaderboard. With a numeric path it renders that game in
// full. The path is never echoed into the output.
func Render(path string) string {
	ensureState()
	path = strings.TrimPrefix(path, "/")
	if id, err := strconv.Atoi(path); err == nil {
		if id >= 1 && id <= len(games) {
			return renderGame(games[id-1])
		}
	}
	return renderHome()
}

func boardCell(g *Game, x, y int) string {
	v := g.Board[cellIndex(x, y)]
	if v == Black {
		return "⚫"
	}
	if v == White {
		return "⚪"
	}
	if g.Status == StatusActive && isLegalMove(g.Board, x, y, g.Turn) {
		return "•"
	}
	return "·"
}

func renderBoard(g *Game) string {
	out := "|   | a | b | c | d | e | f | g | h |\n"
	out += "|---|---|---|---|---|---|---|---|---|\n"
	for y := 7; y >= 0; y-- {
		out += "| " + strconv.Itoa(y+1) + " |"
		for x := 0; x < 8; x++ {
			out += " " + boardCell(g, x, y) + " |"
		}
		out += "\n"
	}
	return out
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) > 12 {
		return s[:6] + "…" + s[len(s)-4:]
	}
	return s
}

func statusLine(g *Game) string {
	switch g.Status {
	case StatusOpen:
		return "Open — waiting for an opponent"
	case StatusActive:
		return "Active — " + colorName(g.Turn) + " to move"
	case StatusFinished:
		if g.IsDraw {
			return "Finished — draw"
		}
		return "Finished — " + colorName(g.colorOf(g.Winner)) + " (" + shortAddr(g.Winner) + ") wins"
	case StatusCancelled:
		return "Cancelled"
	}
	return "Unknown"
}

func renderGame(g *Game) string {
	black := countDiscs(g.Board, Black)
	white := countDiscs(g.Board, White)
	out := "# 🍺 Tavern Reversi — Game " + strconv.Itoa(g.ID) + "\n\n"
	out += "**Black (⚫):** " + shortAddr(g.Creator) + " — " + strconv.Itoa(black) + " discs\n\n"
	if g.Opponent == address("") {
		out += "**White (⚪):** _waiting for an opponent_\n\n"
	} else {
		out += "**White (⚪):** " + shortAddr(g.Opponent) + " — " + strconv.Itoa(white) + " discs\n\n"
	}
	out += "**Status:** " + statusLine(g) + "\n\n"
	if g.Wager > 0 {
		out += "**Wager:** " + strconv.Itoa(int(g.Wager)) + " ugnot per player (pot " + strconv.Itoa(int(2*g.Wager)) + " ugnot)\n\n"
	} else {
		out += "**Wager:** free game\n\n"
	}
	out += "**Moves played:** " + strconv.Itoa(g.Moves) + "\n\n"
	if g.LastMove != "" {
		out += "**Last move:** " + g.LastMove + "\n\n"
	}
	if g.LastPass != address("") {
		out += "⏭️ " + shortAddr(g.LastPass) + " passed (no legal moves).\n\n"
	}
	out += renderBoard(g)
	out += "\n• = legal move for the player to move. ⚫ Black moves first.\n\n"
	out += "[← Back to the tavern](" + realmWebPath + ")\n"
	return out
}

func renderHome() string {
	out := "# 🍺 Tavern Reversi\n\n"
	out += "Welcome to the tavern! Challenge a rival to a game of **Reversi** —\n"
	out += "outflank their discs, own the board, and climb the leaderboard.\n\n"
	out += "## How to play\n\n"
	out += "1. **CreateGame(wager)** — open a challenge. `wager` is the stake in ugnot per player (`0` = free game). A wagered game needs the exact stake attached to the call.\n\n"
	out += "2. **JoinGame(gameID)** — join an open challenge, matching the wager exactly. Black (the creator) moves first.\n\n"
	out += "3. **MakeMove(gameID, x, y)** — play a disc at file `x` (0=a … 7=h) and rank `y` (0=1 … 7=8). The move must flip at least one opponent disc.\n\n"
	out += "4. **Pass(gameID)** — only when you have no legal moves. **Resign(gameID)** — forfeit; your opponent wins.\n\n"
	out += "The game ends when the board is full or neither player can move. Most discs wins; a tie is a draw. The winner takes the whole pot; a draw splits it 50/50.\n\n"
	out += "Every finished game updates both players' **Elo** (start 1000, K=32).\n\n"
	out += "## Open challenges\n\n"
	found := false
	for _, g := range games {
		if g.Status != StatusOpen {
			continue
		}
		found = true
		wager := "free"
		if g.Wager > 0 {
			wager = strconv.Itoa(int(g.Wager)) + " ugnot"
		}
		out += "- **Game " + strconv.Itoa(g.ID) + "** — " + shortAddr(g.Creator) + " — " + wager + " — [play](" + realmWebPath + ":" + strconv.Itoa(g.ID) + ")\n"
	}
	if !found {
		out += "_No open challenges right now — create one!_\n"
	}
	out += "\n## Active games\n\n"
	found = false
	for _, g := range games {
		if g.Status != StatusActive {
			continue
		}
		found = true
		out += "- **Game " + strconv.Itoa(g.ID) + "** — " + shortAddr(g.Creator) + " (⚫) vs " + shortAddr(g.Opponent) + " (⚪) — " + colorName(g.Turn) + " to move — [watch](" + realmWebPath + ":" + strconv.Itoa(g.ID) + ")\n"
	}
	if !found {
		out += "_No games in progress._\n"
	}
	out += "\n## Leaderboard\n\n"
	list := sortedPlayers()
	if len(list) == 0 {
		out += "_No players yet — be the first to play!_\n"
		return out
	}
	out += "| # | Player | Elo | W | L | D |\n"
	out += "|---|---|---|---|---|---|\n"
	top := len(list)
	if top > 10 {
		top = 10
	}
	for i := 0; i < top; i++ {
		p := list[i]
		medal := strconv.Itoa(i + 1)
		if i == 0 {
			medal = "🥇"
		} else if i == 1 {
			medal = "🥈"
		} else if i == 2 {
			medal = "🥉"
		}
		out += "| " + medal + " | " + shortAddr(p.Addr) + " | " + strconv.Itoa(p.Elo) + " | " + strconv.Itoa(p.Wins) + " | " + strconv.Itoa(p.Losses) + " | " + strconv.Itoa(p.Draws) + " |\n"
	}
	return out
}
