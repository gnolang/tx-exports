// Package bellhelper holds the small, stateless pieces every Bellringer
// integration repeats: checking the GNOT a user attached, validating a bell
// argument, and rendering countdowns, GNOT amounts and one-tap gnoweb call
// links.
//
// Gno pure packages cannot import realms or take a realm handle, so this
// package never calls Bellringer or builds a banker itself. With it, a realm
// integration is two Bellringer calls:
//
//	bellhelper.RequireUgnot(tip)
//	pay := banker.NewBanker(banker.BankerTypeOriginSend, cur) // scoped to this message's attached GNOT
//	id := bellringer.ScheduleFromRealm(cross(cur), pay, "label", dueAt, "Action", "", tip)
//	// later, inside Action:
//	bellringer.Ring(cross(cur), id)
package bellhelper

import (
	"chain"
	"chain/runtime/unsafe"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// MaxArgLen is the longest bell argument Bellringer and its keeper accept.
const MaxArgLen = 64

// Attached returns the ugnot attached to the current transaction.
func Attached() int64 {
	return unsafe.OriginSend().AmountOf("ugnot")
}

// RequireUgnot panics unless exactly `amount` ugnot (and no other coin)
// is attached to the current transaction.
func RequireUgnot(amount int64) {
	if amount <= 0 {
		panic("amount must be positive")
	}
	if !IsExactUgnot(unsafe.OriginSend(), amount) {
		panic("attach exactly " + strconv.FormatInt(amount, 10) + "ugnot")
	}
}

// IsExactUgnot reports whether coins is exactly `amount` ugnot and nothing else.
func IsExactUgnot(coins chain.Coins, amount int64) bool {
	if amount <= 0 {
		return false
	}
	return coins.String() == chain.NewCoins(chain.NewCoin("ugnot", amount)).String()
}

// ValidArg reports whether s is a safe bell argument: 1..64 characters from
// A-Z a-z 0-9 space . _ : - (no separators or control characters).
func ValidArg(s string) bool {
	if len(s) == 0 || len(s) > MaxArgLen || s[0] == ' ' || s[0] == '-' {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
			c == ' ' || c == '.' || c == '_' || c == ':' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

// Countdown renders the time from now until t, e.g. "in 4m 05s",
// "due now" or "12s overdue".
func Countdown(t time.Time, now time.Time) string {
	if t.Equal(now) {
		return "due now"
	}
	if t.After(now) {
		return "in " + HumanDuration(t.Sub(now))
	}
	return HumanDuration(now.Sub(t)) + " overdue"
}

// HumanDuration renders d as "1d 2h", "3h 04m", "4m 05s" or "9s".
func HumanDuration(d time.Duration) string {
	if d < 0 {
		d = -d
	}
	s := int64(d / time.Second)
	days := s / 86400
	hours := (s % 86400) / 3600
	mins := (s % 3600) / 60
	secs := s % 60
	switch {
	case days > 0:
		return strconv.FormatInt(days, 10) + "d " + strconv.FormatInt(hours, 10) + "h"
	case hours > 0:
		return strconv.FormatInt(hours, 10) + "h " + pad2(mins) + "m"
	case mins > 0:
		return strconv.FormatInt(mins, 10) + "m " + pad2(secs) + "s"
	default:
		return strconv.FormatInt(secs, 10) + "s"
	}
}

func pad2(n int64) string {
	if n < 10 {
		return "0" + strconv.FormatInt(n, 10)
	}
	return strconv.FormatInt(n, 10)
}

// GNOT renders an ugnot amount as GNOT, e.g. 5000 -> "0.005 GNOT".
func GNOT(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := strconv.FormatInt(ugnot/1000000, 10)
	frac := strconv.FormatInt(ugnot%1000000, 10)
	for len(frac) < 6 {
		frac = "0" + frac
	}
	frac = strings.TrimRight(frac, "0")
	out := whole
	if frac != "" {
		out += "." + frac
	}
	if neg {
		out = "-" + out
	}
	return out + " GNOT"
}

// ShortAddress renders g1lvrf…8g7e style addresses for tables.
func ShortAddress(addr address) string {
	s := addr.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

// CallLink returns a gnoweb "$help" link that opens the function's call form
// pre-filled, so a user with Adena can sign it in one tap. pkgPath is a full
// realm path such as gno.land/r/<addr>/lastorders_v4. sendUgnot > 0 pre-fills
// the GNOT to attach. kv is a list of argument name/value pairs.
func CallLink(pkgPath string, fn string, sendUgnot int64, kv ...string) string {
	if len(kv)%2 != 0 {
		panic("CallLink needs name/value pairs")
	}
	path := pkgPath
	if i := strings.Index(path, "/"); i >= 0 && !strings.HasPrefix(path, "/") {
		path = path[i:]
	}
	link := path + "$help&func=" + fn
	values := url.Values{}
	for i := 0; i < len(kv); i += 2 {
		values.Add(kv[i], kv[i+1])
	}
	if sendUgnot > 0 {
		values.Add(".send", strconv.FormatInt(sendUgnot, 10)+"ugnot")
	}
	if encoded := values.Encode(); encoded != "" {
		link += "&" + encoded
	}
	return link
}

// MarkdownLink is a small helper for [text](link).
func MarkdownLink(text string, link string) string {
	return "[" + text + "](" + link + ")"
}
