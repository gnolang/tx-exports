// Package hiddenrole deals secret roles without a dealer and builds the public inputs that
// the Foul Brew circuits (circuits/src/ticket.circom, move.circom) are verified against.
//
// The flow it supports:
//  1. Each seat publishes an 80-bit identity commitment (and a seed commitment).
//  2. Each seat sends an anonymous ticket (ZK proof: "I own a seat, this is my one ticket").
//  3. Seats reveal their seeds; Deal shuffles the roles over the ticket slots.
//  4. Night moves and reveals are ZK proofs over Ctx, Pack80(seats) and Pack80(tickets).
//
// Nothing here hashes field elements: the chain only concatenates bytes, which is cheap.
package hiddenrole

import (
	"crypto/sha256"
	"encoding/binary"
)

const (
	MaxSeats = 8
	ModeTicket uint8 = 0
	ModeNight  uint8 = 1
	ModeReveal uint8 = 2

	Gnome     uint8 = 0
	Spiker    uint8 = 1
	Herbalist uint8 = 2

	NoTarget = 15
)

// Counts returns the exact number of Spikers and Herbalists for a table size (5-8).
func Counts(seats int) (spikers, herbalists int) {
	switch seats {
	case 5, 6:
		return 1, 1
	case 7, 8:
		return 2, 1
	}
	panic("tables have 5 to 8 seats")
}

// Deal returns the role of each ticket slot for a table of n seats, from a seed.
// Exact counts, uniform over all arrangements (Fisher-Yates driven by SHA-256 of the seed).
func Deal(n int, seed []byte) []uint8 {
	sp, hb := Counts(n)
	roles := make([]uint8, n)
	for i := 0; i < sp; i++ {
		roles[i] = Spiker
	}
	for i := sp; i < sp+hb; i++ {
		roles[i] = Herbalist
	}
	st := stream{seed: seed}
	for i := n - 1; i > 0; i-- {
		j := st.below(uint64(i + 1))
		roles[i], roles[j] = roles[j], roles[i]
	}
	return roles
}

// stream draws unbiased integers from SHA-256(seed || counter).
type stream struct {
	seed []byte
	ctr  uint64
}

func (s *stream) below(m uint64) uint64 {
	limit := ^uint64(0) - (^uint64(0) % m)
	for {
		var c [8]byte
		binary.BigEndian.PutUint64(c[:], s.ctr)
		s.ctr++
		h := sha256.Sum256(append(append([]byte{}, s.seed...), c[:]...))
		v := binary.BigEndian.Uint64(h[:8])
		if v < limit {
			return v % m
		}
	}
}

// Seed combines the revealed seat seeds (in seat order) with the ticket commitments
// (in slot order). Nobody controls it unless every seat colludes.
func Seed(tableID uint64, seeds [][]byte, tickets [][]byte) []byte {
	buf := []byte("foulbrew/deal/v1")
	var b [8]byte
	binary.BigEndian.PutUint64(b[:], tableID)
	buf = append(buf, b[:]...)
	for _, s := range seeds {
		x := sha256.Sum256(s)
		buf = append(buf, x[:]...)
	}
	for _, t := range tickets {
		buf = append(buf, t...)
	}
	h := sha256.Sum256(buf)
	return h[:]
}

// Pack80 packs up to 8 values of 10 bytes (80 bits, big-endian) into three 32-byte field
// elements, three values each, least significant first. A nil or empty value packs as zero
// (an empty or dead seat). Matches pack80 in circuits/lib/foulbrew.mjs.
func Pack80(vals [][]byte) [][]byte {
	if len(vals) > MaxSeats {
		panic("too many values")
	}
	out := make([][]byte, 3)
	for k := 0; k < 3; k++ {
		e := make([]byte, 32)
		for j := 0; j < 3; j++ {
			i := 3*k + j
			if i >= len(vals) || len(vals[i]) == 0 {
				continue
			}
			if len(vals[i]) != 10 {
				panic("values are 10 bytes")
			}
			// value j occupies bits [80j, 80j+80): bytes [32-10(j+1), 32-10j)
			copy(e[32-10*(j+1):32-10*j], vals[i])
		}
		out[k] = e
	}
	return out
}

// Ctx builds the context word: tableId (64 bits) | round (16) | mode (4) | 2 bits per slot role.
func Ctx(tableID uint64, round uint16, mode uint8, roles []uint8) []byte {
	if mode > 15 || len(roles) > MaxSeats {
		panic("bad ctx")
	}
	e := make([]byte, 32)
	binary.BigEndian.PutUint64(e[24:], tableID)
	binary.BigEndian.PutUint16(e[22:24], round)
	// bits 80.. : mode in bits 80-83, roles from bit 84
	var hi uint32 = uint32(mode)
	for s, r := range roles {
		if r > 2 {
			panic("bad role")
		}
		hi |= uint32(r) << uint(4+2*s)
	}
	// hi covers bits 80..111 -> bytes [18,22)
	binary.BigEndian.PutUint32(e[18:22], hi)
	return e
}

// NightAction splits a night proof's action output.
func NightAction(action uint64) (kind uint8, target int) {
	return uint8(action / 16), int(action % 16)
}

// RevealAction splits a reveal proof's action output.
func RevealAction(action uint64) (seat, slot int) {
	return int(action / 16), int(action % 16)
}
