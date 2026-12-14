package taverndarts

// Match status values.
const (
	StatusOpen     = 0 // waiting for a second player
	StatusActive   = 1 // both players in, darts flying
	StatusFinished = 2 // someone reached WinScore
)

// Game constants.
const (
	WinScore     = 100 // first player to reach this many points wins the match
	DartsPerTurn = 3   // darts each player throws per turn
	MaxMatches   = 100 // cap on stored matches
	MaxPlayers   = 500 // cap on registered players
	MaxNameLen   = 32  // longest display name
	BullTarget   = 25  // the bullseye
)

// Player is one dart thrower, tracked across matches.
type Player struct {
	Addr   address
	Name   string
	Wins   int
	Played int // matches finished
	Points int // total points scored across all matches
}

// Match is one game of darts between two players.
type Match struct {
	ID        int
	Player1   address
	Player2   address
	Score1    int
	Score2    int
	Turn      int // 0: player 1 throws, 1: player 2 throws
	DartsLeft int // darts remaining in the current turn
	Status    int
	Winner    address
	Throws    int // total darts thrown in the match
}
