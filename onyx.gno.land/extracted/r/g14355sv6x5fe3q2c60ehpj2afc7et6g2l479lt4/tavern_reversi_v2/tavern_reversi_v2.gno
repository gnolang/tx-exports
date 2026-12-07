// Package tavern_reversi_v2 is Tavern Reversi v2: the full v1 duel engine
// (unchanged behaviour) plus per-player match history, Elo history,
// achievements, player profiles, and a minimal tournament registry.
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
package tavern_reversi_v2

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
const realmWebPath = "/r/g14355sv6x5fe3q2c60ehpj2afc7et6g2l479lt4/tavern_reversi_v2"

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
	Addr          address
	Elo           int
	Wins          int
	Losses        int
	Draws         int
	Games         int
	CurrentStreak int // consecutive wins right now (a loss or draw resets it)
	BestStreak    int // best consecutive-win streak ever
}

// MatchRecord is one finished game from one player's perspective. It is
// stored per player so profiles, Elo history and achievements can all be
// derived from stored data without any extra bookkeeping at game end.
type MatchRecord struct {
	GameID      int
	Opponent    address
	Result      string // "win", "loss", or "draw"
	MyScore     int    // discs of the record owner's color at game end
	OppScore    int    // discs of the opponent's color at game end
	Wager       int64  // ugnot staked per player in this game (0 = free)
	EloAfter    int    // record owner's Elo immediately after this game
	MyEloBefore int    // record owner's Elo immediately before this game
	OpponentElo int    // opponent's Elo immediately before this game
	Resigned    bool   // true when the game ended by resignation
}

// Tournament is a minimal registry entry: a named event players join, the
// creator records results round by round, and a winner is declared at the
// end. It holds no funds and does not run games itself — it is a standings
// book for games played in this realm (or anywhere in the tavern).
type Tournament struct {
	ID         int
	Name       string
	Creator    address
	Status     int // 0 registering, 1 active, 2 finished
	MaxPlayers int
	Players    []address
	Winner     address
	Wins       map[address]int // tournament wins per player
}

// Tournament statuses.
const (
	TourneyRegistering = 0
	TourneyActive      = 1
	TourneyFinished    = 2
)

var games []*Game
var players map[address]*Player
var history map[address][]*MatchRecord
var tournaments []*Tournament

