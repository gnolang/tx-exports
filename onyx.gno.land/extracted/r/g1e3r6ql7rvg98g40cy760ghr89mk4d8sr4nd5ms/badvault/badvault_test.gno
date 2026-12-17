package badvault

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Demonstrates the vulnerability: a stranger takes ownership.
func TestAnyoneCanTakeOwnership(cur realm, t *testing.T) {
	mallory := testutils.TestAddress("mallory")
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "unauthorized", func() { SetMessage(cross(cur), "pwned") })

	testing.SetRealm(testing.NewUserRealm(mallory))
	SetOwner(cross(cur), mallory) // should have been rejected
	testing.SetRealm(testing.NewUserRealm(mallory))
	SetMessage(cross(cur), "pwned")
	uassert.Equal(t, "pwned", message)
}
