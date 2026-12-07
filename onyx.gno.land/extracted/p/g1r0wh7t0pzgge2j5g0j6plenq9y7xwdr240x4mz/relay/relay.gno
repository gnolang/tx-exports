// Package relay helps an immutable Gno realm hand its users over to a
// newer version of itself.
//
// Gno realms cannot be upgraded in place: a fix ships as a new package
// path (v1 -> v2 -> v3 ...). Without help, users keep using the old
// link and their funds stay behind in the old realm. A realm that
// embeds a *Lifecycle can:
//
//   - be marked deprecated by its admin, pointing at its successor,
//   - refuse new deposits once deprecated (AssertActive),
//   - show a "moved to vN" banner at the top of Render (Banner),
//   - release a user's funds only to its designated successor
//     (AssertSuccessor), so migration is opt-in and safe.
//
// The old version never needs to import the new one: the new version
// imports the old one and pulls each user's balance across when that
// user asks for it.
package relay

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Lifecycle tracks whether a realm version is still active and, once
// deprecated, which realm replaces it.
type Lifecycle struct {
	admin        address
	successor    string // package path, e.g. gno.land/r/me/app/v2
	note         string
	deprecatedAt int64 // block height
}

// New returns an active Lifecycle that only admin can deprecate.
func New(admin address) *Lifecycle {
	if admin == "" {
		panic("relay: admin address is empty")
	}
	return &Lifecycle{admin: admin}
}

// Deprecate marks this version as replaced by successor. caller must be
// the admin; pass cur.Previous().Address() from a crossing function.
// It can only happen once, because users and the successor rely on it.
func (l *Lifecycle) Deprecate(caller address, successor, note string) {
	if caller != l.admin {
		panic("relay: only the admin can deprecate")
	}
	if l.successor != "" {
		panic("relay: already deprecated")
	}
	if !strings.HasPrefix(successor, "gno.land/r/") {
		panic("relay: successor must be a realm path like gno.land/r/...")
	}
	l.successor = successor
	l.note = note
	l.deprecatedAt = runtime.ChainHeight()
}

func (l *Lifecycle) Admin() address      { return l.admin }
func (l *Lifecycle) IsDeprecated() bool  { return l.successor != "" }
func (l *Lifecycle) Successor() string   { return l.successor }
func (l *Lifecycle) Note() string        { return l.note }
func (l *Lifecycle) DeprecatedAt() int64 { return l.deprecatedAt }

// AssertActive panics once the version is deprecated. Put it at the top
// of functions that take new money or create new state.
func (l *Lifecycle) AssertActive() {
	if l.IsDeprecated() {
		panic("relay: this version is deprecated, use " + l.successor)
	}
}

// IsSuccessor reports whether pkgPath is the designated successor.
func (l *Lifecycle) IsSuccessor(pkgPath string) bool {
	return l.IsDeprecated() && pkgPath == l.successor
}

// AssertSuccessor panics unless pkgPath is the designated successor.
// Pass cur.Previous().PkgPath() from a crossing function.
func (l *Lifecycle) AssertSuccessor(pkgPath string) {
	if !l.IsSuccessor(pkgPath) {
		panic("relay: caller " + pkgPath + " is not the successor")
	}
}

// Banner returns a markdown warning for the top of Render, or "" while
// the version is active.
func (l *Lifecycle) Banner() string {
	if !l.IsDeprecated() {
		return ""
	}
	out := "> [!WARNING]\n"
	out += "> **This version is deprecated** (since block " + strconv.FormatInt(l.deprecatedAt, 10) + ").\n"
	out += "> New version: [" + l.successor + "](" + WebLink(l.successor) + ")\n"
	if l.note != "" {
		out += ">\n> " + l.note + "\n"
	}
	out += ">\n> New deposits are closed here. Your balance is safe: withdraw it, or move it to the new version with one call.\n\n"
	return out
}

// AssertPredecessor panics unless callerPkgPath is the trusted older
// version. The new version can use it for callbacks from the old one.
func AssertPredecessor(callerPkgPath, trusted string) {
	if callerPkgPath != trusted {
		panic("relay: caller " + callerPkgPath + " is not the trusted predecessor")
	}
}

// WebLink turns "gno.land/r/x/y" into the gnoweb link "/r/x/y".
func WebLink(pkgPath string) string {
	if strings.HasPrefix(pkgPath, "gno.land/") {
		return pkgPath[len("gno.land"):]
	}
	return pkgPath
}
