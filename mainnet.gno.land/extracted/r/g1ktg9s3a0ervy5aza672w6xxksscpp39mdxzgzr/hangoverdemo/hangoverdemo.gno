// Package hangoverdemo is a tiny tip jar whose failures use whyfail, so
// Hangover can show what a structured realm panic looks like end to end.
package hangoverdemo

import (
	"strconv"

	"gno.land/p/g1ktg9s3a0ervy5aza672w6xxksscpp39mdxzgzr/whyfail"
)

var (
	owner address
	tips  int
)

// Claim makes the caller the owner. It can be called once.
func Claim(cur realm) {
	caller := cur.Previous().Address()
	whyfail.Assert(owner == "", "Claim", "already_claimed", "owned by "+owner.String())
	owner = caller
}

// Tip records n tips. n must be between 1 and 100.
func Tip(cur realm, n int) int {
	whyfail.Assert(n >= 1 && n <= 100, "Tip", "bad_amount", "n must be 1..100, got "+strconv.Itoa(n))
	tips += n
	return tips
}

// Withdraw resets the tip count. Only the owner may call it.
func Withdraw(cur realm) int {
	caller := cur.Previous().Address()
	if caller != owner {
		whyfail.Abort("Withdraw", "not_owner", caller.String()+" is not the owner")
	}
	n := tips
	tips = 0
	return n
}

func Render(path string) string {
	return "# Hangover demo\n\nTips: " + strconv.Itoa(tips) + "\n\nOwner: " + owner.String() + "\n"
}
