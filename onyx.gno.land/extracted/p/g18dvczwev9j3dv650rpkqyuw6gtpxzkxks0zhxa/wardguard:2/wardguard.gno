// Package wardguard provides zero-dependency security guards for Gno 1.0 realms:
// Markdown/HTML/table/SVG output sanitization, caller-identity assertions,
// canonical banker & coin-flow guards, and bounded-input validation.
package wardguard

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
)

// CallerInfo is the read-only identity view satisfied by Gno's cur.Previous()
// realm value without granting any spending or banker capability.
type CallerInfo interface {
	Address() address
	PkgPath() string
	IsUserCall() bool
}

// SanitizeMarkdown neutralizes Markdown and HTML injection vectors in untrusted
// text before embedding it in Render() output. Newlines and control characters
// are collapsed to single spaces so untrusted strings cannot break out of
// inline contexts, headings, links, or raw HTML blocks.
func SanitizeMarkdown(s string) string {
	if s == "" {
		return ""
	}
	var b strings.Builder
	b.Grow(len(s) + 16)
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '&':
			b.WriteString("&amp;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '"':
			b.WriteString("&quot;")
		case '\'':
			b.WriteString("&#39;")
		case '`':
			b.WriteString("&#96;")
		case '[':
			b.WriteString("&#91;")
		case ']':
			b.WriteString("&#93;")
		case '(':
			b.WriteString("&#40;")
		case ')':
			b.WriteString("&#41;")
		case '!':
			b.WriteString("&#33;")
		case '|':
			b.WriteString("&#124;")
		case '\\':
			b.WriteString("&#92;")
		case '#':
			b.WriteString("&#35;")
		case '*':
			b.WriteString("&#42;")
		case '~':
			b.WriteString("&#126;")
		case '\r', '\n', '\t':
			b.WriteByte(' ')
		default:
			if c < 0x20 || c == 0x7f {
				continue
			}
			b.WriteByte(c)
		}
	}
	return b.String()
}

// SanitizeTableCell sanitizes untrusted text for safe insertion into a Markdown
// table cell by escaping pipes, HTML/Markdown syntax, and trimming whitespace.
func SanitizeTableCell(s string) string {
	return strings.TrimSpace(SanitizeMarkdown(s))
}

// EscapeSVGText escapes XML/SVG special characters and strips control bytes so
// untrusted labels cannot inject SVG elements or event handlers.
func EscapeSVGText(s string) string {
	if s == "" {
		return ""
	}
	var b strings.Builder
	b.Grow(len(s) + 16)
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '&':
			b.WriteString("&amp;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '"':
			b.WriteString("&quot;")
		case '\'':
			b.WriteString("&#39;")
		default:
			if c < 0x20 || c == 0x7f {
				continue
			}
			b.WriteByte(c)
		}
	}
	return b.String()
}

// AssertOriginCall panics unless prev represents a direct EOA MsgCall (not a
// cross-realm intermediary or MsgRun script). Pass cur.Previous() from the
// crossing realm function.
func AssertOriginCall(prev CallerInfo) {
	if prev == nil || !prev.IsUserCall() {
		panic("wardguard: direct EOA call required")
	}
}

// AssertOwner panics unless prev's verified address matches the non-empty valid
// owner address. Pass cur.Previous() from the crossing realm function.
func AssertOwner(prev CallerInfo, owner address) {
	if prev == nil || !owner.IsValid() || prev.Address() != owner {
		panic("wardguard: caller is not authorized owner")
	}
}

// AssertRealmCaller panics unless prev is a code realm whose exact package path
// equals expectedPkgPath. Pass cur.Previous() from the crossing realm function.
func AssertRealmCaller(prev CallerInfo, expectedPkgPath string) {
	if prev == nil || expectedPkgPath == "" || prev.PkgPath() != expectedPkgPath {
		panic("wardguard: unexpected caller realm path")
	}
}

// AssertCanonicalBanker panics if b is nil or not a canonical runtime-backed
// banker produced by chain/banker.NewBanker, defending against Class 3 open
// interface spoofing.
func AssertCanonicalBanker(b banker.Banker) {
	if b == nil || !banker.IsCanonical(b) {
		panic("wardguard: non-canonical banker rejected")
	}
}

// AssertMinSent verifies that b is a canonical runtime-backed banker and that
// realmAddr holds at least minAmount of denom. Callers construct the banker
// locally (e.g. banker.NewBanker(banker.BankerTypeOriginSend, cur)) without
// ever handing the live cur realm capability to an external package.
func AssertMinSent(b banker.Banker, realmAddr address, denom string, minAmount int64) {
	if denom == "" {
		panic("wardguard: denom must not be empty")
	}
	if minAmount <= 0 {
		panic("wardguard: minAmount must be positive")
	}
	if !realmAddr.IsValid() {
		panic("wardguard: invalid realm address")
	}
	AssertCanonicalBanker(b)
	if b.GetCoin(realmAddr, denom) < minAmount {
		panic("wardguard: insufficient sent " + denom)
	}
}

// AssertMinCoins validates that a chain.Coins set contains at least minAmount
// of denom without relying on ambient stack-walking primitives.
func AssertMinCoins(coins chain.Coins, denom string, minAmount int64) {
	if denom == "" {
		panic("wardguard: denom must not be empty")
	}
	if minAmount <= 0 {
		panic("wardguard: minAmount must be positive")
	}
	if coins.AmountOf(denom) < minAmount {
		panic("wardguard: insufficient coin amount for " + denom)
	}
}

// CheckMaxLen panics when s exceeds maxLen bytes or when maxLen is negative,
// guarding on-chain state against unbounded storage-bloat DoS.
func CheckMaxLen(s string, maxLen int) {
	if maxLen < 0 {
		panic("wardguard: maxLen must be non-negative")
	}
	if len(s) > maxLen {
		panic("wardguard: input length " + strconv.Itoa(len(s)) + " exceeds max " + strconv.Itoa(maxLen))
	}
}

// CheckRange panics when v lies outside the inclusive range [min, max] or when
// min > max.
func CheckRange(v, min, max int64) {
	if min > max {
		panic("wardguard: invalid range bounds")
	}
	if v < min || v > max {
		panic("wardguard: value " + strconv.FormatInt(v, 10) + " out of range [" + strconv.FormatInt(min, 10) + "," + strconv.FormatInt(max, 10) + "]")
	}
}
