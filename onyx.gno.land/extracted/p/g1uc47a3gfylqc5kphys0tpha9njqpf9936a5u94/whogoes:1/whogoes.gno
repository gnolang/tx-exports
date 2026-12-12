// Package whogoes holds caller guards for realm functions that only one
// identity may reach. Each guard looks at the immediate caller of the realm
// function (cur.Previous()), never at the transaction origin, so a hostile
// realm that the owner happens to sign for cannot act as the owner.
//
// Call them from a crossing function with the realm value it received:
//
//	func SetPrice(cur realm, n int64) {
//		whogoes.MustBeCaller(admin, cur)
//		price = n
//	}
//
// The realm value is never the first parameter (p/ code cannot declare
// crossing functions) and every guard first checks rlm.IsCurrent(), so a
// realm value captured earlier and passed in later is refused.
//
// The guards check only the immediate caller: a helper realm calling on behalf
// of a user is the helper, not the user. A chain of helpers is not followed.
package whogoes

// Panic texts. Who Goes There attributes a refusal to this package by matching
// these literals, so they are part of the API.
const (
	ErrStale      = "whogoes: refused: stale realm value"
	ErrNotCaller  = "whogoes: refused: not the caller"
	ErrNotRealm   = "whogoes: refused: not the realm"
	ErrNotUser    = "whogoes: refused: not a direct user call"
	ErrEmptyRealm = "whogoes: refused: empty realm path"
)

// MustBeCaller panics unless the immediate caller of the realm function that
// received rlm is the address want (a user key or a realm's derived address).
func MustBeCaller(want address, rlm realm) {
	if !rlm.IsCurrent() {
		panic(ErrStale)
	}
	if rlm.Previous().Address() != want {
		panic(ErrNotCaller)
	}
}

// MustBeRealm panics unless the immediate caller is the code realm at exactly
// pkgpath. The comparison is exact: "gno.land/r/a/helper2" does not match
// "gno.land/r/a/helper". Users (empty pkgpath) never match.
func MustBeRealm(pkgpath string, rlm realm) {
	if !rlm.IsCurrent() {
		panic(ErrStale)
	}
	if pkgpath == "" {
		panic(ErrEmptyRealm)
	}
	if rlm.Previous().PkgPath() != pkgpath {
		panic(ErrNotRealm)
	}
}

// MustBeDirectUser panics unless the immediate caller is a user signing a
// MsgCall directly: no realm in between, and not a MsgRun script (IsUser()
// alone would admit the ephemeral realm of a MsgRun). It returns the user's
// address. The unused int first parameter keeps the realm value out of the
// first position (the p/moul/authz convention); pass 0.
func MustBeDirectUser(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic(ErrStale)
	}
	p := rlm.Previous()
	if !p.IsUserCall() {
		panic(ErrNotUser)
	}
	return p.Address()
}
