// PKGPATH: gno.land/r/g1hg5q4xfqpwvupz77mu9f3udx82wrkrmvqkurgd/hearthside/reject_unpaid_filetest

package reject_unpaid_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1hg5q4xfqpwvupz77mu9f3udx82wrkrmvqkurgd/hearthside"
)

// Posting a bounty without sending ugnot must be rejected: escrow can
// never be credited for coins that did not arrive.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	hearthside.PostBounty(cross(cur), "Free labour", "", 0)
}

// Error:
// hearthside: send ugnot with this call
