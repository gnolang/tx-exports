package tengen

import (
	"time"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/nt/seqid/v0"
)

// GameStatus represents the lifecycle state of a Tengen match.
type GameStatus uint8

const (
	StatusOpen GameStatus = iota
	StatusActive
	StatusScoring
	StatusFinished
)

func (s GameStatus) String() string {
	switch s {
	case StatusOpen:
		return "Open"
	case StatusActive:
		return "Active"
	case StatusScoring:
		return "Scoring"
	case StatusFinished:
		return "Finished"
	default:
		return "Unknown"
	}
}

const (
	DefaultTimeoutBlocks int64  = 1440 // ~2 hours at ~5s/block
	DefaultDaysPerMove   int64  = 3
	// MaxMovesPerPoint caps a game at size*size*3 plies; reaching it starts scoring,
	// so no game can be kept open forever by passing stones back and forth.
	MaxMovesPerPoint     int    = 3
	SecondsPerDay        int64  = 86400
	TimeModeBlocks       string = "blocks"
	TimeModeDays         string = "days"
	DefaultRating        int    = 1500
	MinRating            int    = 100
	KFactor              int    = 32
)

// Game holds all on-chain state for a single match.
// Defined in the realm package so Gno's storage-ownership rules protect all fields.
type Game struct {
	ID              seqid.ID
	Creator         address
	Opponent        address // optional direct challenge target; empty for open challenge
	Black           address
	White           address
	ColorPref       string // "black", "white", or "auto"
	Size            int
	KomiTenths      int
	TimeMode        string // "blocks" or "days"
	TimeoutBlocks   int64
	TimeoutSeconds  int64
	Board           *goban.Board
	Status          GameStatus
	CreatedBlock    int64
	LastMoveBlock   int64
	CreatedAt       time.Time
	LastMoveAt      time.Time
	DeadStones      []goban.Point
	DeadAgreedBlack bool
	DeadAgreedWhite bool
	// DeadRevision counts changes to the dead-stone selection. A confirmation names
	// the revision it agrees to, so a confirm sent before the other player's toggle
	// cannot agree to a selection the confirming player never saw.
	DeadRevision    uint64
	Rated           bool
	Score           *goban.ScoreResult
	Result          string
	Winner          address
	// Notes[i] is the player's one-line note for move i+1 ("" when none).
	Notes []string
}

// Player stores rating and match history for an address.
type Player struct {
	Addr    address
	Name    string // optional display name set by the player
	Rating  int
	Wins    int
	Losses  int
	Draws   int
	GameIDs []uint64
}

// GameView is a read-only value snapshot returned by query functions.
type GameView struct {
	ID              uint64
	Creator         address
	Opponent        address
	Black           address
	White           address
	ColorPref       string
	Size            int
	KomiTenths      int
	TimeMode        string
	TimeoutBlocks   int64
	TimeoutSeconds  int64
	LastMoveUnix    int64
	Status          string
	Turn            string
	MoveCount       int
	BlackCaptures   int
	WhiteCaptures   int
	CreatedBlock    int64
	LastMoveBlock   int64
	DeadAgreedBlack bool
	DeadAgreedWhite bool
	DeadRevision    uint64
	MaxMoves        int
	Rated           bool
	Result          string
	Winner          address
}

// PlayerView is a read-only value snapshot of a player's stats.
type PlayerView struct {
	Addr        address
	Rating      int
	Wins        int
	Losses      int
	Draws       int
	GamesPlayed int
	Name        string
}
