package coalvault

import (
	"encoding/base64"
	"testing"

	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
)

// A Spend signed by the Go tool pays out through the real vault.
func TestVectorSpendFromGoTool(cur realm, t *testing.T) {
	begin()
	defer end()
	asPaying(tvAddr02, 5000000)
	testing.SetRealm(testing.NewUserRealm(tvAddr02))
	Deposit(cross(cur))
	testing.SetOriginSend(nil) // one call per transaction: no coins on the next one
	coalseal.SealWithKey(cross(cur), tvRootShaA, tvRootKecA)
	testing.SkipHeights(40)
	proof, err := base64.StdEncoding.DecodeString(tvSpendProof)
	if err != nil || len(proof) != 33152 {
		t.Fatal("vector proof")
	}
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	before := bal(fresh)
	mustAbort(t, "rejected", func() { Spend(cross(cur), tvAddr02, tvSpendTo, tvSpendAmount+1, tvSpendLeaf, proof) })
	mustAbort(t, "rejected", func() { Spend(cross(cur), tvAddr02, tvAtkAddr, tvSpendAmount, tvSpendLeaf, proof) })
	Spend(cross(cur), tvAddr02, tvSpendTo, tvSpendAmount, tvSpendLeaf, proof)
	if bal(fresh) != before+tvSpendAmount || BalanceOf(tvAddr02) != 3000000 {
		t.Fatal("the Go-signed spend must pay exactly the signed amount")
	}
	mustAbort(t, "already used", func() { Spend(cross(cur), tvAddr02, tvSpendTo, tvSpendAmount, tvSpendLeaf, proof) })
}
