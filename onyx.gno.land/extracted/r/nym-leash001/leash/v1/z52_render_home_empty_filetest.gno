// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	leash "gno.land/r/nym-leash001/leash/v1"
)

func main() {
	println(leash.Render(""))
}

// Output:
// # Leash
//
// A vault for AI agent spending. An owner deposits GNOT or a listed token and gives each agent an allowance: a limit per period, with an optional per-transfer cap, expiry and recipient list. An agent can only pay out through `Spend`, which refuses anything over its allowance.
//
// - Owners: 0
// - Agents: 0
//
// ## Deposits
//
// | Token | Amount | Base units |
// |---|---|---|
// | GNOT | 0 | 0 |
// | lshUSD | 0 | 0 |
//
// ## Pages
//
// - `:owner/<address>`: an owner's balances and agents
// - `:agent/<address>`: an agent's allowances and what is left this window
//
