// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"strconv"
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v1"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	agent := testutils.TestAddress("agent")
	var recipients []address
	for i := 0; i < 11; i++ {
		recipients = append(recipients, testutils.TestAddress("shop"+strconv.Itoa(i)))
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.SetAllowance(cross(cur), agent, "ugnot", 1000, 3600, 0, 0, recipients)
}

// Error:
// ErrTooManyRecipients: recipient allowlist is too long
