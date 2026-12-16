// Package splitmath provides pure, deterministic basis-point (bps) payout split
// validation, parsing, and dust-free integer distribution for Gno.land realms.
package splitmath

import (
	"errors"
	"strconv"
	"strings"
)

const (
	// TotalBps represents 100.00% in basis points.
	TotalBps int64 = 10000
	// MaxRecipients caps split fan-out to keep gas predictable.
	MaxRecipients = 16
)

var (
	ErrEmptyRecipients    = errors.New("splitmath: at least one recipient is required")
	ErrTooManyRecipients  = errors.New("splitmath: recipient count exceeds limit (16)")
	ErrInvalidAddress     = errors.New("splitmath: invalid recipient address")
	ErrDuplicateAddress   = errors.New("splitmath: duplicate recipient address")
	ErrInvalidBps         = errors.New("splitmath: recipient bps must be positive")
	ErrBpsSumMismatch     = errors.New("splitmath: recipient bps must sum to 10000")
	ErrNonPositiveAmount  = errors.New("splitmath: total amount must be positive")
	ErrInvalidSplitFormat = errors.New("splitmath: expected 'address:bps[:label]' entries separated by commas")
)

// Recipient represents one party in a revenue or milestone payout split.
type Recipient struct {
	Address address
	Bps     int64
	Label   string
}

// ValidateSplits verifies that recipients are non-empty, bounded, unique,
// valid Gno addresses, and that their basis points sum to exactly 10000.
func ValidateSplits(recipients []Recipient) error {
	if len(recipients) == 0 {
		return ErrEmptyRecipients
	}
	if len(recipients) > MaxRecipients {
		return ErrTooManyRecipients
	}

	var sum int64
	for i := 0; i < len(recipients); i++ {
		r := recipients[i]
		if !r.Address.IsValid() {
			return ErrInvalidAddress
		}
		if r.Bps <= 0 || r.Bps > TotalBps {
			return ErrInvalidBps
		}
		for j := 0; j < i; j++ {
			if recipients[j].Address == r.Address {
				return ErrDuplicateAddress
			}
		}
		sum += r.Bps
	}

	if sum != TotalBps {
		return ErrBpsSumMismatch
	}
	return nil
}

// ComputePayouts distributes total across recipients according to their basis points.
// Any integer-division remainder ("dust") is deterministically assigned to the
// recipient with the highest share (first in slice on tie), ensuring the sum of
// returned payouts always equals total with zero stranded coins.
func ComputePayouts(total int64, recipients []Recipient) ([]int64, error) {
	if total <= 0 {
		return nil, ErrNonPositiveAmount
	}
	if err := ValidateSplits(recipients); err != nil {
		return nil, err
	}

	payouts := make([]int64, len(recipients))
	var distributed int64
	bestIdx := 0

	for i, r := range recipients {
		share := (total * r.Bps) / TotalBps
		payouts[i] = share
		distributed += share
		if r.Bps > recipients[bestIdx].Bps {
			bestIdx = i
		}
	}

	remainder := total - distributed
	if remainder > 0 {
		payouts[bestIdx] += remainder
	}

	return payouts, nil
}

// ParseSplits parses a comma-separated split specification of the form:
// "g1addr1:6000:Dev,g1addr2:4000:Design" (label is optional).
func ParseSplits(spec string) ([]Recipient, error) {
	spec = strings.TrimSpace(spec)
	if spec == "" {
		return nil, ErrEmptyRecipients
	}

	parts := strings.Split(spec, ",")
	if len(parts) > MaxRecipients {
		return nil, ErrTooManyRecipients
	}

	out := make([]Recipient, 0, len(parts))
	for _, raw := range parts {
		entry := strings.TrimSpace(raw)
		if entry == "" {
			return nil, ErrInvalidSplitFormat
		}
		fields := strings.SplitN(entry, ":", 3)
		if len(fields) < 2 {
			return nil, ErrInvalidSplitFormat
		}

		addr := address(strings.TrimSpace(fields[0]))
		bps, err := strconv.ParseInt(strings.TrimSpace(fields[1]), 10, 64)
		if err != nil {
			return nil, ErrInvalidBps
		}

		label := ""
		if len(fields) == 3 {
			label = strings.TrimSpace(fields[2])
		}
		if label == "" {
			label = "Member"
		}

		out = append(out, Recipient{
			Address: addr,
			Bps:     bps,
			Label:   label,
		})
	}

	if err := ValidateSplits(out); err != nil {
		return nil, err
	}
	return out, nil
}

// FormatBps formats basis points as a human-readable percentage string (e.g. 6050 -> "60.50%").
func FormatBps(bps int64) string {
	whole := bps / 100
	frac := bps % 100
	if frac < 0 {
		frac = -frac
	}
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + "%"
	}
	if frac < 10 {
		return strconv.FormatInt(whole, 10) + ".0" + strconv.FormatInt(frac, 10) + "%"
	}
	return strconv.FormatInt(whole, 10) + "." + strconv.FormatInt(frac, 10) + "%"
}
