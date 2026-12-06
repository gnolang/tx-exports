// Package permitcheck lets any realm gate an action on Bureau 404 papers
// in one call, and print the Bureau's ranks and denials the Bureau's way.
//
// A pure package cannot import a realm (the pinned gnovm refuses "pure
// package path ... cannot import realm path"), so the caller passes the
// Bureau's own read-only query, bureau.HasPermit, as a function value.
// Calling it runs the Bureau's code against the Bureau's register, and
// nothing here stores anything. The check is only as good as the function
// you pass: pass HasPermit from a static import of the deployed Bureau,
// never a function a caller supplied, and pass the holder you took from
// cur.Previous() inside your own crossing function, never an argument.
//
// Integration, inside your realm:
//
//	import (
//		bureau "gno.land/r/<ns>/bureau404/v2"
//		"gno.land/p/<ns>/permitcheck"
//	)
//
//	func Enter(cur realm) string {
//		caller := cur.Previous()
//		if !caller.IsUser() { return "DENIED:USER_SIGNATURE_REQUIRED" }
//		if d := permitcheck.Require(bureau.HasPermit, caller.Address().String(), "grass"); d != "" { return d }
//		return "WELCOME"
//	}
package permitcheck

import (
	"strconv"
	"strings"
)

// HasFn is the signature of the Bureau's HasPermit: whether holder has been
// issued permitID.
type HasFn func(holder string, permitID string) bool

// MaxPermits bounds the permit lists this package reads, so a call never
// makes more than MaxPermits lookups.
const MaxPermits = 16

// MaxPermitIDLen bounds the permit IDs accepted.
const MaxPermitIDLen = 16

// Denial tokens. Require and RequireAny return "" when the holder may
// proceed. Every check fails closed: a missing register, no permit named,
// too many or malformed permit IDs and an empty holder all deny.
const (
	DeniedUserSignature = "DENIED:USER_SIGNATURE_REQUIRED"
	DeniedAnyPermit     = "DENIED:ANY_PERMIT_REQUIRED"
	DeniedNoRegister    = "DENIED:NO_REGISTER"
	DeniedBadPermit     = "DENIED:UNKNOWN_PERMIT"
)

// Require returns "" if holder holds every permit, else
// "DENIED:<PERMIT>_PERMIT_REQUIRED" for the first missing one (for
// example "DENIED:GRASS_PERMIT_REQUIRED" for "grass").
func Require(has HasFn, holder string, permits ...string) string {
	if d := checkArgs(has, permits); d != "" {
		return d
	}
	for _, p := range permits {
		if holder == "" || !has(holder, p) {
			return RequiredToken(p)
		}
	}
	return ""
}

// RequireAny returns "" if holder holds at least one of permits, else
// "DENIED:ANY_PERMIT_REQUIRED".
func RequireAny(has HasFn, holder string, permits ...string) string {
	if d := checkArgs(has, permits); d != "" {
		return d
	}
	if holder == "" {
		return DeniedAnyPermit
	}
	for _, p := range permits {
		if has(holder, p) {
			return ""
		}
	}
	return DeniedAnyPermit
}

// Count returns how many of permits the holder holds. It reads at most
// MaxPermits entries, counts each permit ID once, and ignores malformed
// IDs; it is 0 without a register or a holder.
func Count(has HasFn, holder string, permits ...string) int {
	if has == nil || holder == "" {
		return 0
	}
	n := 0
	for i, p := range permits {
		if i >= MaxPermits {
			break
		}
		if !IsPermitID(p) || seenBefore(permits, i) {
			continue
		}
		if has(holder, p) {
			n++
		}
	}
	return n
}

// titles is the Bureau's rank table: the title for a number of permits held.
var titles = [...]string{
	"Applicant",
	"Licensed Citizen",
	"Certified Nuisance",
	"Senior Loophole Officer",
	"Undersecretary of Technicalities",
	"Deputy Minister of Exceptions",
	"Minister Without Portfolio",
}

