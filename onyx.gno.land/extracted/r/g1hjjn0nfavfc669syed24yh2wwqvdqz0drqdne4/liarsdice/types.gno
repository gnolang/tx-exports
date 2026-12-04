package liarsdice

// Phase is the stage a game is in.
type Phase int

const (
	PhaseLobby     Phase = iota // waiting for players to join
	PhaseCommit                 // every player commits the hash of a fresh secret
	PhaseBidding                // players take turns raising the bid or calling "liar"
	PhaseReveal                 // after a challenge, every player reveals their secret
	PhaseFinished               // one gnome left standing
	PhaseCancelled              // lobby cancelled by its creator, stakes refunded
)

func (p Phase) String() string {
	switch p {
	case PhaseLobby:
		return "lobby"
	case PhaseCommit:
		return "commit"
	case PhaseBidding:
		return "bidding"
	case PhaseReveal:
		return "reveal"
	case PhaseFinished:
		return "finished"
	case PhaseCancelled:
		return "cancelled"
	}
	return "unknown"
}

// Player is one seat at the table.
type Player struct {
	Addr       address
	Dice       int    // dice left
	Commit     string // hex sha256 of this round's secret ("" = not committed yet)
	Revealed   bool   // secret revealed this round
	Faces      []int  // this round's dice, filled in once revealed
	Eliminated bool
	Forfeited  bool // eliminated by timeout or forfeit, not by losing dice
}

func (p *Player) alive() bool { return !p.Eliminated && p.Dice > 0 }

// Claim is a bid: "there are at least Qty dice showing Face on the table".
// Ones are wild: they count for any face, unless the bid is on ones.
type Claim struct {
	Seat int
	Qty  int
	Face int
}

// Outcome records how a round ended.
type Outcome struct {
	Round      int
	Kind       string // "challenge", "timeout" or "forfeit"
	Bid        Claim  // last bid (challenge only)
	Challenger int    // seat that called liar (challenge only)
	Count      int    // dice matching the bid (challenge only)
	Loser      int    // seat that lost a die (challenge only)
	Faces      [][]int
	Seats      []int // seats whose faces are listed in Faces
	Out        []int // seats eliminated during this round
}

// Game is one table in the tavern.
type Game struct {
	ID          int
	Name        string
	Creator     address
	MaxPlayers  int
	StartDice   int
	TimeoutSec  int64
	Stake       int64 // ugnot each player puts in
	Pot         int64 // ugnot held by the realm for this game
	Players     []*Player
	Phase       Phase
	Round       int
	Seed        string // public seed of the current round, fixed once everyone committed
	Starter     int    // seat that opens the bidding this round
	Turn        int    // seat expected to act
	Bids        []Claim
	Challenger  int
	Deadline    int64 // unix seconds; after it anyone can call Timeout
	Winner      int   // seat of the winner, -1 if none
	History     []*Outcome
	Ranking     []int // seats in elimination order (first out first)
	CreatedAt   int64
	FinishedAt  int64
	TotalRounds int
}

// Stats is a player's career at the tavern.
type Stats struct {
	Addr        address
	Played      int
	Wins        int
	CaughtLiars int   // challenges won as the challenger
	Caught      int   // times this player's bid was called and turned out false
	Earned      int64 // ugnot won from pots
}
