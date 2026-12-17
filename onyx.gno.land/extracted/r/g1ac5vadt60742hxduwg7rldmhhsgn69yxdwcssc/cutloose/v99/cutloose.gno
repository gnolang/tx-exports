// Package cutloose is a tavern rafters game that runs on the chain's own
// storage rules. Things hang from hooks and from each other on ropes. Cut
// lets go of one rope, and the only line in it that lets go of a hold is
// `*slot = nil`. This realm never deletes an object itself: when the transaction
// ends, the chain removes every object that nothing holds any more, and keeps
// any that still hold each other.
package cutloose

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/g1ac5vadt60742hxduwg7rldmhhsgn69yxdwcssc/rigging/v10"
	"gno.land/p/nt/avl/v0"
)

// Who may act. The house key (the account that deployed the realm, used by
// the relay) may act on short tokens. Anyone else may act only on the rig
// keyed by their own address, so a stranger acting for themselves can not
// touch a rig the house hung under a short token.
//
// What this does not protect: a short token is public (it is a call argument
// and sits in every event), and the house key acts on any valid token. A
// program that signs for the house, such as a relay, has to keep its visitors
// apart itself: the realm can not tell them apart.
var house address

// pendingHouse is the address the house offered the role to. It takes the role
// only when it accepts, so a mistyped address can not lock the house out.
var pendingHouse address

// One rig per key. A key is a short token (house only) or an address.
var rigs = avl.NewTree()

// stranded counts the ghost pairs this realm has left on the chain for good: a
// cut that took away the last way to reach a pair of twins that still hold each
// other. Nothing holds a way to such a pair any more, so it is never untied and
// the count only grows.
var stranded int

// Daily budget. The tavern-wide counters apply to the house key only: it pays
// the deposits of the visitors it hangs for, so it is the one that needs a
// cap. They reset when the day number changes. A house token's own count is
// kept in its rig.
//
// Anyone else pays for their own rigs, so they get a count of their own per
// address, kept apart from the rig: a Reset does not clear it, and what they
// hang never uses up the tavern's counters, so a stranger can not block the
// house.
// defaultGhostPerDay is the ghost-level cap a fresh realm starts with. Every visitor plays through the
// house key, so the cap is shared by all of them; a pair of twins a cut leaves behind costs the house a
// small deposit for good, and 60 a day keeps that inside a budget.
const defaultGhostPerDay = 60

var (
	perToken    = 30                 // rigs one key may hang per day
	perDay      = 400                // rigs the house may hang per day, over all its tokens
	ghostPerDay = defaultGhostPerDay // ghost levels the house may hang per day

	today     int64
	usedTotal int
	usedGhost int

	// own counts the rigs each non-house address hung on its latest day.
	own = avl.NewTree()
)

// dayCount is one address's count of rigs hung on one day.
type dayCount struct {
	Day int64
	N   int
}

func init(cur realm) {
	house = cur.Previous().Address()
}

// Hang builds the rig for a level under a key, replacing any rig that key
// already had (the old one is untied, as Reset does). Levels 1 to 6 teach; level 7 is tonight's rigging.
func Hang(cur realm, token string, level int) {
	who := cur.Previous().Address()
	authorize(who, token)
	if level < 1 || level > rigging.MaxLevel {
		panic("level must be from 1 to " + strconv.Itoa(rigging.MaxLevel))
	}
	day := rollDay()
	shape := rigging.LevelShape(level, day)
	hung := 0
	if who == house {
		hung = hungToday(token, day)
		if hung >= perToken {
			panic("this key has hung all its rigs for today")
		}
		if usedTotal >= perDay {
			panic("the tavern has hung all its rigs for today")
		}
		if rigging.HasGhost(shape) {
			if usedGhost >= ghostPerDay {
				panic("the ghost levels are full for today")
			}
			usedGhost++
		}
		usedTotal++
	} else {
		c := ownCount(token, day)
		if c.N >= perToken {
			panic("this key has hung all its rigs for today")
		}
		c.N++
	}
	// a rig this one replaces is untied first, so a pair of twins still on its
	// ropes does not stay behind holding each other
	if v := rigs.Get(token); v != nil {
		old := v.(*rigging.Rig)
		old.Untie(old.Shape())
	}
	rg := rigging.Build(shape, day)
	rg.Hung = hung + 1
	rigs.Set(token, rg)
	chain.Emit("Hang",
		"token", token,
		"level", strconv.Itoa(level),
		"height", strconv.FormatInt(runtime.ChainHeight(), 10))
}

