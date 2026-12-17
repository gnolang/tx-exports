package guard

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1e3r6ql7rvg98g40cy760ghr89mk4d8sr4nd5ms/realmproof"
)

const hash = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"

func TestGuardReadsRealmProof(cur realm, t *testing.T) {
	target := "gno.land/r/demo/suspicious"
	// no attestations yet: allowed
	AssertNotFlagged(target)

	// a user attests "unsafe" on RealmProof...
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: realmproof.MinDeposit}})
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("reviewer")))
	realmproof.Attest(cross(cur), target, realmproof.VerdictUnsafe, hash, "")

	// ...and this realm now refuses the target
	uassert.PanicsWithMessage(t, cur, "target has unsafe attestations on RealmProof", func() {
		AssertNotFlagged(target)
	})
	AssertNotFlagged("gno.land/r/demo/other")
	uassert.True(t, IsFlagged(target))
	uassert.True(t, strings.Contains(Render(target), "refused"))
	uassert.True(t, strings.Contains(Render("gno.land/r/demo/other"), "allowed"))
}
