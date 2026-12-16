// PKGPATH: gno.land/r/test/storageclaim
package storageclaim

import (
	"testing"

	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

// Storage diff of request + claim only (baseline for z_storage_draft).
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(op))
	id := shingle.RequestDraft(cross(cur), "gno.land/r/gnoland/wugnot")
	shingle.ClaimTask(cross(cur), id)
}

// Storage:
// gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0: 3920
// gno.land/r/test/storageclaim: 0
