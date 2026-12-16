// Package dojo lets anyone play Go against the chain itself. The opponent is
// p/engine running inside the Gno VM: it answers each move in the same
// transaction, so there is no server, no bot key and nothing that can go
// offline. Games use the rules of p/goban (captures, suicide, simple ko,
// positional superko) on a 9x9 board and end after two passes, scored by area
// with every stone on the board counted as alive (Tromp-Taylor style), so the
// result needs no agreement and anyone can recompute it.
//
// The exported getters return values and copies. In Gno a method called on a
// stored object may write to the realm that stores it, so a getter that handed
// out the live *goban.Board would let any realm pass or play in your game.
package dojo

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/engine/v2"
	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/nt/avl/v0"
)

const (
	BoardSize  = 9
	KomiTenths = 75 // 7.5 for White
	MaxPlies   = 250
)

// GameView is the state of one game, as a value. GetBoard returns a copy of its
// board.
type GameView struct {
	ID          int
	Player      address
	PlayerColor string // "Black" or "White"
	Moves       int
	Turn        string // "Black" or "White"
	Over        bool
	Result      string // "B+12.5", "W+3.5", "B+R" (resignation) ...
	PlayerWon   bool
	StartHeight int64
	EndHeight   int64
}

type game struct {
	ID          int
	Player      address
	PlayerColor goban.Stone
	Board       *goban.Board
	Reasons     []string // one per ply: "you" for the player, else the engine's reason
	Over        bool
	Result      string // "B+12.5", "W+3.5", "B+R" (resignation) ...
	PlayerWon   bool
	StartHeight int64
	EndHeight   int64
}

var (
	games       *avl.Tree // id (zero-padded) -> *game
	nextID      = 1
	playerWins  int
	engineWins  int
	totalPlies  int
	activeByPly = map[string]int{} // player address -> open game id (one open game each)
)

func init() {
	games = avl.NewTree()
}

func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func mustGame(id int) *game {
	v := games.Get(key(id))
	if v == nil {
		panic("dojo: no such game")
	}
	return v.(*game)
}

// GetGame returns the state of a game; it panics if the id is unknown.
func GetGame(id int) GameView {
	g := mustGame(id)
	return GameView{
		ID:          g.ID,
		Player:      g.Player,
		PlayerColor: g.PlayerColor.String(),
		Moves:       g.Board.MoveCount(),
		Turn:        g.Board.Turn.String(),
		Over:        g.Over,
		Result:      g.Result,
		PlayerWon:   g.PlayerWon,
		StartHeight: g.StartHeight,
		EndHeight:   g.EndHeight,
	}
}

// GetBoard returns a copy of the board of a game. Playing on the copy does not
// touch the game.
func GetBoard(id int) *goban.Board {
	return mustGame(id).Board.Clone()
}

// NewGame starts a 9x9 game against the engine. color is "black" (you move
// first) or "white" (the engine opens in this same transaction). Each address
// has at most one open game; finish or resign it first.
func NewGame(cur realm, color string) int {
	caller := cur.Previous().Address()
	if id, ok := activeByPly[caller.String()]; ok {
		panic("dojo: you already have an open game #" + strconv.Itoa(id) + "; finish or resign it first")
	}
	pc := goban.Black
	switch strings.ToLower(strings.TrimSpace(color)) {
	case "", "black", "b":
	case "white", "w":
		pc = goban.White
	default:
		panic("dojo: color must be black or white")
	}
	b, err := goban.NewBoard(BoardSize)
	if err != nil {
		panic(err)
	}
	g := &game{
		ID:          nextID,
		Player:      caller,
		PlayerColor: pc,
		Board:       b,
		StartHeight: runtime.ChainHeight(),
	}
	nextID++
	games.Set(key(g.ID), g)
	activeByPly[caller.String()] = g.ID
	chain.Emit("DojoGameStarted", "id", strconv.Itoa(g.ID), "player", caller.String(), "color", pc.String())
	if pc == goban.White {
		engineReply(g)
	}
	return g.ID
}

// Play makes your move in game id: a coordinate such as "E5", or "pass".
// The engine answers in the same transaction. When both sides have passed the
// game is scored and closed.
func Play(cur realm, id int, coord string) string {
	caller := cur.Previous().Address()
	g := mustGame(id)
	if g.Player != caller {
		panic("dojo: not your game")
	}
	if g.Over {
		panic("dojo: game is over")
	}
	if g.Board.Turn != g.PlayerColor {
		panic("dojo: not your turn") // cannot happen: the engine always answers at once
	}
	if _, err := g.Board.PlayCoord(strings.TrimSpace(coord)); err != nil {
		panic("dojo: " + err.Error())
	}
	g.Reasons = append(g.Reasons, "you")
	totalPlies++
	if finishIfOver(g) {
		return g.Result
	}
	reply := engineReply(g)
	finishIfOver(g)
	return reply
}

// Resign ends your game as a loss.
func Resign(cur realm, id int) {
	caller := cur.Previous().Address()
	g := mustGame(id)
	if g.Player != caller {
		panic("dojo: not your game")
	}
	if g.Over {
		panic("dojo: game is over")
	}
	winner := g.PlayerColor.Opponent()
	g.Result = winner.Char() + "+R"
	closeGame(g, false)
}

// engineReply plays the engine's move and returns it as text.
func engineReply(g *game) string {
	ch := engine.BestMove(g.Board)
	totalPlies++
	if ch.Pass || g.Board.MoveCount() >= MaxPlies {
		if err := g.Board.Pass(); err != nil {
			panic(err)
		}
		g.Reasons = append(g.Reasons, "passes: "+ch.Reason)
		return "PASS"
	}
	if _, err := g.Board.Play(ch.Point.X, ch.Point.Y); err != nil {
		panic("dojo: engine produced an illegal move: " + err.Error()) // guarded by tests
	}
	g.Reasons = append(g.Reasons, ch.Reason)
	return goban.FormatCoord(ch.Point, BoardSize)
}

func finishIfOver(g *game) bool {
	if !g.Board.IsOver() {
		return false
	}
	res, err := goban.ScoreChinese(g.Board, nil, KomiTenths)
	if err != nil {
		panic(err)
	}
	g.Result = res.Summary()
	closeGame(g, res.Winner == g.PlayerColor)
	return true
}

func closeGame(g *game, playerWon bool) {
	g.Over = true
	g.PlayerWon = playerWon
	g.EndHeight = runtime.ChainHeight()
	if playerWon {
		playerWins++
	} else {
		engineWins++
	}
	delete(activeByPly, g.Player.String())
	chain.Emit("DojoGameOver", "id", strconv.Itoa(g.ID), "player", g.Player.String(), "result", g.Result)
}

// Stats returns games won by players and by the engine, and plies played.
func Stats() (int, int, int) {
	return playerWins, engineWins, totalPlies
}

// OpenGame returns the open game id of addr, or 0.
func OpenGame(addr address) int {
	return activeByPly[addr.String()]
}

// suggestFor returns the engine's move for the side to move as a coordinate,
// or "" for a pass. It is the same call the engine makes for itself.
func suggestFor(b *goban.Board) string {
	ch := engine.BestMove(b)
	if ch.Pass {
		return ""
	}
	return goban.FormatCoord(ch.Point, b.Size)
}
