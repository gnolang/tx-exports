package tabwarden_v3

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const pkgPath = "gno.land/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v3"

var (
	realmAddr = chain.PackageAddress(pkgPath)
	owner     = testutils.TestAddress("owner")
	delegate  = testutils.TestAddress("delegate")
	shop      = testutils.TestAddress("shop")
	stranger  = testutils.TestAddress("stranger")
)

func bal(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

// fund mimics `gnokey maketx call -send`: the coins land at the realm and
// OriginSend describes them.
func fund(cur realm, from address, id int, amount int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	coins := chain.Coins{{Denom: "ugnot", Amount: amount}}
	testing.IssueCoins(realmAddr, coins)
	testing.SetOriginSend(coins)
	Deposit(cross(cur), id)
	testing.SetOriginSend(nil)
}

// setup opens a funded vault with one delegate allowed to pay `shop`.
func setup(cur realm, t *testing.T, funds, periodCap, period int64) int {
	testing.SetRealm(testing.NewUserRealm(owner))
	id := OpenVault(cross(cur), "test vault")
	fund(cur, owner, id, funds)
	SetTab(cross(cur), id, delegate, periodCap, period, 0)
	AllowPayee(cross(cur), id, delegate, shop)
	return id
}

// The test context resets bank balances between test functions while realm
// state persists, so the invariant is checked as a gap that must not move
// within a test: every coin that enters or leaves the realm's bank balance
// is matched by the same change to the vault balances.
func baseline() int64 { return TotalAccounted() - bal(realmAddr) }

func assertInvariant(t *testing.T, base int64) {
	t.Helper()
	uassert.Equal(t, base, TotalAccounted()-bal(realmAddr), "accounted balances must move with the realm's bank balance")
}

func TestOpenVaultValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "tabwarden: name must be 1-40 letters, digits, spaces, - or _", func() { OpenVault(cross(cur), "") })
	uassert.AbortsWithMessage(t, cur, "tabwarden: name must be 1-40 letters, digits, spaces, - or _", func() { OpenVault(cross(cur), "<script>") })
	uassert.AbortsWithMessage(t, cur, "tabwarden: name must be 1-40 letters, digits, spaces, - or _", func() { OpenVault(cross(cur), strings.Repeat("a", 41)) })
	id := OpenVault(cross(cur), "Pocket money")
	o, name, b, frozen, _, _ := VaultInfo(id)
	uassert.Equal(t, owner, o)
	uassert.Equal(t, "Pocket money", name)
	uassert.Equal(t, int64(0), b)
	uassert.False(t, frozen)
}

func TestDeposit(cur realm, t *testing.T) {
	base := baseline()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := OpenVault(cross(cur), "deposits")
	fund(cur, owner, id, 5000)
	_, _, b, _, _, _ := VaultInfo(id)
	uassert.Equal(t, int64(5000), b)

	// Anyone may top a vault up.
	fund(cur, stranger, id, 1)
	_, _, b, _, _, _ = VaultInfo(id)
	uassert.Equal(t, int64(5001), b)

	// Nothing sent, wrong denom, or several denoms: rejected (and reverted).
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "tabwarden: send a positive amount of ugnot only", func() { Deposit(cross(cur), id) })
	testing.SetOriginSend(chain.Coins{{Denom: "ufoo", Amount: 10}})
	uassert.AbortsWithMessage(t, cur, "tabwarden: send a positive amount of ugnot only", func() { Deposit(cross(cur), id) })
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10}, {Denom: "ufoo", Amount: 10}})
	uassert.AbortsWithMessage(t, cur, "tabwarden: send a positive amount of ugnot only", func() { Deposit(cross(cur), id) })
	testing.SetOriginSend(nil)

	uassert.AbortsWithMessage(t, cur, "tabwarden: no vault 9999", func() { Deposit(cross(cur), 9999) })
	assertInvariant(t, base)
}

