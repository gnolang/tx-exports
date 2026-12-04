// Package oathmath provides pure, overflow-safe, zero-dust milestone parsing,
// basis-point dispute split arithmetic, digest validation, and formatting
// utilities reusable by any Gno.land escrow or treasury realm.
package oathmath

import (
	"errors"
	"math/bits"
	"strconv"
	"strings"
)

const (
	// UGNOTPerGNOT is the number of micro-GNOT (ugnot) per 1 GNOT.
	UGNOTPerGNOT int64 = 1_000_000
	// MaxBps represents 100.00% in basis points.
	MaxBps int64 = 10_000
	// MaxMilestones caps milestones per escrow to bound storage and gas.
	MaxMilestones = 6
	// MaxTitleLen caps a single milestone title length in bytes.
	MaxTitleLen = 80

	maxInt64 int64 = 9223372036854775807
)

var (
	ErrNegativeAmount         = errors.New("oathmath: amount must be non-negative")
	ErrInvalidBps             = errors.New("oathmath: contractorBps must be between 0 and 10000")
	ErrEmptyMilestoneSpecs    = errors.New("oathmath: milestone specs cannot be empty")
	ErrTooManyMilestones      = errors.New("oathmath: maximum 6 milestones allowed")
	ErrMalformedMilestone     = errors.New("oathmath: each milestone must use Title:ugnotAmount format")
	ErrInvalidMilestoneTitle  = errors.New("oathmath: milestone title must be 1 to 80 chars")
	ErrInvalidMilestoneAmount = errors.New("oathmath: milestone amount must be a positive integer")
	ErrAmountOverflow         = errors.New("oathmath: cumulative milestone total overflows int64")
)

// MilestoneSpec is a validated milestone definition parsed from a compact string.
type MilestoneSpec struct {
	Title  string
	Amount int64 // ugnot
}

// ComputeSplit divides a remaining escrow balance between contractor and buyer
// according to contractorBps (0..10000) using exact 128-bit integer math.
//
// Conservation invariant (zero dust):
//
//	toContractor >= 0 && toBuyer >= 0 && toContractor + toBuyer == remaining
func ComputeSplit(remaining, contractorBps int64) (int64, int64, error) {
	if remaining < 0 {
		return 0, 0, ErrNegativeAmount
	}
	if contractorBps < 0 || contractorBps > MaxBps {
		return 0, 0, ErrInvalidBps
	}
	if remaining == 0 || contractorBps == 0 {
		return 0, remaining, nil
	}
	if contractorBps == MaxBps {
		return remaining, 0, nil
	}

	hi, lo := bits.Mul64(uint64(remaining), uint64(contractorBps))
	quo, _ := bits.Div64(hi, lo, uint64(MaxBps))
	toContractor := int64(quo)
	toBuyer := remaining - toContractor
	return toContractor, toBuyer, nil
}

// ParseMilestoneSpecs parses pipe-delimited milestone entries of the form:
//
//	"Architecture Spec:1500000|Core Build:2500000|Security Tests:1000000"
//
// It uses the last colon in each segment so titles containing colons remain valid.
func ParseMilestoneSpecs(raw string) ([]MilestoneSpec, int64, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return nil, 0, ErrEmptyMilestoneSpecs
	}

	segments := strings.Split(trimmed, "|")
	if len(segments) > MaxMilestones {
		return nil, 0, ErrTooManyMilestones
	}

	specs := make([]MilestoneSpec, 0, len(segments))
	var total int64

	for _, seg := range segments {
		seg = strings.TrimSpace(seg)
		sep := strings.LastIndex(seg, ":")
		if sep <= 0 || sep >= len(seg)-1 {
			return nil, 0, ErrMalformedMilestone
		}

		title := strings.TrimSpace(seg[:sep])
		if len(title) == 0 || len(title) > MaxTitleLen {
			return nil, 0, ErrInvalidMilestoneTitle
		}

		amtStr := strings.TrimSpace(seg[sep+1:])
		amt, err := strconv.ParseInt(amtStr, 10, 64)
		if err != nil || amt <= 0 {
			return nil, 0, ErrInvalidMilestoneAmount
		}

		if total > maxInt64-amt {
			return nil, 0, ErrAmountOverflow
		}
		total += amt
		specs = append(specs, MilestoneSpec{
			Title:  title,
			Amount: amt,
		})
	}

	return specs, total, nil
}

// ValidateSHA256 accepts an empty string (optional proof hash) or a strict
// 64-character hexadecimal SHA-256 digest.
func ValidateSHA256(hexStr string) bool {
	s := strings.TrimSpace(hexStr)
	if s == "" {
		return true
	}
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isDigit := c >= '0' && c <= '9'
		isLower := c >= 'a' && c <= 'f'
		isUpper := c >= 'A' && c <= 'F'
		if !isDigit && !isLower && !isUpper {
			return false
		}
	}
	return true
}

// FormatGNOT formats an integer ugnot quantity into exact fixed-point GNOT
// without floating-point rounding (e.g. 1500000 -> "1.500000 GNOT").
func FormatGNOT(ugnot int64) string {
	neg := ugnot < 0
	var mag uint64
	if neg {
		mag = uint64(-(ugnot + 1)) + 1
	} else {
		mag = uint64(ugnot)
	}

	whole := mag / uint64(UGNOTPerGNOT)
	frac := mag % uint64(UGNOTPerGNOT)

	fracStr := strconv.FormatUint(frac, 10)
	if len(fracStr) < 6 {
		fracStr = strings.Repeat("0", 6-len(fracStr)) + fracStr
	}

	var b strings.Builder
	if neg {
		b.WriteByte('-')
	}
	b.WriteString(strconv.FormatUint(whole, 10))
	b.WriteByte('.')
	b.WriteString(fracStr)
	b.WriteString(" GNOT")
	return b.String()
}

// ProgressBar renders a deterministic 10-slot ASCII progress bar and integer percentage.
func ProgressBar(released, total int64) string {
	if total <= 0 {
		return "[----------] 0%"
	}
	clamped := released
	if clamped < 0 {
		clamped = 0
	}
	if clamped > total {
		clamped = total
	}

	hi, lo := bits.Mul64(uint64(clamped), 100)
	pctU, _ := bits.Div64(hi, lo, uint64(total))
	pct := int(pctU)
	filled := pct / 10
	if filled > 10 {
		filled = 10
	}

	return "[" + strings.Repeat("#", filled) + strings.Repeat("-", 10-filled) + "] " + strconv.Itoa(pct) + "%"
}

// EscapeJSON escapes a string for safe embedding inside RFC 8259 JSON string literals.
func EscapeJSON(s string) string {
	const hexChars = "0123456789abcdef"
	var b strings.Builder
	b.Grow(len(s) + 8)

	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				b.WriteByte(hexChars[c>>4])
				b.WriteByte(hexChars[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}

