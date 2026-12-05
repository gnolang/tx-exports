// Package tally implements an instant-runoff (ranked-choice) count as a pure
// function over plain data.
//
// Everything here is deterministic and side-effect free: same options, same
// ballots, same rounds — no clock, no caller identity, no ordering that depends
// on how the ballots happen to be stored. That is the whole point of keeping it
// in its own file: the count can be re-run and audited without replaying any
// chain state.
package rankroom

import "strings"

// RoundResult is one round of the count, captured so a reader can see *why* the
// final winner is the winner rather than trusting a number.
type RoundResult struct {
	Round      int
	Active     []int // option IDs still standing at the start of this round
	Counts     []int // votes for each entry of Active, same order
	Total      int   // ballots that still had a preference in this round
	Exhausted  int   // ballots with no remaining preference
	Leader     int   // option ID with the most votes in this round
	Majority   int   // votes needed to win outright in this round
	Eliminated int   // option ID dropped after this round, -1 if none
	Winner     int   // option ID decided by this round, -1 if none
}

// MaxOptions caps how many options one room may carry. The count is O(rounds ×
// ballots × options) and runs inside a query, so the bound is a gas bound.
const MaxOptions = 16

// Tally runs instant-runoff over optionIDs and ballots and returns the winner
// plus every round it took to get there. ballots[i] is voter i's ranking as a
// list of option IDs, best first; entries that name an option outside
// optionIDs are ignored, which is what makes a ballot survive its top choice
// being eliminated.
//
// Returns -1 when there is nothing to decide (no options, or no ballots at all).
// Ties for elimination are broken by dropping the *highest* option ID, so the
// rule is total and reproducible: option IDs are assigned in creation order, so
// an older option survives a tie against a newer one.
func Tally(optionIDs []int, ballots [][]int) (int, []RoundResult) {
	rounds := []RoundResult{}
	if len(optionIDs) == 0 || len(optionIDs) > MaxOptions || len(ballots) == 0 {
		return -1, rounds
	}
	active := make([]int, len(optionIDs))
	copy(active, optionIDs)

	// Each round removes exactly one option, so len(optionIDs) rounds is enough;
	// the extra iteration is for the round that declares the last option winner.
	for guard := 0; guard <= len(optionIDs); guard++ {
		counts := make([]int, len(active))
		exhausted := 0
		for _, ranking := range ballots {
			pick := firstActive(ranking, active)
			if pick < 0 {
				exhausted++
			} else {
				counts[pick]++
			}
		}
		total := len(ballots) - exhausted
		majority := total/2 + 1

		bestIdx, best, tied := 0, -1, false
		for i, c := range counts {
			switch {
			case c > best:
				best, bestIdx, tied = c, i, false
			case c == best:
				tied = true
			}
		}

		rr := RoundResult{
			Round:      len(rounds) + 1,
			Active:     append([]int{}, active...),
			Counts:     append([]int{}, counts...),
			Total:      total,
			Exhausted:  exhausted,
			Leader:     active[bestIdx],
			Majority:   majority,
			Eliminated: -1,
			Winner:     -1,
		}
		if len(active) == 1 {
			rr.Winner = active[0]
			rounds = append(rounds, rr)
			return active[0], rounds
		}
		if !tied && total > 0 && best >= majority {
			rr.Winner = active[bestIdx]
			rounds = append(rounds, rr)
			return active[bestIdx], rounds
		}

		weakest := 0
		for i := 1; i < len(counts); i++ {
			if counts[i] < counts[weakest] ||
				(counts[i] == counts[weakest] && active[i] > active[weakest]) {
				weakest = i
			}
		}
		rr.Eliminated = active[weakest]
		rounds = append(rounds, rr)
		active = append(active[:weakest], active[weakest+1:]...)
	}
	return active[0], rounds
}

// firstActive returns the index in active of the ballot's highest-ranked option
// that is still standing, or -1 when every ranked option has been eliminated.
func firstActive(ranking []int, active []int) int {
	for _, want := range ranking {
		for i, have := range active {
			if have == want {
				return i
			}
		}
	}
	return -1
}

// CheckRanking reports "" when ranking is a legal ballot for options, or the
// reason it is not. A legal ballot names at least one option, names each option
// at most once, and names only options that exist in the room.
func CheckRanking(ranking []int, optionIDs []int) string {
	if len(ranking) == 0 {
		return "rankroom: a ballot must rank at least one option"
	}
	seen := make(map[int]bool, len(ranking))
	for _, r := range ranking {
		if seen[r] {
			return "rankroom: duplicate option in ballot"
		}
		seen[r] = true
	}
	if len(ranking) > len(optionIDs) {
		return "rankroom: a ballot cannot rank more options than the room has"
	}
	for _, r := range ranking {
		known := false
		for _, o := range optionIDs {
			if o == r {
				known = true
				break
			}
		}
		if !known {
			return "rankroom: ballot names an option this room does not have"
		}
	}
	return ""
}

// ParseRanking turns "3,1,2" into []int{3,1,2}. Whitespace around each part is
// ignored; an empty part, a non-number, or a value <= 0 is an error. Parsing is
// strict on purpose: a silently-misread ballot is worse than a rejected one.
func ParseRanking(s string) ([]int, string) {
	parts := strings.Split(s, ",")
	ids := make([]int, 0, len(parts))
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p == "" {
			return nil, "rankroom: empty entry in ranking"
		}
		for _, c := range p {
			if c < '0' || c > '9' {
				return nil, "rankroom: ranking must be comma-separated option IDs: " + s
			}
		}
		if len(p) > 9 {
			return nil, "rankroom: option ID out of range: " + p
		}
		n := 0
		for _, c := range p {
			n = n*10 + int(c-'0')
		}
		if n == 0 {
			return nil, "rankroom: option IDs start at 1: " + p
		}
		ids = append(ids, n)
	}
	return ids, ""
}
