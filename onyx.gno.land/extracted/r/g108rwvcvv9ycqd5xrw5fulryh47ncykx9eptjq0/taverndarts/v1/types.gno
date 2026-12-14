package taverndarts

// Match status values.
const (
	StatusOpen      = 0 // waiting for a second player
	StatusActive    = 1 // both players in, darts flying
	StatusFinished  = 2 // someone reached WinScore
	StatusCancelled = 3 // cancelled before finishing; any stakes refunded
)

// Game constants.
const (
	WinScore     = 100 // first player to reach this many points wins the match
	DartsPerTurn = 3   // darts each player throws per turn
	MaxMatches   = 100 // cap on stored matches
	MaxPlayers   = 500 // cap on registered players
	MaxNameLen   = 32  // longest display name
	BullTarget   = 25  // the bullseye
	MaxHistory   = 200 // cap on stored throws per match (spectator log)
)

// Wager constants. Stakes are native coin (ugnot; 1 GNOT = 1,000,000 ugnot)
// held by the realm itself between the two players staking and the pot
// being paid or refunded. There is no house cut and no admin key.
const (
	// MaxStake bounds a single player's stake: 100 GNOT.
	MaxStake = 100000000
	// StallTimeoutSeconds is how long a match may sit untouched (open
	// and unjoined, or active with no throw) before anyone may trigger
	// a refund of the stakes: 3 days.
	StallTimeoutSeconds = 3 * 24 * 60 * 60
)

// Player is one dart thrower, tracked across matches.
type Player struct {
	Addr       address
	Name       string
	Wins       int
	Played     int   // matches finished
	Points     int   // total points scored across all matches
	Bullseyes  int   // bulls hit (target 25, scored 25)
	BestScore  int   // biggest final score in a single finished match
	Streak     int   // current win streak
	BestStreak int   // longest win streak
	PotWon     int64 // total wager pot won, in ugnot
}

// Throw is one dart in a match's spectator log. The running scores after
// the throw are stored so the log stays exact even if it hits MaxHistory.
type Throw struct {
	Player address
	Target int
	Points int
	Score1 int // player 1 score after this throw
	Score2 int // player 2 score after this throw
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
	Stake     int64
	// Stake is each player's wager in ugnot; 0 is a friendly match.
	// The pot is 2*Stake, paid to the winner, or refunded on cancel.
	Settled      bool    // pot paid to winner or stakes refunded
	Invited      address // rematch opponent; only they may join (empty: anyone)
	RematchOf    int     // previous match id this is a rematch of (0: none)
	CreatedAt    int64   // unix seconds
	LastActionAt int64   // unix seconds of join / last throw
	History      []Throw // throw-by-throw log, capped at MaxHistory
}
