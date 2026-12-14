// SPDX-License-Identifier: GPL-3.0-or-later

package paykit

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"
	"gno.land/p/g1j0gmyw5lfum8766mugujdkkl49ctl8wlghsp3l/pact/policy"
)

func coins(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin("ugnot", n))
}

func fund(n int64) {
	testing.IssueCoins(chain.PackageAddress(pkgPath), coins(n))
}

func bal(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func asUser(user address, height, unix int64, sent chain.Coins) {
	ctx := testing.GetContext()
	ctx.CurrentRealm = testing.NewUserRealm(user)
	ctx.OriginCaller = user
	ctx.OriginSend = sent
	ctx.Height = height
	if unix > 0 {
		ctx.Time = time.Unix(unix, 0)
	}
	testing.SetContext(ctx)
}

func openReg(cur realm, t *testing.T, admin address, name string, custody bool, expiry int64) {
	t.Helper()
	asUser(admin, 100, 1_700_000_000, nil)
	urequire.NotPanics(t, cur, func() {
		CreateRegistry(cross(cur), name, custody, expiry)
	})
}

func TestPayHappyPathAndSnapshot(cur realm, t *testing.T) {
	admin := testutils.TestAddress("adm-happy")
	payer := testutils.TestAddress("pay-happy")
	recv := testutils.TestAddress("rcv-happy")
	openReg(cur, t, admin, "happy", false, 0)
	before := bal(recv)
	fund(1000)
	asUser(payer, 120, 1_700_000_000, coins(1000))
	urequire.NotPanics(t, cur, func() {
		PayRegistry(cross(cur), "happy", "nonce-001", 1000, "ugnot", recv)
	})
	urequire.Equal(t, before+1000, bal(recv))
	urequire.True(t, HasReceipt("happy", "nonce-001", 1000, "ugnot", recv), "has receipt")
	rc, ok := GetReceipt("happy", "nonce-001", 1000, "ugnot", recv)
	urequire.True(t, ok, "get receipt")
	urequire.Equal(t, payer, rc.Payer)
	urequire.Equal(t, recv, rc.Receiver)
	urequire.Equal(t, int64(1000), rc.Amount)
	urequire.Equal(t, "ugnot", rc.Denom)
	urequire.False(t, rc.Custody)
	rc.Amount = 1
	rc2, _ := GetReceipt("happy", "nonce-001", 1000, "ugnot", recv)
	urequire.Equal(t, int64(1000), rc2.Amount)
	reg, ok := GetRegistry("happy")
	urequire.True(t, ok)
	reg.Paused = true
	reg2, _ := GetRegistry("happy")
	urequire.False(t, reg2.Paused)

	home := Render("")
	urequire.True(t, strings.Contains(home, "happy"), "home")
	page := Render("registry/happy")
	urequire.True(t, strings.Contains(page, "PayRegistry"), "pay link")
	urequire.True(t, strings.Contains(page, "gnokey maketx call"), "gnokey")
	// Table cells escape '-' so the nonce is visible as nonce\-001.
	urequire.True(t, strings.Contains(page, "nonce\\-001"), "nonce on registry page")
	listed := Render("registry/happy/receipts?offset=0&limit=5")
	urequire.True(t, strings.Contains(listed, "nonce\\-001"), "nonce on list")
	urequire.True(t, strings.Contains(Render("nope"), "Unknown path"), "unknown")
}

func TestDuplicateAndExactAmount(cur realm, t *testing.T) {
	admin := testutils.TestAddress("adm-dup")
	payer := testutils.TestAddress("pay-dup")
	recv := testutils.TestAddress("rcv-dup")
	openReg(cur, t, admin, "dup", false, 0)

	fund(500)
	asUser(payer, 130, 1_700_000_000, coins(500))
	urequire.NotPanics(t, cur, func() {
		PayRegistry(cross(cur), "dup", "nonce-dup", 500, "ugnot", recv)
	})
	fund(500)
	asUser(payer, 131, 1_700_000_000, coins(500))
	urequire.AbortsContains(t, cur, "duplicate payment", func() {
		PayRegistry(cross(cur), "dup", "nonce-dup", 500, "ugnot", recv)
	})
	urequire.Equal(t, int64(500), bal(recv))

	asUser(payer, 132, 1_700_000_000, coins(499))
	urequire.AbortsContains(t, cur, "exact amount required", func() {
		PayRegistry(cross(cur), "dup", "nonce-mis", 500, "ugnot", recv)
	})
	mixed := chain.NewCoins(chain.NewCoin("ugnot", 500), chain.NewCoin("atom", 1))
	asUser(payer, 133, 1_700_000_000, mixed)
	urequire.AbortsContains(t, cur, "exact amount required", func() {
		PayRegistry(cross(cur), "dup", "nonce-mix", 500, "ugnot", recv)
	})
	asUser(payer, 134, 1_700_000_000, coins(500))
	urequire.AbortsContains(t, cur, "bad nonce", func() {
		PayRegistry(cross(cur), "dup", "bad", 500, "ugnot", recv)
	})
	urequire.False(t, HasReceipt("dup", "nonce-mis", 500, "ugnot", recv))
}

func TestRejectsNonUserCall(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1j0gmyw5lfum8766mugujdkkl49ctl8wlghsp3l/pact/zzcaller"))
	testing.SetOriginSend(coins(10))
	urequire.AbortsContains(t, cur, "user call required", func() {
		PayRegistry(cross(cur), "missing", "nonce-001", 10, "ugnot", testutils.TestAddress("rcv-user"))
	})
	urequire.AbortsContains(t, cur, "user call required", func() {
		PayEphemeral(cross(cur), "nonce-001", 10, "ugnot", testutils.TestAddress("rcv-user"))
	})
}

func TestPolicyRejections(cur realm, t *testing.T) {
	admin := testutils.TestAddress("adm-pol")
	alice := testutils.TestAddress("alice-pol")
	bob := testutils.TestAddress("bob-pol")
	recv := testutils.TestAddress("rcv-pol")
	openReg(cur, t, admin, "pol", false, 0)

	asUser(admin, 200, 1_700_000_000, nil)
	limit := policy.AmountSpec("ugnot", 1, 100).Canonical()
	urequire.NotPanics(t, cur, func() {
		SetPolicy(cross(cur), "pol", limit)
	})
	fund(150)
	asUser(alice, 201, 1_700_000_000, coins(150))
	urequire.AbortsContains(t, cur, "amount above max", func() {
		PayRegistry(cross(cur), "pol", "nonce-big", 150, "ugnot", recv)
	})
	fund(50)
	asUser(alice, 202, 1_700_000_000, coins(50))
	urequire.NotPanics(t, cur, func() {
		PayRegistry(cross(cur), "pol", "nonce-ok", 50, "ugnot", recv)
	})

	asUser(admin, 203, 1_700_000_000, nil)
	urequire.NotPanics(t, cur, func() {
		SetPaused(cross(cur), "pol", true)
	})
	fund(10)
	asUser(alice, 204, 1_700_000_000, coins(10))
	urequire.AbortsContains(t, cur, "registry paused", func() {
		PayRegistry(cross(cur), "pol", "nonce-pause", 10, "ugnot", recv)
	})
	asUser(admin, 205, 1_700_000_000, nil)
	urequire.NotPanics(t, cur, func() {
		SetPaused(cross(cur), "pol", false)
		ClearPolicy(cross(cur), "pol")
		SetPolicy(cross(cur), "pol", policy.AllowSpec(policy.PartyPayer, alice.String()).Canonical())
	})
	fund(10)
	asUser(bob, 206, 1_700_000_000, coins(10))
	urequire.AbortsContains(t, cur, "allowlist miss", func() {
		PayRegistry(cross(cur), "pol", "nonce-bob", 10, "ugnot", recv)
	})

	asUser(admin, 207, 1_700_000_000, nil)
	urequire.NotPanics(t, cur, func() {
		SetPolicy(cross(cur), "pol", policy.SpendSpec("cap", "ugnot", policy.PartyPayer, 100, 3600, 1).Canonical())
	})
	fund(60)
	asUser(alice, 208, 1_700_000_000, coins(60))
	urequire.NotPanics(t, cur, func() {
		PayRegistry(cross(cur), "pol", "nonce-cap1", 60, "ugnot", recv)
	})
	fund(60)
	asUser(alice, 209, 1_700_000_000, coins(60))
	urequire.AbortsContains(t, cur, "spending cap exceeded", func() {
		PayRegistry(cross(cur), "pol", "nonce-cap2", 60, "ugnot", recv)
	})

	asUser(admin, 210, 1_700_000_000, nil)
	urequire.NotPanics(t, cur, func() {
		SetPolicy(cross(cur), "pol", policy.WindowSpec(1, 10).Canonical())
	})
	fund(10)
	asUser(alice, 211, 1_700_000_000, coins(10))
	urequire.AbortsContains(t, cur, "outside time window", func() {
		PayRegistry(cross(cur), "pol", "nonce-time", 10, "ugnot", recv)
	})
}

func TestCustodyWithdrawAndPrune(cur realm, t *testing.T) {
	admin := testutils.TestAddress("adm-cus")
	payer := testutils.TestAddress("pay-cus")
	recv := testutils.TestAddress("rcv-cus")
	dest := testutils.TestAddress("dst-cus")
	openReg(cur, t, admin, "hold", true, 1)

	fund(800)
	asUser(payer, 300, 1_700_000_000, coins(800))
	urequire.NotPanics(t, cur, func() {
		PayRegistry(cross(cur), "hold", "nonce-hold", 800, "ugnot", recv)
	})
	urequire.Equal(t, int64(0), bal(recv))
	urequire.Equal(t, int64(800), CustodyOf("hold", "ugnot"))
	urequire.True(t, HasReceipt("hold", "nonce-hold", 800, "ugnot", recv))

	asUser(payer, 301, 1_700_000_000, nil)
	urequire.AbortsContains(t, cur, "admin only", func() {
		Withdraw(cross(cur), "hold", "ugnot", 800, dest)
	})
	asUser(admin, 301, 1_700_000_000, nil)
	urequire.AbortsContains(t, cur, "insufficient custody", func() {
		Withdraw(cross(cur), "hold", "ugnot", 801, dest)
	})
	before := bal(dest)
	urequire.NotPanics(t, cur, func() {
		Withdraw(cross(cur), "hold", "ugnot", 800, dest)
	})
	urequire.Equal(t, before+800, bal(dest))
	urequire.Equal(t, int64(0), CustodyOf("hold", "ugnot"))

	// A second registry with expiry, paid at height 400, expires at 401.
	openReg(cur, t, admin, "old", false, 1)
	fund(25)
	asUser(payer, 400, 1_700_000_000, coins(25))
	urequire.NotPanics(t, cur, func() {
		PayRegistry(cross(cur), "old", "nonce-old1", 25, "ugnot", recv)
	})
	urequire.True(t, HasReceipt("old", "nonce-old1", 25, "ugnot", recv))
	asUser(admin, 401, 1_700_000_000, nil)
	urequire.True(t, HasReceipt("old", "nonce-old1", 25, "ugnot", recv))
	urequire.Equal(t, 0, Prune(cross(cur), "old", 10))
	asUser(admin, 402, 1_700_000_000, nil)
	urequire.False(t, HasReceipt("old", "nonce-old1", 25, "ugnot", recv))
	n := 0
	urequire.NotPanics(t, cur, func() {
		n = Prune(cross(cur), "old", 10)
	})
	urequire.Equal(t, 1, n)
	_, ok := GetReceipt("old", "nonce-old1", 25, "ugnot", recv)
	urequire.False(t, ok)

	openReg(cur, t, admin, "fwd", false, 0)
	asUser(admin, 410, 1_700_000_000, nil)
	urequire.AbortsContains(t, cur, "not a custody registry", func() {
		Withdraw(cross(cur), "fwd", "ugnot", 1, dest)
	})
}

func TestEphemeralAndAdmin(cur realm, t *testing.T) {
	payer := testutils.TestAddress("pay-eph")
	recv := testutils.TestAddress("rcv-eph")
	before := bal(recv)
	fund(77)
	asUser(payer, 500, 1_700_000_000, coins(77))
	urequire.NotPanics(t, cur, func() {
		PayEphemeral(cross(cur), "nonce-eph", 77, "ugnot", recv)
	})
	urequire.Equal(t, before+77, bal(recv))
	urequire.False(t, HasReceipt("eph", "nonce-eph", 77, "ugnot", recv))

	admin := testutils.TestAddress("adm-eph")
	next := testutils.TestAddress("adm-next")
	openReg(cur, t, admin, "admins", false, 0)
	asUser(admin, 510, 1_700_000_000, nil)
	urequire.NotPanics(t, cur, func() {
		ProposeAdmin(cross(cur), "admins", next)
	})
	asUser(payer, 511, 1_700_000_000, nil)
	urequire.AbortsContains(t, cur, "admin only", func() {
		AcceptAdmin(cross(cur), "admins")
	})
	asUser(next, 512, 1_700_000_000, nil)
	urequire.NotPanics(t, cur, func() {
		AcceptAdmin(cross(cur), "admins")
	})
	reg, _ := GetRegistry("admins")
	urequire.Equal(t, next, reg.Admin)
	urequire.Equal(t, address(""), reg.PendingAdmin)
	asUser(admin, 513, 1_700_000_000, nil)
	urequire.AbortsContains(t, cur, "admin only", func() {
		SetPaused(cross(cur), "admins", true)
	})
	page := Render("registry/admins")
	urequire.True(t, strings.Contains(page, "admins"))
	urequire.True(t, strings.Contains(page, "No policy"))
}
