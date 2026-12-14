// Package agentvault is a spending-limit vault for AI agents on Gno.land.
//
// The problem: an AI agent that can pay for things (API credits, data,
// compute, tips) normally needs a hot wallet, and a hot wallet can be
// drained in one bad transaction — by a prompt injection, a bug, or a
// compromised key.
//
// AgentVault flips the custody model. The owner deposits GNOT into this
// realm and registers each agent with an on-chain policy:
//
//   - a daily spending limit (ugnot per UTC day),
//   - a recipient allowlist (empty means any recipient),
//   - an expiry timestamp,
//   - instant revocation by the owner at any time.
//
// Every agent spend is policy-checked inside the realm before coins move,
// and every spend is recorded on-chain. The agent never holds the vault
// balance; it can only ask the realm to pay, within policy.
//
// Built for the Gnome Tavern hackathon (DoraHacks), Onyx testnet.
package agentvault

import (
	"strconv"
	"strings"
	"time"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

const Denom = "ugnot"

// Agent is one AI agent registered under a vault, with its policy.
type Agent struct {
	Addr       address
	Name       string
	DailyLimit int64 // ugnot per UTC day
	Allowlist  []address
	Expiry     int64 // unix seconds; 0 = never expires
	Revoked    bool
	SpentDay   int64 // UTC day number (unix/86400) of SpentToday
	SpentToday int64
	TotalSpent int64
}

// SpendRecord is one recorded payment made by an agent.
type SpendRecord struct {
	Agent  address
	To     address
	Amount int64
	Memo   string
	At     int64 // unix seconds
}

// Vault is one owner's balance, agents and spend history.
type Vault struct {
	Owner   address
	Balance int64 // ugnot held for this owner
	Agents  []Agent
	History []SpendRecord
}

var vaults []Vault

// selfAddr is learned from the first crossing call, so RealmBalance stays
// correct whatever address-based path this realm is deployed under.
var selfAddr address

// --- internal helpers ---

func caller(cur realm) address {
	return cur.Previous().Address()
}

func vaultIndex(owner address) int {
	for i := range vaults {
		if vaults[i].Owner == owner {
			return i
		}
	}
	return -1
}

func getOrCreateVault(owner address) int {
	if i := vaultIndex(owner); i >= 0 {
		return i
	}
	vaults = append(vaults, Vault{Owner: owner})
	return len(vaults) - 1
}

func agentIndex(v *Vault, agent address) int {
	for i := range v.Agents {
		if v.Agents[i].Addr == agent {
			return i
		}
	}
	return -1
}

func today() int64 {
	return time.Now().Unix() / 86400
}

func assertNoCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic("this call must not send coins")
	}
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), Denom) < amount {
		panic("realm balance below payout")
	}
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amount)))
}

// --- owner: fund / withdraw ---

// Deposit credits the ugnot sent with this call to the caller's vault.
// Call with: gnokey maketx call -func Deposit -send 5000000ugnot ...
func Deposit(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("deposit must be a direct user call")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("deposit exactly one positive ugnot coin")
	}
	selfAddr = cur.Address()
	owner := caller(cur)
	i := getOrCreateVault(owner)
	vaults[i].Balance += sent[0].Amount
	chain.Emit("Deposit", "owner", string(owner), "amount", strconv.FormatInt(sent[0].Amount, 10))
	return vaults[i].Balance
}

// Withdraw returns unspent vault balance to the owner.
func Withdraw(cur realm, amount int64) int64 {
	assertNoCoins()
	if amount <= 0 {
		panic("amount must be positive")
	}
	owner := caller(cur)
	i := vaultIndex(owner)
	if i < 0 || vaults[i].Balance < amount {
		panic("insufficient vault balance")
	}
	vaults[i].Balance -= amount
	pay(cur, owner, amount)
	chain.Emit("Withdraw", "owner", string(owner), "amount", strconv.FormatInt(amount, 10))
	return vaults[i].Balance
}

// --- owner: agent policy management ---

// RegisterAgent adds an agent to the caller's vault, or updates the policy
// of an already-registered agent (keeping its spend counters).
// dailyLimit is in ugnot per UTC day; expiryUnix 0 means no expiry.
func RegisterAgent(cur realm, agent address, name string, dailyLimit int64, expiryUnix int64) {
	assertNoCoins()
	if dailyLimit <= 0 {
		panic("daily limit must be positive")
	}
	if len(name) == 0 || len(name) > 64 {
		panic("name must be 1-64 chars")
	}
	owner := caller(cur)
	i := getOrCreateVault(owner)
	if j := agentIndex(&vaults[i], agent); j >= 0 {
		vaults[i].Agents[j].Name = name
		vaults[i].Agents[j].DailyLimit = dailyLimit
		vaults[i].Agents[j].Expiry = expiryUnix
		vaults[i].Agents[j].Revoked = false
	} else {
		vaults[i].Agents = append(vaults[i].Agents, Agent{
			Addr:       agent,
			Name:       name,
			DailyLimit: dailyLimit,
			Expiry:     expiryUnix,
			SpentDay:   today(),
		})
	}
	chain.Emit("RegisterAgent", "owner", string(owner), "agent", string(agent),
		"dailyLimit", strconv.FormatInt(dailyLimit, 10))
}

