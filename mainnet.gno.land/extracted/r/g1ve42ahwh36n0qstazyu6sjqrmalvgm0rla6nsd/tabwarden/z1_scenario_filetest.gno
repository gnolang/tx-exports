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
	"gno.land/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden"
)

var (
	owner  = testutils.TestAddress("patron")
	agent  = testutils.TestAddress("shopping-bot")
	grocer = testutils.TestAddress("grocer")
	thief  = testutils.TestAddress("thief")
)

func main(cur realm) {
	rAddr := chain.PackageAddress("gno.land/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := tabwarden.OpenVault(cross(cur), "Household")
	testing.IssueCoins(rAddr, chain.Coins{{"ugnot", 50_000_000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 50_000_000}})
	tabwarden.Deposit(cross(cur), id)
	testing.SetOriginSend(nil)
	tabwarden.SetTab(cross(cur), id, agent, 10_000_000, 86400, 0)
	tabwarden.AllowPayee(cross(cur), id, agent, grocer)

	testing.SetRealm(testing.NewUserRealm(agent))
	println("groceries:", tabwarden.Spend(cross(cur), id, grocer, 3_500_000))
	println("drain:", tabwarden.Spend(cross(cur), id, grocer, 46_500_000))
	println("thief:", tabwarden.Spend(cross(cur), id, thief, 1_000_000))

	testing.SetRealm(testing.NewUserRealm(owner))
	tabwarden.Freeze(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(agent))
	println("after freeze:", tabwarden.Spend(cross(cur), id, grocer, 1))

	bk := banker.NewReadonlyBanker()
	println("grocer:", bk.GetCoins(grocer).String())
	println("thief:", bk.GetCoins(thief).String())
	println("realm:", bk.GetCoins(rAddr).String(), "accounted:", tabwarden.TotalAccounted())
	println(tabwarden.Render("vault/1"))
}

// Output:
// groceries: ok
// drain: over_period_cap
// thief: payee_not_allowed
// after freeze: frozen
// grocer: 3500000ugnot
// thief:
// realm: 46500000ugnot accounted: 46500000
// # Vault #1: Household
//
// > [!CAUTION]
// > **Frozen.** Every delegate spend is denied until the owner unfreezes.
//
// - Owner: `g1wpshgun0de047h6lta047h6lta047h6l6azd6q`
// - Balance: **46.5 GNOT** (deposited 50 GNOT in total)
// - Attempts: 1 allowed, **3 denied**
//
// ## Tabs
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
// ## Recent attempts
//
// | # | Block | Delegate | To | Amount | Result |
// |---|---|---|---|---|---|
// | 4 | 123 | `g1wd5x7u…rcfp` | `g1vaex7c…cjdq` | 0.000001 GNOT | **DENIED: frozen** |
// | 3 | 123 | `g1wd5x7u…rcfp` | `g1w35xje…vppk` | 1 GNOT | **DENIED: payee_not_allowed** |
// | 2 | 123 | `g1wd5x7u…rcfp` | `g1vaex7c…cjdq` | 46.5 GNOT | **DENIED: over_period_cap** |
// | 1 | 123 | `g1wd5x7u…rcfp` | `g1vaex7c…cjdq` | 3.5 GNOT | allowed |
//
// [Full log](:vault/1/log) · [All vaults](/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden)
//
// ## Spend from this vault (delegates)
//
// <gno-form exec="Spend">
//   <gno-input name="vaultID" type="number" value="1" readonly="true" />
//   <gno-input name="to" type="text" placeholder="payee g1..." />
//   <gno-input name="amount" type="number" placeholder="ugnot" />
// </gno-form>
