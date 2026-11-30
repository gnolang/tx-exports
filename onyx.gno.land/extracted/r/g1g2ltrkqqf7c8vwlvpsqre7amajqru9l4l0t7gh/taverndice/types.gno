package taverndice

import "time"

// Player tracks one tavern patron's record.
type Player struct {
	addr       address
	points     int64
	wins       int
	losses     int
	draws      int
	streak     int
	bestStreak int
	mugs       int // one mug per win
	wagered    int64
	wonBack    int64
}

// Round records a single roll for the tavern log.
type Round struct {
	player   address
	pDice    [3]int
	kDice    [3]int
	pTotal   int
	kTotal   int
	outcome  string // "win", "lose", "draw"
	stake    int64
	payout   int64
	points   int64
	happy    bool
	playedAt time.Time
}
