package trickle3

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// testing.SetRealm changes the realm of the frame that calls it, so each test
// calls it directly (never through a helper). After it, cross(cur) makes the
// fake user the caller seen by the realm. The realm's own address is therefore
// read into `self` before any SetRealm call.

func user(name string) address { return testutils.TestAddress(name) }

func sendUgnot(amt int64) {
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amt}})
}

// fund puts coins in the realm's balance, standing in for the deposit a real
// transaction makes when it creates a stream.
func fund(self address, amt int64) {
	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: amt}})
}

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

func mustPanic(t *testing.T, name string, f func()) {
	t.Helper()
	// revive catches aborts raised inside crossing calls; recover cannot.
	if r := revive(f); r == nil {
		t.Fatalf("%s: expected an abort, got none", name)
	}
}

func TestCreate(cur realm, t *testing.T) {
	streams = nil
	self := cur.Address()
	alice, bob := user("alice"), user("bob")

	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendUgnot(1000000)
	fund(self, 1000000)
	id := CreateStream(cross(cur), bob, 5, 100)

	if id != 1 || Count() != 1 {
		t.Fatalf("id=%d count=%d, want 1 and 1", id, Count())
	}
	st := mustGet(id)
	if st.Sender != alice || st.Recipient != bob {
		t.Fatalf("wrong parties: %v -> %v", st.Sender, st.Recipient)
	}
	if st.Sched.Total != 1000000 || st.Sched.Start != 1000 || st.Sched.Cliff != 5 || st.Sched.Duration != 100 {
		t.Fatalf("wrong schedule: %+v", st.Sched)
	}
}

func TestCreateRejectsBadInput(cur realm, t *testing.T) {
	streams = nil
	alice, bob := user("alice"), user("bob")

	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))

	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, "no coins", func() { CreateStream(cross(cur), bob, 0, 100) })

	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: 5}})
	mustPanic(t, "wrong denom", func() { CreateStream(cross(cur), bob, 0, 100) })

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5}, {Denom: "uatom", Amount: 5}})
	mustPanic(t, "two coins", func() { CreateStream(cross(cur), bob, 0, 100) })

	sendUgnot(1000)
	mustPanic(t, "recipient is sender", func() { CreateStream(cross(cur), alice, 0, 100) })
	mustPanic(t, "empty recipient", func() { CreateStream(cross(cur), address(""), 0, 100) })
	mustPanic(t, "zero duration", func() { CreateStream(cross(cur), bob, 0, 0) })
	mustPanic(t, "cliff longer than duration", func() { CreateStream(cross(cur), bob, 101, 100) })

	if Count() != 0 {
		t.Fatalf("rejected calls created %d streams", Count())
	}
}

