package undercup

import (
	"gno.land/p/nt/avl/v0"
)

// Stats is one player's record across every table.
type Stats struct {
	Games      int   // games started
	Wins       int   // games won
	Bids       int   // bids made
	Calls      int   // times the player called a bid a lie
	CallsRight int   // calls that caught a lie
	Caught     int   // the player's own bids that were called and false
	Won        int64 // ugnot won
}

var stats avl.Tree // address string -> *Stats

func statsOf(player address) *Stats {
	key := player.String()
	if v := stats.Get(key); v != nil {
		return v.(*Stats)
	}
	s := &Stats{}
	stats.Set(key, s)
	return s
}

// GetStats returns a copy of a player's record.
func GetStats(player address) Stats {
	if v := stats.Get(player.String()); v != nil {
		return *(v.(*Stats))
	}
	return Stats{}
}
