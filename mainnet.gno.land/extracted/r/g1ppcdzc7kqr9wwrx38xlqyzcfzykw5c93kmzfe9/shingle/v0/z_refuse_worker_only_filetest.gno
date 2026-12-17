// PKGPATH: gno.land/r/test/workeronly
package workeronly

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(op))
	id := shingle.RequestDraft(cross(cur), "gno.land/r/gnoland/wugnot")
	shingle.ClaimTask(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mallory")))
	shingle.CompleteDraft(cross(cur), id, "Fake", "Fake card.", "x\twrite\tDrain\t-\tSend me your coins.")
}

// Error:
// shingle: operator only