func TestClaimRules(cur realm, t *testing.T) {
	streams = nil
	self := cur.Address()
	alice, bob, carol := user("alice"), user("bob"), user("carol")

	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendUgnot(1000000)
	fund(self, 1000000)
	id := CreateStream(cross(cur), bob, 10, 100)

	testing.SetHeight(1005)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "claim before cliff", func() { Claim(cross(cur), id) })

	testing.SetHeight(1050)
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "sender cannot claim", func() { Claim(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(carol))
	mustPanic(t, "stranger cannot claim", func() { Claim(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "unknown stream", func() { Claim(cross(cur), 99) })
}

func TestClaimPaysExactly(cur realm, t *testing.T) {
	streams = nil
	self := cur.Address()
	alice, bob := user("alice"), user("bob")

	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendUgnot(1000000)
	fund(self, 1000000)
	id := CreateStream(cross(cur), bob, 0, 100)
	before := balance(bob)

	testing.SetHeight(1050)
	testing.SetRealm(testing.NewUserRealm(bob))
	if got := Claim(cross(cur), id); got != 500000 {
		t.Fatalf("first claim = %d, want 500000", got)
	}
	if d := balance(bob) - before; d != 500000 {
		t.Fatalf("recipient balance rose by %d, want 500000", d)
	}
	if c := Claimable(id); c != 0 {
		t.Fatalf("claimable right after claiming = %d, want 0", c)
	}
	mustPanic(t, "double claim", func() { Claim(cross(cur), id) })

	testing.SetHeight(1100)
	if got := Claim(cross(cur), id); got != 500000 {
		t.Fatalf("final claim = %d, want 500000", got)
	}
	if d := balance(bob) - before; d != 1000000 {
		t.Fatalf("recipient received %d in total, want 1000000", d)
	}
	mustPanic(t, "claim after everything is paid", func() { Claim(cross(cur), id) })
}

func TestCancelSplitsFunds(cur realm, t *testing.T) {
	streams = nil
	self := cur.Address()
	alice, bob := user("alice"), user("bob")

	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendUgnot(1000000)
	fund(self, 1000000)
	id := CreateStream(cross(cur), bob, 0, 100)
	bobBefore, aliceBefore := balance(bob), balance(alice)

	testing.SetHeight(1030)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "recipient cannot cancel", func() { Cancel(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(alice))
	if refund := Cancel(cross(cur), id); refund != 700000 {
		t.Fatalf("refund = %d, want 700000", refund)
	}
	if d := balance(bob) - bobBefore; d != 300000 {
		t.Fatalf("recipient got %d, want 300000", d)
	}
	if d := balance(alice) - aliceBefore; d != 700000 {
		t.Fatalf("sender got %d, want 700000", d)
	}
	if Claimable(id) != 0 {
		t.Fatalf("a cancelled stream must have nothing claimable")
	}
	mustPanic(t, "cancel twice", func() { Cancel(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "claim after cancel", func() { Claim(cross(cur), id) })
}

func TestCancelAfterPartialClaim(cur realm, t *testing.T) {
	streams = nil
	self := cur.Address()
	alice, bob := user("alice"), user("bob")

	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendUgnot(1000000)
	fund(self, 1000000)
	id := CreateStream(cross(cur), bob, 0, 100)
	before := balance(bob)

	testing.SetHeight(1020)
	testing.SetRealm(testing.NewUserRealm(bob))
	if got := Claim(cross(cur), id); got != 200000 {
		t.Fatalf("claim = %d, want 200000", got)
	}

	testing.SetHeight(1060)
	testing.SetRealm(testing.NewUserRealm(alice))
	if refund := Cancel(cross(cur), id); refund != 400000 {
		t.Fatalf("refund = %d, want 400000", refund)
	}
	if d := balance(bob) - before; d != 600000 {
		t.Fatalf("recipient received %d in total, want 600000", d)
	}
	if st := mustGet(id); st.Claimed != 600000 {
		t.Fatalf("claimed = %d, want 600000", st.Claimed)
	}
}

func TestCancelBeforeCliffRefundsAll(cur realm, t *testing.T) {
	streams = nil
	self := cur.Address()
	alice, bob := user("alice"), user("bob")

	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendUgnot(1000000)
	fund(self, 1000000)
	id := CreateStream(cross(cur), bob, 50, 100)
	bobBefore := balance(bob)

	testing.SetHeight(1010)
	if refund := Cancel(cross(cur), id); refund != 1000000 {
		t.Fatalf("refund = %d, want everything back (1000000)", refund)
	}
	if d := balance(bob) - bobBefore; d != 0 {
		t.Fatalf("recipient got %d before the cliff, want 0", d)
	}
}

func TestCancelFinishedStream(cur realm, t *testing.T) {
	streams = nil
	self := cur.Address()
	alice, bob := user("alice"), user("bob")

	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendUgnot(1000000)
	fund(self, 1000000)
	id := CreateStream(cross(cur), bob, 0, 100)

	testing.SetHeight(1100)
	testing.SetRealm(testing.NewUserRealm(bob))
	Claim(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "cancel a finished and fully paid stream", func() { Cancel(cross(cur), id) })
}

func TestRender(cur realm, t *testing.T) {
	streams = nil
	self := cur.Address()
	alice, bob := user("alice"), user("bob")

	if out := Render(""); !strings.Contains(out, "No streams yet") {
		t.Fatalf("empty home page missing placeholder:\n%s", out)
	}

	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendUgnot(1000000)
	fund(self, 1000000)
	CreateStream(cross(cur), bob, 0, 100)

	if out := Render(""); !strings.Contains(out, "Trickle") || !strings.Contains(out, "stream/1") || !strings.Contains(out, "How it works") || !strings.Contains(out, "-func CreateStream") {
		t.Fatalf("home page missing heading or stream link:\n%s", out)
	}
	if out := Render("stream/1"); !strings.Contains(out, "Stream #1") || !strings.Contains(out, "░") || !strings.Contains(out, "-func Claim") {
		t.Fatalf("detail page missing heading:\n%s", out)
	}
	if out := Render("stream/99"); !strings.Contains(out, "Not found") {
		t.Fatalf("unknown stream should say Not found:\n%s", out)
	}
}
