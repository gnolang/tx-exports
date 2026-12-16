// Package seatmatch is a pure, deterministic top trading cycles matcher.
//
// The package has no realm state, clock, identity checks, callbacks, or realm
// imports. Callers pass fixed-size value inputs; the package returns fixed-size
// value outputs. Seat IDs are 1 through SeatCount. A choice of 0 is never valid;
// entries beyond Counts[i] are ignored.
//
// Matching rule:
//   - each remaining person points at the original holder of their most
//     preferred seat that is still remaining;
//   - a person with no remaining listed choice points at their own seat, which
//     is always their last acceptable choice;
//   - every cycle in that graph is assigned at once and removed;
//   - rounds are numbered from one, each displayed cycle starts at its smallest
//     seat ID, and cycles in a round are ordered by that ID.
//
// Because each round removes at least one person, the loop is bounded by
// MaxRounds = MaxSeats = 12.
package seatmatch

const (
	// MaxSeats is the hard cap on seats in one exchange.
	MaxSeats = 12
	// MaxChoices is the hard cap on ranked alternatives per seat.
	MaxChoices = 11
	// MaxRounds is the hard cap on settlement rounds.
	MaxRounds = 12
)

// Input is the complete matcher input by value.
type Input struct {
	SeatCount uint8
	Choices   [MaxSeats][MaxChoices]uint8
	Counts    [MaxSeats]uint8
}

// Cycle is one cycle in a settlement round. Seats are in pointing order:
// Seats[k] points at Seats[k+1], and the last points back at Seats[0].
type Cycle struct {
	Count uint8
	Seats [MaxSeats]uint8
}

// Round groups all cycles assigned in one settlement round.
type Round struct {
	CycleCount uint8
	Cycles     [MaxSeats]Cycle
}

// Result is the complete settlement receipt.
//
// Final and Round are indexed by original seat ID minus one. Rounds and
// RoundCount describe the displayed cycles.
type Result struct {
	Final      [MaxSeats]uint8
	Round      [MaxSeats]uint8
	RoundCount uint8
	Rounds     [MaxRounds]Round
}

// Match runs top trading cycles over a caller-validated fixed-size input.
//
// The caller must supply SeatCount in 1..MaxSeats, Counts[i] at most
// MaxChoices, and listed choice IDs in 1..SeatCount with no self-choice and no
// duplicate within one list. Entries at or beyond Counts[i] are ignored. Match
// checks the seat count, every count, and every listed choice ID up front; it
// does not re-check self-choices or duplicates, because the realm's
// parseChoices and the CLI's parseChoiceIDs enforce them before either
// implementation runs. For inputs outside the documented domain, results are
// not meaningful. It panics if a remaining person points at a seat that is no
// longer available.
func Match(in Input) Result {
	var out Result
	n := int(in.SeatCount)
	if n < 1 || n > MaxSeats {
		panic("seatmatch: seat count out of range")
	}
	for i := 0; i < n; i++ {
		count := int(in.Counts[i])
		if count > MaxChoices {
			panic("seatmatch: choice count out of range")
		}
		for c := 0; c < count; c++ {
			cand := in.Choices[i][c]
			if cand < 1 || cand > uint8(n) {
				panic("seatmatch: choice ID out of range")
			}
		}
	}

	var remaining [MaxSeats]bool
	for i := 0; i < n; i++ {
		remaining[i] = true
	}
	left := n

	for round := 1; round <= MaxRounds && left > 0; round++ {
		var next [MaxSeats]uint8
		for i := 0; i < n; i++ {
			if !remaining[i] {
				continue
			}
			picked := uint8(0)
			for c := 0; c < int(in.Counts[i]); c++ {
				cand := in.Choices[i][c]
				if remaining[int(cand)-1] {
					picked = cand
					break
				}
			}
			if picked == 0 {
				picked = uint8(i + 1)
			}
			if !remaining[int(picked)-1] {
				panic("seatmatch: pointer left the remaining set")
			}
			next[i] = picked
		}

		// Find every cycle in the functional graph. State: 0 unvisited,
		// 1 on the current walk, 2 already processed.
		var state [MaxSeats]uint8
		var cycles [MaxSeats]Cycle
		cycleCount := 0
		for start := 0; start < n; start++ {
			if !remaining[start] || state[start] != 0 {
				continue
			}
			var path [MaxSeats]int
			pathLen := 0
			cursor := start
			for state[cursor] == 0 {
				state[cursor] = 1
				path[pathLen] = cursor
				pathLen++
				cursor = int(next[cursor]) - 1
			}
			if state[cursor] == 1 {
				cycleStart := 0
				for path[cycleStart] != cursor {
					cycleStart++
				}
				count := pathLen - cycleStart
				// Rotate so the displayed cycle starts at its smallest seat.
				minPos := 0
				for k := 1; k < count; k++ {
					if path[cycleStart+k] < path[cycleStart+minPos] {
						minPos = k
					}
				}
				var cyc Cycle
				cyc.Count = uint8(count)
				for k := 0; k < count; k++ {
					cyc.Seats[k] = uint8(path[cycleStart+(minPos+k)%count] + 1)
				}
				cycles[cycleCount] = cyc
				cycleCount++
			}
			for k := 0; k < pathLen; k++ {
				state[path[k]] = 2
			}
		}
		if cycleCount == 0 {
			panic("seatmatch: no cycle found")
		}

		// Order cycles by their smallest seat ID.
		for i := 1; i < cycleCount; i++ {
			key := cycles[i]
			j := i - 1
			for j >= 0 && cycles[j].Seats[0] > key.Seats[0] {
				cycles[j+1] = cycles[j]
				j--
			}
			cycles[j+1] = key
		}

		var receipt Round
		receipt.CycleCount = uint8(cycleCount)
		for c := 0; c < cycleCount; c++ {
			cyc := cycles[c]
			receipt.Cycles[c] = cyc
			for k := 0; k < int(cyc.Count); k++ {
				idx := int(cyc.Seats[k]) - 1
				out.Final[idx] = next[idx]
				out.Round[idx] = uint8(round)
				remaining[idx] = false
				left--
			}
		}
		out.Rounds[round-1] = receipt
		out.RoundCount = uint8(round)
	}
	if left != 0 {
		panic("seatmatch: settlement incomplete")
	}
	return out
}
