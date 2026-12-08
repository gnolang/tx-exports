package hints

import (
	"strconv"
	"unicode"
	"unicode/utf8"
)

// The limits keep one realm's hints small enough for a client to fetch and
// show in full. They are documented on New; change both together.
const (
	maxFuncs        = 64
	maxParams       = 32
	maxChoices      = 32
	maxLabelRunes   = 80
	maxDescRunes    = 280
	maxExampleRunes = 120
	maxUnitRunes    = 16
	maxDecimals     = 18
	maxMaxLen       = 65536
)

// Each check returns "" when the value is fine, or the problem. The caller
// adds where the value sits only on failure, since quoting every name up
// front would cost gas on every realm deploy.

func checkFuncs(funcs []Func) {
	if len(funcs) > maxFuncs {
		panic("hints: " + strconv.Itoa(len(funcs)) + " funcs, limit " + strconv.Itoa(maxFuncs))
	}
	first := make(map[string]int, len(funcs))
	for i, f := range funcs {
		if problem := funcProblem(f, first); problem != "" {
			panic("hints: funcs[" + strconv.Itoa(i) + "] " + strconv.Quote(f.Name) + ": " + problem)
		}
		first[f.Name] = i
	}
}

func funcProblem(f Func, first map[string]int) string {
	if !isExportedIdent(f.Name) {
		return "name must be an exported Go identifier"
	}
	if j, dup := first[f.Name]; dup {
		return "name is a duplicate of funcs[" + strconv.Itoa(j) + "]"
	}
	if msg := textProblem("label", f.Label, maxLabelRunes); msg != "" {
		return msg
	}
	if msg := textProblem("description", f.Description, maxDescRunes); msg != "" {
		return msg
	}
	if f.Send != nil {
		if msg := unitProblem(*f.Send); msg != "" {
			return "send: " + msg
		}
	}
	return paramsProblem(f.Params)
}

func paramsProblem(params []Param) string {
	if len(params) > maxParams {
		return strconv.Itoa(len(params)) + " params, limit " + strconv.Itoa(maxParams)
	}
	first := make(map[string]int, len(params))
	for i, p := range params {
		if problem := paramProblem(p, first); problem != "" {
			return "params[" + strconv.Itoa(i) + "] " + strconv.Quote(p.Name) + ": " + problem
		}
		first[p.Name] = i
	}
	return ""
}

func paramProblem(p Param, first map[string]int) string {
	if msg := paramNameProblem(p.Name); msg != "" {
		return msg
	}
	if j, dup := first[p.Name]; dup {
		return "name is a duplicate of params[" + strconv.Itoa(j) + "]"
	}
	if msg := textProblem("label", p.Label, maxLabelRunes); msg != "" {
		return msg
	}
	if msg := textProblem("description", p.Description, maxDescRunes); msg != "" {
		return msg
	}
	if msg := textProblem("example", p.Example, maxExampleRunes); msg != "" {
		return msg
	}
	if p.Unit != nil {
		if msg := unitProblem(*p.Unit); msg != "" {
			return "unit: " + msg
		}
	}
	if msg := choicesProblem(p.Choices); msg != "" {
		return msg
	}
	if msg := boundsProblem(p.Min, p.Max); msg != "" {
		return msg
	}
	if p.MaxLen < 0 || p.MaxLen > maxMaxLen {
		return "maxLen is " + strconv.Itoa(p.MaxLen) + ", must be 0 to " + strconv.Itoa(maxMaxLen)
	}
	return ""
}

// paramNameProblem refuses "_" because a function may have several
// parameters named "_" and a hint matched by name could not say which one it
// means.
func paramNameProblem(name string) string {
	switch {
	case !isIdent(name):
		return "name must be a Go identifier"
	case name == "_":
		return "name is the blank identifier, which no hint can be matched to"
	case isKeyword(name):
		return "name is a Go keyword"
	}
	return ""
}

func choicesProblem(choices []Choice) string {
	if len(choices) > maxChoices {
		return strconv.Itoa(len(choices)) + " choices, limit " + strconv.Itoa(maxChoices)
	}
	first := make(map[string]int, len(choices))
	for i, c := range choices {
		if problem := choiceProblem(c, first); problem != "" {
			return "choices[" + strconv.Itoa(i) + "] " + strconv.Quote(c.Value) + ": " + problem
		}
		first[c.Value] = i
	}
	return ""
}

