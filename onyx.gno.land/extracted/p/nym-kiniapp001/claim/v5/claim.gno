// Package claim decides whether a statement about a recorded value still holds.
//
// It is pure: it keeps no state and knows nothing about realms. A caller passes
// the value it has, how old that value is, and what the statement expects.
package claim

import "strings"

// Status is the verdict on a claim.
type Status int

const (
	NoData      Status = iota // nothing recorded, or a number was needed and there is none
	Stale                     // the value is older than the claim allows
	True                      // the value is fresh and matches
	False                     // the value is fresh and does not match
	Unsupported               // a conclusion, and something it rests on no longer holds
)

// Operators a claim can use.
const (
	Is      = "is"
	IsNot   = "is-not"
	AtLeast = "at-least"
	AtMost  = "at-most"
	Within  = "within" // want is a range such as "98..102", ends included
)

func (s Status) String() string {
	switch s {
	case Stale:
		return "STALE"
	case True:
		return "TRUE"
	case False:
		return "NO LONGER TRUE"
	case Unsupported:
		return "UNSUPPORTED"
	}
	return "NO DATA"
}

// ValidOp reports whether op is one of the operators above.
func ValidOp(op string) bool {
	return op == Is || op == IsNot || op == AtLeast || op == AtMost || op == Within
}

// Range splits a range such as "98..102" into its two ends.
func Range(s string) (low, high string, ok bool) {
	low, high, _ = strings.Cut(s, "..")
	cmp, numeric := Compare(low, high)
	return low, high, numeric && cmp <= 0
}

// Evaluate compares value with want. age is how many blocks ago value was
// reported; maxAge is the oldest acceptable age, and 0 means any age will do.
// Staleness wins over the comparison: an old match is not called true.
func Evaluate(value, op, want string, age, maxAge int64) Status {
	if maxAge > 0 && age > maxAge {
		return Stale
	}
	if op == Within {
		low, high, ok := Range(want)
		if !ok {
			return NoData
		}
		if below := Evaluate(value, AtLeast, low, 0, 0); below != True {
			return below
		}
		return Evaluate(value, AtMost, high, 0, 0)
	}
	cmp, numeric := Compare(value, want)
	ok := false
	switch op {
	case Is, IsNot:
		same := value == want || (numeric && cmp == 0)
		ok = same == (op == Is)
	case AtLeast, AtMost:
		if !numeric {
			return NoData
		}
		ok = cmp == 0 || (cmp > 0) == (op == AtLeast)
	default:
		return NoData
	}
	if ok {
		return True
	}
	return False
}

// Conclude is the verdict on a statement that rests on other statements. It is
// never False: when a premise breaks, the conclusion may still be right, but
// nothing here supports it any more.
func Conclude(premises ...Status) Status {
	if len(premises) == 0 {
		return NoData
	}
	out := True
	for _, p := range premises {
		switch {
		case p == False || p == Unsupported:
			return Unsupported
		case p == NoData:
			out = NoData
		case p == Stale && out == True:
			out = Stale
		}
	}
	return out
}

// Not is the verdict on "that does not hold". Old or missing data proves
// neither side, so it stays as it is. Neither does a conclusion that lost its
// support: Conclude never calls one false, so its opposite is not proven.
func Not(s Status) Status {
	switch s {
	case True:
		return False
	case False:
		return True
	}
	return s
}

// IsNumber reports whether s is a plain decimal such as -12 or 3.50.
func IsNumber(s string) bool {
	_, _, _, ok := split(s)
	return ok
}

// Compare compares two decimals exactly, without floats, so any length works.
// ok is false when either side is not a plain decimal.
func Compare(a, b string) (cmp int, ok bool) {
	an, ai, af, aok := split(a)
	bn, bi, bf, bok := split(b)
	if !aok || !bok {
		return 0, false
	}
	if an != bn {
		if an {
			return -1, true
		}
		return 1, true
	}
	cmp = magnitude(ai, af, bi, bf)
	if an {
		cmp = -cmp
	}
	return cmp, true
}

func magnitude(ai, af, bi, bf string) int {
	if len(ai) != len(bi) {
		if len(ai) < len(bi) {
			return -1
		}
		return 1
	}
	if ai != bi {
		return strings.Compare(ai, bi)
	}
	return strings.Compare(af, bf) // no trailing zeros, so text order is numeric order
}

// split returns the sign, the integer digits without leading zeros and the
// fraction digits without trailing zeros. Zero is never negative.
func split(s string) (neg bool, whole, frac string, ok bool) {
	if strings.HasPrefix(s, "-") {
		neg = true
		s = s[1:]
	}
	whole, frac, dot := strings.Cut(s, ".")
	if whole == "" || (dot && frac == "") || !digits(whole) || !digits(frac) {
		return false, "", "", false
	}
	whole = strings.TrimLeft(whole, "0")
	frac = strings.TrimRight(frac, "0")
	if whole == "" && frac == "" {
		neg = false
	}
	return neg, whole, frac, true
}

func digits(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}