func ensureState() {
	if players == nil {
		players = make(map[address]*Player)
	}
	if history == nil {
		history = make(map[address][]*MatchRecord)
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
	endGameWithWinner(cur, g, g.addrOf(otherColor(color)), true)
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


// ---------------------------------------------------------------------------
// Tournaments (minimal registry: no funds, standings only)
// ---------------------------------------------------------------------------

func getTournament(tourneyID int) *Tournament {
	if tourneyID < 1 || tourneyID > len(tournaments) {
		panic("tournament not found")
	}
	return tournaments[tourneyID-1]
}

func tourneyHasPlayer(t *Tournament, addr address) bool {
	for _, a := range t.Players {
		if a == addr {
			return true
		}
	}
	return false
}

// CreateTournament opens a new tournament. The creator is automatically
// the first registered player. `maxPlayers` must be between 2 and 64.
// Returns the new tournament's ID.
func CreateTournament(cur realm, name string, maxPlayers int) int {
	ensureState()
	if name == "" {
		panic("tournament name cannot be empty")
	}
	if maxPlayers < 2 || maxPlayers > 64 {
		panic("max players must be between 2 and 64")
	}
	creator := cur.Previous().Address()
	getOrCreatePlayer(creator)
	t := &Tournament{
		ID:         len(tournaments) + 1,
		Name:       name,
		Creator:    creator,
		Status:     TourneyRegistering,
		MaxPlayers: maxPlayers,
		Players:    []address{creator},
		Wins:       make(map[address]int),
	}
	tournaments = append(tournaments, t)
	return t.ID
}

// JoinTournament registers the caller in a tournament that is still
// open for registration.
func JoinTournament(cur realm, tourneyID int) {
	ensureState()
	t := getTournament(tourneyID)
	if t.Status != TourneyRegistering {
		panic("tournament is not open for registration")
	}
	caller := cur.Previous().Address()
	if tourneyHasPlayer(t, caller) {
		panic("already registered in this tournament")
	}
	if len(t.Players) >= t.MaxPlayers {
		panic("tournament is full")
	}
	getOrCreatePlayer(caller)
	t.Players = append(t.Players, caller)
}

// StartTournament moves a tournament from registration to active. Only
// the creator can start it, and it needs at least 2 players.
func StartTournament(cur realm, tourneyID int) {
	ensureState()
	t := getTournament(tourneyID)
	if t.Status != TourneyRegistering {
		panic("tournament is not open for registration")
	}
	if cur.Previous().Address() != t.Creator {
		panic("only the tournament creator can start it")
	}
	if len(t.Players) < 2 {
		panic("tournament needs at least 2 players to start")
	}
	t.Status = TourneyActive
}

// RecordTournamentResult records one played match inside an active
// tournament. Only the creator records results, both players must be
// registered, and the winner must be one of the two players.
func RecordTournamentResult(cur realm, tourneyID int, playerA, playerB, winner address) {
	ensureState()
	t := getTournament(tourneyID)
	if t.Status != TourneyActive {
		panic("tournament is not active")
	}
	if cur.Previous().Address() != t.Creator {
		panic("only the tournament creator can record results")
	}
	if !tourneyHasPlayer(t, playerA) || !tourneyHasPlayer(t, playerB) {
		panic("both players must be registered in this tournament")
	}
	if playerA == playerB {
		panic("a player cannot play themself")
	}
	if winner != playerA && winner != playerB {
		panic("winner must be one of the two players")
	}
	t.Wins[winner]++
}

// FinishTournament closes an active tournament and declares its winner.
// Only the creator can finish it, and the winner must be registered.
func FinishTournament(cur realm, tourneyID int, winner address) {
	ensureState()
	t := getTournament(tourneyID)
	if t.Status != TourneyActive {
		panic("tournament is not active")
	}
	if cur.Previous().Address() != t.Creator {
		panic("only the tournament creator can finish it")
	}
	if !tourneyHasPlayer(t, winner) {
		panic("winner must be registered in this tournament")
	}
	t.Winner = winner
	t.Status = TourneyFinished
}

// endGame finishes a game by disc count: most discs wins, equal is a draw.
func endGame(cur realm, g *Game) {
	black := countDiscs(g.Board, Black)
	white := countDiscs(g.Board, White)
	if black == white {
		endGameWithWinner(cur, g, address(""), false)
		return
	}
	if black > white {
		endGameWithWinner(cur, g, g.Creator, false)
		return
	}
	endGameWithWinner(cur, g, g.Opponent, false)
}

// endGameWithWinner finalizes a game: records the result, updates Elo,
// stores a match record (with Elo before/after) for both players, and
// pays out the pot. `winner` is the zero address for a draw.
func endGameWithWinner(cur realm, g *Game, winner address, resigned bool) {
	if g.Status != StatusActive {
		panic("game is not active")
	}
	g.Status = StatusFinished
	if winner == address("") {
		g.IsDraw = true
	} else {
		g.Winner = winner
	}
	black := getOrCreatePlayer(g.Creator)
	white := getOrCreatePlayer(g.Opponent)
	blackBefore, whiteBefore := black.Elo, white.Elo
	blackScore := countDiscs(g.Board, Black)
	whiteScore := countDiscs(g.Board, White)
	applyElo(g)
	recordMatch(g, black, white, blackBefore, whiteBefore, blackScore, whiteScore, resigned)
	payOutWinnings(cur, g)
}

// resultFor returns "win", "loss", or "draw" from `me`'s perspective.
func resultFor(winner, me address, isDraw bool) string {
	if isDraw {
		return "draw"
	}
	if winner == me {
		return "win"
	}
	return "loss"
}

// recordMatch stores a MatchRecord for both players and updates their win
// streaks (a win extends the streak, a loss or draw resets it).
func recordMatch(g *Game, black, white *Player, blackBefore, whiteBefore, blackScore, whiteScore int, resigned bool) {
	ensureState()
	br := &MatchRecord{
		GameID: g.ID, Opponent: g.Opponent, Result: resultFor(g.Winner, g.Creator, g.IsDraw),
		MyScore: blackScore, OppScore: whiteScore, Wager: g.Wager,
		EloAfter: black.Elo, MyEloBefore: blackBefore, OpponentElo: whiteBefore, Resigned: resigned,
	}
	wr := &MatchRecord{
		GameID: g.ID, Opponent: g.Creator, Result: resultFor(g.Winner, g.Opponent, g.IsDraw),
		MyScore: whiteScore, OppScore: blackScore, Wager: g.Wager,
		EloAfter: white.Elo, MyEloBefore: whiteBefore, OpponentElo: blackBefore, Resigned: resigned,
	}
	history[g.Creator] = append(history[g.Creator], br)
	history[g.Opponent] = append(history[g.Opponent], wr)
	updateStreak(black, br.Result)
	updateStreak(white, wr.Result)
}

func updateStreak(p *Player, result string) {
	if result == "win" {
		p.CurrentStreak++
		if p.CurrentStreak > p.BestStreak {
			p.BestStreak = p.CurrentStreak
		}
		return
	}
	p.CurrentStreak = 0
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
// Profiles, match history, achievements (v2)
// ---------------------------------------------------------------------------

// PlayerProfile returns one player's profile as a single string:
// "address:elo:wins-losses-draws:games:currentStreak:bestStreak".
// It returns the default (1000 Elo, all zeros) for an address that has
// never played.
func PlayerProfile(addr address) string {
	elo, wins, losses, draws, games := initialElo, 0, 0, 0, 0
	streak, best := 0, 0
	if p := playerOf(addr); p != nil {
		elo, wins, losses, draws, games = p.Elo, p.Wins, p.Losses, p.Draws, p.Games
		streak, best = p.CurrentStreak, p.BestStreak
	}
	return string(addr) + ":" + strconv.Itoa(elo) + ":" +
		strconv.Itoa(wins) + "-" + strconv.Itoa(losses) + "-" + strconv.Itoa(draws) + ":" +
		strconv.Itoa(games) + ":" + strconv.Itoa(streak) + ":" + strconv.Itoa(best)
}

// PlayerStreak returns the player's current consecutive-win streak.
func PlayerStreak(addr address) int {
	if p := playerOf(addr); p != nil {
		return p.CurrentStreak
	}
	return 0
}

// PlayerBestStreak returns the player's best consecutive-win streak ever.
func PlayerBestStreak(addr address) int {
	if p := playerOf(addr); p != nil {
		return p.BestStreak
	}
	return 0
}

// PlayerHistoryCount returns how many finished games are recorded for `addr`.
func PlayerHistoryCount(addr address) int {
	ensureState()
	return len(history[addr])
}

// PlayerHistory returns `addr`'s finished games, oldest first, as
// "gameID:opponent:result:myScore-oppScore:wager:eloAfter;..." —
// result is "win", "loss", or "draw". Empty string when no games finished.
func PlayerHistory(addr address) string {
	ensureState()
	parts := make([]string, len(history[addr]))
	for i, r := range history[addr] {
		parts[i] = strconv.Itoa(r.GameID) + ":" + string(r.Opponent) + ":" + r.Result + ":" +
			strconv.Itoa(r.MyScore) + "-" + strconv.Itoa(r.OppScore) + ":" +
			strconv.Itoa(int(r.Wager)) + ":" + strconv.Itoa(r.EloAfter)
	}
	return strings.Join(parts, ";")
}

// PlayerEloHistory returns `addr`'s Elo after each finished game,
// comma-separated, oldest first. Empty string when no games finished.
func PlayerEloHistory(addr address) string {
	ensureState()
	parts := make([]string, len(history[addr]))
	for i, r := range history[addr] {
		parts[i] = strconv.Itoa(r.EloAfter)
	}
	return strings.Join(parts, ",")
}

// PlayerMatchResult returns the stored result ("win", "loss", "draw") of
// game `gameID` from `addr`'s perspective, or "" when `addr` has no
// finished record for that game.
func PlayerMatchResult(addr address, gameID int) string {
	ensureState()
	for _, r := range history[addr] {
		if r.GameID == gameID {
			return r.Result
		}
	}
	return ""
}

// achievementIDs lists every achievement in display order.
var achievementIDs = [7]string{
	"first_win", "win_streak_3", "win_streak_5", "tavern_regular",
	"shutout", "wager_win", "giant_killer",
}

// achievementsOf computes which achievements `addr` has unlocked, from
// stored match records and streaks:
//   - first_win: won at least one game
//   - win_streak_3 / win_streak_5: best win streak of 3 / 5
//   - tavern_regular: finished at least 10 games
//   - shutout: won a game 64-0 or better (opponent left with 0 discs)
//   - wager_win: won a wagered game
//   - giant_killer: beat an opponent rated higher than themself
func achievementsOf(addr address) []string {
	p := playerOf(addr)
	if p == nil {
		return nil
	}
	ensureState()
	shutout, wagerWin, giant := false, false, false
	for _, r := range history[addr] {
		if r.Result != "win" {
			continue
		}
		if r.OppScore == 0 {
			shutout = true
		}
		if r.Wager > 0 {
			wagerWin = true
		}
		if r.OpponentElo > r.MyEloBefore {
			giant = true
		}
	}
	unlocked := map[string]bool{
		"first_win":      p.Wins >= 1,
		"win_streak_3":   p.BestStreak >= 3,
		"win_streak_5":   p.BestStreak >= 5,
		"tavern_regular": p.Games >= 10,
		"shutout":        shutout,
		"wager_win":      wagerWin,
		"giant_killer":   giant,
	}
	var out []string
	for _, id := range achievementIDs {
		if unlocked[id] {
			out = append(out, id)
		}
	}
	return out
}

// PlayerAchievements returns `addr`'s unlocked achievements as a
// comma-separated list in display order, or "" when none are unlocked.
func PlayerAchievements(addr address) string {
	return strings.Join(achievementsOf(addr), ",")
}

// PlayerAchievementCount returns how many achievements `addr` has unlocked.
func PlayerAchievementCount(addr address) int {
	return len(achievementsOf(addr))
}

// HasAchievement reports whether `addr` has unlocked the achievement `id`.
// Unknown achievement ids return false.
func HasAchievement(addr address, id string) bool {
	for _, a := range achievementsOf(addr) {
		if a == id {
			return true
		}
	}
	return false
}

// AllAchievements returns every achievement id the realm defines,
// comma-separated, in display order.
func AllAchievements() string {
	return strings.Join(achievementIDs[:], ",")
}

// ---------------------------------------------------------------------------
// Tournament getters (v2)
// ---------------------------------------------------------------------------

// TournamentCount returns the number of tournaments ever created.
func TournamentCount() int { return len(tournaments) }

func TournamentName(tourneyID int) string    { return getTournament(tourneyID).Name }
func TournamentCreator(tourneyID int) address { return getTournament(tourneyID).Creator }
func TournamentStatus(tourneyID int) int     { return getTournament(tourneyID).Status }
func TournamentMaxPlayers(tourneyID int) int { return getTournament(tourneyID).MaxPlayers }
func TournamentWinner(tourneyID int) address { return getTournament(tourneyID).Winner }

// TournamentStatusString returns "registering", "active", or "finished".
func TournamentStatusString(tourneyID int) string {
	switch getTournament(tourneyID).Status {
	case TourneyRegistering:
		return "registering"
	case TourneyActive:
		return "active"
	case TourneyFinished:
		return "finished"
	}
	return "unknown"
}

// TournamentPlayerCount returns how many players are registered.
func TournamentPlayerCount(tourneyID int) int {
	return len(getTournament(tourneyID).Players)
}

// TournamentPlayers returns the registered players, comma-separated.
func TournamentPlayers(tourneyID int) string {
	t := getTournament(tourneyID)
	parts := make([]string, len(t.Players))
	for i, a := range t.Players {
		parts[i] = string(a)
	}
	return strings.Join(parts, ",")
}

// TournamentWins returns how many tournament matches `addr` has won.
func TournamentWins(tourneyID int, addr address) int {
	return getTournament(tourneyID).Wins[addr]
}

// TournamentStandings returns the standings as "address:wins;..." ordered
// by wins descending, then address ascending for ties.
func TournamentStandings(tourneyID int) string {
	t := getTournament(tourneyID)
	standing := make([]address, len(t.Players))
	copy(standing, t.Players)
	for i := 1; i < len(standing); i++ {
		for j := i; j > 0; j-- {
			a, b := standing[j], standing[j-1]
			if t.Wins[a] > t.Wins[b] || (t.Wins[a] == t.Wins[b] && a < b) {
				standing[j], standing[j-1] = standing[j-1], standing[j]
			} else {
				break
			}
		}
	}
	parts := make([]string, len(standing))
	for i, a := range standing {
		parts[i] = string(a) + ":" + strconv.Itoa(t.Wins[a])
	}
	return strings.Join(parts, ";")
}

// Tournaments returns all tournament IDs, comma-separated.
func Tournaments() string {
	ids := []string{}
	for _, t := range tournaments {
		ids = append(ids, strconv.Itoa(t.ID))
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
	out := "# 🍺 Tavern Reversi v2\n\n"
	out += "Welcome to the tavern! Challenge a rival to a game of **Reversi** —\n"
	out += "outflank their discs, own the board, and climb the leaderboard.\n\n"
	out += "v2 adds **player profiles** (`PlayerProfile`), **match history**\n"
	out += "(`PlayerHistory`, `PlayerEloHistory`), **achievements**\n"
	out += "(`PlayerAchievements`), and **tournaments** below. Every v1 function\n"
	out += "still works exactly as before.\n\n"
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
	out += "\n## Tournaments\n\n"
	found = false
	for _, t := range tournaments {
		found = true
		line := "- **" + t.Name + "** (tournament " + strconv.Itoa(t.ID) + ") — " + TournamentStatusString(t.ID) + " — " + strconv.Itoa(len(t.Players)) + "/" + strconv.Itoa(t.MaxPlayers) + " players"
		if t.Status == TourneyFinished {
			line += " — 🏆 " + shortAddr(t.Winner)
		}
		out += line + "\n"
	}
	if !found {
		out += "_No tournaments yet — create one with CreateTournament!_\n"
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