// Cut lets go of one rope. `*slot = nil` is the only line here that lets go of
// a hold; the lines around it check the rope and keep a count. Nothing here
// says what should fall.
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
		panic("nothing reaches that rope from the rafters any more, so cutting it changes nothing")
	}
	reachedBefore := rg.Reached(shape)
	rg.MarkCut(rope)
	*slot = nil // the one line: let go of this hold
	// count the pairs of twins this cut left out of reach
	reachedAfter := rg.Reached(shape)
	for _, pair := range rigging.TwinPairs(shape) {
		if reachedBefore[pair[0]] && !reachedAfter[pair[0]] && !reachedAfter[pair[1]] && !rg.IsCut(pair[2]) && !rg.IsCut(pair[3]) {
			stranded++
		}
	}
	chain.Emit("Cut",
		"token", token,
		"level", strconv.Itoa(rg.Level),
		"rope", strconv.Itoa(rope),
		"height", strconv.FormatInt(runtime.ChainHeight(), 10))
}

// Reset lets go of the whole rig. First it unties everything the rig still
// reaches, so a loop of things that hold each other, such as a ghost pair that
// no cut has orphaned yet, is broken and the chain removes it with the rest.
// A pair that a cut already left alone is out of reach: nothing holds a way to
// it any more, so it stays for good.
func Reset(cur realm, token string) {
	authorize(cur.Previous().Address(), token)
	rg := rigFor(token)
	level := rg.Level
	rg.Untie(rg.Shape())
	rigs.Remove(token)
	chain.Emit("Reset",
		"token", token,
		"level", strconv.Itoa(level),
		"height", strconv.FormatInt(runtime.ChainHeight(), 10))
}

// SetLimits changes the daily budget of the house. Only the house key may. A
// day limit of 0 pauses the house.
func SetLimits(cur realm, tokenLimit, dayLimit, ghostLimit int) {
	if cur.Previous().Address() != house {
		panic("only the house key may change the limits")
	}
	if tokenLimit < 1 || dayLimit < 0 || ghostLimit < 0 {
		panic("the per-key limit must be at least 1 and the others at least 0")
	}
	perToken, perDay, ghostPerDay = tokenLimit, dayLimit, ghostLimit
}

// ProposeHouse offers the house role to another address. Only the house key
// may. Nothing changes until that address calls AcceptHouse.
func ProposeHouse(cur realm, next address) {
	if cur.Previous().Address() != house {
		panic("only the house key may offer the house")
	}
	if !next.IsValid() {
		panic("that is not a valid address")
	}
	pendingHouse = next
}

// AcceptHouse takes the house role. Only the address that was offered it may.
func AcceptHouse(cur realm) {
	who := cur.Previous().Address()
	if !pendingHouse.IsValid() || who != pendingHouse {
		panic("the house was not offered to this address")
	}
	house = who
	pendingHouse = ""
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
var probeDay int64

func SetProbeDay(cur realm, d int64) {
	if cur.Previous().Address() != house {
		panic("house only")
	}
	probeDay = d
}

func rollDay() int64 {
	day := time.Now().Unix() / 86400
	if probeDay != 0 {
		day = probeDay
	}
	return rollDay2(day)
}

func rollDay2(day int64) int64 {
	if day != today {
		today = day
		usedTotal = 0
		usedGhost = 0
	}
	return day
}

// ownCount returns the count of a non-house address for this day, starting it
// if it is a new day. It lives outside the rig, so Reset does not clear it.
func ownCount(key string, day int64) *dayCount {
	if v := own.Get(key); v != nil {
		c := v.(*dayCount)
		if c.Day != day {
			c.Day, c.N = day, 0
		}
		return c
	}
	c := &dayCount{Day: day}
	own.Set(key, c)
	return c
}

// hungToday is how many rigs a house token has hung on this day. The count
// lives in the token's own rig, so it costs no storage of its own and nothing
// is left behind to free later; Reset starts the count again, and the
// tavern-wide cap is what bounds the house.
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
