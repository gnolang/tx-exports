package susucircle

import "errors"

var ErrRoundOutOfRange = errors.New("susucircle: round is outside the circle's rotation")

// Rounds are numbered from 1 for people and from 0 for slices. The helpers
// below take and return human round numbers (1..size) so the realm, the
// renderer and the tests all speak the same language.

// RecipientIndex returns the position in join order of the member who
// collects the pot in the given round. The first person to join (the
// organiser) collects in round 1, the second in round 2, and so on.
func RecipientIndex(round, size int) (int, error) {
	if size < MinMembers || size > MaxMembers || round < 1 || round > size {
		return -1, ErrRoundOutOfRange
	}
	return round - 1, nil
}

// PayoutRound is the inverse of RecipientIndex: the round in which the
// member at join position index collects.
func PayoutRound(index, size int) (int, error) {
	if size < MinMembers || size > MaxMembers || index < 0 || index >= size {
		return -1, ErrRoundOutOfRange
	}
	return index + 1, nil
}

// IsRoundFunded reports whether every member has paid into the round.
// It is the only gate in front of a payout: no partial pot is ever sent.
func IsRoundFunded(paid, size int) bool {
	return size > 0 && paid == size
}

// IsLastRound reports whether the given round completes the rotation.
func IsLastRound(round, size int) bool {
	return round == size
}
