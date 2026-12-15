package registry

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/g1c9q4xvazl74a478jupyd4z8mk7euul0ah2m9cp/mandate"
	"gno.land/p/nt/avl/v0"
)

var (
	ownerAddr    = address("g1c9q4xvazl74a478jupyd4z8mk7euul0ah2m9cp")
	agentAddr    = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	strangerAddr = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	registryAddr = chain.PackageAddress("gno.land/r/g1c9q4xvazl74a478jupyd4z8mk7euul0ah2m9cp/registry")
	sourceHash   = mandate.HashText("demo source v1")
)

func reset() {
	seals = avl.Tree{}
	byPkgPath = avl.Tree{}
	counter, totalBonded, totalSlashed, sealCount = 0, 0, 0, 0
	testing.IssueCoins(registryAddr, chain.Coins{{"ugnot", 100000000}})
}

func mustPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	// revive() captures a panic across a realm boundary; recover() cannot.
	if r := revive(fn); r == nil {
		t.Fatalf("%s: expected panic", name)
	}
}

func TestPingCrossing(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(chain.Coins{})
	if n := Ping(cross(cur)); n != 1 {
		t.Fatalf("expected 1, got %d", n)
	}
	if lastActor != ownerAddr {
		t.Fatalf("expected caller %s, got %s", ownerAddr, lastActor)
	}
}

func TestRegisterGuardAndStatus(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
	id := RegisterSeal(cross(cur), "gno.land/r/demo/app", sourceHash, "maxCalls<=10", agentAddr, 3, 3600)
	if id != 1 {
		t.Fatalf("want id 1, got %d", id)
	}
	status := SealStatus("gno.land/r/demo/app")
	if !strings.HasPrefix(status, "SEALED|") {
		t.Fatalf("want SEALED status, got %s", status)
	}
	if SealStatus("gno.land/r/demo/none") != "NONE" {
		t.Fatalf("unknown pkgpath must be NONE")
	}
	// Stranger cannot spend the agent's budget.
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, "stranger guarded call", func() { GuardedCall(cross(cur), id) })
	// Agent can, until the budget is gone.
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	testing.SetOriginSend(chain.Coins{})
	GuardedCall(cross(cur), id)
	GuardedCall(cross(cur), id)
	if left := GuardedCall(cross(cur), id); left != 0 {
		t.Fatalf("want 0 remaining, got %d", left)
	}
	mustPanic(t, "exhausted", func() { GuardedCall(cross(cur), id) })
	if !strings.HasPrefix(SealStatus("gno.land/r/demo/app"), "EXHAUSTED|") {
		t.Fatalf("want EXHAUSTED, got %s", SealStatus("gno.land/r/demo/app"))
	}
	if !strings.Contains(Render(""), "IronSeal Registry") || !strings.Contains(Render("1"), "maxCalls<=10") {
		t.Fatalf("render label missing seal detail")
	}
}

func TestRegistrationRejectsFalseInvariantAndLowBond(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
	mustPanic(t, "false invariant", func() {
		RegisterSeal(cross(cur), "gno.land/r/demo/app", sourceHash, "maxCalls<=2", agentAddr, 5, 3600)
	})
	mustPanic(t, "unknown invariant", func() {
		RegisterSeal(cross(cur), "gno.land/r/demo/app", sourceHash, "trust me", agentAddr, 5, 3600)
	})
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	mustPanic(t, "low bond", func() {
		RegisterSeal(cross(cur), "gno.land/r/demo/app", sourceHash, "maxCalls<=10", agentAddr, 5, 3600)
	})
	if counter != 0 {
		t.Fatalf("refused registrations must not enter state, counter=%d", counter)
	}
}

func TestChallengeSlashesBrokenInvariant(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
	id := RegisterSeal(cross(cur), "gno.land/r/demo/app", sourceHash, "maxCalls<=10", agentAddr, 5, 3600)
	// Honest seal: challenge refused.
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, "false challenge", func() { Challenge(cross(cur), id) })
	// Owner breaks the invariant by extending past the bound.
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(chain.Coins{})
	ExtendCalls(cross(cur), id, 20)
	// Anyone may now slash; challenger gets half the bond.
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	testing.SetOriginSend(chain.Coins{})
	share := Challenge(cross(cur), id)
	if share != 500000 {
		t.Fatalf("want challenger share 500000, got %d", share)
	}
	if !strings.HasPrefix(SealStatus("gno.land/r/demo/app"), "SLASHED|") {
		t.Fatalf("want SLASHED, got %s", SealStatus("gno.land/r/demo/app"))
	}
	_, bonded, slashed := Totals()
	if bonded != 0 || slashed != 1000000 {
		t.Fatalf("conservation: bonded=%d slashed=%d", bonded, slashed)
	}
	mustPanic(t, "double slash", func() { Challenge(cross(cur), id) })
}

func TestRevokeReturnsBond(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
	id := RegisterSeal(cross(cur), "gno.land/r/demo/app", sourceHash, "agent==owner", ownerAddr, 5, 3600)
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, "stranger revoke", func() { RevokeSeal(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(chain.Coins{})
	if bond := RevokeSeal(cross(cur), id); bond != 1000000 {
		t.Fatalf("want full bond back, got %d", bond)
	}
	if !strings.HasPrefix(SealStatus("gno.land/r/demo/app"), "REVOKED|") {
		t.Fatalf("want REVOKED, got %s", SealStatus("gno.land/r/demo/app"))
	}
}

func TestSweepExpiredPaysBounty(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
	// ttl 1s; test clock is fixed, so sweep must refuse before expiry.
	id := RegisterSeal(cross(cur), "gno.land/r/demo/app", sourceHash, "expiry>created", agentAddr, 5, 1)
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, "early sweep", func() { SweepExpired(cross(cur), id) })
	// Force expiry in state to exercise the sweep path deterministically.
	seal := getSeal(id)
	m := seal.lease.Mandate()
	seal.lease = mandate.NewLease(mandate.NewMandate(m.Agent(), m.Target(), m.MaxCalls(), 1))
	bounty := SweepExpired(cross(cur), id)
	if bounty != 100000 {
		t.Fatalf("want 10%% bounty 100000, got %d", bounty)
	}
	if SealStatus("gno.land/r/demo/app") != "NONE" {
		t.Fatalf("swept seal must be gone")
	}
	_, bonded, _ := Totals()
	if bonded != 0 {
		t.Fatalf("conservation after sweep: bonded=%d", bonded)
	}
}
