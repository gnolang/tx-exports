package coalkeys

import (
	"encoding/base64"
	"testing"

	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
)

// A Register and a Revoke signed by the Go tool (tools/rescue keys, keys-revoke) work on the real realm,
// and the digests the Go tool wrote are the ones this realm computes from the raw keys.
func TestVectorsFromGoTool(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr02)
	testing.SetRealm(testing.NewUserRealm(tvAddr02))
	coalseal.SealWithKey(cross(cur), tvRootShaA, tvRootKecA)
	testing.SkipHeights(40)
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	keyA, keyB := unhex(tvKeyHexA), unhex(tvKeyHexB)
	if entryOf(tvKeyAlgoA, keyA) != tvEntryA || entryOf(tvKeyAlgoB, keyB) != tvEntryB || len(keyB) != 1312 || tvEntryA+"\n"+tvEntryB != tvBatch {
		t.Fatal("entries computed here differ from the Go tool's")
	}
	reg, err := base64.StdEncoding.DecodeString(tvRegProof)
	rev, err2 := base64.StdEncoding.DecodeString(tvRevProof)
	if err != nil || err2 != nil || len(reg) != 33152 || len(rev) != 33152 {
		t.Fatal("vector proofs")
	}
	mustAbort(t, "rejected", func() { Register(cross(cur), tvAddr02, tvRegLeaf, tvEntryA, reg) }) // the whole batch is in the payload
	if Register(cross(cur), tvAddr02, tvRegLeaf, tvBatch, reg) != 1 {
		t.Fatal("batch 1")
	}
	if !IsRegistered(tvAddr02, tvKeyAlgoA, keyA) || !IsRegistered(tvAddr02, tvKeyAlgoB, keyB) || KeyCount(tvAddr02) != 2 {
		t.Fatal("registered")
	}
	Revoke(cross(cur), tvAddr02, tvRevLeaf, 1, rev)
	if IsRegistered(tvAddr02, tvKeyAlgoA, keyA) || IsRegistered(tvAddr02, tvKeyAlgoB, keyB) || KeyCount(tvAddr02) != 0 {
		t.Fatal("revoked")
	}
}
