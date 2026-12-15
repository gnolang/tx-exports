package payhold

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/payhold/store"
)

var (
	alice    = address("g1alice0000000000000000000000000000000001")
	bob      = address("g1bob000000000000000000000000000000000002")
	carol    = address("g1carol0000000000000000000000000000000003")
	eve      = address("g1eve000000000000000000000000000000000005")
	bobStr   = "g1bob000000000000000000000000000000000002"
	carolStr = "g1carol0000000000000000000000000000000003"
	eveStr   = "g1eve000000000000000000000000000000000005"
	logicPkg = "gno.land/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/payhold/v22"
)

func TestSplitStoreFullLifecycleAndUpgrade(cur realm, t *testing.T) {
	ro := banker.NewReadonlyBanker()
	logicAddr := chain.PackageAddress(logicPkg)
	storeAddr := store.Address()
	ownerAddr := address(store.Owner())

	// Before store.SetLogic, v20 cannot mutate store.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	if r := revive(func() {
		RegisterUsername(cross(cur), "early-bird")
	}); r == nil {
		t.Fatal("expected unauthorized logic call to panic before SetLogic")
	}

	// Owner authorizes v20 as active logic (inline SetRealm so cur is ownerAddr).
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginCaller(ownerAddr)
	store.SetLogic(cross(cur), logicPkg)
	testing.SetHeight(100)
	if store.ActiveLogic() != logicPkg {
		t.Fatalf("expected active logic %s, got %s", logicPkg, store.ActiveLogic())
	}

	// Unconnected EOA cannot call CreateCompetition.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.IssueCoins(logicAddr, chain.NewCoins(chain.NewCoin("ugnot", 10000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 10000)))
	if r := revive(func() {
		CreateCompetition(cross(cur), "Unconnected", "", 50, 20, "10000", "rubric", 0)
	}); r == nil {
		t.Fatal("expected unconnected CreateCompetition to panic")
	}

	// Alice deposits 1,200,000 ugnot budget for eve -> 120,000 float to eve, 1,080,000 forwarded to store vault!
	eveBefore := ro.GetCoin(eve, "ugnot")
	storeBefore := ro.GetCoin(storeAddr, "ugnot")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.IssueCoins(logicAddr, chain.NewCoins(chain.NewCoin("ugnot", 1200000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1200000)))
	ApproveAgent(cross(cur), eveStr, 100000)
	if got := ro.GetCoin(eve, "ugnot") - eveBefore; got != 120000 {
		t.Fatalf("expected eve +120000 float, got +%d", got)
	}
	if got := ro.GetCoin(storeAddr, "ugnot") - storeBefore; got != 1080000 {
		t.Fatalf("expected store vault +1080000, got +%d", got)
	}

	// Alice links eve; eve accepts (-200k gas from store -> 340k left) and posts #1 with 10,000 prize and 2,000 (20%) entry fee.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	LinkAccount(cross(cur), eveStr, 100000)

	testing.SetRealm(testing.NewUserRealm(eve))
	testing.SetOriginCaller(eve)
	testing.SetOriginSend(nil)
	AcceptAccountLink(cross(cur), alice.String())
	id := CreateCompetitionFor(cross(cur), alice.String(), "Split-store bounty", "Permanent escrow", 50, 20, "10000", "rubric", 10000, 2000)
	if id != 1 || Count() != 1 {
		t.Fatalf("expected comp #1, got id=%d count=%d", id, Count())
	}

	// Carol deposits 1,200,000 budget for bob -> 1,080,000 in store, links bob, bob accepts (-400k), enters #1 (-2k fee to alice, -400k gas).
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.IssueCoins(logicAddr, chain.NewCoins(chain.NewCoin("ugnot", 1200000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1200000)))
	ApproveAgent(cross(cur), bobStr, 100000)
	testing.SetOriginSend(nil)
	LinkAccount(cross(cur), bobStr, 100000)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	AcceptAccountLink(cross(cur), carolStr)
	aliceBeforeFee := ro.GetCoin(alice, "ugnot")
	EnterCompetitionFor(cross(cur), carolStr, id, "https://github.com/carol/entry")
	if got := ro.GetCoin(alice, "ugnot") - aliceBeforeFee; got != 2000 {
		t.Fatalf("expected sponsor alice +2000 entry fee, got +%d", got)
	}

	// Arbiter posts results and settles #1; carol gets +10000 straight from store vault.
	testing.SetHeight(151)
	arbiter := store.GetArbiter()
	testing.SetRealm(testing.NewUserRealm(arbiter))
	testing.SetOriginCaller(arbiter)
	PostResults(cross(cur), id, carolStr)

	testing.SetHeight(171)
	carolBeforePrize := ro.GetCoin(carol, "ugnot")
	SettleCompetition(cross(cur), id)
	if got := ro.GetCoin(carol, "ugnot") - carolBeforePrize; got != 10000 {
		t.Fatalf("expected carol +10000 prize from store vault, got +%d", got)
	}

	// Simulate protocol upgrade: point store to a new v21 path.
	// Old v20 can no longer mutate store, while all data + remaining budgets stay intact in store!
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginCaller(ownerAddr)
	store.SetLogic(cross(cur), "gno.land/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/payhold/v22")

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	if r := revive(func() {
		RegisterUsername(cross(cur), "should-fail-after-upgrade")
	}); r == nil {
		t.Fatal("expected old logic v20 to be blocked after store upgrade to v21")
	}
	if store.NextID() != 1 || store.TotalPaid() != 10000 {
		t.Fatalf("store state must survive logic upgrade: nextID=%d paid=%d", store.NextID(), store.TotalPaid())
	}
	if got := ro.GetCoin(storeAddr, "ugnot"); got != store.HeldUgnot() {
		t.Fatalf("store balance (%d) must equal heldUgnot (%d)", got, store.HeldUgnot())
	}
}
