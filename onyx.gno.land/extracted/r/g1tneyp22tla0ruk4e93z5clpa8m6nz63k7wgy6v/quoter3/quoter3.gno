// Package quoter3: a service realm in the owner's namespace (spike c1-claim).
// Price is the endpoint. ClaimMe lets this realm claim its own listing.
package quoter3

import (
	"strconv"

	claimreg "gno.land/r/g1rfjngze9m6pvfc4l3e9lsxz0hk40vfcyqq48hn/claimreg"
)

var calls int

// Price returns a fake deterministic quote.
func Price(cur realm, sym string) int64 {
	calls++
	return int64(190000 + len(sym)*1000 + calls)
}

func Last() string { return "calls " + strconv.Itoa(calls) }

// ClaimMe: this realm claims a listing whose endpoint points at it.
func ClaimMe(cur realm, name string) string {
	return claimreg.ClaimAsRealm(cross(cur), name)
}

func Render(path string) string { return "# quoter3\n\nPrice service. " + Last() + "\n" }