// SetAllowlist replaces an agent's recipient allowlist.
// recipients is a comma-separated list of g1... addresses;
// an empty string clears the allowlist (any recipient allowed).
func SetAllowlist(cur realm, agent address, recipients string) {
	assertNoCoins()
	owner := caller(cur)
	i := vaultIndex(owner)
	if i < 0 {
		panic("no vault for caller")
	}
	j := agentIndex(&vaults[i], agent)
	if j < 0 {
		panic("agent not registered")
	}
	var list []address
	if strings.TrimSpace(recipients) != "" {
		for _, part := range strings.Split(recipients, ",") {
			part = strings.TrimSpace(part)
			if len(part) < 10 || !strings.HasPrefix(part, "g1") {
				panic("bad recipient address: " + part)
			}
			list = append(list, address(part))
		}
	}
	vaults[i].Agents[j].Allowlist = list
	chain.Emit("SetAllowlist", "owner", string(owner), "agent", string(agent),
		"count", strconv.Itoa(len(list)))
}

// RevokeAgent instantly disables an agent. The very next Spend fails.
func RevokeAgent(cur realm, agent address) {
	assertNoCoins()
	owner := caller(cur)
	i := vaultIndex(owner)
	if i < 0 {
		panic("no vault for caller")
	}
	j := agentIndex(&vaults[i], agent)
	if j < 0 {
		panic("agent not registered")
	}
	vaults[i].Agents[j].Revoked = true
	chain.Emit("RevokeAgent", "owner", string(owner), "agent", string(agent))
}

// --- agent: spend within policy ---

// Spend is called BY the agent. It asks the owner's vault to pay `to`.
// The realm checks: agent registered, not revoked, not expired, recipient
// on the allowlist (if set), amount within today's remaining limit, and
// vault balance sufficient. Only then do coins move, and the spend is
// recorded on-chain. Returns the agent's remaining limit for today.
func Spend(cur realm, owner address, to address, amount int64, memo string) int64 {
	assertNoCoins()
	if amount <= 0 {
		panic("amount must be positive")
	}
	if len(memo) > 128 {
		panic("memo too long")
	}
	agent := caller(cur)
	i := vaultIndex(owner)
	if i < 0 {
		panic("no vault for owner")
	}
	j := agentIndex(&vaults[i], agent)
	if j < 0 {
		panic("caller is not a registered agent of this vault")
	}
	a := &vaults[i].Agents[j]
	if a.Revoked {
		panic("agent revoked by owner")
	}
	now := time.Now().Unix()
	if a.Expiry != 0 && now > a.Expiry {
		panic("agent policy expired")
	}
	if len(a.Allowlist) > 0 {
		ok := false
		for _, allowed := range a.Allowlist {
			if allowed == to {
				ok = true
				break
			}
		}
		if !ok {
			panic("recipient not on allowlist")
		}
	}
	day := today()
	if a.SpentDay != day {
		a.SpentDay = day
		a.SpentToday = 0
	}
	if a.SpentToday+amount > a.DailyLimit {
		panic("daily spending limit exceeded")
	}
	if vaults[i].Balance < amount {
		panic("insufficient vault balance")
	}

	// Effects before interaction.
	vaults[i].Balance -= amount
	a.SpentToday += amount
	a.TotalSpent += amount
	vaults[i].History = append(vaults[i].History, SpendRecord{
		Agent: agent, To: to, Amount: amount, Memo: memo, At: now,
	})
	remaining := a.DailyLimit - a.SpentToday

	pay(cur, to, amount)
	chain.Emit("Spend", "owner", string(owner), "agent", string(agent),
		"to", string(to), "amount", strconv.FormatInt(amount, 10), "memo", memo)
	return remaining
}

// --- read-only getters (dashboard / qeval) ---

// VaultBalance returns the owner's vault balance in ugnot.
func VaultBalance(owner address) int64 {
	if i := vaultIndex(owner); i >= 0 {
		return vaults[i].Balance
	}
	return 0
}

