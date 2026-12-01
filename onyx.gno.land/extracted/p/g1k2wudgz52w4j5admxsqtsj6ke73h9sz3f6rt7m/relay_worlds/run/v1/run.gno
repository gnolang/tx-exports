// Package run answers who may act on a floor, and how misses and hints count.
// Odd floors give the code to seat A and the switches to seat B. Even floors swap them.
package run

const (
	Code     = "code"
	Sequence = "sequence"
	Door     = "door"
	SeatA    = "a"
	SeatB    = "b"
	Either   = "either"
)

// Seat is the seat that acts in a room on a 1-based floor.
// A door accepts either seat. An unknown room returns an empty string.
func Seat(floor int, room string) string {
	if floor < 1 {
		return ""
	}
	odd := floor%2 == 1
	switch room {
	case Code:
		if odd {
			return SeatA
		}
		return SeatB
	case Sequence:
		if odd {
			return SeatB
		}
		return SeatA
	case Door:
		return Either
	default:
		return ""
	}
}

// SeatOf reports which seat caller holds. The second result is false for anyone else.
func SeatOf(playerA, playerB, caller address) (string, bool) {
	if caller.IsValid() && caller == playerA {
		return SeatA, true
	}
	if caller.IsValid() && caller == playerB {
		return SeatB, true
	}
	return "", false
}

// Member reports whether caller is one of the two seats.
func Member(playerA, playerB, caller address) bool {
	_, ok := SeatOf(playerA, playerB, caller)
	return ok
}

// MayAct reports whether seat may take this room on this floor.
func MayAct(floor int, room string, seat string) bool {
	actor := Seat(floor, room)
	if actor == Either {
		return seat == SeatA || seat == SeatB
	}
	return actor != "" && actor == seat
}

// Miss records one more miss. limit 0 never ends the run.
// The bool is true when this miss reaches the limit.
func Miss(count, limit int) (int, bool) {
	if count < 0 || limit < 0 {
		panic("Miss counts must not be negative.")
	}
	next := count + 1
	if limit == 0 {
		return next, false
	}
	return next, next >= limit
}

// Hint records the next hint level. The bool is false when none remain.
func Hint(level, max int) (int, bool) {
	if level < 0 || max < 0 {
		panic("Hint counts must not be negative.")
	}
	if level >= max {
		return level, false
	}
	return level + 1, true
}
