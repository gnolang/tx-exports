package roundtable

import (
	"chain"
	"crypto/bech32"
	"testing"
)

// testAddress derives a deterministic bech32 address from a short name,
// mirroring gno.land/p/nt/testutils TestAddress without the network fetch.
func testAddress(name string) address {
	addr := []byte("____________________")
	copy(addr[:], name)
	converted, err := bech32.ConvertBits(addr, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

var (
	alice = testAddress("alice")
	bob   = testAddress("bob")
	carol = testAddress("carol")
	dave  = testAddress("dave")
)

func reset() {
	circles = nil
	nextID = 0
}

func pay(amount int64) {
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

func mustPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("%s: expected panic, got none", name)
	}
}

func TestFullCycle(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), 100, 3)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	JoinCircle(cross(cur), id)

	realmAddr := chain.PackageAddress("gno.land/r/g1vrn6zg8csr363wftr4tfhw7p36erzd4zpdm4j0/roundtable")
	members := []address{alice, bob, carol}

	for round := 0; round < 3; round++ {
		for _, m := range members {
			testing.SetRealm(testing.NewUserRealm(m))
			pay(100)
			Contribute(cross(cur), id)
		}
		c := circles[id]
		if c.Pot != 300 {
			t.Fatalf("round %d: pot = %d, want 300", round, c.Pot)
		}
		// Fund the realm so the payout transfer can happen in tests.
		testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 300)))
		testing.SetRealm(testing.NewUserRealm(alice))
		PayoutRound(cross(cur), id)
		if c.Pot != 0 {
			t.Fatalf("round %d: pot after payout = %d, want 0", round, c.Pot)
		}
	}

	c := circles[id]
	if !c.Completed {
		t.Fatalf("circle should be completed after 3 rounds")
	}
	if len(c.Payouts) != 3 {
		t.Fatalf("payouts = %d, want 3", len(c.Payouts))
	}
	seen := make(map[address]bool)
	for _, p := range c.Payouts {
		if seen[p] {
			t.Fatalf("member %s received the pot twice", p)
		}
		seen[p] = true
	}
	for _, m := range members {
		if !c.Received[m] {
			t.Fatalf("member %s never received the pot", m)
		}
	}
}

func TestDoubleContributePanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), 100, 3)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	JoinCircle(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(alice))
	pay(100)
	Contribute(cross(cur), id)
	mustPanic(t, "double contribute", func() {
		pay(100)
		Contribute(cross(cur), id)
	})
}

func TestPayoutBeforeAllPaidPanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), 100, 3)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	JoinCircle(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(alice))
	pay(100)
	Contribute(cross(cur), id)
	mustPanic(t, "payout before all paid", func() {
		PayoutRound(cross(cur), id)
	})
}

func TestNonMemberContributePanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), 100, 3)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	JoinCircle(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(dave))
	mustPanic(t, "non-member contribute", func() {
		pay(100)
		Contribute(cross(cur), id)
	})
}

func TestWrongAmountPanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), 100, 3)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	JoinCircle(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "wrong amount", func() {
		pay(50)
		Contribute(cross(cur), id)
	})
}

func TestJoinRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), 100, 2)
	mustPanic(t, "duplicate join", func() {
		JoinCircle(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustPanic(t, "join full circle", func() {
		JoinCircle(cross(cur), id)
	})
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "zero contribution", func() {
		CreateCircle(cross(cur), 0, 3)
	})
	mustPanic(t, "too few members", func() {
		CreateCircle(cross(cur), 100, 1)
	})
}
