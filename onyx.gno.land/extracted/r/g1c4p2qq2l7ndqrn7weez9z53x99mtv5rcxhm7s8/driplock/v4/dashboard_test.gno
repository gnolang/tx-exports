package driplock

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Gno has no JSON decoder in its standard library, so the tests read the
// document with a few small helpers and check it is well formed.

// wellFormed checks quotes, escapes and bracket nesting of a JSON document.
func wellFormed(raw string) bool {
	var stack []byte
	inStr := false
	for i := 0; i < len(raw); i++ {
		c := raw[i]
		if inStr {
			switch {
			case c == '\\':
				i++
			case c == '"':
				inStr = false
			case c < 0x20:
				return false
			}
			continue
		}
		switch c {
		case '"':
			inStr = true
		case '{', '[':
			stack = append(stack, c)
		case '}', ']':
			if len(stack) == 0 {
				return false
			}
			open := stack[len(stack)-1]
			if (c == '}' && open != '{') || (c == ']' && open != '[') {
				return false
			}
			stack = stack[:len(stack)-1]
		}
	}
	return !inStr && len(stack) == 0
}

// list returns the objects of a top-level array, newest first as written.
func list(raw, name string) []string {
	start := strings.Index(raw, `"`+name+`":[`)
	if start < 0 {
		return nil
	}
	rest := raw[start+len(name)+4:]
	depth, inStr, begin := 0, false, 0
	var out []string
	for i := 0; i < len(rest); i++ {
		c := rest[i]
		if inStr {
			if c == '\\' {
				i++
			} else if c == '"' {
				inStr = false
			}
			continue
		}
		switch c {
		case '"':
			inStr = true
		case '{':
			if depth == 0 {
				begin = i
			}
			depth++
		case '}':
			depth--
			if depth == 0 {
				out = append(out, rest[begin:i+1])
			}
		case ']':
			if depth == 0 {
				return out
			}
		}
	}
	return out
}

func num(obj, key string) int64 {
	i := strings.Index(obj, `"`+key+`":`)
	if i < 0 {
		panic("missing key " + key)
	}
	rest := obj[i+len(key)+3:]
	end := 0
	for end < len(rest) && (rest[end] == '-' || (rest[end] >= '0' && rest[end] <= '9')) {
		end++
	}
	v, err := strconv.ParseInt(rest[:end], 10, 64)
	if err != nil {
		panic(err)
	}
	return v
}

func has(obj, fragment string) bool { return strings.Contains(obj, fragment) }

func TestDashboardListsBothSides(cur realm, t *testing.T) {
	reset()
	newCoinStream(cur, 1000, 0, 100*day, true) // alice -> bob
	newCoinStream(cur, 500, 0, 50*day, false)  // alice -> bob
	sec(10 * day)

	raw := DashboardJSON(string(bob))
	uassert.True(t, wellFormed(raw), raw)
	uassert.True(t, has(raw, `"address":"`+string(bob)+`"`))
	rec := list(raw, "receiving")
	uassert.Equal(t, 2, len(rec))
	uassert.Equal(t, 0, len(list(raw, "sending")))
	// Newest first.
	uassert.Equal(t, int64(2), num(rec[0], "id"))
	uassert.Equal(t, int64(500), num(rec[0], "total"))
	uassert.Equal(t, int64(100), num(rec[0], "vested"))
	uassert.Equal(t, int64(6), num(rec[0], "decimals"))
	uassert.True(t, has(rec[0], `"symbol":"GNOT"`))
	uassert.True(t, has(rec[0], `"status":"streaming"`))
	uassert.True(t, has(rec[0], `"cancelOpen":false`), "stream 2 has no cancel window")
	uassert.True(t, has(rec[1], `"cancelOpen":true`), "stream 1 can still be canceled")

	sent := DashboardJSON(string(alice))
	uassert.True(t, wellFormed(sent), sent)
	uassert.Equal(t, 2, len(list(sent, "sending")))
	uassert.Equal(t, 0, len(list(sent, "receiving")))
}

func TestDashboardShowsCancelAndWithdraw(cur realm, t *testing.T) {
	reset()
	id := newCoinStream(cur, 1000, 0, 100*day, true)
	sec(40 * day)
	testing.SetRealm(testing.NewUserRealm(bob))
	Withdraw(cross(cur), id)
	sec(10 * day)
	testing.SetRealm(testing.NewUserRealm(alice))
	Cancel(cross(cur), id)

	row := list(DashboardJSON(string(bob)), "receiving")[0]
	uassert.True(t, has(row, `"canceled":true`))
	uassert.Equal(t, int64(400), num(row, "withdrawn"))
	uassert.Equal(t, int64(500), num(row, "vested"))
	uassert.Equal(t, int64(100), num(row, "withdrawable"))
	uassert.Equal(t, int64(500), num(row, "refunded"))
	uassert.True(t, has(row, `"status":"canceled, vested part claimable"`))
}

func TestDashboardIsBounded(cur realm, t *testing.T) {
	reset()
	for i := 0; i < DashboardLimit+3; i++ {
		newCoinStream(cur, 10, 0, 10*day, false)
	}
	raw := DashboardJSON(string(bob))
	uassert.True(t, wellFormed(raw))
	rec := list(raw, "receiving")
	uassert.Equal(t, DashboardLimit, len(rec))
	uassert.True(t, has(raw, `"moreReceiving":true`))
	uassert.True(t, has(raw, `"moreSending":false`))
	uassert.Equal(t, int64(DashboardLimit+3), num(rec[0], "id")) // the newest leads
}

func TestDashboardRejectsBadInput(t *testing.T) {
	reset()
	for _, bad := range []string{"", "bob", "g1xyz", "g1\"}", "../x"} {
		raw := DashboardJSON(bad)
		uassert.True(t, wellFormed(raw), bad)
		uassert.Equal(t, `{"error":"not a valid address"}`, raw, bad)
	}
	// An address with nothing yet is a valid, empty dashboard.
	raw := DashboardJSON(string(dave))
	uassert.True(t, wellFormed(raw))
	uassert.Equal(t, 0, len(list(raw, "receiving")))
}

func TestJSONStringEscapes(t *testing.T) {
	uassert.Equal(t, `"a\"b\\c"`, jsonString(`a"b\c`))
	uassert.Equal(t, `"x\u000ay"`, jsonString("x\ny"))
	uassert.Equal(t, "\"é\"", jsonString("é"))
	uassert.True(t, wellFormed(jsonString("q\"\\\x01\x7f]}[")))
	uassert.False(t, wellFormed(`{"a":"b}`), "the checker itself rejects a broken document")
}