func choiceProblem(c Choice, first map[string]int) string {
	if msg := requiredProblem("value", c.Value, maxExampleRunes); msg != "" {
		return msg
	}
	// JSON can carry only valid UTF-8, so an invalid value would reach
	// clients altered and they could never send the value the realm expects.
	if !utf8.ValidString(c.Value) {
		return "value is not valid UTF-8"
	}
	if j, dup := first[c.Value]; dup {
		return "value is a duplicate of choices[" + strconv.Itoa(j) + "]"
	}
	return textProblem("label", c.Label, maxLabelRunes)
}

func boundsProblem(lo, hi string) string {
	if lo != "" && !isCanonicalInt(lo) {
		return "min " + strconv.Quote(lo) + " is not a canonical decimal integer"
	}
	if hi != "" && !isCanonicalInt(hi) {
		return "max " + strconv.Quote(hi) + " is not a canonical decimal integer"
	}
	if lo != "" && hi != "" && compareInts(lo, hi) > 0 {
		return "min " + lo + " is above max " + hi
	}
	return ""
}

func unitProblem(u Unit) string {
	if msg := requiredProblem("display", u.Display, maxUnitRunes); msg != "" {
		return msg
	}
	if msg := requiredProblem("base", u.Base, maxUnitRunes); msg != "" {
		return msg
	}
	if u.Decimals < 0 || u.Decimals > maxDecimals {
		return "decimals is " + strconv.Itoa(u.Decimals) + ", must be 0 to " + strconv.Itoa(maxDecimals)
	}
	return ""
}

func requiredProblem(field, s string, limit int) string {
	if s == "" {
		return field + " is empty"
	}
	return textProblem(field, s, limit)
}

// textProblem counts runes, so the limits mean the same for every script.
// unicode.IsControl covers C0, DEL and C1 (category Cc). It does not cover
// format characters such as bidi overrides or zero-width joiners, which
// emoji sequences need; clients must still treat the text as untrusted.
// One pass does both checks; the length is reported first.
func textProblem(field, s string, limit int) string {
	n := 0
	bad := rune(-1)
	for _, r := range s {
		n++
		if bad < 0 && unicode.IsControl(r) {
			bad = r
		}
	}
	if n > limit {
		return field + " is " + strconv.Itoa(n) + " runes, limit " + strconv.Itoa(limit)
	}
	if bad >= 0 {
		return field + " contains control character " + strconv.QuoteRune(bad)
	}
	return ""
}

// isIdent follows the Go spec: a letter or "_", then letters, digits or "_",
// where letter and digit are the Unicode categories L and Nd. An invalid UTF-8
// byte decodes to U+FFFD, which is neither, so it is refused.
func isIdent(s string) bool {
	if s == "" {
		return false
	}
	for i, r := range s {
		if r == '_' || unicode.IsLetter(r) || (i > 0 && unicode.IsDigit(r)) {
			continue
		}
		return false
	}
	return true
}

// isExportedIdent follows the Go spec: the first rune is an upper case letter
// (category Lu), so title case letters such as U+01C5 do not count.
func isExportedIdent(s string) bool {
	r, _ := utf8.DecodeRuneInString(s)
	return unicode.IsUpper(r) && isIdent(s)
}

// isKeyword lists the 25 keywords of the Go spec, which Gno shares. A
// keyword cannot name a parameter, so a hint for one could never match.
func isKeyword(s string) bool {
	switch s {
	case "break", "case", "chan", "const", "continue", "default", "defer",
		"else", "fallthrough", "for", "func", "go", "goto", "if", "import",
		"interface", "map", "package", "range", "return", "select", "struct",
		"switch", "type", "var":
		return true
	}
	return false
}

// isCanonicalInt accepts exactly one spelling per integer, so a client can
// compare bounds as text or parse them with any big integer parser and get
// the same answer.
func isCanonicalInt(s string) bool {
	digits := s
	if digits != "" && digits[0] == '-' {
		digits = digits[1:]
	}
	if digits == "" {
		return false
	}
	for i := 0; i < len(digits); i++ {
		if digits[i] < '0' || digits[i] > '9' {
			return false
		}
	}
	if digits[0] == '0' {
		return s == "0"
	}
	return true
}

// compareInts orders two canonical integers of any length without parsing
// them: canonical form makes a longer magnitude always the larger one.
func compareInts(a, b string) int {
	aNeg, bNeg := a[0] == '-', b[0] == '-'
	switch {
	case aNeg && !bNeg:
		return -1
	case !aNeg && bNeg:
		return 1
	case aNeg && bNeg:
		return compareMagnitudes(b[1:], a[1:])
	}
	return compareMagnitudes(a, b)
}

func compareMagnitudes(a, b string) int {
	switch {
	case len(a) < len(b):
		return -1
	case len(a) > len(b):
		return 1
	case a < b:
		return -1
	case a > b:
		return 1
	}
	return 0
}
