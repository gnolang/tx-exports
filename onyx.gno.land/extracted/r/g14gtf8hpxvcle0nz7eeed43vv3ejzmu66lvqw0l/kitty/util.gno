package kitty

import (
	"strconv"
	"strings"
)

const ugnotPerGNOT = int64(1_000_000)

// maxGNOT caps a single amount (1e9 GNOT, about the whole supply) so that
// int64 sums over a kitty (at most MaxEvents events) can never overflow.
// Global sums across all kitties (totalSpent, totalSent) have no such bound,
// so they saturate at the int64 limits instead of wrapping (see satAdd).
const maxGNOT = int64(1_000_000_000)

const (
	maxInt64 = int64(1<<63 - 1)
	minInt64 = int64(-1 << 63)
)

// satAdd returns a+b, clamped to [minInt64, maxInt64] instead of wrapping.
func satAdd(a, b int64) int64 {
	if b > 0 && a > maxInt64-b {
		return maxInt64
	}
	if b < 0 && a < minInt64-b {
		return minInt64
	}
	return a + b
}

// normAddr trims and lowercases a typed address. Bech32 also accepts the
// all-uppercase form, which would otherwise name the same account twice.
func normAddr(s string) address {
	return address(strings.ToLower(strings.TrimSpace(s)))
}

// normNick trims and lowercases a typed nickname: nicknames are
// case-insensitive everywhere.
func normNick(s string) string {
	return strings.ToLower(strings.TrimSpace(s))
}

// parseAmount reads an amount typed by a person.
//
//	"12"         -> 12 GNOT       = 12_000_000 ugnot
//	"12.5"       -> 12.5 GNOT     = 12_500_000 ugnot
//	"0.000001"   -> 1 ugnot
//	"2500ugnot"  -> 2_500 ugnot
//
// The result is always > 0.
func parseAmount(s string) (int64, error) {
	s = strings.TrimSpace(strings.ToLower(s))
	s = strings.ReplaceAll(s, "_", "")
	if s == "" {
		return 0, errorf("amount is empty")
	}
	if strings.HasSuffix(s, "ugnot") {
		n, err := strconv.ParseInt(strings.TrimSpace(strings.TrimSuffix(s, "ugnot")), 10, 64)
		if err != nil || n <= 0 {
			return 0, errorf("invalid amount %q", s)
		}
		if n > maxGNOT*ugnotPerGNOT {
			return 0, errorf("amount too large")
		}
		return n, nil
	}
	s = strings.TrimSpace(strings.TrimSuffix(s, "gnot"))
	intPart, fracPart := s, ""
	if i := strings.IndexByte(s, '.'); i >= 0 {
		intPart, fracPart = s[:i], s[i+1:]
	}
	if intPart == "" {
		intPart = "0"
	}
	if !allDigits(intPart) || !allDigits(fracPart) || (fracPart == "" && strings.Contains(s, ".")) {
		return 0, errorf("invalid amount %q", s)
	}
	if len(fracPart) > 6 {
		return 0, errorf("at most 6 decimals (1 ugnot = 0.000001 GNOT)")
	}
	if len(intPart) > 10 {
		return 0, errorf("amount too large")
	}
	whole, err := strconv.ParseInt(intPart, 10, 64)
	if err != nil {
		return 0, errorf("invalid amount %q", s)
	}
	if whole > maxGNOT {
		return 0, errorf("amount too large")
	}
	var frac int64
	if fracPart != "" {
		frac, _ = strconv.ParseInt(fracPart+strings.Repeat("0", 6-len(fracPart)), 10, 64)
	}
	n := whole*ugnotPerGNOT + frac
	if n <= 0 {
		return 0, errorf("amount must be greater than zero")
	}
	if n > maxGNOT*ugnotPerGNOT {
		return 0, errorf("amount too large")
	}
	return n, nil
}

