package thaw

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"
)

func chainHeight() int64 { return runtime.ChainHeight() }

// onMainnet is true on gno.land mainnet, the only chain whose balances belong to the
// genesis accounts, so the only place a spendable figure means anything.
func onMainnet() bool { return runtime.ChainID() == "gnoland-1" }

// group writes n with thousands separators.
func group(n int64) string {
	s := strconv.FormatInt(n, 10)
	neg := strings.HasPrefix(s, "-")
	if neg {
		s = s[1:]
	}
	var b strings.Builder
	for i, c := range s {
		if i > 0 && (len(s)-i)%3 == 0 {
			b.WriteByte(',')
		}
		b.WriteRune(c)
	}
	if neg {
		return "-" + b.String()
	}
	return b.String()
}

// gnot renders ugnot as whole GNOT with separators, plus two decimals below 1,000.
func gnot(u int64) string {
	whole := u / 1_000_000
	if whole >= 1000 || u%1_000_000 == 0 {
		return group(whole) + " GNOT"
	}
	cents := (u % 1_000_000) / 10_000
	c := strconv.FormatInt(cents, 10)
	if cents < 10 {
		c = "0" + c
	}
	return group(whole) + "." + c + " GNOT"
}

// pct renders part/whole as a percentage with one decimal, without floats.
func pct(part, whole int64) string {
	if whole <= 0 {
		return "0%"
	}
	q, r := part/whole, part%whole
	p := q*1000 + r*1000/whole
	return strconv.FormatInt(p/10, 10) + "." + strconv.FormatInt(p%10, 10) + "%"
}

func date(unix int64) string { return time.Unix(unix, 0).UTC().Format("2 Jan 2006") }

func isAddr(s string) bool {
	if len(s) != 40 || !strings.HasPrefix(s, "g1") {
		return false
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') {
			return false
		}
	}
	return true
}

// short abbreviates an address for tables.
func short(a address) string {
	s := a.String()
	return s[:8] + "..." + s[len(s)-4:]
}
