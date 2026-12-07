package phaigo

import (
	"errors"
	"strconv"
	"strings"
)

var (
	ErrEmptyList    = errors.New("phaigo: empty list")
	ErrListTooLong  = errors.New("phaigo: list too long")
	ErrBadAmount    = errors.New("phaigo: invalid amount")
	ErrEmptyElement = errors.New("phaigo: empty list element")
)

// SplitList splits a comma-separated argument (MsgCall only takes primitive
// arguments, so lists travel as strings). Elements are trimmed; empty
// elements and lists longer than max are rejected.
func SplitList(s string, max int) ([]string, error) {
	if strings.TrimSpace(s) == "" {
		return nil, ErrEmptyList
	}
	parts := strings.Split(s, ",")
	if len(parts) > max {
		return nil, ErrListTooLong
	}
	for i, p := range parts {
		p = strings.TrimSpace(p)
		if p == "" {
			return nil, ErrEmptyElement
		}
		parts[i] = p
	}
	return parts, nil
}

// ParseAmount parses a strictly positive base-10 int64 with no sign or spaces.
func ParseAmount(s string) (int64, error) {
	if s == "" || s[0] == '+' || s[0] == '-' {
		return 0, ErrBadAmount
	}
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n <= 0 {
		return 0, ErrBadAmount
	}
	return n, nil
}

// FormatAmount renders an integer amount with the given number of decimals,
// trimming trailing zeros: FormatAmount(1500000, 6) == "1.5".
func FormatAmount(amount int64, decimals int) string {
	neg := amount < 0
	u := uint64(amount)
	if neg {
		u = uint64(-(amount + 1)) + 1
	}
	s := strconv.FormatUint(u, 10)
	if decimals > 0 {
		for len(s) <= decimals {
			s = "0" + s
		}
		whole := s[:len(s)-decimals]
		frac := strings.TrimRight(s[len(s)-decimals:], "0")
		s = whole
		if frac != "" {
			s += "." + frac
		}
	}
	if neg {
		s = "-" + s
	}
	return s
}

// JSONString returns s as a quoted JSON string literal.
func JSONString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		case '<':
			b.WriteString(`<`)
		case '>':
			b.WriteString(`>`)
		case '&':
			b.WriteString(`&`)
		default:
			if c < 0x20 {
				const hexd = "0123456789abcdef"
				b.WriteString(`\u00`)
				b.WriteByte(hexd[c>>4])
				b.WriteByte(hexd[c&0xf])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
