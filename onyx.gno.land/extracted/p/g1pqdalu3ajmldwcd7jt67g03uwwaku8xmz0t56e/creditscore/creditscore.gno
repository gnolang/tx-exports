// Package creditscore provides deterministic on-chain reputation and trust
// scoring for CirclePot ROSCA participants.
package creditscore

import (
	"gno.land/p/nt/avl/v0"
)

const (
	BaseScore       int64 = 300
	MaxScore        int64 = 1000
	MinScore        int64 = 0
	OnTimeBonus     int64 = 25
	StreakBonusUnit int64 = 10
	MaxStreakBonus  int64 = 100
	CompletedBonus  int64 = 50
	LatePenalty     int64 = 40
	SlashPenalty    int64 = 120
)

// Trust tier names.
const (
	TierNew      = "New"
	TierReliable = "Reliable"
	TierTrusted  = "Trusted"
	TierElder    = "Elder"
)

// Profile holds credit history for a single participant address.
type Profile struct {
	Address          address
	OnTimePayments   int64
	LatePayments     int64
	Slashes          int64
	CompletedCircles int64
	Streak           int64
}

// Tracker maintains per-address credit profiles in a deterministic AVL tree.
type Tracker struct {
	profiles *avl.Tree
}

// NewTracker creates a new empty credit score Tracker.
func NewTracker() *Tracker {
	return &Tracker{
		profiles: avl.NewTree(),
	}
}

func (t *Tracker) getOrCreate(addr address) *Profile {
	if !addr.IsValid() {
		panic("invalid address")
	}
	key := addr.String()
	if val := t.profiles.Get(key); val != nil {
		return val.(*Profile)
	}
	p := &Profile{Address: addr}
	t.profiles.Set(key, p)
	return p
}

// RecordOnTime records an on-time round contribution and increments the streak.
func (t *Tracker) RecordOnTime(addr address) {
	p := t.getOrCreate(addr)
	p.OnTimePayments++
	p.Streak++
}

// RecordLate records a late contribution and resets the current streak.
func (t *Tracker) RecordLate(addr address) {
	p := t.getOrCreate(addr)
	p.LatePayments++
	p.Streak = 0
}

// RecordSlash records a bond slash for a missed payment and resets the streak.
func (t *Tracker) RecordSlash(addr address) {
	p := t.getOrCreate(addr)
	p.Slashes++
	p.Streak = 0
}

// RecordCompletedCircle records a successfully completed ROSCA circle.
func (t *Tracker) RecordCompletedCircle(addr address) {
	p := t.getOrCreate(addr)
	p.CompletedCircles++
}

// GetProfile returns a value copy of the address's credit profile.
func (t *Tracker) GetProfile(addr address) Profile {
	if !addr.IsValid() {
		return Profile{}
	}
	if val := t.profiles.Get(addr.String()); val != nil {
		return *val.(*Profile)
	}
	return Profile{Address: addr}
}

// ComputeScore computes a deterministic score in [0, 1000] from a Profile.
func ComputeScore(p Profile) int64 {
	// Cap positive terms before multiplication to prevent int64 overflow.
	onTime := p.OnTimePayments
	if onTime > 100 {
		onTime = 100
	}
	completed := p.CompletedCircles
	if completed > 100 {
		completed = 100
	}
	streakBonus := p.Streak * StreakBonusUnit
	if streakBonus > MaxStreakBonus {
		streakBonus = MaxStreakBonus
	}
	if streakBonus < 0 {
		streakBonus = 0
	}

	late := p.LatePayments
	if late > 100 {
		late = 100
	}
	slashes := p.Slashes
	if slashes > 100 {
		slashes = 100
	}

	score := BaseScore +
		onTime*OnTimeBonus +
		streakBonus +
		completed*CompletedBonus -
		late*LatePenalty -
		slashes*SlashPenalty

	if score < MinScore {
		return MinScore
	}
	if score > MaxScore {
		return MaxScore
	}
	return score
}

// Score returns the current deterministic credit score (0-1000) for addr.
func (t *Tracker) Score(addr address) int64 {
	return ComputeScore(t.GetProfile(addr))
}

// TierForScore maps a numeric score to a trust tier.
func TierForScore(score int64) string {
	switch {
	case score >= 850:
		return TierElder
	case score >= 650:
		return TierTrusted
	case score >= 400:
		return TierReliable
	default:
		return TierNew
	}
}

// Tier returns the current trust tier for addr.
func (t *Tracker) Tier(addr address) string {
	return TierForScore(t.Score(addr))
}

// Iterate walks all tracked profiles in sorted address order, passing value copies.
func (t *Tracker) Iterate(fn func(Profile) bool) {
	t.profiles.Iterate("", "", func(_ string, val any) bool {
		p := val.(*Profile)
		return fn(*p)
	})
}
