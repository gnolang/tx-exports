// Package feemath computes a percentage fee that cannot be dodged by splitting
// a payment into small parts.
package feemath

import "math"

// Fee returns the fee on amount at bps basis points (100 bps = 1%), rounded
// up. It panics on a negative amount or a rate outside 0 to 10000.
func Fee(amount, bps int64) int64 {
	if amount < 0 {
		panic("feemath: negative amount")
	}
	if bps < 0 || bps > 10000 {
		panic("feemath: rate must be between 0 and 10000 basis points")
	}
	if bps == 0 {
		return 0
	}
	// Split amount so the multiplication cannot overflow.
	whole, rest := amount/10000, amount%10000
	if whole > math.MaxInt64/bps {
		panic("feemath: overflow")
	}
	return whole*bps + (rest*bps+9999)/10000
}
