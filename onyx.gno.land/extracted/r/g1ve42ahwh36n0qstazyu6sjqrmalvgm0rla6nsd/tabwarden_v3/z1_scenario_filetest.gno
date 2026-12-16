// PKGPATH: gno.land/r/test/z1scenario

// The demo story end to end: fund, grant a tab, a small spend passes, a
// drain attempt and an off-list payee are denied and logged, then the owner
// freezes the vault. Prints results, the realm's bank balance and the page.
package z1scenario

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	tabwarden_v3 "gno.land/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v3"
)

var (
	owner  = testutils.TestAddress("patron")
	agent  = testutils.TestAddress("shopping-bot")
	grocer = testutils.TestAddress("grocer")
	thief  = testutils.TestAddress("thief")
)

func main(cur realm) {
	rAddr := chain.PackageAddress("gno.land/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v3")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := tabwarden_v3.OpenVault(cross(cur), "Household")
	testing.IssueCoins(rAddr, chain.Coins{{"ugnot", 50_000_000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 50_000_000}})
	tabwarden_v3.Deposit(cross(cur), id)
	testing.SetOriginSend(nil)
	tabwarden_v3.SetTab(cross(cur), id, agent, 10_000_000, 86400, 0)
	tabwarden_v3.AllowPayee(cross(cur), id, agent, grocer)

	testing.SetRealm(testing.NewUserRealm(agent))
	println("groceries:", tabwarden_v3.Spend(cross(cur), id, grocer, 3_500_000))
	println("drain:", tabwarden_v3.Spend(cross(cur), id, grocer, 46_500_000))
	println("thief:", tabwarden_v3.Spend(cross(cur), id, thief, 1_000_000))

	testing.SetRealm(testing.NewUserRealm(owner))
	tabwarden_v3.Freeze(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(agent))
	println("after freeze:", tabwarden_v3.Spend(cross(cur), id, grocer, 1))

	bk := banker.NewReadonlyBanker()
	println("grocer:", bk.GetCoins(grocer).String())
	println("thief:", bk.GetCoins(thief).String())
	println("realm:", bk.GetCoins(rAddr).String(), "accounted:", tabwarden_v3.TotalAccounted())
	println(tabwarden_v3.Render("vault/1"))
}

// Output:
// groceries: ok
// drain: over_period_cap
// thief: payee_not_allowed
// after freeze: frozen
// grocer: 3500000ugnot
// thief:
// realm: 46500000ugnot accounted: 46500000
// [All vaults](/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v3) · Vault #1
//
// # Vault #1: Household
//
// _Tabwarden · delegated spending with caps, allow-lists and a public denial log_
//
// > [!CAUTION]
// > **Frozen.** Every delegate spend is denied until the owner unfreezes.
//
// ## Status
//
// | Status | Balance | Deposited in total | Delegates | Attempts |
// |---|---:|---:|---:|---|
// | **FROZEN** | **46.5 GNOT** | 50 GNOT | 1 | 1 allowed · **3 denied** |
//
// Owner: `g1wpshgun0de047h6lta047h6lta047h6l6azd6q`
//
// ## Allowances
//
// ### Delegate `g1wd5x7ursd9hxwttzda697h6lta047h6lxmrcfp`
//
// ![35% of cap used](data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSIyNDAiIGhlaWdodD0iMjIiIHZpZXdCb3g9IjAgMCAyNDAgMjIiPjxyZWN0IHg9IjAiIHk9IjAiIHdpZHRoPSIyNDAiIGhlaWdodD0iMjIiIHJ4PSIwIiByeT0iMCIgZmlsbD0iI2U3ZTVkZiIgLz48cmVjdCB4PSIwIiB5PSIwIiB3aWR0aD0iODQiIGhlaWdodD0iMjIiIHJ4PSIwIiByeT0iMCIgZmlsbD0iIzJlOWQ1NyIgLz48dGV4dCB4PSI4IiB5PSIxNSIgZHg9IjAiIGR5PSIwIiByb3RhdGU9IiIgZmlsbD0iIzFiMWIxYiIgPjM1JSBvZiBjYXAgdXNlZDwvdGV4dD48L3N2Zz4=)
//
// | Cap per 1d 0h | Used | Remaining | Resets in | Lifetime spent | Denied | State |
// |---|---|---|---|---|---|---|
// | 10 GNOT | 3.5 GNOT | **6.5 GNOT** | 1d 0h | 3.5 GNOT | 3 | active |
//
// Allowed payees: `g1vaex7c…cjdq`
//
// ## Spend log
//
// 1 allowed · 3 denied in total
//
// | # | Block | Delegate | To | Amount | Result |
// |---|---|---|---|---:|---|
// | 4 | 123 | `g1wd5x7u…rcfp` | `g1vaex7c…cjdq` | 0.000001 GNOT | **DENIED · frozen** |
// | 3 | 123 | `g1wd5x7u…rcfp` | `g1w35xje…vppk` | 1 GNOT | **DENIED · payee_not_allowed** |
// | 2 | 123 | `g1wd5x7u…rcfp` | `g1vaex7c…cjdq` | 46.5 GNOT | **DENIED · over_period_cap** |
// | 1 | 123 | `g1wd5x7u…rcfp` | `g1vaex7c…cjdq` | 3.5 GNOT | allowed · `ok` |
//
// ---
//
// [All vaults](/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v3) · **Vault #1** · [Log](:vault/1/log)
//
// ## Owner actions
//
// Only the vault owner can use these. Amounts and caps are in ugnot (1 GNOT = 1,000,000 ugnot); periods and expiries are in seconds (expiry 0 = never).
//
// <gno-form exec="Deposit">
//   <gno-input name="vaultID" type="number" value="1" readonly="true" />
// </gno-form>
//
// <gno-form exec="SetTab">
//   <gno-input name="vaultID" type="number" value="1" readonly="true" />
//   <gno-input name="delegate" type="text" placeholder="delegate g1..." />
//   <gno-input name="periodCap" type="number" placeholder="cap per period (ugnot)" />
//   <gno-input name="periodSeconds" type="number" placeholder="period (seconds, e.g. 86400)" />
//   <gno-input name="expiresAt" type="number" placeholder="expiry (unix seconds, 0 = never)" />
// </gno-form>
//
// <gno-form exec="AllowPayee">
//   <gno-input name="vaultID" type="number" value="1" readonly="true" />
//   <gno-input name="delegate" type="text" placeholder="delegate g1..." />
//   <gno-input name="payee" type="text" placeholder="payee g1..." />
// </gno-form>
//
// <gno-form exec="Unfreeze">
//   <gno-input name="vaultID" type="number" value="1" readonly="true" />
// </gno-form>
//
// <gno-form exec="Withdraw">
//   <gno-input name="vaultID" type="number" value="1" readonly="true" />
//   <gno-input name="amount" type="number" placeholder="amount (ugnot)" />
// </gno-form>
//
// ## Spend (delegates)
//
// Amounts are in ugnot (1 GNOT = 1,000,000 ugnot).
//
// <gno-form exec="Spend">
//   <gno-input name="vaultID" type="number" value="1" readonly="true" />
//   <gno-input name="to" type="text" placeholder="payee g1..." />
//   <gno-input name="amount" type="number" placeholder="ugnot" />
// </gno-form>
