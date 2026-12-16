package nauarch

import (
	"chain"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
)

const (
	StartGold = 100
	XPHit     = 10
	XPWin     = 100
	NickMin   = 3
	NickMax   = 24
)

var ErrNickname = errors.New("nauarch: nickname must be 3..24 letters, digits, single spaces, - or _, start with a letter, not end with a space and not start with g1")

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
	Addr        address
	XP          int
	Wins        int
	Losses      int
	Battles     int
	Since       int64
	Nick        string
	Streak      int
	NauarchWins int
	Ladder      int
	Skin        string
	FightDay    int64
	Fights      int
}

var (
	gold     *grc20.Token
	treasury *grc20.PrivateLedger
	captains avl.Tree
	home     string
)

func init(cur realm) {
	initNauarch(cur)
	initRelics(cur)
	home = strings.TrimPrefix(cur.PkgPath(), "gno.land")
	gold, treasury = grc20.NewToken("Nauarch Gold", "NAUGOLD", 0, 0, cur)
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
	seasonXP(addr, xp)
	if after := rankOf(c.XP); after > before {
		chain.Emit("RankUp", "captain", addr.String(), "rank", Ranks[after].Title)
	}
}

func settle(b *Battle) {
	if !b.scored() {
		return
	}
	out := b.disqualified()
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
		decorate(b, c, i, i == b.Winner)
		seasonBattle(b, c.Addr, i == b.Winner)
		if i == out {
			continue
		}
		xp := b.Sides[1-i].Hits * XPHit
		if i == b.Winner {
			xp += XPWin
		}
		award(c.Addr, xp)
		if i == 0 && i == b.Winner {
			prizeCredit(b, c.Addr, xp)
		}
	}
}

func validNickname(nick string) bool {
	if len(nick) < NickMin || len(nick) > NickMax || strings.TrimSpace(nick) != nick || strings.Contains(nick, "  ") {
		return false
	}
	for i := 0; i < len(nick); i++ {
		c := nick[i]
		letter := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
		if i == 0 && !letter {
			return false
		}
		if !letter && !(c >= '0' && c <= '9') && c != ' ' && c != '-' && c != '_' {
			return false
		}
	}
	return !strings.HasPrefix(strings.ToLower(nick), "g1")
}

func SetNickname(cur realm, nick string) {
	if !validNickname(nick) {
		panic(ErrNickname)
	}
	addr := cur.Previous().Address()
	c := enlist(addr, now())
	c.Nick = nick
	chain.Emit("CaptainNamed", "captain", addr.String(), "nickname", nick)
}
