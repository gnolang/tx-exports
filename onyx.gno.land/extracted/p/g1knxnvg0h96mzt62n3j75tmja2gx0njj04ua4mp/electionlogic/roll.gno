package electionlogic

import (
	"errors"
	"strings"
)

// RollVersion prefixes the roll hash input.
const RollVersion = "chapter/roll/v1"

var (
	ErrRollNotSorted = errors.New("roll must be sorted")
	ErrRollDuplicate = errors.New("roll has a duplicate address")
	ErrRollEmptyAddr = errors.New("roll has an empty address")
)

// RollHash hashes a sorted, duplicate-free list of addresses. The caller
// sorts (the realm reads AVL keys, which are already in order). This
// function rejects input that is not strictly increasing, so a bad caller
// cannot produce two hashes for the same roll.
//
// Input bytes: "chapter/roll/v1\n" + addresses joined with "\n".
func RollHash(sortedAddrs []string) (string, error) {
	for i, a := range sortedAddrs {
		if a == "" {
			return "", ErrRollEmptyAddr
		}
		if i > 0 {
			prev := sortedAddrs[i-1]
			if a == prev {
				return "", ErrRollDuplicate
			}
			if a < prev {
				return "", ErrRollNotSorted
			}
		}
	}
	return HashHex(RollVersion + "\n" + strings.Join(sortedAddrs, "\n")), nil
}
