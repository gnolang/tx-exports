// Package nolinks registers the example no-links policy with Fork Club.
//
// Transactions can only pass plain values, so a policy function reaches
// Fork Club through a small realm like this one. Call Register once; after
// that any club can switch to the "no-links" policy.
package nolinks

import (
	policypkg "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/examples/nolinks/v0"

	forkclub "gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/v1"
)

// PolicyName is the name the policy is registered under.
const PolicyName = "no-links"

const source = "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/examples/nolinks/v0"

var registered bool

// Register adds the no-links policy to Fork Club. It can run only once.
func Register(cur realm) {
	if registered {
		panic("already registered")
	}
	registered = true
	forkclub.RegisterPolicy(cross(cur), PolicyName, policypkg.Visible, source,
		"Folds posts with links from authors who have no registered name")
}

// Render explains what this realm does.
func Render(_ string) string {
	status := "not registered yet: call `Register`"
	if registered {
		status = "registered"
	}
	return "# no-links policy\n\nAn example Fork Club policy that folds posts with links from authors " +
		"who have no registered name. Read the [policy source](/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/examples/nolinks/v0$source).\n\n" +
		"Status: " + status + ".\n"
}
