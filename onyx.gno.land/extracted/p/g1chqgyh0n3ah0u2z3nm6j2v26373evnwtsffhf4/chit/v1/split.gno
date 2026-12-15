package chit

import (
	"crypto/bech32"
	"errors"
)

const (
	// TotalBPS is the sum every split must reach: 100% in basis points.
	TotalBPS = 10000
	// MaxReceivers caps how many receivers one channel pays.
	MaxReceivers = 4
)

var (
	ErrNoReceivers       = errors.New("chit: no receivers")
	ErrTooManyReceivers  = errors.New("chit: more than 4 receivers")
	ErrInvalidReceiver   = errors.New("chit: invalid receiver address")
	ErrNonCanonical      = errors.New("chit: receiver address is not in canonical form")
	ErrDuplicateReceiver = errors.New("chit: receiver listed twice")
	ErrZeroShare         = errors.New("chit: receiver share is zero")
	ErrSharesNotTotal    = errors.New("chit: shares must add up to 10000 bps")
)

// Split is one receiver's share of every settlement, in basis points.
type Split struct {
	Receiver address
	BPS      uint32
}

// ValidateSplits checks that splits name distinct valid receivers, each in
// canonical form (lowercase bech32), whose shares add up to exactly 100%.
// A realm runs it once, when a channel opens; the address check is the costly
// part, so Distribute does not repeat it.
func ValidateSplits(splits []Split) error {
	if len(splits) == 0 {
		return ErrNoReceivers
	}
	if len(splits) > MaxReceivers {
		return ErrTooManyReceivers
	}
	for _, s := range splits {
		if !s.Receiver.IsValid() {
			return ErrInvalidReceiver
		}
		if !isCanonical(s.Receiver) {
			return ErrNonCanonical
		}
	}
	return checkShares(splits)
}

// checkShares checks the count, the shares and repeated receivers, without
// decoding addresses.
func checkShares(splits []Split) error {
	if len(splits) == 0 {
		return ErrNoReceivers
	}
	if len(splits) > MaxReceivers {
		return ErrTooManyReceivers
	}
	var total uint32
	for i, s := range splits {
		if s.BPS == 0 {
			return ErrZeroShare
		}
		if s.BPS > TotalBPS {
			return ErrSharesNotTotal
		}
		for j := 0; j < i; j++ {
			if splits[j].Receiver == s.Receiver {
				return ErrDuplicateReceiver
			}
		}
		total += s.BPS
	}
	if total != TotalBPS {
		return ErrSharesNotTotal
	}
	return nil
}

// Distribute divides amount among splits. The parts always add up to amount;
// the rounding remainder goes to the first receiver. splits must have passed
// ValidateSplits when the channel opened: Distribute rechecks the shares but
// not the address spelling.
func Distribute(amount int64, splits []Split) ([]int64, error) {
	if amount < 0 {
		return nil, ErrNegativeAmount
	}
	if err := checkShares(splits); err != nil {
		return nil, err
	}

	parts := make([]int64, len(splits))
	var given int64
	whole, rest := amount/TotalBPS, amount%TotalBPS
	for i, s := range splits {
		// split the product so amount * bps never overflows int64
		bps := int64(s.BPS)
		parts[i] = whole*bps + rest*bps/TotalBPS
		given += parts[i]
	}
	parts[0] += amount - given
	return parts, nil
}

// isCanonical reports whether addr is written the one way the chain writes it.
// Uppercase and bech32m spellings decode to the same account, so without this
// check one account could appear twice in a split.
func isCanonical(addr address) bool {
	hrp, data, err := bech32.DecodeToBase256(string(addr))
	if err != nil {
		return false
	}
	again, err := bech32.EncodeFromBase256(hrp, data)
	return err == nil && again == string(addr)
}
