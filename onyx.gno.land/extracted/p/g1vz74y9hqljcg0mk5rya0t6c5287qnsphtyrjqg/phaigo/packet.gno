package phaigo

import (
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"strconv"
)

var ErrPacketParams = errors.New("phaigo: invalid packet parameters")

// PacketEntropy derives 32 bytes from public claim data. It is deterministic
// and predictable by anyone who can see the chain: it decides how a pool is
// split between claimers, it is not a source of secret randomness.
func PacketEntropy(seed string, dropID uint64, claimIdx int64, claimer string, height int64, unixTime int64) [32]byte {
	s := DomainRand + seed +
		":" + strconv.FormatUint(dropID, 10) +
		":" + strconv.FormatInt(claimIdx, 10) +
		":" + claimer +
		":" + strconv.FormatInt(height, 10) +
		":" + strconv.FormatInt(unixTime, 10)
	return sha256.Sum256([]byte(s))
}

// ComputePacketShare returns the payout for the next claimer of a random-split
// packet (integer "double mean" method).
//
// Preconditions: remSlots >= 1, minUnit >= 1, remAmount >= remSlots*minUnit.
//
// Guarantees:
//   - remSlots == 1 returns remAmount, so the pool always empties exactly.
//   - otherwise the result r satisfies minUnit <= r <= min(2*(remAmount/remSlots),
//     remAmount-(remSlots-1)*minUnit), which leaves at least minUnit for every
//     remaining slot.
func ComputePacketShare(remAmount, remSlots, minUnit int64, entropy [32]byte) (int64, error) {
	if remSlots < 1 || minUnit < 1 || remAmount < 1 {
		return 0, ErrPacketParams
	}
	reserved, ok := SafeMulInt64(remSlots, minUnit)
	if !ok || remAmount < reserved {
		return 0, ErrPacketParams
	}
	if remSlots == 1 {
		return remAmount, nil
	}
	// remSlots >= 2, so remAmount/remSlots <= MaxInt64/2 and doubling cannot overflow.
	upper := (remAmount / remSlots) * 2
	maxAllowed := remAmount - (remSlots-1)*minUnit
	if upper > maxAllowed {
		upper = maxAllowed
	}
	if upper < minUnit {
		upper = minUnit
	}
	span := uint64(upper-minUnit) + 1
	r := binary.BigEndian.Uint64(entropy[:8])
	return minUnit + int64(r%span), nil
}
