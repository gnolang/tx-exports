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
	tabwarden_v2 "gno.land/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v2"
)

var (
	owner  = testutils.TestAddress("patron")
	agent  = testutils.TestAddress("shopping-bot")
	grocer = testutils.TestAddress("grocer")
	thief  = testutils.TestAddress("thief")
)

func main(cur realm) {
	rAddr := chain.PackageAddress("gno.land/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v2")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := tabwarden_v2.OpenVault(cross(cur), "Household")
	testing.IssueCoins(rAddr, chain.Coins{{"ugnot", 50_000_000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 50_000_000}})
	tabwarden_v2.Deposit(cross(cur), id)
	testing.SetOriginSend(nil)
	tabwarden_v2.SetTab(cross(cur), id, agent, 10_000_000, 86400, 0)
	tabwarden_v2.AllowPayee(cross(cur), id, agent, grocer)

	testing.SetRealm(testing.NewUserRealm(agent))
	println("groceries:", tabwarden_v2.Spend(cross(cur), id, grocer, 3_500_000))
	println("drain:", tabwarden_v2.Spend(cross(cur), id, grocer, 46_500_000))
	println("thief:", tabwarden_v2.Spend(cross(cur), id, thief, 1_000_000))

	testing.SetRealm(testing.NewUserRealm(owner))
	tabwarden_v2.Freeze(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(agent))
	println("after freeze:", tabwarden_v2.Spend(cross(cur), id, grocer, 1))

	bk := banker.NewReadonlyBanker()
	println("grocer:", bk.GetCoins(grocer).String())
	println("thief:", bk.GetCoins(thief).String())
	println("realm:", bk.GetCoins(rAddr).String(), "accounted:", tabwarden_v2.TotalAccounted())
	println(tabwarden_v2.Render("vault/1"))
}

// Output:
// groceries: ok
// drain: over_period_cap
// thief: payee_not_allowed
// after freeze: frozen
// grocer: 3500000ugnot
// thief:
// realm: 46500000ugnot accounted: 46500000
// [All vaults](/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v2) · Vault #1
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
// | Vault | Owner | Balance | Delegates | Allowed | Denied | Status |
// |---|---|---:|---:|---:|---:|---|
// | #1 · Household | `g1wpshgun0de047h6lta047h6lta047h6l6azd6q` | **46.5 GNOT** (deposited 50 GNOT) | 1 | 1 | 3 | **FROZEN** |
//
// ## Allowances
//
// | Delegate | Cap per period | Used this period | Remaining | Resets in | Allowed payees | Lifetime spent | Denied | State |
// |---|---|---|---|---|---|---:|---:|---|
// | `g1wd5x7u…rcfp` | 10 GNOT / 1d 0h | 3.5 GNOT | **6.5 GNOT** | 1d 0h | `g1vaex7c…cjdq` | 3.5 GNOT | 3 | active |
//
// **Cap meters**
//
// - Delegate `g1wd5x7ursd9hxwttzda697h6lta047h6lxmrcfp`: ![35% of cap used](data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSIyNDAiIGhlaWdodD0iMjIiIHZpZXdCb3g9IjAgMCAyNDAgMjIiPjxyZWN0IHg9IjAiIHk9IjAiIHdpZHRoPSIyNDAiIGhlaWdodD0iMjIiIHJ4PSIwIiByeT0iMCIgZmlsbD0iI2U3ZTVkZiIgLz48cmVjdCB4PSIwIiB5PSIwIiB3aWR0aD0iODQiIGhlaWdodD0iMjIiIHJ4PSIwIiByeT0iMCIgZmlsbD0iIzJlOWQ1NyIgLz48dGV4dCB4PSI4IiB5PSIxNSIgZHg9IjAiIGR5PSIwIiByb3RhdGU9IiIgZmlsbD0iIzFiMWIxYiIgPjM1JSBvZiBjYXAgdXNlZDwvdGV4dD48L3N2Zz4=)
//
// ## Spend log
//
// 1 allowed · 3 denied in total
//
// | # | Block | Delegate | To | Amount | Result | Reason code |
// |---|---|---|---|---:|---|---|
// | 4 | 123 | `g1wd5x7u…rcfp` | `g1vaex7c…cjdq` | 0.000001 GNOT | ⛔ **DENIED** | `frozen` |
// | 3 | 123 | `g1wd5x7u…rcfp` | `g1w35xje…vppk` | 1 GNOT | ⛔ **DENIED** | `payee_not_allowed` |
// | 2 | 123 | `g1wd5x7u…rcfp` | `g1vaex7c…cjdq` | 46.5 GNOT | ⛔ **DENIED** | `over_period_cap` |
// | 1 | 123 | `g1wd5x7u…rcfp` | `g1vaex7c…cjdq` | 3.5 GNOT | ✅ allowed | `ok` |
//
// [Full log](:vault/1/log) · [All vaults](/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v2)
//
// ## Spend from this vault (delegates)
//
// <gno-form exec="Spend">
//   <gno-input name="vaultID" type="number" value="1" readonly="true" />
//   <gno-input name="to" type="text" placeholder="payee g1..." />
//   <gno-input name="amount" type="number" placeholder="ugnot" />
// </gno-form>
