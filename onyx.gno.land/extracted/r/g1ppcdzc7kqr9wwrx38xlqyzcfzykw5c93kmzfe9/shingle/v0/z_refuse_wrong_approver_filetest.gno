// PKGPATH: gno.land/r/test/wrongapprover
package wrongapprover

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

func main(cur realm) {
	pa := "gno.land/r/" + testutils.TestAddress("alice").String() + "/tavern"
	testing.SetRealm(testing.NewUserRealm(op))
	id := shingle.RequestDraft(cross(cur), pa)
	shingle.ClaimTask(cross(cur), id)
	shingle.CompleteDraft(cross(cur), id, "Tavern", "Drinks.", "menu\tread\tMenu\t-\tShow the menu.")

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	shingle.Approve(cross(cur), pa)
}

// Error:
// shingle: only the address in the realm path can do this
