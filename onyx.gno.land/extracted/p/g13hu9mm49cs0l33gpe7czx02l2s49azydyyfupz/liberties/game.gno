package liberties

import "errors"

// Status is the lifecycle stage of a Game.
type Status int

const (
	// StatusOpen means the game has a Black player and is waiting for
	// anyone to accept and play White.
	StatusOpen Status = iota
	StatusActive
	StatusFinished
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusActive:
		return "active"
	case StatusFinished:
		return "finished"
	default:
		return "unknown"
	}
}

// Result identifies how a finished game was decided.
type Result int

const (
	ResultNone Result = iota
	ResultScore
	ResultResignation
)

func (r Result) String() string {
	switch r {
	case ResultScore:
		return "score"
	case ResultResignation:
		return "resignation"
	default:
		return "none"
	}
}

// Errors returned by Game methods, in addition to the Board errors
// (ErrOutOfBounds, ErrOccupied, ErrSuicide) that can bubble up from Move.
var (
	ErrNotActive     = errors.New("liberties: game is not active")
	ErrNotOpen       = errors.New("liberties: game is not open")
	ErrNotAPlayer    = errors.New("liberties: address is not a player in this game")
	ErrNotYourTurn   = errors.New("liberties: it is not your turn")
	ErrKoViolation   = errors.New("liberties: move repeats the previous board position (ko)")
	ErrSelfChallenge = errors.New("liberties: cannot accept your own challenge")
)

// Game tracks one match from challenge through scoring. Player identity
// is a plain string (a chain address in the realm layer, but the engine
// itself has no idea what the string means, which keeps it testable
// without any gno.land-specific types).
type Game struct {
	Black string
	White string // empty until a game created as "open" is accepted

	Board  *Board
	ToMove Color
	Komi   int

	Status     Status
	PassStreak int
	MoveCount  int

	Result      Result
	Winner      string // "" (undecided/draw), else equals Black or White
	BlackScore  int
	WhiteScore  int
	koForbidden *Board // board position forbidden for the side to move, if any
}

// NewOpenGame creates a game with a Black player and no White yet; any
// other address can join with Accept.
func NewOpenGame(black string, size, komi int) *Game {
	return &Game{
		Black:  black,
		Board:  NewBoard(size),
		ToMove: Black,
		Komi:   komi,
		Status: StatusOpen,
	}
}

// NewDirectGame creates an already-active game between two known players.
func NewDirectGame(black, white string, size, komi int) *Game {
	return &Game{
		Black:  black,
		White:  white,
		Board:  NewBoard(size),
		ToMove: Black,
		Komi:   komi,
		Status: StatusActive,
	}
}

// Accept seats `player` as White on an open game and activates it.
func (g *Game) Accept(player string) error {
	if g.Status != StatusOpen {
		return ErrNotOpen
	}
	if player == g.Black {
		return ErrSelfChallenge
	}
	g.White = player
	g.Status = StatusActive
	return nil
}

// colorOf returns which color `player` plays, if any.
func (g *Game) colorOf(player string) (Color, bool) {
	switch {
	case player == g.Black:
		return Black, true
	case g.White != "" && player == g.White:
		return White, true
	default:
		return Empty, false
	}
}

func (g *Game) requireTurn(player string) (Color, error) {
	if g.Status != StatusActive {
		return Empty, ErrNotActive
	}
	color, ok := g.colorOf(player)
	if !ok {
		return Empty, ErrNotAPlayer
	}
	if color != g.ToMove {
		return Empty, ErrNotYourTurn
	}
	return color, nil
}

// Move plays a stone for `player` at (x, y). On success the turn passes
// to the opponent and the pass streak resets.
func (g *Game) Move(player string, x, y int) error {
	color, err := g.requireTurn(player)
	if err != nil {
		return err
	}

	before := g.Board
	candidate, _, err := before.TryMove(color, x, y)
	if err != nil {
		return err
	}
	if g.koForbidden != nil && candidate.Equal(g.koForbidden) {
		return ErrKoViolation
	}

	g.koForbidden = before
	g.Board = candidate
	g.ToMove = color.Opponent()
	g.PassStreak = 0
	g.MoveCount++
	return nil
}

// Pass skips `player`'s turn. Two consecutive passes end the game and
// trigger area scoring. A pass clears the ko restriction, since the
// player who could have retaken chose not to.
func (g *Game) Pass(player string) error {
	_, err := g.requireTurn(player)
	if err != nil {
		return err
	}

	g.koForbidden = nil
	g.ToMove = g.ToMove.Opponent()
	g.PassStreak++
	g.MoveCount++

	if g.PassStreak >= 2 {
		g.finishByScore()
	}
	return nil
}

// Resign ends the game immediately in the opponent's favor.
func (g *Game) Resign(player string) error {
	color, ok := g.colorOf(player)
	if g.Status != StatusActive {
		return ErrNotActive
	}
	if !ok {
		return ErrNotAPlayer
	}

	g.BlackScore, g.WhiteScore = g.Board.AreaScore(g.Komi)
	g.Status = StatusFinished
	g.Result = ResultResignation
	if color == Black {
		g.Winner = g.White
	} else {
		g.Winner = g.Black
	}
	return nil
}

func (g *Game) finishByScore() {
	g.Status = StatusFinished
	g.Result = ResultScore
	g.BlackScore, g.WhiteScore = g.Board.AreaScore(g.Komi)
	switch {
	case g.BlackScore > g.WhiteScore:
		g.Winner = g.Black
	case g.WhiteScore > g.BlackScore:
		g.Winner = g.White
	default:
		g.Winner = "" // draw
	}
}