// parseTotal reads an amount with an optional surcharge (tip, tax):
// "84+10%" adds 10% of 84 (rounded to the ugnot), "84+5" adds 5 GNOT. It
// returns the total and the amount before the surcharge (0 without one).
func parseTotal(s string) (int64, int64) {
	i := strings.IndexByte(s, '+')
	if i < 0 {
		n, err := parseAmount(s)
		check(err)
		return n, 0
	}
	base, err := parseAmount(s[:i])
	check(err)
	add := strings.TrimSpace(s[i+1:])
	var extra int64
	if strings.HasSuffix(add, "%") {
		pm, ok := permille(strings.TrimSuffix(add, "%"))
		if !ok || pm == 0 {
			fail("invalid surcharge %q: use 0.1%% to 100%%, e.g. 84+10%%", add)
		}
		extra = (base*pm + 500) / 1000 // base <= 1e15, pm <= 1000: fits
	} else {
		extra, err = parseAmount(add)
		check(err)
	}
	checkTotal(base + extra)
	return base + extra, base
}

// checkTotal keeps a computed total within the cap parseAmount enforces.
func checkTotal(n int64) {
	if n > maxGNOT*ugnotPerGNOT {
		fail("amount too large")
	}
}

// permille reads a percentage with at most one decimal ("40", "12.5") as
// tenths of a percent (400, 125); ok is false if malformed or above 100%.
func permille(s string) (int64, bool) {
	s = strings.TrimSpace(s)
	w, f := s, "0"
	if i := strings.IndexByte(s, '.'); i >= 0 {
		w, f = s[:i], s[i+1:]
	}
	if w == "" || len(w) > 3 || len(f) != 1 || !allDigits(w) || !allDigits(f) {
		return 0, false
	}
	n, _ := strconv.ParseInt(w, 10, 64)
	n = n*10 + int64(f[0]-'0')
	return n, n <= 1000
}

func allDigits(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// gnot formats ugnot as a GNOT amount with no trailing zeros: 12500000 -> "12.5".
func gnot(u int64) string {
	neg := u < 0
	if neg {
		u = -u
	}
	whole := strconv.FormatInt(u/ugnotPerGNOT, 10)
	frac := u % ugnotPerGNOT
	out := whole
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		f = strings.Repeat("0", 6-len(f)) + f
		out += "." + strings.TrimRight(f, "0")
	}
	if neg {
		out = "-" + out
	}
	return out
}

// gnotShort formats ugnot for headlines, buttons and chart labels: at most
// 2 decimals, prefixed with "≈" when rounding to the cent dropped something
// ("50.166666" -> "≈50.17", "1.5" -> "1.5"). Like gnot() it has no unit; the
// caller adds " GNOT". Exact amounts (tables, history, CSV, call arguments
// and .send values) keep using gnot().
func gnotShort(u int64) string {
	approx, s := roundCents(u)
	if approx {
		return "≈" + s
	}
	return s
}

// signedShort is gnotShort with an explicit sign: "+12.5", "≈-3.33", "0".
func signedShort(u int64) string {
	approx, s := roundCents(u)
	if u > 0 {
		s = "+" + s
	}
	if approx {
		return "≈" + s
	}
	return s
}

// roundCents rounds u to the nearest cent of a GNOT (half away from zero),
// formatted like gnot(), and reports whether that dropped any precision.
func roundCents(u int64) (bool, string) {
	const cent = ugnotPerGNOT / 100
	if u%cent == 0 || u == minInt64 {
		return false, gnot(u)
	}
	neg := u < 0
	if neg {
		u = -u
	}
	q, r := u/cent, u%cent
	if r*2 >= cent {
		q++
	}
	if neg {
		q = -q
	}
	return true, gnot(q * cent)
}

// signedGNOT formats a balance with an explicit sign: "+12.5", "-3", "0".
func signedGNOT(u int64) string {
	if u > 0 {
		return "+" + gnot(u)
	}
	return gnot(u)
}

