package sealcore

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

// The Go tool (tools/rescue) is a second implementation. Its commit hash, its signed
// messages and its proofs are accepted here, and nothing else is.
func TestVectorsFromGoTool(t *testing.T) {
	// commit formula
	h := CommitHashXpub(tvAddr00, unhex(tvRootShaA), unhex(tvRootKecA), unhex(tvSalt), XpubDigest(unhex(tvAcct0Pub), unhex(tvAcct0Chain)))
	if hx(h) != tvCommitA {
		t.Fatal("xpub commit hash differs from the Go tool: " + hx(h))
	}
	ha := CommitHashAncestor(tvAddr00, unhex(tvRootShaA), unhex(tvRootKecA), unhex(tvSalt), unhex(tvKCoin), unhex(tvCCoin))
	if hx(ha) != tvCommitAncA {
		t.Fatal("ancestor commit hash differs from the Go tool: " + hx(ha))
	}
	r := newR(t)
	if r.Config().Instance != tvRegistry || testConsumer != tvConsumer {
		t.Fatal("vector context")
	}
	_, err := r.SealWithKey(keyIn(tvAddr02, tvRootShaA, tvRootKecA), 100)
	mustOK(t, err, "key seal with the Go tool's roots")
	proofA := b64d(t, tvAuthProofA)
	mustErrHas(t, r.Authorize(tvAddr02, tvAuthLeaf, testConsumer, tvAuthPayload, proofA, 139), "provisional", "before final")
	// wrong leaf, payload or consumer, even with the right signature bytes
	mustErrHas(t, r.Authorize(tvAddr02, tvAuthLeaf+1, testConsumer, tvAuthPayload, proofA, 140), "rejected", "other leaf")
	mustErrHas(t, r.Authorize(tvAddr02, tvAuthLeaf, testConsumer, tvAuthPayload+"0", proofA, 140), "rejected", "other payload")
	mustErrHas(t, r.Authorize(tvAddr02, tvAuthLeaf, "gno.land/r/test/other", tvAuthPayload, proofA, 140), "rejected", "other consumer")
	mustErrHas(t, r.Authorize(tvAddr01, tvAuthLeaf, testConsumer, tvAuthPayload, proofA, 140), "not sealed", "other account")
	mustOK(t, r.Authorize(tvAddr02, tvAuthLeaf, testConsumer, tvAuthPayload, proofA, 140), "the Go-made proof is accepted at final")
	mustErrHas(t, r.Authorize(tvAddr02, tvAuthLeaf, testConsumer, tvAuthPayload, proofA, 141), "already used", "replay")

	// rotate A -> B with the Go-made rotation proof; relayed by anyone
	if tvRotLeaf != RotateLeaf {
		t.Fatal("the vector rotates with the reserved leaf")
	}
	rot := RotateInput{Caller: bob, Addr: tvAddr02, NewShaHex: tvRootShaB, NewKecHex: tvRootKecB, Leaf: tvRotLeaf, Proof: b64d(t, tvRotProofAB)}
	bad := rot
	bad.NewKecHex = tvRootKecA
	_, err = r.Rotate(bad, 141)
	mustErr(t, err, "rotation to other roots")
	v, err := r.Rotate(rot, 141)
	mustOK(t, err, "Go-made rotation proof")
	if v.RootShaHex != tvRootShaB || v.Epoch != 1 || v.LeafMask != 0 || !v.Final {
		t.Fatal("rotated view")
	}
	// under roots B, epoch 1, the Go-made proof of B verifies; the epoch-0 proof of A is dead
	proofB := b64d(t, tvAuthProofB)
	mustErrHas(t, r.Authorize(tvAddr02, tvAuthLeaf, testConsumer, tvAuthPayload, proofA, 142), "rejected", "pre-rotation proof")
	mustOK(t, r.Authorize(tvAddr02, tvAuthLeafB, testConsumer, "spend:g1veex2umgta047h6lta047h6lta047h6lthkk3k:7", proofB, 142), "Go-made proof under the new roots and epoch")
	if err := r.CheckInvariants(200); err != nil {
		t.Fatal(err.Error())
	}
}

// The message text is exactly what the Go tool signs.
func TestAuthMessageFormat(t *testing.T) {
	got := AuthMessage("dev", "gno.land/r/x/coalseal", "gno.land/r/x/coalvault", tvAddr00, tvRootShaA, tvRootKecA, 2, 9, "spend:g1to:5")
	want := "coalseal:authorize:v4:dev:gno.land/r/x/coalseal:gno.land/r/x/coalvault:" + string(tvAddr00) + ":" + tvRootShaA + ":" + tvRootKecA + ":2:9:spend:g1to:5"
	if got != want {
		t.Fatal("message format: " + got)
	}
	if RotatePayload("aa", "bb") != "rotate:aa:bb" {
		t.Fatal("rotate payload")
	}
}
