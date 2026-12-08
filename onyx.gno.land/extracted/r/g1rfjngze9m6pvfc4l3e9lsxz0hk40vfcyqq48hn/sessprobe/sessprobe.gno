// Package sessprobe: reports what a realm sees on a session-signed call (spike s1-session).
package sessprobe

import (
	"chain/runtime"
	"strconv"
	"strings"
)

var (
	log  []string
	blob string
)

func see(cur realm, tag string) string {
	prev := cur.Previous()
	sk, exp, paths, isS := runtime.GetSessionInfo()
	out := tag + " caller=" + prev.Address().String() +
		" isSession=" + strconv.FormatBool(isS) +
		" sessionKey=" + sk.String() +
		" expiresAt=" + strconv.FormatInt(exp, 10) +
		" allowPaths=[" + strings.Join(paths, ",") + "]" +
		" height=" + strconv.FormatInt(runtime.ChainHeight(), 10)
	return out
}

// Probe: records and returns what this realm sees. Small fixed storage.
func Probe(cur realm) string {
	s := see(cur, "probe")
	if len(log) >= 30 {
		log = log[1:]
	}
	log = append(log, s)
	return s
}

// Grow writes n bytes of new state (storage deposit), to test spend limits.
func Grow(cur realm, n int) string {
	blob += strings.Repeat("x", n)
	return see(cur, "grow len="+strconv.Itoa(len(blob)))
}

// FromRealm is called by sessrelay: what does a nested realm see?
func FromRealm(cur realm) string {
	return see(cur, "nested")
}

func Render(path string) string {
	out := "# sessprobe\n\n"
	for i := len(log) - 1; i >= 0; i-- {
		out += "- " + log[i] + "\n"
	}
	return out
}
