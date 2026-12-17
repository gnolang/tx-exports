// Package questrep is the shared, importable definition of Quest Board
// reputation. It holds no state: the numbers live in the Quest Board realm
// (gno.land/r/<ns>/questboard), which returns a questrep.Stats for any
// address. This package defines what those numbers mean, so every realm
// that gates on quest reputation (DAOs, forums, grant programs) uses the
// same formula and the same thresholds.
//
// Typical use from another realm:
//
//	import (
//		"gno.land/p/<ns>/questrep"
//		"gno.land/r/<ns>/questboard"
//	)
//
//	gate := questrep.Gate{MinScore: 10, MinCompleted: 1}
//	if !gate.Allows(questboard.Stats(caller)) { panic("not enough quest reputation") }
package questrep

import "gno.land/p/nt/ufmt/v0"

// Stats is an adventurer's record on the Quest Board.
type Stats struct {
	Completed    int   // quests accepted and paid (directly or by dispute)
	Rejected     int   // submissions the patron rejected
	DisputesWon  int   // disputes the reviewers decided in the adventurer's favour
	DisputesLost int   // disputes the reviewers decided against the adventurer
	Earned       int64 // total ugnot received, after the tavern fee
	Posted       int   // quests posted as a patron
	Paid         int64 // total ugnot paid out as a patron
}

// Reviewed is how many submissions reached a final verdict.
func (s Stats) Reviewed() int {
	return s.Completed + s.Rejected + s.DisputesLost
}

// AcceptanceRate is the share of reviewed submissions that were accepted,
// in whole percent (0-100). It is 0 when nothing has been reviewed yet.
func (s Stats) AcceptanceRate() int {
	r := s.Reviewed()
	if r == 0 {
		return 0
	}
	return s.Completed * 100 / r
}

// EarnedGNOT is Earned in whole GNOT (1 GNOT = 1,000,000 ugnot).
func (s Stats) EarnedGNOT() int64 {
	return s.Earned / 1_000_000
}

// Score is the single number other realms gate on:
//
//	10 points per completed quest
//	+ 1 point per whole GNOT earned (capped at 500, so money alone can't buy rank)
//	+ acceptance rate / 10 (0-10 points), once at least one quest is completed
//	- 5 points per lost dispute
//
// It never goes below zero.
func (s Stats) Score() int {
	earned := s.EarnedGNOT()
	if earned > 500 {
		earned = 500
	}
	score := s.Completed*10 + int(earned)
	if s.Completed > 0 {
		score += s.AcceptanceRate() / 10
	}
	score -= s.DisputesLost * 5
	if score < 0 {
		return 0
	}
	return score
}

// Rank is a tavern title for a score.
func Rank(score int) string {
	switch {
	case score >= 200:
		return "Legend"
	case score >= 100:
		return "Veteran"
	case score >= 40:
		return "Journeyman"
	case score >= 10:
		return "Adventurer"
	default:
		return "Newcomer"
	}
}

// Gate is a reusable reputation check. Zero fields are ignored.
type Gate struct {
	MinScore          int
	MinCompleted      int
	MinAcceptanceRate int // percent
}

// Allows reports whether stats pass every threshold of the gate.
func (g Gate) Allows(s Stats) bool {
	return s.Score() >= g.MinScore &&
		s.Completed >= g.MinCompleted &&
		(g.MinAcceptanceRate == 0 || s.AcceptanceRate() >= g.MinAcceptanceRate)
}

// Explain describes what the gate needs, for error messages and Render().
func (g Gate) Explain() string {
	out := ufmt.Sprintf("score >= %d", g.MinScore)
	if g.MinCompleted > 0 {
		out += ufmt.Sprintf(", at least %d completed quest(s)", g.MinCompleted)
	}
	if g.MinAcceptanceRate > 0 {
		out += ufmt.Sprintf(", acceptance rate >= %d%%", g.MinAcceptanceRate)
	}
	return out
}