// validNickname reports whether s is 1-20 chars of a-z, 0-9, '-' and '_',
// starting with a letter. Keeping nicknames this narrow makes them
// unambiguous in arguments and safe to print in markdown.
func validNickname(s string) bool {
	if len(s) == 0 || len(s) > 20 {
		return false
	}
	if s[0] < 'a' || s[0] > 'z' {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
			return false
		}
	}
	// Words AddExpense reads as keywords cannot be nicknames, nor can
	// "all-bo", which a split reads as "everyone except bo".
	if s == "me" || s == "all" || s == "everyone" || strings.HasPrefix(s, "all-") || strings.HasPrefix(s, "everyone-") {
		return false
	}
	// "g1..." would read like an address.
	return !(len(s) >= 2 && s[:2] == "g1")
}

// cleanText trims free text (kitty names, notes) and limits its length.
func cleanText(s string, max int) (string, error) {
	s = strings.Map(func(r rune) rune {
		switch {
		case r == '\r' || r == '\n' || r == '\t':
			return ' '
		case r < 0x20 || (r >= 0x7f && r <= 0x9f) || invisible(r):
			return -1
		}
		return r
	}, s)
	s = strings.TrimSpace(s)
	if len(s) > max {
		return "", errorf("text longer than %d bytes", max)
	}
	return s, nil
}

// invisible reports whether r is a zero-width, blank-looking or
// bidirectional control character, which could hide or reverse text on the
// page or make a required text look empty.
func invisible(r rune) bool {
	return (r >= 0x200B && r <= 0x200F) || (r >= 0x202A && r <= 0x202E) ||
		(r >= 0x2060 && r <= 0x206F) || r == 0xFEFF || r == 0x061C ||
		r == 0x00AD || r == 0x034F || r == 0x115F || r == 0x1160 || r == 0x180E ||
		r == 0x2800 || r == 0x3164 || r == 0xFFA0 ||
		(r >= 0xFE00 && r <= 0xFE0F) || (r >= 0xE0000 && r <= 0xE0FFF)
}

// md escapes user text so it renders literally, on one line, inside markdown
// and tables.
// Besides the CommonMark specials it escapes '$' (gnoweb's math extension),
// '@' (gnoweb turns @name into a link to a global user profile) and '&'
// (entity references such as &amp; would otherwise be decoded).
func md(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+', '!', '|', '~', '>', '<', '$', '@', '&':
			b.WriteByte('\\')
			b.WriteByte(c)
		case '\r', '\n':
			b.WriteByte(' ') // a line break could start a heading or end a table
		default:
			b.WriteByte(c)
		}
	}
	return b.String()
}

// shortAddr turns g1abcdefgh...wxyz into "g1abcd…wxyz".
func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

// splitList splits "a, b ,c" into ["a","b","c"], dropping empty items.
func splitList(s string) []string {
	out := []string{}
	for _, p := range strings.Split(s, ",") {
		p = strings.TrimSpace(p)
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}

type kittyError struct{ msg string }

func (e *kittyError) Error() string { return "kitty: " + e.msg }

// errorf builds an error using a small subset of fmt verbs (%s %q %d %%).
func errorf(format string, args ...any) error {
	var b strings.Builder
	ai := 0
	for i := 0; i < len(format); i++ {
		c := format[i]
		if c != '%' || i+1 >= len(format) {
			b.WriteByte(c)
			continue
		}
		i++
		verb := format[i]
		if verb == '%' {
			b.WriteByte('%')
			continue
		}
		if ai >= len(args) {
			b.WriteString("%!" + string(verb))
			continue
		}
		arg := args[ai]
		ai++
		switch v := arg.(type) {
		case string:
			if verb == 'q' {
				b.WriteString(strconv.Quote(v))
			} else {
				b.WriteString(v)
			}
		case address:
			b.WriteString(string(v))
		case int:
			b.WriteString(strconv.Itoa(v))
		case int64:
			b.WriteString(strconv.FormatInt(v, 10))
		default:
			b.WriteString("?")
		}
	}
	return &kittyError{msg: b.String()}
}

// check panics with err's message if err is not nil.
func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// fail panics with a formatted kitty error.
func fail(format string, args ...any) {
	panic(errorf(format, args...).Error())
}
