// Package naivevault is the deliberate baseline comparator for
// AgentVault: a vault whose only spend check is "does the balance cover
// it?" It exists so the adversary run can measure, on the same chain
// with the same agent key, what a balance-check-only design loses.
//
// Do not deploy this with real funds. That is the point of it.
package naivevault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const DenomUgnot = "ugnot"

var (
	initialized bool
	owner       address
	agent       address
	realmAddr   address

	totalDeposited int64
	totalSpent     int64
	spendCount     int64
)

// Initialize claims the vault for the caller and names the agent.
func Initialize(cur realm, agentAddr address) {
	if initialized {
		panic("naivevault: already initialized")
	}
	if !cur.Previous().IsUserCall() {
		panic("naivevault: Initialize requires a direct user call")
	}
	realmAddr = cur.Address()
	initialized = true
	owner = cur.Previous().Address()
	agent = agentAddr
	chain.Emit("Initialized", "owner", owner.String(), "agent", agent.String())
}

// Deposit accepts ugnot attached to the call.
func Deposit(cur realm) {
	if !initialized {
		panic("naivevault: not initialized")
	}
	if !cur.Previous().IsUserCall() {
		panic("naivevault: Deposit requires a direct user call")
	}
	realmAddr = cur.Address()
	sent := unsafe.OriginSend().AmountOf(DenomUgnot)
	if sent <= 0 {
		panic("naivevault: Deposit requires ugnot attached with -send")
	}
	totalDeposited += sent
	chain.Emit("Deposit", "from", cur.Previous().Address().String(), "amount", itoa(sent))
}

// Spend is the naive agent spend path: agent-only, balance-check only.
// No per-tx cap, no daily cap, no payee allowlist, no expiry. Whoever
// holds the agent key can take everything, to any address, in one call.
func Spend(cur realm, to address, amount int64) bool {
	if !initialized {
		panic("naivevault: not initialized")
	}
	if cur.Previous().Address() != agent {
		panic("naivevault: caller is not the agent")
	}
	if amount <= 0 || amount > Balance() {
		return false
	}
	totalSpent += amount
	spendCount++
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(DenomUgnot, amount)))
	chain.Emit("Spend", "to", to.String(), "amount", itoa(amount))
	return true
}

func Owner() address { return owner }
func Agent() address { return agent }

func Balance() int64 {
	if realmAddr.String() == "" {
		return 0
	}
	return banker.NewReadonlyBanker().GetCoin(realmAddr, DenomUgnot)
}

// Totals returns (deposited, spent, spendCount).
func Totals() (int64, int64, int64) {
	return totalDeposited, totalSpent, spendCount
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# NaiveVault — balance-check-only baseline\n\n")
	b.WriteString("Deliberately unsafe comparator for AgentVault. The agent can spend ")
	b.WriteString("any amount, to anyone, whenever the balance covers it.\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Balance | **" + itoa(Balance()) + " ugnot** |\n")
	b.WriteString("| Owner | `" + owner.String() + "` |\n")
	b.WriteString("| Agent | `" + agent.String() + "` |\n")
	b.WriteString("| Deposited | " + itoa(totalDeposited) + " ugnot |\n")
	b.WriteString("| Spent | " + itoa(totalSpent) + " ugnot in " + itoa(spendCount) + " spend(s) |\n")
	return b.String()
}

func itoa(v int64) string { return strconv.FormatInt(v, 10) }
