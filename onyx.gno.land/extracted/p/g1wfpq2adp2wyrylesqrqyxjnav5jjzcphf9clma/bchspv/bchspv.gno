// Package bchspv holds what differs between Bitcoin Cash and Bitcoin for a light client.
//
// The two chains share the 80-byte header, SHA-256 proof-of-work, the Merkle tree and the
// transaction format, so btcspv checks those for both. Bitcoin Cash sets its difficulty
// differently: for every block instead of every 2016, with the ASERT rule (aserti3-2d) in force
// since November 2020. That rule is here.
//
// The relay that uses it is r/bchrelay.
package bchspv

import (
	"errors"

	u256 "gno.land/p/onbloc/uint256/v0"
	btcspv "gno.land/p/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/btcspv/v2"
)

// The block the rule counts from: 661,647, the last one before ASERT took over.
const (
	AnchorHeight     = 661647
	anchorBits       = 0x1804dafe
	anchorParentTime = 1605447844 // time of block 661,646
)

const (
	targetSpacing = 600        // seconds per block
	halfLife      = 2 * 86_400 // the target doubles when blocks are this many seconds late, and halves when early
)

// ErrBeforeAnchor means the rule was not in force yet at that height.
var ErrBeforeAnchor = errors.New("bchspv: ASERT starts after block 661,647")

// Params returns the Bitcoin Cash constants that btcspv's proof-of-work check uses. The difficulty
// rule is RequiredBits below: never pass these to btcspv.RequiredBits.
func Params() btcspv.Params {
	p := btcspv.Mainnet()
	p.Name = "bitcoin-cash"
	p.Bech32HRP = "" // Bitcoin Cash has no bech32 addresses
	return p
}

// RequiredBits returns the nBits the header at height must carry, from its parent's timestamp
// (GetNextASERTWorkRequired in Bitcoin Cash Node). Nothing else about the chain is needed.
//
// The target is the anchor's times 2^(how late the chain is / halfLife). The power is computed in
// 16-bit fixed point with a cubic approximation, all in integers, so every node gets the same bits.
func RequiredBits(height uint64, parentTime uint32) (uint32, error) {
	if height <= AnchorHeight {
		return 0, ErrBeforeAnchor
	}
	late := int64(parentTime) - anchorParentTime - targetSpacing*int64(height-AnchorHeight)
	exponent := late * 65536 / halfLife
	shifts := exponent >> 16 // rounds down, also below zero
	frac := uint64(exponent - shifts<<16)
	factor := 65536 + (195_766_423_245_049*frac+971_821_376*frac*frac+5_127*frac*frac*frac+1<<47)>>48

	target, err := btcspv.CompactToTarget(anchorBits)
	if err != nil {
		return 0, err
	}
	p := Params()
	target.Mul(target, u256.NewUint(factor)) // under 2^188 * 2^17: no overflow
	shifts -= 16
	if shifts <= 0 {
		target.Rsh(target, uint(-shifts))
	} else {
		if uint64(target.BitLen())+uint64(shifts) > 256 {
			return p.PowLimitBits, nil
		}
		target.Lsh(target, uint(shifts))
	}
	if target.IsZero() {
		target = u256.One()
	}
	if target.Gt(p.PowLimit) {
		return p.PowLimitBits, nil
	}
	return btcspv.TargetToCompact(target), nil
}

// CheckHeader verifies that a header carries the difficulty Bitcoin Cash requires at height and
// meets it. The caller still checks that it links to its parent and is dated after the median of
// the last eleven blocks.
func CheckHeader(h btcspv.Header, height uint64, parentTime uint32) error {
	want, err := RequiredBits(height, parentTime)
	if err != nil {
		return err
	}
	if h.Bits != want {
		return ErrWrongBits
	}
	return btcspv.CheckProofOfWork(h, Params())
}

// ErrWrongBits means a header claims another difficulty than the chain requires.
var ErrWrongBits = errors.New("bchspv: header does not carry the required difficulty")
