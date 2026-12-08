package splittab

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetTestState() {
	tabs = avl.Tree{}
	counter = 0
}

func setupTab(cur realm, t *testing.T, total int64) (int, address, address, address) {
	host := testutils.TestAddress("host1")
	alice := testutils.TestAddress("alice1")
	bob := testutils.TestAddress("bob1")
	testing.SetRealm(testing.NewUserRealm(host))
	id := CreateTab(cross(cur), "Dinner at the Tavern", host.String()+","+alice.String()+","+bob.String(), total, 7)
	return id, host, alice, bob
}

func TestCreateTab_SplitRounding(cur realm, t *testing.T) {
	defer resetTestState()
	id, host, alice, bob := setupTab(cur, t, 100)
	uassert.Equal(t, 1, id)
	tab := mustGet(id)
	uassert.Equal(t, "Dinner at the Tavern", tab.title)
	uassert.Equal(t, host, tab.host)
	uassert.Equal(t, int64(100), tab.total)
	uassert.Equal(t, int64(33), tab.share)
	uassert.Equal(t, int64(1), tab.remainder)
	uassert.Equal(t, int64(34), dueAmount(tab, host))
	uassert.Equal(t, int64(33), dueAmount(tab, alice))
	uassert.Equal(t, int64(33), dueAmount(tab, bob))
	uassert.Equal(t, "open", tab.status)
	uassert.Equal(t, int64(0), tab.collected)
}

func TestCreateTab_Validation(cur realm, t *testing.T) {
	defer resetTestState()
	host := testutils.TestAddress("host1")
	alice := testutils.TestAddress("alice1")
	testing.SetRealm(testing.NewUserRealm(host))
	uassert.AbortsWithMessage(t, cur, "title required", func() {
		CreateTab(cross(cur), "", host.String()+","+alice.String(), 100, 7)
	})
	uassert.AbortsWithMessage(t, cur, "host must be a participant", func() {
		CreateTab(cross(cur), "No host", alice.String(), 100, 7)
	})
	uassert.AbortsWithMessage(t, cur, "duplicate participant", func() {
		CreateTab(cross(cur), "Dup", host.String()+","+alice.String()+","+alice.String(), 100, 7)
	})
	uassert.AbortsWithMessage(t, cur, "total must be positive", func() {
		CreateTab(cross(cur), "Zero", host.String()+","+alice.String(), 0, 7)
	})
	uassert.AbortsWithMessage(t, cur, "invalid participant address", func() {
		CreateTab(cross(cur), "Bad addr", "not-an-address", 100, 7)
	})
	uassert.AbortsWithMessage(t, cur, "deadline must be 1-30 days", func() {
		CreateTab(cross(cur), "Long", host.String()+","+alice.String(), 100, 31)
	})
}

func TestPay_Claim_Full(cur realm, t *testing.T) {
	defer resetTestState()
	pkgAddr := chain.PackageAddress("gno.land/r/g10qs23k544wp0x65gmn6w6z8cxv8cy9a5frqvyr/splittab/v1")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	id, host, alice, bob := setupTab(cur, t, 100)
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 33}})
	Pay(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 33}})
	Pay(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 34}})
	Pay(cross(cur), id)

	tab := mustGet(id)
	uassert.Equal(t, int64(100), tab.collected)
	uassert.True(t, allPaid(tab), "expected all participants paid")

	testing.SetRealm(testing.NewUserRealm(host))
	Claim(cross(cur), id)
	uassert.Equal(t, "claimed", mustGet(id).status)
	uassert.Equal(t, int64(100), banker_.GetCoin(host, ugnot))

	uassert.AbortsWithMessage(t, cur, "tab is not open", func() {
		Claim(cross(cur), id)
	})
}

func TestPay_WrongAmount_Aborts(cur realm, t *testing.T) {
	defer resetTestState()
	id, _, alice, _ := setupTab(cur, t, 100)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 32}})
	uassert.AbortsWithMessage(t, cur, "must send exactly your share", func() {
		Pay(cross(cur), id)
	})
	uassert.Equal(t, int64(0), mustGet(id).collected)
}

func TestPay_DoublePay_Aborts(cur realm, t *testing.T) {
	defer resetTestState()
	id, _, alice, _ := setupTab(cur, t, 100)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 33}})
	Pay(cross(cur), id)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 33}})
	uassert.AbortsWithMessage(t, cur, "already paid", func() {
		Pay(cross(cur), id)
	})
}

func TestPay_NonParticipant_Aborts(cur realm, t *testing.T) {
	defer resetTestState()
	id, _, _, _ := setupTab(cur, t, 100)
	stranger := testutils.TestAddress("stranger1")
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 33}})
	uassert.AbortsWithMessage(t, cur, "caller is not a participant", func() {
		Pay(cross(cur), id)
	})
}

func TestClaim_BeforeAllPaid_Aborts(cur realm, t *testing.T) {
	defer resetTestState()
	id, host, alice, _ := setupTab(cur, t, 100)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 33}})
	Pay(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(host))
	uassert.AbortsWithMessage(t, cur, "not all paid and deadline not reached", func() {
		Claim(cross(cur), id)
	})
}

func TestCancel_Refunds(cur realm, t *testing.T) {
	defer resetTestState()
	pkgAddr := chain.PackageAddress("gno.land/r/g10qs23k544wp0x65gmn6w6z8cxv8cy9a5frqvyr/splittab/v1")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	id, host, alice, _ := setupTab(cur, t, 100)
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 33}})
	Pay(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 34}})
	Pay(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(host))
	Cancel(cross(cur), id)
	uassert.Equal(t, "cancelled", mustGet(id).status)
	uassert.Equal(t, int64(33), banker_.GetCoin(alice, ugnot))
	uassert.Equal(t, int64(34), banker_.GetCoin(host, ugnot))

	uassert.AbortsWithMessage(t, cur, "tab is not open", func() {
		Claim(cross(cur), id)
	})
	uassert.AbortsWithMessage(t, cur, "tab is not open", func() {
		Pay(cross(cur), id)
	})
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()
	id, _, _, _ := setupTab(cur, t, 100)
	_ = id
	list := Render("")
	uassert.True(t, len(list) > 0, "expected non-empty list render")
	detail := Render("1")
	uassert.True(t, len(detail) > 0, "expected non-empty detail render")
	uassert.Equal(t, "404", Render("999"))
}
