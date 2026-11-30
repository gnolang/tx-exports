// Package seatcycle verifies a proposed ring of exact, versioned preferences.
// Importers provide current state from their own ledger and apply the rotation
// only after Check returns an empty string. Seat numbers start at one.
package seatcycle

const MaxSeats = 32

type Preference struct {
	Wanted   int
	Revision uint64
	Redeemed bool
}

// Check is read-only. Each holder must have consented to the next seat in
// route, including the last holder's return edge to the first seat.
func Check(seats []Preference, route []int, revisions []uint64) string {
	if len(seats) > MaxSeats || len(route) < 2 || len(route) > len(seats) || len(route) != len(revisions) {
		return "invalid ring size"
	}
	var visited [MaxSeats]bool
	for i, seat := range route {
		if seat < 1 || seat > len(seats) {
			return "unknown seat"
		}
		if visited[seat-1] {
			return "seat repeated"
		}
		visited[seat-1] = true
		current := seats[seat-1]
		if current.Redeemed {
			return "seat already checked in"
		}
		if current.Revision != revisions[i] {
			return "stale approval"
		}
		if current.Wanted != route[(i+1)%len(route)] {
			return "missing approval for next seat"
		}
	}
	return ""
}
