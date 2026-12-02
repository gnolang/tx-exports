// Package vbcalls is "VietBoard Calls", a small prediction game on top of
// the VietBoard oracle realm. Pick a market (SJC gold, world gold, the
// dollar), call UP or DOWN, and the next print published to VietBoard
// settles your call. Scores and streaks are kept on-chain.
//
// It is also the reference consumer of VietBoard: it only uses the
// public read API (Has, Seq, Latest, ValueAt, GetInfo).
package vbcalls

import (
	"chain"
	"strconv"

	"gno.land/p/nt/avl/v0"
	vb "gno.land/r/g1zuqwk6gf530ttgfkqc4f00p5ztn7nucene78dh/vietboard"
)

const (
	MaxOpenPerMarket = 500
	WinPoints        = 10
	LossPoints       = 5
	maxRecent        = 15
)

// Markets are the VietBoard series you can call.
var Markets = []string{
	"gold.sjc.bar.sell",
	"gold.sjc.ring.sell",
	"gold.world.usd",
	"fx.vcb.usd.sell",
}

// Call is one open prediction.
type Call struct {
	Player address
	Key    string
	Up     bool
	Seq    int   // VietBoard sequence number when the call was made
	Value  int64 // value of that point
}

// Result is a settled call.
type Result struct {
	Call
	Next    int64
	Outcome string // "win" | "loss" | "push"
}

// Player holds a player's record.
type Player struct {
	Addr                 address
	Score                int
	Wins, Losses, Pushes int
	Streak, BestStreak   int
}

var (
	open    = avl.NewTree() // market key -> []Call
	hasOpen = avl.NewTree() // addr + "|" + key -> true
	players = avl.NewTree() // addr -> *Player
	recent  []Result
	settled int
)

func isMarket(key string) bool {
	for _, m := range Markets {
		if m == key {
			return true
		}
	}
	return false
}

func openCalls(key string) []Call {
	v := open.Get(key)
	if v == nil {
		return nil
	}
	return v.([]Call)
}

func getPlayer(addr address) *Player {
	v := players.Get(addr.String())
	if v == nil {
		p := &Player{Addr: addr}
		players.Set(addr.String(), p)
		return p
	}
	return v.(*Player)
}

// settle resolves every open call on key that has a newer VietBoard print.
func settle(key string) int {
	calls := openCalls(key)
	if len(calls) == 0 {
		return 0
	}
	cur := vb.Seq(key)
	keep := []Call{}
	n := 0
	for _, c := range calls {
		if c.Seq >= cur {
			keep = append(keep, c)
			continue
		}
		next, _, ok := vb.ValueAt(key, c.Seq+1)
		outcome := "push"
		if ok && next != c.Value {
			if (next > c.Value) == c.Up {
				outcome = "win"
			} else {
				outcome = "loss"
			}
		}
		p := getPlayer(c.Player)
		switch outcome {
		case "win":
			p.Wins++
			p.Score += WinPoints
			p.Streak++
			if p.Streak > p.BestStreak {
				p.BestStreak = p.Streak
			}
		case "loss":
			p.Losses++
			p.Score -= LossPoints
			p.Streak = 0
		default:
			p.Pushes++
		}
		hasOpen.Remove(c.Player.String() + "|" + key)
		recent = append(recent, Result{Call: c, Next: next, Outcome: outcome})
		if len(recent) > maxRecent {
			trimmed := make([]Result, maxRecent)
			copy(trimmed, recent[len(recent)-maxRecent:])
			recent = trimmed
		}
		chain.Emit("CallSettled", "player", c.Player.String(), "key", key, "outcome", outcome)
		n++
	}
	open.Set(key, keep)
	settled += n
	return n
}

// MakeCall predicts the direction of the next VietBoard print of key.
// dir is "up" or "down". One open call per player per market.
func MakeCall(cur realm, key string, dir string) string {
	if !isMarket(key) {
		panic("vbcalls: not a market: pick one of the markets listed on the page")
	}
	var up bool
	switch dir {
	case "up", "UP", "Up":
		up = true
	case "down", "DOWN", "Down":
		up = false
	default:
		panic("vbcalls: dir must be \"up\" or \"down\"")
	}
	settle(key)

	player := cur.Previous().Address()
	seq := vb.Seq(key)
	value, _, ok := vb.Latest(key)
	if seq == 0 || !ok {
		panic("vbcalls: market has no data yet")
	}
	k := player.String() + "|" + key
	if hasOpen.Has(k) {
		panic("vbcalls: you already have an open call on this market; wait for the next print")
	}
	calls := openCalls(key)
	if len(calls) >= MaxOpenPerMarket {
		panic("vbcalls: market is full, try again after the next print")
	}
	open.Set(key, append(calls, Call{Player: player, Key: key, Up: up, Seq: seq, Value: value}))
	hasOpen.Set(k, true)
	getPlayer(player) // register
	chain.Emit("CallMade", "player", player.String(), "key", key, "dir", dir, "seq", strconv.Itoa(seq))
	return "call recorded: " + key + " " + dir + " from print #" + strconv.Itoa(seq)
}

// Settle resolves all calls that have a newer print. Anyone may call it;
// the VietBoard feeder calls it after each publish.
func Settle(cur realm) int {
	n := 0
	for _, m := range Markets {
		n += settle(m)
	}
	return n
}

// ---------------------------------------------------------------------------
// Read API

// GetPlayer returns a copy of a player's record.
func GetPlayer(addr address) (Player, bool) {
	v := players.Get(addr.String())
	if v == nil {
		return Player{}, false
	}
	return *(v.(*Player)), true
}

// OpenCount returns the open calls on key split by direction.
func OpenCount(key string) (up, down int) {
	for _, c := range openCalls(key) {
		if c.Up {
			up++
		} else {
			down++
		}
	}
	return up, down
}

// Pending reports how many open calls on key can already be settled.
func Pending(key string) int {
	cur := vb.Seq(key)
	n := 0
	for _, c := range openCalls(key) {
		if c.Seq < cur {
			n++
		}
	}
	return n
}