// RealmBalance returns the realm's real ugnot balance at the bank.
// Invariant: RealmBalance() == sum of all VaultBalance(owner).
func RealmBalance() int64 {
	if selfAddr == "" {
		return 0
	}
	return banker.NewReadonlyBanker().GetCoin(selfAddr, Denom)
}

// Stats returns "vaults,agents,spends,totalSpentUgnot" for dashboards.
func Stats() string {
	agents, spends := 0, 0
	var total int64
	for _, v := range vaults {
		agents += len(v.Agents)
		spends += len(v.History)
		for _, s := range v.History {
			total += s.Amount
		}
	}
	return strconv.Itoa(len(vaults)) + "," + strconv.Itoa(agents) + "," +
		strconv.Itoa(spends) + "," + strconv.FormatInt(total, 10)
}

func fmtGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) > 16 {
		return s[:8] + "..." + s[len(s)-4:]
	}
	return s
}

// Render serves the gnoweb pages: "" home, "vault/<owner-address>" detail.
func Render(path string) string {
	if strings.HasPrefix(path, "vault/") {
		return renderVault(address(strings.TrimPrefix(path, "vault/")))
	}
	var b strings.Builder
	b.WriteString("# AgentVault — spending limits for AI agents\n\n")
	b.WriteString("Your AI agent can pay for things, but it can never drain you. ")
	b.WriteString("Deposit GNOT, register agents with a **daily limit**, a **recipient allowlist** ")
	b.WriteString("and an **expiry**, and revoke any agent instantly. Every spend is ")
	b.WriteString("policy-checked in this realm and recorded on-chain.\n\n")
	parts := strings.Split(Stats(), ",")
	b.WriteString("## Live stats\n\n")
	b.WriteString("- Vaults: **" + parts[0] + "**\n")
	b.WriteString("- Registered agents: **" + parts[1] + "**\n")
	b.WriteString("- Recorded spends: **" + parts[2] + "**\n\n")
	b.WriteString("## How to use\n\n")
	b.WriteString("1. `Deposit` with `-send <amount>ugnot` to fund your vault.\n")
	b.WriteString("2. `RegisterAgent(agent, name, dailyLimitUgnot, expiryUnix)`.\n")
	b.WriteString("3. `SetAllowlist(agent, \"g1...,g1...\")` (optional).\n")
	b.WriteString("4. The agent calls `Spend(owner, to, amountUgnot, memo)`.\n")
	b.WriteString("5. `RevokeAgent(agent)` kills access instantly; `Withdraw(amount)` takes funds back.\n\n")
	b.WriteString("View a vault at `vault/<owner-address>`.\n")
	return b.String()
}

func renderVault(owner address) string {
	i := vaultIndex(owner)
	if i < 0 {
		return "# AgentVault\n\nNo vault for `" + string(owner) + "` yet. Deposit to create one.\n"
	}
	v := &vaults[i]
	var b strings.Builder
	b.WriteString("# Vault of `" + shortAddr(owner) + "`\n\n")
	b.WriteString("Balance: **" + fmtGNOT(v.Balance) + "** (" + strconv.FormatInt(v.Balance, 10) + " ugnot)\n\n")
	b.WriteString("## Agents\n\n")
	if len(v.Agents) == 0 {
		b.WriteString("No agents registered.\n\n")
	}
	for _, a := range v.Agents {
		status := "active"
		if a.Revoked {
			status = "REVOKED"
		} else if a.Expiry != 0 && time.Now().Unix() > a.Expiry {
			status = "EXPIRED"
		}
		spentToday := a.SpentToday
		if a.SpentDay != today() {
			spentToday = 0
		}
		b.WriteString("- **" + a.Name + "** `" + shortAddr(a.Addr) + "` — " + status +
			", limit " + fmtGNOT(a.DailyLimit) + "/day, spent today " + fmtGNOT(spentToday) +
			", total " + fmtGNOT(a.TotalSpent) + "\n")
		if len(a.Allowlist) > 0 {
			b.WriteString("  - allowlist:")
			for _, allowed := range a.Allowlist {
				b.WriteString(" `" + shortAddr(allowed) + "`")
			}
			b.WriteString("\n")
		}
	}
	b.WriteString("\n## Spend history\n\n")
	if len(v.History) == 0 {
		b.WriteString("No spends yet.\n")
	}
	// Latest first, cap the page.
	shown := 0
	for k := len(v.History) - 1; k >= 0 && shown < 50; k-- {
		s := v.History[k]
		b.WriteString("- " + fmtGNOT(s.Amount) + " to `" + shortAddr(s.To) + "` by `" +
			shortAddr(s.Agent) + "` — " + s.Memo + "\n")
		shown++
	}
	return b.String()
}
