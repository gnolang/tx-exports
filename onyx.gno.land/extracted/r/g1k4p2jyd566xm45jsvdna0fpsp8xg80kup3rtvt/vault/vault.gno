// Package vault holds the Treasury Steward funds (ugnot) and moves
// them only when the policy realm authorizes the spend.
//
// The agent (an off-chain bot with its own key) may call Execute, but
// every spend is gated by policy.AuthorizeSpend: pause switch,
// destination allowlist, per-period spend cap, and a timelock for
// large amounts. The vault itself never decides whether a spend is
// allowed — it only moves coins the policy approved and writes a
// receipt for every movement.
//
// The owner may withdraw directly (OwnerWithdraw); that is owner
// sovereignty over their own treasury, not agent power, and it is
// recorded in the receipt log like any other movement.
package vault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"

	policy "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/policy"
	receipt "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/receipt"
)

const (
	vaultPkgPath   = "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/vault"
	policyPkgPath  = "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/policy"
	receiptPkgPath = "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/receipt"
	denomUGNOT     = "ugnot"
	maxReasonLen   = 280
)

// Identity. Production values; tests override the vars (same package)
// to impersonate the owner / agent.
var ownerAddr address = "g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt"
var agentAddr address = "g1shremhu3jvezn7qcwyuymehzfytl070tdwn5gx"

// requireAgent aborts unless the caller is the steward agent via a
// direct user call.
func requireAgent(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("only a direct user call")
	}
	if prev.Address() != agentAddr {
		panic("only the steward agent")
	}
}

// requireOwner aborts unless the caller is the owner via a direct
// user call.
func requireOwner(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("only a direct user call")
	}
	if prev.Address() != ownerAddr {
		panic("only the owner")
	}
}

// send moves ugnot from this vault to dest. The whole transaction
// aborts (and the policy deduction rolls back with it) if the vault
// does not hold enough.
func send(cur realm, dest address, amount int64) {
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), dest, chain.NewCoins(chain.NewCoin(denomUGNOT, amount)))
}

// Deposit accepts ugnot sent with the call. Anyone may fund the
// treasury. The payment guard is IsUserCall: an ephemeral MsgRun
// realm could attach -send to a transaction but spend the envelope
// elsewhere, so OriginSend would describe a phantom payment.
func Deposit(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	sent := unsafe.OriginSend()
	if sent.AmountOf(denomUGNOT) <= 0 {
		panic("deposit must send ugnot")
	}
}

// Execute runs an agent action.
//
// Amounts at or below the policy threshold execute immediately and
// return (true, 0). Larger amounts are registered as timelocked
// proposals in the policy realm and return (false, proposalID);
// no funds move until ExecuteProposed runs after the delay.
func Execute(cur realm, amount int64, dest address, reason string) (bool, int) {
	requireAgent(cur)
	if amount <= 0 {
		panic("amount must be positive")
	}
	if len(reason) > maxReasonLen {
		panic("reason too long")
	}
	executed, id := policy.AuthorizeSpend(cross(cur), amount, dest, reason)
	if executed {
		send(cur, dest, amount)
		receipt.Record(cross(cur), "execute", amount, dest, reason)
		return true, 0
	}
	receipt.Record(cross(cur), "propose", amount, dest, reason)
	return false, id
}

// ExecuteProposed executes a matured, non-vetoed proposal.
func ExecuteProposed(cur realm, id int, reason string) {
	requireAgent(cur)
	if len(reason) > maxReasonLen {
		panic("reason too long")
	}
	amount, dest := policy.AuthorizeProposed(cross(cur), id)
	send(cur, dest, amount)
	receipt.Record(cross(cur), "execute-proposed", amount, dest, reason)
}

// OwnerWithdraw lets the owner move treasury funds directly, bypassing
// the agent policy. It is recorded in the receipt log like any other
// movement. Owner only.
func OwnerWithdraw(cur realm, amount int64, dest address, reason string) {
	requireOwner(cur)
	if amount <= 0 {
		panic("amount must be positive")
	}
	if len(reason) > maxReasonLen {
		panic("reason too long")
	}
	send(cur, dest, amount)
	receipt.Record(cross(cur), "owner-withdraw", amount, dest, reason)
}

// ---- read-only getters (no realm needed) ----

func Owner() address { return ownerAddr }
func Agent() address { return agentAddr }

// Balance returns the vault's ugnot balance.
func Balance() int64 {
	addr := chain.PackageAddress(vaultPkgPath)
	return banker.NewReadonlyBanker().GetCoin(addr, denomUGNOT)
}

// Render shows the vault balance and wiring. Policy status and the
// decision history live on the policy and receipt realm pages.
func Render(path string) string {
	out := "# Treasury Steward — Vault\n\n"
	out += "- Balance: " + strconv.FormatInt(Balance(), 10) + " " + denomUGNOT + "\n"
	out += "- Owner: " + string(ownerAddr) + "\n"
	out += "- Agent: " + string(agentAddr) + "\n"
	out += "- Policy realm: " + policyPkgPath + "\n"
	out += "- Receipt realm: " + receiptPkgPath + "\n"
	return out
}