// Title maps a count of permits held to the Bureau rank title. Counts below
// zero read as zero and counts above the table read as its last row.
func Title(count int) string {
	if count < 0 {
		count = 0
	}
	if count >= len(titles) {
		count = len(titles) - 1
	}
	return titles[count]
}

// ParseCredentialID splits "B404-V2-GRASS-12" into ("V2", "GRASS", 12,
// true). The version is "V" and digits, the code is upper-case letters and
// the sequence is a positive number without leading zeros. Anything else
// returns ("", "", 0, false).
func ParseCredentialID(id string) (version, code string, seq int, ok bool) {
	if len(id) > 48 {
		return "", "", 0, false
	}
	f := strings.Split(id, "-")
	if len(f) != 4 || f[0] != "B404" {
		return "", "", 0, false
	}
	if len(f[1]) < 2 || len(f[1]) > 4 || f[1][0] != 'V' || !allIn(f[1][1:], '0', '9') {
		return "", "", 0, false
	}
	if len(f[2]) == 0 || len(f[2]) > MaxPermitIDLen || !allIn(f[2], 'A', 'Z') {
		return "", "", 0, false
	}
	s := f[3]
	if len(s) == 0 || len(s) > 9 || s[0] == '0' || !allIn(s, '0', '9') {
		return "", "", 0, false
	}
	n, err := strconv.Atoi(s)
	if err != nil {
		return "", "", 0, false
	}
	return f[1], f[2], n, true
}

// DenialNotice returns a deadpan one-liner for a denial token, for consumer
// UIs. Unknown tokens get a generic line; "" (no denial) gets "".
func DenialNotice(token string) string {
	switch token {
	case "":
		return ""
	case DeniedUserSignature:
		return "The Bureau deals with citizens in person. Sign the transaction yourself; intermediaries are not recognised."
	case DeniedAnyPermit:
		return "Admission requires a Bureau 404 permit. Any permit. The Bureau will reject you first; that is how it starts."
	case DeniedNoRegister:
		return "The register could not be consulted. In the absence of a register, the answer is no."
	case DeniedBadPermit:
		return "The permit named does not exist. The Bureau cannot deny you a permit it has not invented."
	}
	if strings.HasPrefix(token, "DENIED:") && strings.HasSuffix(token, "_PERMIT_REQUIRED") {
		id := token[len("DENIED:") : len(token)-len("_PERMIT_REQUIRED")]
		if IsPermitID(strings.ToLower(id)) {
			return "Admission requires a Bureau 404 " + strings.ToLower(id) + " permit. Apply at the Bureau, be rejected, and find the loophole."
		}
	}
	return "Denied. The reason is on file. The file is not available to you."
}

// RequiredToken is the denial for a holder without the permit, e.g.
// "DENIED:GRASS_PERMIT_REQUIRED" for "grass".
func RequiredToken(permitID string) string {
	return "DENIED:" + strings.ToUpper(permitID) + "_PERMIT_REQUIRED"
}

// IsPermitID reports whether s has the shape of a Bureau permit ID: 1 to
// MaxPermitIDLen lower-case ASCII letters.
func IsPermitID(s string) bool {
	return len(s) > 0 && len(s) <= MaxPermitIDLen && allIn(s, 'a', 'z')
}

// checkArgs validates a permit list before any lookup.
func checkArgs(has HasFn, permits []string) string {
	if has == nil {
		return DeniedNoRegister
	}
	if len(permits) == 0 || len(permits) > MaxPermits {
		return DeniedBadPermit
	}
	for _, p := range permits {
		if !IsPermitID(p) {
			return DeniedBadPermit
		}
	}
	return ""
}

// seenBefore reports whether permits[i] already appears earlier in permits.
func seenBefore(permits []string, i int) bool {
	for j := 0; j < i; j++ {
		if permits[j] == permits[i] {
			return true
		}
	}
	return false
}

// allIn reports whether every byte of s is in [lo, hi].
func allIn(s string, lo, hi byte) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < lo || s[i] > hi {
			return false
		}
	}
	return true
}
