package chit

import (
	"strconv"
	"strings"

	receipt "gno.land/p/g1chqgyh0n3ah0u2z3nm6j2v26373evnwtsffhf4/chit/v1"
)

// maxSplitsLen bounds the splits argument before any parsing: four bech32
// addresses with their shares fit well within it.
const maxSplitsLen = 256

// parseSplits reads "g1...:6000,g1...:4000" into validated splits. self is the
// realm's own address, which may never receive: coins sent there would be
// counted as nobody's.
func parseSplits(s string, self address) []receipt.Split {
	if s == "" || len(s) > maxSplitsLen {
		panic(ErrBadSplits)
	}
	parts := strings.Split(s, ",")
	if len(parts) > receipt.MaxReceivers {
		panic(receipt.ErrTooManyReceivers)
	}
	splits := make([]receipt.Split, 0, len(parts))
	for _, p := range parts {
		addr, bps, ok := strings.Cut(p, ":")
		if !ok {
			panic(ErrBadSplits)
		}
		n, err := strconv.ParseUint(bps, 10, 32)
		if err != nil {
			panic(ErrBadSplits)
		}
		if address(addr) == self {
			panic(ErrSelfReceiver)
		}
		splits = append(splits, receipt.Split{Receiver: address(addr), BPS: uint32(n)})
	}
	if err := receipt.ValidateSplits(splits); err != nil {
		panic(err)
	}
	return splits
}

// formatSplits writes splits back in the form parseSplits reads.
func formatSplits(splits []receipt.Split) string {
	var b strings.Builder
	for i, s := range splits {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(string(s.Receiver))
		b.WriteString(":")
		b.WriteString(strconv.FormatUint(uint64(s.BPS), 10))
	}
	return b.String()
}
