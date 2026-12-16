package coaltips

import (
	"encoding/base64"
	"testing"

	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
)

// A Withdraw signed by the Go tool pays out through the real tip jar.
func TestVectorWithdrawFromGoTool(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr02)
	testing.SetRealm(testing.NewUserRealm(tvAddr02))
	coalseal.SealWithKey(cross(cur), tvRootShaA, tvRootKecA)
	testing.SkipHeights(40)
	asPaying(carol, 3000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	Tip(cross(cur), tvAddr02)
	testing.SetOriginSend(nil)
	proof, err := base64.StdEncoding.DecodeString(tvSpendProof)
	if err != nil || len(proof) != 33152 {
		t.Fatal("vector proof")
	}
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	before := bal(fresh)
	mustAbort(t, "rejected", func() { Withdraw(cross(cur), tvAddr02, tvSpendTo, tvSpendAmount-1, tvSpendLeaf, proof) })
	Withdraw(cross(cur), tvAddr02, tvSpendTo, tvSpendAmount, tvSpendLeaf, proof)
	if bal(fresh) != before+tvSpendAmount || BalanceOf(tvAddr02) != 1000000 {
		t.Fatal("the Go-signed withdraw must pay exactly the signed amount")
	}
}
