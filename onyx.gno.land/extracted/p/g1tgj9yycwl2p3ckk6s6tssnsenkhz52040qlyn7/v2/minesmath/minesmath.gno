package minesmath

import (
	"crypto/sha256"
)

const (
	GridSize        = 25 // 5x5 GnoMine grid
	BPS       int64 = 10000
	DefaultEdgeBps  = 200 // 2.00% house edge -> goes 100% to community LP vault
)

// CalcMultiplierBps computes the exact hypergeometric 5x5 Mines multiplier in basis points.
// Mirrors PlayKaboom's exact integer combinatoric math with zero floating-point drift.
func CalcMultiplierBps(safeReveals int, mineCount int, houseEdgeBps int64) int64 {
	if safeReveals < 0 || mineCount < 1 || mineCount >= GridSize || safeReveals+mineCount > GridSize {
		return 0
	}
	if safeReveals == 0 {
		return BPS
	}
	// Use iterative scaled division to prevent int64 overflow while preserving exact precision.
	mult := BPS
	for i := 0; i < safeReveals; i++ {
		tilesRem := int64(GridSize - i)
		safeRem := int64(GridSize - mineCount - i)
		mult = (mult * tilesRem) / safeRem
	}
	return (mult * (BPS - houseEdgeBps)) / BPS
}

// DeriveMineMask deterministically derives a 25-bit bitmask with exactly mineCount bits set
// using SHA-256 Fisher-Yates over the 5x5 board. Identical to the browser verifier.
func DeriveMineMask(seed string, mineCount int) uint32 {
	if mineCount < 1 {
		mineCount = 1
	}
	if mineCount >= GridSize {
		mineCount = GridSize - 1
	}
	tiles := make([]int, GridSize)
	for i := 0; i < GridSize; i++ {
		tiles[i] = i
	}
	for i := 0; i < mineCount; i++ {
		h := sha256.Sum256([]byte(seed + ":" + itoa(i)))
		r := uint64(h[0])<<56 | uint64(h[1])<<48 | uint64(h[2])<<40 | uint64(h[3])<<32 |
			uint64(h[4])<<24 | uint64(h[5])<<16 | uint64(h[6])<<8 | uint64(h[7])
		j := i + int(r%uint64(GridSize-i))
		tiles[i], tiles[j] = tiles[j], tiles[i]
	}
	var mask uint32
	for i := 0; i < mineCount; i++ {
		mask |= uint32(1) << uint(tiles[i])
	}
	return mask
}

// IsMine reports whether tileIdx (0..24) contains a mine in mask.
func IsMine(mask uint32, tileIdx int) bool {
	if tileIdx < 0 || tileIdx >= GridSize {
		return false
	}
	return (mask & (uint32(1) << uint(tileIdx))) != 0
}

// MaxBetForVault returns the maximum allowed bet in ugnot so a 1-safe-reveal or cap payout
// never threatens vault solvency (PlayKaboom health-aware cap).
func MaxBetForVault(vaultBalanceUgnot int64, maxExposureBps int64) int64 {
	if vaultBalanceUgnot <= 0 || maxExposureBps <= 0 {
		return 0
	}
	return (vaultBalanceUgnot * maxExposureBps) / BPS
}

// SHA256Hex returns the lowercase 64-character hex SHA-256 digest of input.
func SHA256Hex(input string) string {
	h := sha256.Sum256([]byte(input))
	const hexDigits = "0123456789abcdef"
	var out [64]byte
	for i := 0; i < 32; i++ {
		out[i*2] = hexDigits[h[i]>>4]
		out[i*2+1] = hexDigits[h[i]&0x0f]
	}
	return string(out[:])
}

// VerifyHashStep proves that preimageHex hashes directly to expectedHashHex via SHA-256.
// Used on every Commit-Reveal VRF tile reveal so the house cannot alter pre-committed randomness.
func VerifyHashStep(preimageHex string, expectedHashHex string) bool {
	if len(preimageHex) != 64 || len(expectedHashHex) != 64 {
		return false
	}
	return SHA256Hex(preimageHex) == expectedHashHex
}

// VerifyHashChainN verifies that hashing seedHex n times produces expectedRootHex.
func VerifyHashChainN(seedHex string, steps int, expectedRootHex string) bool {
	if len(seedHex) != 64 || len(expectedRootHex) != 64 || steps < 0 || steps > GridSize {
		return false
	}
	cur := seedHex
	for i := 0; i < steps; i++ {
		cur = SHA256Hex(cur)
	}
	return cur == expectedRootHex
}

// EvalStepIsMine evaluates a single tile pick using the verified VRF preimage, player clientSeed,
// gameID, and tileIdx with exact hypergeometric odds: P(mine) = mineCount / remainingTiles.
func EvalStepIsMine(preimageHex string, clientSeed string, gameID uint64, tileIdx int, remainingTiles int, mineCount int) bool {
	if remainingTiles <= 0 || mineCount <= 0 {
		return false
	}
	if mineCount >= remainingTiles {
		return true
	}
	msg := "gnomine-vrf:" + preimageHex + ":" + clientSeed + ":" + u64toa(gameID) + ":" + itoa(tileIdx)
	h := sha256.Sum256([]byte(msg))
	r := uint64(h[0])<<56 | uint64(h[1])<<48 | uint64(h[2])<<40 | uint64(h[3])<<32 |
		uint64(h[4])<<24 | uint64(h[5])<<16 | uint64(h[6])<<8 | uint64(h[7])
	return (r % uint64(remainingTiles)) < uint64(mineCount)
}

func u64toa(v uint64) string {
	if v == 0 {
		return "0"
	}
	var buf [20]byte
	i := len(buf)
	for v > 0 {
		i--
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	return string(buf[i:])
}

func itoa(v int) string {
	if v == 0 {
		return "0"
	}
	var buf [12]byte
	i := len(buf)
	for v > 0 {
		i--
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	return string(buf[i:])
}
