package agentvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// AgentVault: an on-chain spending guard for AI agents.
// One owner, one agent, O(1) continuous token bucket, native ugnot only.

var (
	owner      address
	agent      address
	maxPerTx   int64
	capacity   int64
	available  int64
	lastUpdate int64
	paused     bool
)

// The deployer EOA becomes the vault owner.
func init() {
	owner = unsafe.OriginCaller()
}

// Configure binds the agent and sets risk limits. Owner only.
// Attach ugnot to this call (or call Deposit) to fund the vault.
func Configure(cur realm, agentAddr address, perTxLimit, dailyCap int64) {
	assertOwner(cur)
	if perTxLimit <= 0 || perTxLimit > dailyCap {
		panic("invalid limits")
	}
	agent = agentAddr
	maxPerTx = perTxLimit
	capacity = dailyCap
	available = dailyCap
	lastUpdate = time.Now().Unix()
	paused = false
	chain.Emit("Configured", "agent", agent.String(), "dailyCap", strconv.FormatInt(dailyCap, 10))
}

// SetPaused freezes or resumes the agent's spending permission. Owner only.
func SetPaused(cur realm, state bool) {
	assertOwner(cur)
	paused = state
	chain.Emit("Paused", "state", strconv.FormatBool(state))
}

// Spend is called by the authorized agent to pay out native ugnot within limits.
func Spend(cur realm, to address, amount int64, memo string) {
	if agent == "" || cur.Previous().Address() != agent {
		panic("unauthorized agent")
	}
	if paused || amount <= 0 || amount > maxPerTx {
		panic("capguard: paused or exceeds maxPerTx")
	}

	// O(1) continuous token bucket: refill linearly by the second.
	now := time.Now().Unix()
	if elapsed := now - lastUpdate; elapsed > 0 {
		if refill := (elapsed * capacity) / 86400; refill > 0 {
			available += refill
			if available > capacity {
				available = capacity
			}
			lastUpdate = now
		}
	}

	if amount > available {
		panic("capguard: rate limit exceeded")
	}
	available -= amount

	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})

	chain.Emit("AgentSpend", "to", to.String(), "amount", strconv.FormatInt(amount, 10), "memo", memo)
}

// Deposit credits ugnot attached to the transaction to the vault.
func Deposit(cur realm) {
	runtime.AssertOriginCall()
	sent := unsafe.OriginSend()
	if sent.AmountOf("ugnot") == 0 {
		panic("deposit: no ugnot attached")
	}
	chain.Emit("Deposit", "amount", strconv.FormatInt(sent.AmountOf("ugnot"), 10))
}

// Withdraw lets the owner pull funds out at any time.
func Withdraw(cur realm, amount int64) {
	assertOwner(cur)
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), owner, chain.Coins{{Denom: "ugnot", Amount: amount}})
	chain.Emit("Withdraw", "amount", strconv.FormatInt(amount, 10))
}

// Render is the on-chain dashboard, readable directly on gnoweb.
func Render(cur realm, path string) string {
	vaultAddr := cur.Address()
	bal := banker.NewReadonlyBanker().GetCoins(vaultAddr).AmountOf("ugnot")
	status := "ACTIVE"
	if paused {
		status = "PAUSED"
	}

	var sb strings.Builder
	sb.WriteString("# AgentVault\n\n")
	sb.WriteString("- **Vault:** `" + vaultAddr.String() + "` (" + strconv.FormatInt(bal, 10) + " ugnot)\n")
	sb.WriteString("- **Owner:** `" + owner.String() + "`\n")
	sb.WriteString("- **Agent:** `" + agent.String() + "` (" + status + ")\n")
	sb.WriteString("- **Max / Tx:** `" + strconv.FormatInt(maxPerTx, 10) + " ugnot`\n")
	sb.WriteString("- **Token Bucket:** `" + strconv.FormatInt(available, 10) + " / " + strconv.FormatInt(capacity, 10) + " ugnot`\n")
	return sb.String()
}

func assertOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("unauthorized")
	}
}
