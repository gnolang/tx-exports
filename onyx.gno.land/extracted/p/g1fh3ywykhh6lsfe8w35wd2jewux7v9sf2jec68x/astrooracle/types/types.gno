package types

import (
	"math/bits"
	"strconv"
	"strings"
)

const (
	// DomainV1 is the canonical domain separation prefix matching offchain/pkg/protocol.
	DomainV1 = "ASTRO_ORACLE_V1"

	// DefaultDecimals is the standard fixed-point precision (1e8) for USD feeds.
	DefaultDecimals uint8 = 8

	// MaxBps represents 100.00% in basis points.
	MaxBps uint64 = 10000
)

// PriceData stores an accepted on-chain oracle round.
type PriceData struct {
	FeedID      string
	Price       uint64
	Decimals    uint8
	Timestamp   int64
	BlockHeight int64
	RoundID     uint64
	SignerCount int
}

// FeedConfig defines operational and safety bounds for a registered price feed.
type FeedConfig struct {
	FeedID                string
	Decimals              uint8
	HeartbeatSec          int64
	MaxDeviationBps       uint64
	MaxPublishAgeSec      int64
	MaxFutureSkewSec      int64
	MaxTimestampSpreadSec int64
	HistoryCap            int
	Paused                bool
}

// SignedObservation is a single signer's price attestation.
type SignedObservation struct {
	Price        uint64
	Timestamp    int64
	PubKeyHex    string
	SignatureHex string
}

// BatchFeedUpdate groups observations for one feed inside a batch update.
type BatchFeedUpdate struct {
	FeedID       string
	Observations []SignedObservation
}

// U128 is a 128-bit unsigned integer backed by Gno stdlib math/bits.
type U128 struct {
	Hi uint64
	Lo uint64
}

// Mul64 returns the full 128-bit product a * b.
func Mul64(a, b uint64) U128 {
	hi, lo := bits.Mul64(a, b)
	return U128{Hi: hi, Lo: lo}
}

// Add returns x + y and whether the sum overflowed 128 bits.
func (x U128) Add(y U128) (U128, bool) {
	lo, carry := bits.Add64(x.Lo, y.Lo, 0)
	hi, carry := bits.Add64(x.Hi, y.Hi, carry)
	return U128{Hi: hi, Lo: lo}, carry != 0
}

// Div64 divides x by a non-zero uint64 divisor d, returning quotient and remainder.
func (x U128) Div64(d uint64) (U128, uint64) {
	if d == 0 {
		panic("astrooracle/types: division by zero")
	}
	qHi, rHi := bits.Div64(0, x.Hi, d)
	qLo, rLo := bits.Div64(rHi, x.Lo, d)
	return U128{Hi: qHi, Lo: qLo}, rLo
}

// MulDiv64 computes floor(a * b / d) without 64-bit intermediate overflow.
// Returns (result, true) if result fits in uint64, or (^uint64(0), false) on overflow.
func MulDiv64(a, b, d uint64) (uint64, bool) {
	if d == 0 {
		panic("astrooracle/types: division by zero")
	}
	prod := Mul64(a, b)
	if prod.Hi >= d {
		return ^uint64(0), false
	}
	q, _ := bits.Div64(prod.Hi, prod.Lo, d)
	return q, true
}

// DeviationBps computes abs(newPrice - oldPrice) * 10000 / oldPrice using overflow-safe 128-bit math.
func DeviationBps(oldPrice, newPrice uint64) uint64 {
	if oldPrice == 0 {
		return 0
	}
	var diff uint64
	if newPrice >= oldPrice {
		diff = newPrice - oldPrice
	} else {
		diff = oldPrice - newPrice
	}
	if diff == 0 {
		return 0
	}
	res, ok := MulDiv64(diff, MaxBps, oldPrice)
	if !ok {
		return ^uint64(0)
	}
	return res
}

// FormatFixed formats a fixed-point price with the specified number of decimals.
func FormatFixed(price uint64, decimals uint8) string {
	s := strconv.FormatUint(price, 10)
	if decimals == 0 {
		return s
	}
	d := int(decimals)
	if len(s) <= d {
		return "0." + strings.Repeat("0", d-len(s)) + s
	}
	split := len(s) - d
	return s[:split] + "." + s[split:]
}
