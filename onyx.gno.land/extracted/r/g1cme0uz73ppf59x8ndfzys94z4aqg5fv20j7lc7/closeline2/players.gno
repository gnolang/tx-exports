package closeline2

import (
	"gno.land/p/nt/avl/v0"
)

// Player is one address's record, kept on-chain so the leaderboard needs no indexer.
type Player struct {
	Addr     address
	Trades   int
	Volume   int64 // dollars traded
	Settled  int   // positions settled
	Wins     int   // settled positions that made money
	Realized int64 // profit on settled positions: payouts + sales − money in
}

var players = avl.NewTree() // address -> *Player

func player(who address) *Player {
	if p, ok := players.Get(who.String()).(*Player); ok && p != nil {
		return p
	}
	p := &Player{Addr: who}
	players.Set(who.String(), p)
	return p
}

func recordTrade(who address, amount int64) {
	p := player(who)
	p.Trades++
	p.Volume += amount
}

func recordSettled(who address, profit int64) {
	p := player(who)
	p.Settled++
	if profit > 0 {
		p.Wins++
	}
	p.Realized += profit
}

// leaderboard returns players (house wallets left out) by realized profit, best first.
func leaderboard(limit int) []*Player {
	var out []*Player
	players.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Player)
		if !IsHouse(p.Addr) && p.Trades > 0 {
			out = append(out, p)
		}
		return false
	})
	// insertion sort: the list is small
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && better(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	return out
}

func better(a, b *Player) bool {
	if a.Realized != b.Realized {
		return a.Realized > b.Realized
	}
	return a.Volume > b.Volume
}
