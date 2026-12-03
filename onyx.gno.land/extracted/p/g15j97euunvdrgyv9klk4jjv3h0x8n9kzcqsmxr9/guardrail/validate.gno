package guardrail

import (
	"errors"
	"strings"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Limits on user-supplied values.
const (
	MaxNameLen   = 40  // policy name, bytes
	MaxDenomLen  = 16  // coin denom, bytes
	MaxListLen   = 30  // addresses per allow list and per block list
	MaxAmount    = int64(1_000_000_000_000_000) // 1e15: keeps every sum far from int64 overflow
	MaxBlocks    = int64(100_000_000)           // windows, cooldowns and expiry offsets
)

var (
	ErrNameEmpty      = errors.New("name must not be empty")
	ErrNameTooLong    = errors.New("name is too long (max 40 bytes)")
	ErrBadUTF8        = errors.New("text must be valid UTF-8")
	ErrControlChars   = errors.New("text must be a single line without control characters")
	ErrInvisibleChars = errors.New("text must not contain invisible, bidi or line-separator characters")
	ErrBadDenom       = errors.New("denom must be 1-16 lowercase letters or digits, starting with a letter")
	ErrNegative       = errors.New("limits must not be negative")
	ErrTooLarge       = errors.New("a limit is too large")
	ErrWindowPair     = errors.New("windowBlocks and windowMax must both be set, or both be 0")
	ErrBadAddress     = errors.New("not a valid g1 address")
	ErrListTooLong    = errors.New("an address list may hold at most 30 addresses")
	ErrListOverlap    = errors.New("an address cannot be on both the allow list and the block list")
	ErrExpiryPast     = errors.New("expiry height must be in the future (or 0 for none)")
)

// cleanLine trims s and rejects anything that could render differently from
// what it says: invalid UTF-8, control characters, line/paragraph separators
// and format characters (bidi controls, zero-width characters, BOM, ...).
// Policy names are shown to people deciding whether to trust a policy, so they
// are rejected, not silently stripped.
func cleanLine(s string) (string, error) {
	if !utf8.ValidString(s) {
		return "", ErrBadUTF8
	}
	s = strings.TrimSpace(s)
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return "", ErrControlChars
		}
		if r < 0x80 {
			continue
		}
		if unicode.Is(unicode.Cc, r) {
			return "", ErrControlChars
		}
		if r == 0x2028 || r == 0x2029 || unicode.Is(unicode.Cf, r) {
			return "", ErrInvisibleChars
		}
	}
	return s, nil
}

// ValidateName trims and checks a policy name (1-40 bytes, one line).
func ValidateName(name string) (string, error) {
	n, err := cleanLine(name)
	if err != nil {
		return "", err
	}
	if n == "" {
		return "", ErrNameEmpty
	}
	if len(n) > MaxNameLen {
		return "", ErrNameTooLong
	}
	return n, nil
}

// ValidateDenom checks a coin denomination such as "ugnot".
func ValidateDenom(d string) error {
	if len(d) < 1 || len(d) > MaxDenomLen {
		return ErrBadDenom
	}
	for i := 0; i < len(d); i++ {
		c := d[i]
		letter := c >= 'a' && c <= 'z'
		digit := c >= '0' && c <= '9'
		if !letter && !(digit && i > 0) {
			return ErrBadDenom
		}
	}
	return nil
}

// ValidateLimits checks the numeric rules of a policy. height is the current
// block height; expiresAt is an absolute height (0 = never expires).
func ValidateLimits(perTx, windowBlocks, windowMax, cooldown, expiresAt, height int64) error {
	if perTx < 0 || windowBlocks < 0 || windowMax < 0 || cooldown < 0 || expiresAt < 0 {
		return ErrNegative
	}
	if perTx > MaxAmount || windowMax > MaxAmount {
		return ErrTooLarge
	}
	if windowBlocks > MaxBlocks || cooldown > MaxBlocks {
		return ErrTooLarge
	}
	if (windowBlocks == 0) != (windowMax == 0) {
		return ErrWindowPair
	}
	if expiresAt != 0 && expiresAt <= height {
		return ErrExpiryPast
	}
	return nil
}

// ParseAddrList parses a comma-separated list of g1 addresses into a sorted,
// de-duplicated slice. Empty input gives an empty list.
func ParseAddrList(csv string) ([]address, error) {
	csv = strings.TrimSpace(csv)
	if csv == "" {
		return nil, nil
	}
	seen := map[string]bool{}
	var out []address
	for _, part := range strings.Split(csv, ",") {
		s := strings.TrimSpace(part)
		if s == "" {
			continue
		}
		if !strings.HasPrefix(s, "g1") || !address(s).IsValid() {
			return nil, ErrBadAddress
		}
		if seen[s] {
			continue
		}
		seen[s] = true
		out = append(out, address(s))
	}
	if len(out) > MaxListLen {
		return nil, ErrListTooLong
	}
	// insertion sort: the list holds at most 30 entries
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j] < out[j-1]; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out, nil
}

// CheckDisjoint returns ErrListOverlap if any address is on both lists.
func CheckDisjoint(allow, block []address) error {
	for _, a := range allow {
		if contains(block, a) {
			return ErrListOverlap
		}
	}
	return nil
}

func contains(list []address, a address) bool {
	// Lists are sorted; they are tiny (<= 30), so a scan is fine and obvious.
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

// Inline makes user text safe for an inline Markdown slot in gnoweb: it
// escapes inline-active punctuation, strips bidi/zero-width characters, and
// defuses gnoweb's @mention and bare-address autolinkers.
func Inline(s string) string {
	s = sanitize.InlineText(s)
	s = strings.ReplaceAll(s, "@", "\\@")
	s = strings.ReplaceAll(s, " g1", "\u00a0g1")
	return s
}
