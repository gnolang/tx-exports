package demo3

import (
	"chain"
	"testing"
)

func TestR1_INV1_INV2_seeded_partial_and_empty_SP_redistribution(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000000)
	OpenTrove(cross(cur), 1000000000)
	testing.SetOriginSend(chain.Coins{})
	seed := uint64(19073)
	for step := 0; step < 30; step++ {
		priceSource = testFeed{100000000, true}
		testing.SetRealm(testing.NewUserRealm(bob))
		coll := uint64(40000000 + nextRandom(&seed)%1000000)
		fundNative(coll)
		OpenTrove(cross(cur), 20000000)
		testing.SetOriginSend(chain.Coins{})
		assertCustody(t)
		testing.SetRealm(testing.NewUserRealm(alice))
		if nextRandom(&seed)%2 == 0 {
			DepositSP(cross(cur), 1000000)
		}
		assertCustody(t)
		priceSource = testFeed{50000000, true}
		debt, supply := GetTrove(bob).Debt, TotalSupply()
		offset := spTotal
		if offset > debt {
			offset = debt
		}
		Liquidate(cross(cur), bob)
		if TotalSupply() != supply-offset || GetTrove(bob).Debt != 0 {
			t.Fatal("offset supply")
		}
		if GetTrove(alice).Debt != totalDebt {
			t.Fatal("last survivor must include every reward")
		}
		assertCustody(t)
		fundNative(1000000)
		AddColl(cross(cur))
		testing.SetOriginSend(chain.Coins{})
		if redistributedDebt != 0 || redistributedCollateral != 0 {
			t.Fatal("touch did not apply pending rewards")
		}
		assertCustody(t)
	}
}

func TestR1_pending_rewards_are_visible_and_new_stakes_do_not_inherit_history(cur realm, t *testing.T) {
	fixture(cross(cur))
	for _, who := range []address{alice, carol} {
		testing.SetRealm(testing.NewUserRealm(who))
		fundNative(200000000)
		OpenTrove(cross(cur), 20000000)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(40000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	priceSource = testFeed{50000000, true}
	Liquidate(cross(cur), bob)
	if GetTrove(alice).Debt <= storedTrove(alice).Debt {
		t.Fatal("pending debt not visible")
	}
	assertCustody(t)
	testing.SetRealm(testing.NewUserRealm(bob))
	priceSource = testFeed{100000000, true}
	fundNative(100000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	if GetTrove(bob).Debt != 20600000 {
		t.Fatal("new trove inherited rewards")
	}
	assertCustody(t)
	testing.SetRealm(testing.NewUserRealm(alice))
	Repay(cross(cur), 1000000)
	assertCustody(t)
}
