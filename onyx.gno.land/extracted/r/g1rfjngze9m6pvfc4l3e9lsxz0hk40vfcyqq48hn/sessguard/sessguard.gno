// Package sessguard: two admin functions, one naive and one session-aware (spike s1-session).
// Both check caller == admin. Only SafeSetNote also refuses session-signed txs.
package sessguard

import "chain/runtime"

const admin = address("g1tneyp22tla0ruk4e93z5clpa8m6nz63k7wgy6v")

var note = "original"

// Post is the harmless function a session is meant for.
func Post(cur realm, s string) string { return "posted:" + s }

// SetNote: admin-only by address. A session of the admin passes this check.
func SetNote(cur realm, s string) string {
	if cur.Previous().Address() != admin {
		return "error: admin only"
	}
	note = s
	return "note set:" + s
}

// SafeSetNote: admin-only AND master key only.
func SafeSetNote(cur realm, s string) string {
	if cur.Previous().Address() != admin {
		return "error: admin only"
	}
	if _, _, _, isS := runtime.GetSessionInfo(); isS {
		return "error: admin action refused for session keys"
	}
	note = s
	return "note set:" + s
}

func Note() string { return note }

func Render(path string) string { return "# sessguard\n\nnote: " + note + "\n" }
