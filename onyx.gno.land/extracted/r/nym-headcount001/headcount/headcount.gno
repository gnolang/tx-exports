package headcount

import (
	"chain"
	"strconv"
	"strings"
)

// Hit counts one call for the realm that calls it.
//
//	func Play(cur realm) {
//		headcount.Hit(cross(cur))
//		...
//	}
func Hit(cur realm) {
	count(cur, "")
}

// Tag counts one call like Hit and also adds it to a named group, so a
// realm can see which of its functions people use. Labels are 1 to 24
// characters from a-z, 0-9, '-' and '_', and a badly formed label
// panics, because that is a mistake in the calling code. A realm can
// use up to 12 different labels; a call with a 13th is still counted,
// only without the label.
func Tag(cur realm, label string) {
	if !validLabel(label) {
		panic("headcount: label must be 1-24 characters of a-z, 0-9, - or _")
	}
	count(cur, label)
}

func count(cur realm, label string) {
	src := cur.Previous()
	path := src.PkgPath()
	if !src.IsCode() || !isRealmPath(path) {
		panic("headcount: call Hit from inside a realm function, not from a wallet")
	}

	// Walk up the call chain to the user who started it. The chain is
	// built by the VM; nothing in it comes from an argument.
	who := src.Previous()
	for hops := 0; !who.IsUser(); hops++ {
		if hops == maxHops {
			// Too deep to be sure who the user is. Not counting is better
			// than guessing, and better than failing the caller's call.
			chain.Emit("Skipped", "realm", path, "reason", "call chain too deep")
			return
		}
		who = who.Previous()
	}

	day := today()
	m := getMeter(path)
	if m == nil {
		m = openMeter(path, day)
		chain.Emit("MeterOpened", "realm", path)
	}
	before := m.users
	if m.record(who.Address(), day, label) {
		chain.Emit("LabelDropped", "realm", path, "label", label)
	}
	if m.users != before {
		chain.Emit("NewUser", "realm", path, "user", who.Address().String(), "users", strconv.FormatInt(m.users, 10))
	}
}

// isRealmPath reports whether path is "<domain>/r/...". Only realms are
// counted: not packages, and not the temporary package of a run script.
func isRealmPath(path string) bool {
	i := strings.IndexByte(path, '/')
	return i > 0 && strings.HasPrefix(path[i:], "/r/")
}
