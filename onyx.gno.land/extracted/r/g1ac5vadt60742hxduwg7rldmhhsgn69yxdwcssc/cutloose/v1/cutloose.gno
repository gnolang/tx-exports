// Package cutloose is a tavern rafters game that runs on the chain's own
// storage rules. Things hang from hooks and from each other on ropes. Cut
// pulls on one rope: it lets go of one hold and nothing else. This realm has
// no delete code. When the transaction ends, the chain removes every object
// that nothing holds any more, and keeps any that still hold each other.
package cutloose

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/g1ac5vadt60742hxduwg7rldmhhsgn69yxdwcssc/rigging/v1"
	"gno.land/p/nt/avl/v0"
)

// Who may act. The house key (the account that deployed the realm, used by
// the relay) may act on short tokens. Anyone else may act only on the rig
// keyed by their own address. This stops a stranger from cutting a visitor's
// rig with a token seen in an event or a link.
var house address

// One rig per key. A key is a short token (house only) or an address.
var rigs = avl.NewTree()

// Daily budget. The tavern-wide counters reset when the day number changes;
// a key's own count is kept in its rig.
var (
	perToken    = 30  // rigs one key may hang per day
	perDay      = 400 // rigs the whole tavern may hang per day
	ghostPerDay = 20  // ghost levels the whole tavern may hang per day

	today     int64
	usedTotal int
	usedGhost int
)

func init(cur realm) {
	house = cur.Previous().Address()
}

// Hang builds the rig for a level under a key, replacing any rig that key
// already had. Levels 1 to 6 teach; level 7 is tonight's rigging.
func Hang(cur realm, token string, level int) {
	authorize(cur.Previous().Address(), token)
	if level < 1 || level > rigging.MaxLevel {
		panic("level must be from 1 to " + strconv.Itoa(rigging.MaxLevel))
	}
	day := rollDay()
	hung := hungToday(token, day)
	if hung >= perToken {
		panic("this key has hung all its rigs for today")
	}
	if usedTotal >= perDay {
		panic("the tavern has hung all its rigs for today")
	}
	shape := rigging.LevelShape(level, day)
	if rigging.HasGhost(shape) {
		if usedGhost >= ghostPerDay {
			panic("the ghost levels are full for today")
		}
		usedGhost++
	}
	usedTotal++
	rg := rigging.Build(shape, day)
	rg.Hung = hung + 1
	rigs.Set(token, rg)
	chain.Emit("Hang",
		"token", token,
		"level", strconv.Itoa(level),
		"height", strconv.FormatInt(runtime.ChainHeight(), 10))
}

// Cut lets go of one rope. The one line below is the whole rule: it sets one
// hold to nil. Nothing here says what should fall.
func Cut(cur realm, token string, rope int) {
	authorize(cur.Previous().Address(), token)
	rg := rigFor(token)
	shape := rg.Shape()
	if rope < 0 || rope >= len(shape.Ropes) {
		panic("there is no rope " + strconv.Itoa(rope) + " in this rigging")
	}
	if rg.IsCut(rope) {
		panic("that rope is already cut")
	}
	slot := rg.Slot(shape, rope)
	if slot == nil {
		panic("that rope is gone: what held it has already fallen")
	}
	rg.MarkCut(rope)
	*slot = nil // the one line: let go of this hold
	chain.Emit("Cut",
		"token", token,
		"level", strconv.Itoa(rg.Level),
		"rope", strconv.Itoa(rope),
		"height", strconv.FormatInt(runtime.ChainHeight(), 10))
}

// Reset lets go of the whole rig. Whatever nothing holds is removed by the
// chain; a ghost pair holds itself and stays.
func Reset(cur realm, token string) {
	authorize(cur.Previous().Address(), token)
	rg := rigFor(token)
	level := rg.Level
	rigs.Remove(token)
	chain.Emit("Reset",
		"token", token,
		"level", strconv.Itoa(level),
		"height", strconv.FormatInt(runtime.ChainHeight(), 10))
}

// SetLimits changes the daily budget. Only the house key may.
func SetLimits(cur realm, tokenLimit, dayLimit, ghostLimit int) {
	if cur.Previous().Address() != house {
		panic("only the house key may change the limits")
	}
	if tokenLimit < 1 || dayLimit < 1 || ghostLimit < 0 {
		panic("limits must be positive")
	}
	perToken, perDay, ghostPerDay = tokenLimit, dayLimit, ghostLimit
}

// SetHouse hands the house role to another address. Only the house key may.
func SetHouse(cur realm, next address) {
	if cur.Previous().Address() != house {
		panic("only the house key may hand over the house")
	}
	if !next.IsValid() {
		panic("that is not a valid address")
	}
	house = next
}

// authorize applies the caller rule: the house key acts on short tokens,
// anyone else acts only on their own address.
func authorize(who address, token string) {
	if who == house {
		checkToken(token)
		return
	}
	if token != who.String() {
		panic("this rig belongs to someone else: use your own address as the key")
	}
}

// checkToken enforces the input rule for house tokens: 8 to 32 characters,
// each a lower-case letter or a digit.
func checkToken(token string) {
	if len(token) < 8 || len(token) > 32 {
		panic("a token has 8 to 32 characters")
	}
	for i := 0; i < len(token); i++ {
		c := token[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9') {
			panic("a token has only a-z and 0-9")
		}
	}
}

// rollDay moves the budget to today's day number and returns it.
func rollDay() int64 {
	day := time.Now().Unix() / 86400
	if day != today {
		today = day
		usedTotal = 0
		usedGhost = 0
	}
	return day
}

// hungToday is how many rigs this key has hung on this day. The count lives in
// the key's own rig, so it costs no storage of its own and nothing is left
// behind to free later; Reset starts the count again.
func hungToday(token string, day int64) int {
	if v := rigs.Get(token); v != nil {
		if rg := v.(*rigging.Rig); rg.Seed == day {
			return rg.Hung
		}
	}
	return 0
}

func rigFor(token string) *rigging.Rig {
	v := rigs.Get(token)
	if v == nil {
		panic("there is no rig for this key: hang one first")
	}
	return v.(*rigging.Rig)
}