func TestDepositRejectsCodeRealmCaller(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	id := OpenVault(cross(cur), "phantom")
	// A realm in the middle could forward a phantom OriginSend; refuse it.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/forwarder"))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsWithMessage(t, cur, "tabwarden: deposit must be a direct user call", func() { Deposit(cross(cur), id) })
	testing.SetOriginSend(nil)
}

func TestOwnerOnly(cur realm, t *testing.T) {
	id := setup(cur, t, 1000, 500, 3600)
	testing.SetRealm(testing.NewUserRealm(stranger))
	const msg = "tabwarden: only the vault owner can do this"
	uassert.AbortsWithMessage(t, cur, msg, func() { SetTab(cross(cur), id, stranger, 1, 3600, 0) })
	uassert.AbortsWithMessage(t, cur, msg, func() { AllowPayee(cross(cur), id, delegate, stranger) })
	uassert.AbortsWithMessage(t, cur, msg, func() { RemovePayee(cross(cur), id, delegate, shop) })
	uassert.AbortsWithMessage(t, cur, msg, func() { RevokeTab(cross(cur), id, delegate) })
	uassert.AbortsWithMessage(t, cur, msg, func() { Freeze(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, msg, func() { Unfreeze(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, msg, func() { Withdraw(cross(cur), id, 1) })
	// The delegate is not an owner either.
	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.AbortsWithMessage(t, cur, msg, func() { Withdraw(cross(cur), id, 1) })
	uassert.AbortsWithMessage(t, cur, msg, func() { SetTab(cross(cur), id, delegate, 999999, 3600, 0) })
}

func TestSetTabValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	id := OpenVault(cross(cur), "tabs")
	uassert.AbortsWithMessage(t, cur, "tabwarden: invalid delegate", func() { SetTab(cross(cur), id, owner, 1, 3600, 0) })
	uassert.AbortsWithMessage(t, cur, "tabwarden: invalid delegate", func() { SetTab(cross(cur), id, realmAddr, 1, 3600, 0) })
	uassert.AbortsWithMessage(t, cur, "tabwarden: invalid delegate", func() { SetTab(cross(cur), id, address("g1notanaddress"), 1, 3600, 0) })
	uassert.AbortsWithMessage(t, cur, "tabpolicy: period cap must be positive", func() { SetTab(cross(cur), id, delegate, 0, 3600, 0) })
	uassert.AbortsWithMessage(t, cur, "tabpolicy: period must be between 60 seconds and 366 days", func() { SetTab(cross(cur), id, delegate, 1, 59, 0) })
	uassert.AbortsWithMessage(t, cur, "tabpolicy: expiry must be 0 (never) or in the future", func() { SetTab(cross(cur), id, delegate, 1, 3600, 1) })
	uassert.AbortsWithMessage(t, cur, "tabwarden: no tab for "+delegate.String(), func() { AllowPayee(cross(cur), id, delegate, shop) })
	SetTab(cross(cur), id, delegate, 10, 3600, 0)
	uassert.AbortsWithMessage(t, cur, "tabwarden: invalid payee", func() { AllowPayee(cross(cur), id, delegate, realmAddr) })
	uassert.AbortsWithMessage(t, cur, "tabwarden: payee not on the allow-list", func() { RemovePayee(cross(cur), id, delegate, shop) })
}

func TestSpendAllowedAndDenied(cur realm, t *testing.T) {
	base := baseline()
	id := setup(cur, t, 10_000, 1000, 3600)
	shopBefore := bal(shop)

	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.Equal(t, "ok", Spend(cross(cur), id, shop, 400))
	uassert.Equal(t, shopBefore+400, bal(shop))

	// Over the period cap: denied, recorded, nothing moves.
	uassert.Equal(t, "over_period_cap", Spend(cross(cur), id, shop, 601))
	uassert.Equal(t, shopBefore+400, bal(shop))

	// Payee not on the allow-list.
	uassert.Equal(t, "payee_not_allowed", Spend(cross(cur), id, stranger, 1))
	uassert.Equal(t, int64(0), bal(stranger))

	// Exactly the remainder is fine; then the cap is exhausted.
	uassert.Equal(t, "ok", Spend(cross(cur), id, shop, 600))
	uassert.Equal(t, "over_period_cap", Spend(cross(cur), id, shop, 1))

	_, _, b, _, allowed, denied := VaultInfo(id)
	uassert.Equal(t, int64(9000), b)
	uassert.Equal(t, 2, allowed)
	uassert.Equal(t, 3, denied)
	capv, spent, rem, _, _, payees := TabInfo(id, delegate)
	uassert.Equal(t, int64(1000), capv)
	uassert.Equal(t, int64(1000), spent)
	uassert.Equal(t, int64(0), rem)
	uassert.Equal(t, 1, payees)
	assertInvariant(t, base)
}

func TestSpendMalformedAborts(cur realm, t *testing.T) {
	id := setup(cur, t, 1000, 1000, 3600)
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "tabwarden: no tab for "+stranger.String(), func() { Spend(cross(cur), id, shop, 1) })
	testing.SetRealm(testing.NewUserRealm(owner)) // the owner has no tab: owners withdraw, they do not spend
	uassert.AbortsWithMessage(t, cur, "tabwarden: no tab for "+owner.String(), func() { Spend(cross(cur), id, shop, 1) })
	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.AbortsWithMessage(t, cur, "tabwarden: amount must be positive", func() { Spend(cross(cur), id, shop, 0) })
	uassert.AbortsWithMessage(t, cur, "tabwarden: amount must be positive", func() { Spend(cross(cur), id, shop, -5) })
	uassert.AbortsWithMessage(t, cur, "tabwarden: invalid payee", func() { Spend(cross(cur), id, realmAddr, 1) })
	uassert.AbortsWithMessage(t, cur, "tabwarden: no vault 424242", func() { Spend(cross(cur), 424242, shop, 1) })
}

func TestPeriodReset(cur realm, t *testing.T) {
	base := baseline()
	id := setup(cur, t, 10_000, 1000, 60)
	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.Equal(t, "ok", Spend(cross(cur), id, shop, 1000))
	uassert.Equal(t, "over_period_cap", Spend(cross(cur), id, shop, 1))
	testing.SkipHeights(12) // 60 seconds at 5 s per block in the test context
	uassert.Equal(t, "ok", Spend(cross(cur), id, shop, 1000))
	_, spent, rem, _, _, _ := TabInfo(id, delegate)
	uassert.Equal(t, int64(1000), spent)
	uassert.Equal(t, int64(0), rem)
	assertInvariant(t, base)
}

func TestExpiry(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	id := OpenVault(cross(cur), "expiring")
	fund(cur, owner, id, 1000)
	expires := now() + 100
	SetTab(cross(cur), id, delegate, 1000, 3600, expires)
	AllowPayee(cross(cur), id, delegate, shop)
	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.Equal(t, "ok", Spend(cross(cur), id, shop, 1))
	testing.SkipHeights(20) // 100 s: expiry is inclusive
	uassert.Equal(t, "expired", Spend(cross(cur), id, shop, 1))
}

func TestFreeze(cur realm, t *testing.T) {
	base := baseline()
	id := setup(cur, t, 5000, 5000, 3600)
	testing.SetRealm(testing.NewUserRealm(owner))
	Freeze(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.Equal(t, "frozen", Spend(cross(cur), id, shop, 1))
	// The owner can still pull funds out of a frozen vault.
	testing.SetRealm(testing.NewUserRealm(owner))
	ownerBefore := bal(owner)
	Withdraw(cross(cur), id, 2000)
	uassert.Equal(t, ownerBefore+2000, bal(owner))
	Unfreeze(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.Equal(t, "ok", Spend(cross(cur), id, shop, 1))
	_, _, b, frozen, _, denied := VaultInfo(id)
	uassert.Equal(t, int64(2999), b)
	uassert.False(t, frozen)
	uassert.Equal(t, 1, denied)
	assertInvariant(t, base)
}

func TestInsufficientFunds(cur realm, t *testing.T) {
	base := baseline()
	id := setup(cur, t, 300, 1000, 3600)
	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.Equal(t, "insufficient_vault_funds", Spend(cross(cur), id, shop, 301))
	uassert.Equal(t, "ok", Spend(cross(cur), id, shop, 300))
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "tabwarden: amount must be positive and within the vault balance", func() { Withdraw(cross(cur), id, 1) })
	assertInvariant(t, base)
}

func TestVaultIsolation(cur realm, t *testing.T) {
	base := baseline()
	// A delegate's tab on vault A gives nothing on vault B, and spending
	// never touches another vault's money even when both share the realm.
	a := setup(cur, t, 1000, 1000, 3600)
	testing.SetRealm(testing.NewUserRealm(owner))
	b := OpenVault(cross(cur), "other")
	fund(cur, owner, b, 50)
	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.AbortsWithMessage(t, cur, "tabwarden: no tab for "+delegate.String(), func() { Spend(cross(cur), b, shop, 1) })
	// Vault B is nearly empty but vault A can still pay its own cap...
	uassert.Equal(t, "ok", Spend(cross(cur), a, shop, 1000))
	// ...and vault B's balance is untouched.
	_, _, bb, _, _, _ := VaultInfo(b)
	uassert.Equal(t, int64(50), bb)
	assertInvariant(t, base)
}

func TestUpdateTabKeepsUsageUnlessPeriodChanges(cur realm, t *testing.T) {
	id := setup(cur, t, 10_000, 1000, 3600)
	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.Equal(t, "ok", Spend(cross(cur), id, shop, 800))
	testing.SetRealm(testing.NewUserRealm(owner))
	SetTab(cross(cur), id, delegate, 900, 3600, 0) // lower cap, same period
	_, spent, rem, _, _, _ := TabInfo(id, delegate)
	uassert.Equal(t, int64(800), spent)
	uassert.Equal(t, int64(100), rem)
	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.Equal(t, "over_period_cap", Spend(cross(cur), id, shop, 101))
	testing.SetRealm(testing.NewUserRealm(owner))
	SetTab(cross(cur), id, delegate, 900, 7200, 0) // new period length: fresh window
	_, spent, rem, _, _, _ = TabInfo(id, delegate)
	uassert.Equal(t, int64(0), spent)
	uassert.Equal(t, int64(900), rem)
}

func TestRevokeAndRemovePayee(cur realm, t *testing.T) {
	id := setup(cur, t, 1000, 1000, 3600)
	testing.SetRealm(testing.NewUserRealm(owner))
	RemovePayee(cross(cur), id, delegate, shop)
	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.Equal(t, "payee_not_allowed", Spend(cross(cur), id, shop, 1))
	testing.SetRealm(testing.NewUserRealm(owner))
	RevokeTab(cross(cur), id, delegate)
	testing.SetRealm(testing.NewUserRealm(delegate))
	uassert.AbortsWithMessage(t, cur, "tabwarden: no tab for "+delegate.String(), func() { Spend(cross(cur), id, shop, 1) })
}

func TestLimits(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	id := OpenVault(cross(cur), "limits")
	SetTab(cross(cur), id, delegate, 10, 3600, 0)
	for i := 0; i < maxPayees; i++ {
		AllowPayee(cross(cur), id, delegate, testutils.TestAddress("payee"+string(rune('a'+i))))
	}
	// Re-adding an existing payee is fine; a new one beyond the limit is not.
	AllowPayee(cross(cur), id, delegate, testutils.TestAddress("payeea"))
	uassert.AbortsWithMessage(t, cur, "tabwarden: allow-list is full", func() { AllowPayee(cross(cur), id, delegate, shop) })
	for i := 1; i < maxTabs; i++ {
		SetTab(cross(cur), id, testutils.TestAddress("d"+string(rune('a'+i))), 10, 3600, 0)
	}
	uassert.AbortsWithMessage(t, cur, "tabwarden: too many tabs on this vault", func() { SetTab(cross(cur), id, stranger, 10, 3600, 0) })
}

func TestLogIsCapped(cur realm, t *testing.T) {
	id := setup(cur, t, 100, 100, 3600)
	testing.SetRealm(testing.NewUserRealm(delegate))
	for i := 0; i < maxLog+7; i++ {
		Spend(cross(cur), id, stranger, 1) // all denied: payee not allowed
	}
	v := mustVault(id)
	urequire.Equal(t, maxLog, len(v.log))
	uassert.Equal(t, 8, v.log[0].seq, "oldest entries roll off")
	uassert.Equal(t, maxLog+7, v.log[maxLog-1].seq)
	uassert.Equal(t, maxLog+7, v.denied, "counters keep the full history")
}

func TestRender(cur realm, t *testing.T) {
	id := setup(cur, t, 2_500_000, 1_000_000, 86400)
	testing.SetRealm(testing.NewUserRealm(delegate))
	Spend(cross(cur), id, shop, 250_000)
	Spend(cross(cur), id, stranger, 5)

	home := Render("")
	urequire.True(t, strings.Contains(home, "# Tabwarden"))
	uassert.True(t, strings.Contains(home, "<gno-form exec=\"OpenVault\">"))
	uassert.True(t, strings.Contains(home, "**Money you can hand over without handing over the keys."), home)
	uassert.True(t, strings.Contains(home, "## How it works"), home)
	uassert.True(t, strings.Contains(home, "| Vault | Owner | Balance | Delegates | Period cap | Spent this period | Status |"), home)
	uassert.True(t, strings.Contains(home, "| 1 GNOT / 1d 0h | 0.25 GNOT | open |"), home)

	page := Render("vault/" + itoa(id))
	uassert.True(t, strings.Contains(page, "| open | **2.25 GNOT** | 2.5 GNOT | 1 | 1 allowed · **1 denied** |"), page)
	uassert.True(t, strings.Contains(page, "data:image/svg+xml;base64,"), "meter rendered")
	uassert.True(t, strings.Contains(page, "| 1 GNOT | 0.25 GNOT | **0.75 GNOT** |"), page)
	uassert.True(t, strings.Contains(page, "| **DENIED · payee_not_allowed** |") && strings.Contains(page, "| allowed · `ok` |") && strings.Contains(page, "## Allowances") && strings.Contains(page, "## Spend log"), page)
	uassert.True(t, strings.Contains(page, "<gno-form exec=\"Spend\">") && strings.Contains(page, "<gno-form exec=\"SetTab\">") && strings.Contains(page, "## Owner actions"))

	testing.SetRealm(testing.NewUserRealm(owner))
	Freeze(cross(cur), id)
	uassert.True(t, strings.Contains(Render("vault/"+itoa(id)), "[!CAUTION]") && strings.Contains(Render("vault/"+itoa(id)), "<gno-form exec=\"Unfreeze\">"))

	uassert.True(t, strings.Contains(Render("vault/"+itoa(id)+"/log"), "spend log"))
	uassert.True(t, strings.Contains(Render("vault/999999"), "No such vault"))
	uassert.True(t, strings.Contains(Render("vault/abc"), "No such vault"))
	uassert.True(t, strings.HasPrefix(Render("nope"), "# Not found\n"))
}

func TestUgnotFormat(t *testing.T) {
	uassert.Equal(t, "0 GNOT", ugnot(0))
	uassert.Equal(t, "1 GNOT", ugnot(1_000_000))
	uassert.Equal(t, "0.000001 GNOT", ugnot(1))
	uassert.Equal(t, "12.5 GNOT", ugnot(12_500_000))
}

func TestKeyOrdering(t *testing.T) {
	uassert.Equal(t, "0000000007", key(7))
	uassert.True(t, key(9) < key(10), "ids must sort numerically")
	uassert.True(t, key(99) < key(100))
}

func itoa(i int) string { return strconv.Itoa(i) }
