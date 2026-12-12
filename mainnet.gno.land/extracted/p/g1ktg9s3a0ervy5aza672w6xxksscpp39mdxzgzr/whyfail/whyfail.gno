// Package whyfail gives realm authors structured panics that tools can
// decode exactly.
//
//	whyfail.Abort("Withdraw", "not_owner", "only the owner may withdraw")
//
// panics with the stable message
//
//	gno.land/r/alice/vault: Withdraw: not_owner: only the owner may withdraw
//
// The realm path is read from the calling realm, never typed by hand, so a
// decoder can check it against the stack trace the chain records. Hangover
// decodes these messages and accepts one only when its realm and function
// match the panicking frame.
package whyfail

import (
	"chain/runtime/unsafe"
	"strings"
)

// Format builds the structured message without panicking.
//
// fn is the exported function the check belongs to; code is a short stable
// identifier in lower snake_case; detail is free text for humans.
func Format(realmPath, fn, code, detail string) string {
	if !IsCode(code) {
		panic("whyfail: invalid code " + quote(code) + ": use lower snake_case, like not_owner")
	}
	if !isIdent(fn) {
		panic("whyfail: invalid function name " + quote(fn))
	}
	detail = strings.ReplaceAll(detail, "\n", " ")
	return realmPath + ": " + fn + ": " + code + ": " + detail
}

// Abort panics with a structured message for the realm that calls it.
func Abort(fn, code, detail string) {
	panic(Format(unsafe.CurrentRealm().PkgPath(), fn, code, detail))
}

// Assert calls Abort when cond is false.
func Assert(cond bool, fn, code, detail string) {
	if !cond {
		Abort(fn, code, detail)
	}
}

// Parsed is a decoded structured message.
type Parsed struct {
	Realm  string
	Func   string
	Code   string
	Detail string
}

// Parse decodes a message built by Format. ok is false for anything else.
func Parse(msg string) (p Parsed, ok bool) {
	parts := strings.SplitN(msg, ": ", 4)
	if len(parts) != 4 {
		return p, false
	}
	if !strings.HasPrefix(parts[0], "gno.land/r/") || !isIdent(parts[1]) || !IsCode(parts[2]) {
		return p, false
	}
	return Parsed{Realm: parts[0], Func: parts[1], Code: parts[2], Detail: parts[3]}, true
}

// IsCode reports whether s is a valid code: [a-z][a-z0-9_]*.
func IsCode(s string) bool {
	if s == "" || s[0] < 'a' || s[0] > 'z' {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_') {
			return false
		}
	}
	return true
}

func isIdent(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		letter := c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c == '_'
		if !letter && !(i > 0 && c >= '0' && c <= '9') {
			return false
		}
	}
	return true
}

func quote(s string) string { return "\"" + s + "\"" }
