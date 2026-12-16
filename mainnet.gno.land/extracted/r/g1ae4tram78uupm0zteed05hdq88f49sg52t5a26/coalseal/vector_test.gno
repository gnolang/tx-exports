package coalseal

import (
	"encoding/base64"
	"testing"
)

func b64d(t *testing.T, s string) []byte {
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		t.Fatal("base64 vector")
	}
	return b
}

// The Go tool's proofs, through the real realm: SealWithKey, Authorize, Rotate, Authorize again.
func TestVectorsFromGoTool(cur realm, t *testing.T) {
	begin()
	defer end()
	if tvRegistry != realmPath || tvConsumer != consumer {
		t.Fatal("vector context")
	}
	as(tvAddr02)
	testing.SetRealm(testing.NewUserRealm(tvAddr02))
	SealWithKey(cross(cur), tvRootShaA, tvRootKecA)
	testing.SkipHeights(40)
	testing.SetRealm(testing.NewCodeRealm(consumer))
	pa := b64d(t, tvAuthProofA)
	mustAbort(t, "rejected", func() { Authorize(cross(cur), tvAddr02, tvAuthLeaf, tvAuthPayload+"0", pa) })
	Authorize(cross(cur), tvAddr02, tvAuthLeaf, tvAuthPayload, pa)
	mustAbort(t, "already used", func() { Authorize(cross(cur), tvAddr02, tvAuthLeaf, tvAuthPayload, pa) })
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Rotate(cross(cur), tvAddr02, tvRootShaB, tvRootKecB, tvRotLeaf, b64d(t, tvRotProofAB))
	rs, rk := Roots(tvAddr02)
	if rs != tvRootShaB || rk != tvRootKecB || Epoch(tvAddr02) != 1 || LeafMask(tvAddr02) != 0 {
		t.Fatal("rotated")
	}
	testing.SetRealm(testing.NewCodeRealm(consumer))
	mustAbort(t, "rejected", func() { Authorize(cross(cur), tvAddr02, tvAuthLeaf, tvAuthPayload, pa) })
	Authorize(cross(cur), tvAddr02, tvAuthLeafB, "spend:g1veex2umgta047h6lta047h6lta047h6lthkk3k:7", b64d(t, tvAuthProofB))
}

func TestCommitFormulaMatchesGoTool(cur realm, t *testing.T) {
	begin()
	defer end()
	h := commitHex(tvAddr00, tvRootShaA, tvRootKecA, tvSalt, tvAcct0Pub, tvAcct0Chain)
	if h != tvCommitA {
		t.Fatal("xpub commit hash differs from the Go tool: " + h)
	}
	if ancCommitHex(tvAddr00, tvRootShaA, tvRootKecA, tvSalt, tvKCoin, tvCCoin) != tvCommitAncA {
		t.Fatal("ancestor commit hash differs from the Go tool")
	}
}
