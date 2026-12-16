// PKGPATH: gno.land/r/test/illegal
package illegal

import (
	"testing"

	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(op))
	id := shingle.RequestDraft(cross(cur), "gno.land/r/gnoland/wugnot")
	shingle.CompleteDraft(cross(cur), id, "Skip", "Skipped WORKING.", "x\tread\tX\t-\tRead x.")
}

// Error:
// illegal transition TASK_STATE_SUBMITTED -> TASK_STATE_COMPLETED
