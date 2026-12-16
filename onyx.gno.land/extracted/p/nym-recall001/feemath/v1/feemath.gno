// Package feemath computes a percentage fee.
//
// This version has a real flaw, kept on purpose: it is the recalled package in
// the Recall walkthrough. It rounds down, so any order small enough pays no
// fee at all, and a large order can be split to avoid the fee. Use
// gno.land/p/nym-recall001/feemath/v2.
package feemath

// Fee returns the fee on amount at bps basis points (100 bps = 1%).
func Fee(amount, bps int64) int64 {
	return amount * bps / 10000
}
