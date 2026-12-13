package onewrongstep

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

// Board and odds. They match the original Zama/FHEVM build exactly.
const (
	Rows     = 9 // rows on the bridge
	Cols     = 5 // tiles per row
	EasyRows = 4 // rows [0, EasyRows) have p = 25% traps per tile, the rest 50%

	BPS           int64 = 10_000 // 10_000 = 1.00x
	EasyFactorBps int64 = 12_933 // 0.97 / 0.75
	HardFactorBps int64 = 19_400 // 0.97 / 0.50

	SeedLen = 32 // bytes per hash-chain link
)

// MultiplierAfter returns the multiplier, in basis points, after clearing `rows` safe rows.
// MultiplierAfter(0) = 10_000 (1.00x), MultiplierAfter(9) ≈ 767_000 (≈ 76.7x).
func MultiplierAfter(rows int) int64 {
	m := BPS
	for r := 0; r < rows && r < Rows; r++ {
		if r < EasyRows {
			m = m * EasyFactorBps / BPS
		} else {
			m = m * HardFactorBps / BPS
		}
	}
	return m
}

// RowMask derives the trap mask of one row (bit c set = tile c is a trap) from the revealed
// hash-chain seed for that row, the player's client seed, the game id and the 0-based row index:
//
//	h    = sha256(seed ‖ "|" ‖ clientSeed ‖ "|" ‖ gameID ‖ "|" ‖ row)   (gameID and row in decimal)
//	mask = h[0]            (row >= EasyRows: p = 50% per tile)
//	mask = h[0] & h[1]     (row <  EasyRows: p = 25% per tile)
//	mask &= 0b11111
//	if mask == 0b11111 { mask ^= 1 << (h[2] % 5) }   // never five traps in a row
//
// It is exported so anyone can recompute a finished board from the published seeds.
func RowMask(seed []byte, clientSeed string, gameID, row int) uint8 {
	msg := make([]byte, 0, len(seed)+len(clientSeed)+24)
	msg = append(msg, seed...)
	msg = append(msg, '|')
	msg = append(msg, clientSeed...)
	msg = append(msg, '|')
	msg = append(msg, strconv.Itoa(gameID)...)
	msg = append(msg, '|')
	msg = append(msg, strconv.Itoa(row)...)
	h := sha256.Sum256(msg)

	mask := h[0]
	if row < EasyRows {
		mask &= h[1]
	}
	mask &= 31
	if mask == 31 {
		mask ^= uint8(1) << (h[2] % Cols)
	}
	return mask
}

// IsTrap reports whether tile col is a trap in the given row mask.
func IsTrap(mask uint8, col int) bool {
	return mask&(uint8(1)<<uint(col)) != 0
}

// linksTo reports whether sha256(seed) == prev, i.e. seed is the next link of the chain after prev.
func linksTo(seed, prev []byte) bool {
	return bytesEqual(sha256Sum(seed), prev)
}

func sha256Sum(b []byte) []byte {
	h := sha256.Sum256(b)
	return h[:]
}

func bytesEqual(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// decodeSeed parses a 64-char hex string into 32 bytes, or panics.
func decodeSeed(s string) []byte {
	if len(s) != SeedLen*2 {
		panic("seed must be 64 hex characters")
	}
	b, err := hex.DecodeString(s)
	if err != nil {
		panic("seed is not valid hex")
	}
	return b
}

// validClientSeed: 1-64 chars of [A-Za-z0-9_-], so it is safe in Markdown and JSON as is.
func validClientSeed(s string) bool {
	if len(s) == 0 || len(s) > 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}
