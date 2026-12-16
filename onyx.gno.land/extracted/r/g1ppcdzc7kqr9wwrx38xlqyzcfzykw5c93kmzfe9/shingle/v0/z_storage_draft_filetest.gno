// PKGPATH: gno.land/r/test/storagedraft
package storagedraft

import (
	"testing"

	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

// Storage diff of request + claim + one CompleteDraft with a 2-skill spec.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(op))
	id := shingle.RequestDraft(cross(cur), "gno.land/r/gnoland/wugnot")
	shingle.ClaimTask(cross(cur), id)
	shingle.CompleteDraft(cross(cur), id, "Wrapped GNOT", "GRC20 wrapper for GNOT.",
		"balance\tread\tBalanceOf\taddr:address\tToken balance of an address.\ndeposit\twrite\tDeposit\t-\tWrap the GNOT you send.")
}

// Storage:
// gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0: 7675
// gno.land/r/test/storagedraft: 0
