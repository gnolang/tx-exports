package brinewar

import (
	"chain"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	StartGold = 100
	XPHit     = 10
	XPWin     = 100
)

type Rank struct {
	Title string
	MinXP int
	Ship  string
}

var Ranks = []Rank{
	{"Ensign", 0, "Cutter"},
	{"Lieutenant", 100, "Sloop"},
	{"Captain", 300, "Frigate"},
	{"Commodore", 700, "Ship of the line"},
	{"Admiral", 1500, "Flagship"},
}

type Captain struct {
	Addr    address
	XP      int
	Wins    int
	Losses  int
	Battles int
	Since   int64
}

var (
	Gold     *grc20.Token
	treasury *grc20.PrivateLedger
	captains avl.Tree
)

func init(cur realm) {
	Gold, treasury = grc20.NewToken("Brinewar Gold", "BRINEGOLD", 0, 0, cur)
	grc20reg.Register(cross(cur), Gold, "")
}

func captainOf(addr address) (*Captain, bool) {
	c, ok := captains.Get(addr.String()).(*Captain)
	return c, ok
}

func enlist(addr address, now int64) *Captain {
	if c, ok := captainOf(addr); ok {
		return c
	}
	c := &Captain{Addr: addr, Since: now}
	captains.Set(addr.String(), c)
	must(treasury.Mint(addr, StartGold))
	chain.Emit("CaptainEnlisted", "captain", addr.String(), "gold", strconv.Itoa(StartGold))
	return c
}

func rankOf(xp int) int {
	r := 0
	for i, rank := range Ranks {
		if xp >= rank.MinXP {
			r = i
		}
	}
	return r
}

func award(addr address, xp int) {
	c, ok := captainOf(addr)
	if !ok {
		return
	}
	before := rankOf(c.XP)
	c.XP += xp
	if after := rankOf(c.XP); after > before {
		chain.Emit("RankUp", "captain", addr.String(), "rank", Ranks[after].Title)
	}
}

func settle(b *Battle) {
	for i := range b.Sides {
		c, ok := captainOf(b.Sides[i].Captain)
		if !ok {
			continue
		}
		c.Battles++
		if i == b.Winner {
			c.Wins++
		} else {
			c.Losses++
		}
	}
	if b.Winner != NoSeat {
		award(b.Sides[b.Winner].Captain, XPWin)
	}
}
