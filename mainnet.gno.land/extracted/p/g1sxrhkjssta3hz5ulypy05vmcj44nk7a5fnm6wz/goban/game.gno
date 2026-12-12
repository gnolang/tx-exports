package goban

import "errors"

var (
	ErrBadColor   = errors.New("goban: invalid color")
	ErrOffBoard   = errors.New("goban: point is off the board")
	ErrOccupied   = errors.New("goban: point is occupied")
	ErrSuicide    = errors.New("goban: suicide is not allowed")
	ErrSuperko    = errors.New("goban: ko: move repeats an earlier position")
	ErrBadCoord   = errors.New("goban: invalid coordinate")
	ErrNotYourTurn = errors.New("goban: not your turn")
	ErrNotPlaying = errors.New("goban: game is not in the playing phase")
	ErrNotScoring = errors.New("goban: game is not in the scoring phase")
	ErrNoStone    = errors.New("goban: no stone at that point")
	ErrBadKomi    = errors.New("goban: komi must be a half-point value between -20.5 and 20.5")
)

// Phase of a game.
type Phase uint8

const (
	Playing  Phase = 0 // stones are being placed
	Scoring  Phase = 1 // both players passed; agreeing on dead stones
	Finished Phase = 2 // result is final
)

func (p Phase) String() string {
	switch p {
	case Playing:
		return "playing"
	case Scoring:
		return "scoring"
	}
	return "finished"
}

// Move is one entry of the game record. Pass moves have Pass == true.
type Move struct {
	Color    Color
	X, Y     int
	Pass     bool
	Captured int
}

// Game is a full game of Go: board, record, ko history and scoring.
//
// Komi is stored in half points (KomiHalf = 13 means 6.5) so all
// arithmetic stays integer and draws are impossible when KomiHalf is odd.
type Game struct {
	Board    *Board
	ToMove   Color
	Moves    []Move
	History  []uint64 // hashes of every position reached (positional superko)
	Captures [3]int   // stones captured BY each color
	Passes   int      // consecutive passes
	Phase    Phase
	KomiHalf int

	// Scoring phase state.
	Dead     []bool  // dead-stone marks, indexed like Board.Points
	Accepted [3]bool // which colors accepted the current marking

	// Set when Phase == Finished.
	Winner     Color
	MarginHalf int    // winning margin in half points (0 for resign/timeout)
	Reason     string // "score", "resign" or "timeout"
}

// NewGame starts a game. Black moves first.
func NewGame(size int, komiHalf int) *Game {
	if komiHalf < -41 || komiHalf > 41 || komiHalf%2 == 0 {
		panic(ErrBadKomi.Error())
	}
	b := NewBoard(size)
	return &Game{
		Board:    b,
		ToMove:   Black,
		History:  []uint64{b.Hash()},
		KomiHalf: komiHalf,
	}
}

func (g *Game) seen(h uint64) bool {
	for _, old := range g.History {
		if old == h {
			return true
		}
	}
	return false
}

// Play places a stone for color c at (x, y), enforcing turn order,
// suicide and positional superko. The board is unchanged on error.
func (g *Game) Play(c Color, x, y int) (int, error) {
	if g.Phase != Playing {
		return 0, ErrNotPlaying
	}
	if c != g.ToMove {
		return 0, ErrNotYourTurn
	}
	next := g.Board.Clone()
	captured, err := next.Place(x, y, c)
	if err != nil {
		return 0, err
	}
	h := next.Hash()
	if g.seen(h) {
		return 0, ErrSuperko
	}
	g.Board = next
	g.History = append(g.History, h)
	g.Captures[c] += captured
	g.Moves = append(g.Moves, Move{Color: c, X: x, Y: y, Captured: captured})
	g.Passes = 0
	g.ToMove = c.Opponent()
	return captured, nil
}

// Pass passes the turn for color c. Two consecutive passes move the
// game to the scoring phase.
func (g *Game) Pass(c Color) error {
	if g.Phase != Playing {
		return ErrNotPlaying
	}
	if c != g.ToMove {
		return ErrNotYourTurn
	}
	g.Moves = append(g.Moves, Move{Color: c, Pass: true})
	g.Passes++
	g.ToMove = c.Opponent()
	if g.Passes >= 2 {
		g.Phase = Scoring
		g.Dead = make([]bool, len(g.Board.Points))
		g.Accepted = [3]bool{}
	}
	return nil
}

// ToggleDead flips the dead mark on the whole group at (x, y) and
// clears both players' acceptance, so any change must be re-approved.
func (g *Game) ToggleDead(x, y int) error {
	if g.Phase != Scoring {
		return ErrNotScoring
	}
	if !g.Board.InBounds(x, y) {
		return ErrOffBoard
	}
	if g.Board.At(x, y) == Empty {
		return ErrNoStone
	}
	stones := g.Board.Group(x, y)
	mark := !g.Dead[stones[0]]
	for _, s := range stones {
		g.Dead[s] = mark
	}
	g.Accepted = [3]bool{}
	return nil
}

// Accept records that color c agrees with the current dead-stone
// marking. Once both colors accept, the game is scored and finished.
func (g *Game) Accept(c Color) (bool, error) {
	if g.Phase != Scoring {
		return false, ErrNotScoring
	}
	if c != Black && c != White {
		return false, ErrBadColor
	}
	g.Accepted[c] = true
	if g.Accepted[Black] && g.Accepted[White] {
		s := g.Score()
		g.Phase = Finished
		g.Reason = "score"
		if s.BlackHalf > s.WhiteHalf {
			g.Winner = Black
			g.MarginHalf = s.BlackHalf - s.WhiteHalf
		} else {
			g.Winner = White
			g.MarginHalf = s.WhiteHalf - s.BlackHalf
		}
		return true, nil
	}
	return false, nil
}

// Resume returns a game in the scoring phase to play, for when the
// players disagree about which stones are dead. The player who did not
// make the final pass moves next.
func (g *Game) Resume() error {
	if g.Phase != Scoring {
		return ErrNotScoring
	}
	g.Phase = Playing
	g.Passes = 0
	g.Dead = nil
	g.Accepted = [3]bool{}
	return nil
}

// Resign ends the game in favour of c's opponent.
func (g *Game) Resign(c Color) error {
	if g.Phase == Finished {
		return ErrNotPlaying
	}
	if c != Black && c != White {
		return ErrBadColor
	}
	g.finish(c.Opponent(), "resign")
	return nil
}

// Forfeit ends the game in favour of winner for a non-board reason
// such as a timeout.
func (g *Game) Forfeit(winner Color, reason string) error {
	if g.Phase == Finished {
		return ErrNotPlaying
	}
	g.finish(winner, reason)
	return nil
}

func (g *Game) finish(winner Color, reason string) {
	g.Phase = Finished
	g.Winner = winner
	g.MarginHalf = 0
	g.Reason = reason
}

// LastMove returns the last move and whether there is one.
func (g *Game) LastMove() (Move, bool) {
	if len(g.Moves) == 0 {
		return Move{}, false
	}
	return g.Moves[len(g.Moves)-1], true
}

// IsDead reports whether the stone at index i is marked dead.
func (g *Game) IsDead(i int) bool {
	return g.Dead != nil && i < len(g.Dead) && g.Dead[i]
}
