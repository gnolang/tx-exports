package uhodl

import (
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Proof of HODL.
//
// A Uhodl lock is a promise with money behind it: the coins cannot leave
// before the unlock date unless the owner breaks the lock and pays 10%. That
// makes a lock a costly, public signal that any other realm can read, live,
// in the same transaction, with no oracle, bridge or indexer in between.
//
// Uhodl exposes that signal as a credential:
//
//	uhodl.LockedFor(addr, 30)                // ugnot locked for at least 30 more days
//	uhodl.HasLocked(addr, 10_000_000, 30)    // at least 10 GNOT, at least 30 more days?
//	uhodl.Conviction(addr)                   // GNOT-days still promised (amount × days left)
//	uhodl.Record(addr)                       // locks kept and broken, forever
//	uhodl.Tier(addr)                         // "", "bronze", "silver", "gold", "diamond"
//
// The values change the moment the owner deposits, withdraws or breaks a
// lock, so a realm that gates on them never has to trust a snapshot. A broken
// lock stays on the owner's record forever. Two example realms in this
// repository use it: examples/den (a room only lockers can enter) and
// examples/poll (votes weighted by conviction).
//
// Reading the credential costs gas in proportion to the owner's active goals,
// which is capped at MaxActiveGoals.

// MaxActiveGoals is the most goals one saver can have active at once. It keeps
// the credential cheap for every realm that reads it.
const MaxActiveGoals = 32

// Conviction tier thresholds, in GNOT-days.
const (
	TierBronze  int64 = 100
	TierSilver  int64 = 1_000
	TierGold    int64 = 10_000
	TierDiamond int64 = 100_000
)

// record is one saver's lifetime track record.
type record struct {
	Kept        int
	Broken      int
	KeptUgnot   int64 // principal returned from kept locks
	BrokenUgnot int64 // principal in locks that were broken
	active      []uint64
}

var records = avl.NewTree() // owner -> *record

func recordOf(owner address) *record {
	v := records.Get(owner.String())
	if v == nil {
		return nil
	}
	return v.(*record)
}

func mustRecord(owner address) *record {
	r := recordOf(owner)
	if r == nil {
		r = &record{}
		records.Set(owner.String(), r)
	}
	return r
}

// trackOpen adds goal id to its owner's active list.
func trackOpen(owner address, id uint64) {
	r := mustRecord(owner)
	if len(r.active) >= MaxActiveGoals {
		panic("you already have " + strconv.Itoa(MaxActiveGoals) + " active goals: close one first")
	}
	r.active = append(r.active, id)
}

// trackClose removes g from its owner's active list and records the outcome.
func trackClose(g *Goal, principal int64, kept bool) {
	r := mustRecord(g.Owner)
	rest := make([]uint64, 0, len(r.active))
	for _, id := range r.active {
		if id != g.ID {
			rest = append(rest, id)
		}
	}
	r.active = rest
	if kept {
		r.Kept++
		r.KeptUgnot += principal
	} else {
		r.Broken++
		r.BrokenUgnot += principal
	}
}

// activeGoals calls fn for each active goal of owner.
func activeGoals(owner address, fn func(g *Goal)) {
	r := recordOf(owner)
	if r == nil {
		return
	}
	for _, id := range r.active {
		fn(mustGetGoal(id))
	}
}

// LockedFor returns the ugnot owner has locked in goals that stay locked for
// at least minDaysLeft more days. LockedFor(addr, 0) is everything owner has
// locked right now, including goals whose lock has ended but that are not yet
// withdrawn.
func LockedFor(owner address, minDaysLeft int) int64 {
	if minDaysLeft < 0 {
		minDaysLeft = 0
	}
	cutoff := time.Now().Add(time.Duration(minDaysLeft) * day)
	var sum int64
	activeGoals(owner, func(g *Goal) {
		if minDaysLeft == 0 || !g.UnlockAt.Before(cutoff) {
			sum += g.Balance
		}
	})
	return sum
}

// HasLocked reports whether owner has at least minUgnot locked for at least
// minDaysLeft more days. It is the one-line gate for other realms.
func HasLocked(owner address, minUgnot int64, minDaysLeft int) bool {
	return LockedFor(owner, minDaysLeft) >= minUgnot
}

// Conviction returns how much owner has promised to keep holding, in
// GNOT-days: each active goal counts its balance times the days left before it
// unlocks. 10 GNOT locked for 100 more days is 1,000 GNOT-days. Conviction
// falls every day as locks approach their end and drops to zero for a goal
// the moment it is broken or withdrawn.
func Conviction(owner address) int64 {
	now := time.Now()
	var sum int64
	activeGoals(owner, func(g *Goal) {
		left := g.UnlockAt.Sub(now)
		if left <= 0 || g.Balance <= 0 {
			return
		}
		sum += int64(mulDiv(uint64(g.Balance), uint64(left/time.Second), uint64(UgnotPerGnot)*86400))
	})
	return sum
}

// Record returns owner's lifetime record: locks kept and broken, and the
// principal in each. It never resets.
func Record(owner address) (kept, broken int, keptUgnot, brokenUgnot int64) {
	r := recordOf(owner)
	if r == nil {
		return 0, 0, 0, 0
	}
	return r.Kept, r.Broken, r.KeptUgnot, r.BrokenUgnot
}

// ActiveGoalIDs returns the ids of owner's active goals.
func ActiveGoalIDs(owner address) []uint64 {
	r := recordOf(owner)
	if r == nil {
		return nil
	}
	return append([]uint64(nil), r.active...)
}

// Tier names owner's conviction level: "", "bronze", "silver", "gold" or
// "diamond".
func Tier(owner address) string {
	return tierFor(Conviction(owner))
}

func tierFor(c int64) string {
	switch {
	case c >= TierDiamond:
		return "diamond"
	case c >= TierGold:
		return "gold"
	case c >= TierSilver:
		return "silver"
	case c >= TierBronze:
		return "bronze"
	}
	return ""
}

// TierEmoji is a short label for a tier, for realms that show it.
func TierEmoji(tier string) string {
	switch tier {
	case "diamond":
		return "💎 Diamond"
	case "gold":
		return "🥇 Gold"
	case "silver":
		return "🥈 Silver"
	case "bronze":
		return "🥉 Bronze"
	}
	return "no tier"
}
