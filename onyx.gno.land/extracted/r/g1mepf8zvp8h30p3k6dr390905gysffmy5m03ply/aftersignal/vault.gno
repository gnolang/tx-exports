// Package aftersignal is a dead man's switch inheritance vault for Gno.land.
//
// Each owner creates one vault, deposits native coin (ugnot, i.e. micro-GNOT;
// 1 GNOT = 1_000_000 ugnot), names a beneficiary and a heartbeat interval.
// While the owner keeps calling Heartbeat, nothing can leave except by the
// owner's own Withdraw. If the owner stays silent past
// lastHeartbeat + interval, anyone may call Release(owner), which sends the
// vault's whole ledger balance to the beneficiary. Release is permissionless
// on purpose: the beneficiary (or a keeper) does not need the owner's key.
//
// This is the Gno.land port of AfterSignal (originally a Base Sepolia vault
// automated by a Reactive Smart Contract). On Gno there is no callback
// automation layer, so the trigger is an explicit, permissionless Release
// call after the deadline instead of an automatic on-chain callback.
//
// Testnet prototype for the Gnome Tavern hackathon. Not audited; do not use
// for real value.
package aftersignal

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	// Denom is the native coin denom held by every vault.
	Denom = "ugnot"
	// MinIntervalSeconds is the shortest heartbeat interval allowed (60s,
	// so a demo can show a full release cycle quickly). A real inheritance
	// vault would use months; the interval is the owner's choice.
	MinIntervalSeconds int64 = 60
	// MaxIntervalSeconds caps the interval at ~10 years to avoid overflow
	// when computing the deadline.
	MaxIntervalSeconds int64 = 10 * 365 * 24 * 60 * 60
)

// Vault is one owner's inheritance vault. Balance is a ledger amount in
// ugnot; the coins themselves sit in this realm's bank account, pooled
// across vaults, and the ledger is what Release/Withdraw may pay out.
type Vault struct {
	Beneficiary   address
	Balance       int64 // ugnot
	Interval      int64 // seconds of silence allowed
	LastHeartbeat int64 // unix seconds (block time)
	Released      bool
	ReleaseCount  int
}

var (
	vaults     = make(map[address]*Vault)
	vaultCount int
	totalHeld  int64 // sum of all vault ledger balances, ugnot
)

// CreateVault opens the caller's vault. It may carry an initial deposit via
// -send (e.g. `gnokey maketx call ... -send 1000000ugnot`). The heartbeat
// clock starts now.
func CreateVault(cur realm, beneficiary address, intervalSeconds int64) {
	owner := caller(cur)
	if _, exists := vaults[owner]; exists {
		panic("vault already exists for caller")
	}
	requireValidBeneficiary(owner, beneficiary)
	requireValidInterval(intervalSeconds)
	sent := sentUgnot(cur) // 0 if no -send attached
	vaults[owner] = &Vault{
		Beneficiary:   beneficiary,
		Balance:       sent,
		Interval:      intervalSeconds,
		LastHeartbeat: time.Now().Unix(),
	}
	vaultCount++
	totalHeld += sent
}

// Deposit adds the ugnot attached with -send to the caller's vault and
// counts as a heartbeat (the owner is demonstrably alive).
func Deposit(cur realm) int64 {
	owner := caller(cur)
	v := mustVault(owner)
	sent := sentUgnot(cur)
	if sent <= 0 {
		panic("deposit must send ugnot, e.g. -send 1000000ugnot")
	}
	v.Balance += sent
	totalHeld += sent
	v.LastHeartbeat = time.Now().Unix()
	v.Released = false
	return v.Balance
}

// Heartbeat resets the caller's deadline to now + interval.
func Heartbeat(cur realm) int64 {
	owner := caller(cur)
	v := mustVault(owner)
	v.LastHeartbeat = time.Now().Unix()
	v.Released = false
	return deadlineOf(v)
}

// SetBeneficiary changes who receives the vault on release. Owner only
// (the vault is keyed by caller, so nobody else can reach it).
func SetBeneficiary(cur realm, beneficiary address) {
	owner := caller(cur)
	v := mustVault(owner)
	requireValidBeneficiary(owner, beneficiary)
	v.Beneficiary = beneficiary
}

// SetInterval changes the silence interval and restarts the clock. Owner only.
func SetInterval(cur realm, intervalSeconds int64) {
	owner := caller(cur)
	v := mustVault(owner)
	requireValidInterval(intervalSeconds)
	v.Interval = intervalSeconds
	v.LastHeartbeat = time.Now().Unix()
}

// Withdraw sends amount ugnot from the caller's vault back to the caller.
// Owner only, and counts as a heartbeat.
func Withdraw(cur realm, amount int64) int64 {
	owner := caller(cur)
	v := mustVault(owner)
	if amount <= 0 {
		panic("amount must be positive")
	}
	if amount > v.Balance {
		panic("insufficient vault balance")
	}
	// Effects before interaction.
	v.Balance -= amount
	totalHeld -= amount
	v.LastHeartbeat = time.Now().Unix()
	send(cur, owner, amount)
	return v.Balance
}

// Release is permissionless: after the owner's deadline has passed, anyone
// (beneficiary, keeper, stranger) can trigger payout of the vault's whole
// balance to the beneficiary. Returns the amount paid.
func Release(cur realm, owner address) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	v := mustVault(owner)
	if v.Balance <= 0 {
		panic("vault is empty")
	}
	now := time.Now().Unix()
	if now < deadlineOf(v) {
		panic("deadline not reached: owner heartbeat still fresh")
	}
	amount := v.Balance
	beneficiary := v.Beneficiary
	// Effects before interaction: even if the send somehow re-entered,
	// the ledger is already zeroed.
	v.Balance = 0
	totalHeld -= amount
	v.Released = true
	v.ReleaseCount++
	send(cur, beneficiary, amount)
	return amount
}

// GetVault returns a copy of owner's vault state for queries/tests.
func GetVault(owner address) (beneficiary address, balance, interval, lastHeartbeat, deadline int64, released bool, exists bool) {
	v, ok := vaults[owner]
	if !ok {
		return "", 0, 0, 0, 0, false, false
	}
	return v.Beneficiary, v.Balance, v.Interval, v.LastHeartbeat, deadlineOf(v), v.Released, true
}

// VaultCount returns how many vaults exist.
func VaultCount() int { return vaultCount }

// TotalHeld returns the sum of all vault balances in ugnot.
func TotalHeld() int64 { return totalHeld }

// Render shows realm state as Markdown for gnoweb.
// Render("") lists the summary; Render("<owner g1 address>") shows one vault.
func Render(path string) string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("# AfterSignal — Dead Man's Switch Vault\n\n")
	b.WriteString("Deposit GNOT, name a beneficiary, and keep sending a heartbeat. ")
	b.WriteString("If you go silent past your deadline, anyone can call `Release(owner)` ")
	b.WriteString("and your balance goes to your beneficiary — no key, no custodian.\n\n")
	b.WriteString("- Vaults: " + strconv.Itoa(vaultCount) + "\n")
	b.WriteString("- Total held: " + formatUgnot(totalHeld) + "\n")
	b.WriteString("- Block time (unix): " + strconv.FormatInt(now, 10) + "\n\n")

	path = strings.Trim(path, "/")
	if path != "" {
		owner := address(path)
		v, ok := vaults[owner]
		if !ok {
			b.WriteString("No vault for `" + path + "`.\n")
			return b.String()
		}
		dl := deadlineOf(v)
		b.WriteString("## Vault of `" + path + "`\n\n")
		b.WriteString("- Beneficiary: `" + string(v.Beneficiary) + "`\n")
		b.WriteString("- Balance: " + formatUgnot(v.Balance) + "\n")
		b.WriteString("- Heartbeat interval: " + strconv.FormatInt(v.Interval, 10) + "s\n")
		b.WriteString("- Last heartbeat (unix): " + strconv.FormatInt(v.LastHeartbeat, 10) + "\n")
		b.WriteString("- Deadline (unix): " + strconv.FormatInt(dl, 10) + "\n")
		if v.Balance > 0 && now >= dl {
			b.WriteString("- Status: **DEADLINE PASSED — `Release` can be called by anyone**\n")
		} else if v.Released {
			b.WriteString("- Status: released to beneficiary\n")
		} else {
			b.WriteString("- Status: alive, " + strconv.FormatInt(dl-now, 10) + "s of silence remaining\n")
		}
		b.WriteString("- Releases so far: " + strconv.Itoa(v.ReleaseCount) + "\n")
		return b.String()
	}

	b.WriteString("## How to use (gnokey)\n\n")
	b.WriteString("1. `CreateVault(beneficiary, intervalSeconds)` with `-send <amount>ugnot`\n")
	b.WriteString("2. `Heartbeat()` before your deadline; `Deposit()` / `Withdraw(amount)` anytime\n")
	b.WriteString("3. After the deadline anyone calls `Release(owner)`\n\n")
	b.WriteString("View one vault at `:/<owner-address>` appended to this realm's URL.\n")
	return b.String()
}

// --- internals ---

// caller returns the direct EOA caller. Direct-user-call enforcement matters
// for deposits: unsafe.OriginSend() only describes coins actually received
// by this realm when no intermediate realm/ephemeral package is involved.
func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	return cur.Previous().Address()
}

func mustVault(owner address) *Vault {
	v, ok := vaults[owner]
	if !ok {
		panic("no vault for caller/owner: call CreateVault first")
	}
	return v
}

func requireValidBeneficiary(owner, beneficiary address) {
	if len(string(beneficiary)) != 40 || !strings.HasPrefix(string(beneficiary), "g1") {
		panic("beneficiary must be a g1... address")
	}
	if beneficiary == owner {
		panic("beneficiary must differ from owner")
	}
}

func requireValidInterval(intervalSeconds int64) {
	if intervalSeconds < MinIntervalSeconds || intervalSeconds > MaxIntervalSeconds {
		panic("interval out of range (60s .. ~10 years)")
	}
}

// sentUgnot validates the -send envelope: ugnot only, nothing else.
func sentUgnot(cur realm) int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	if len(sent) != 1 || sent.AmountOf(Denom) <= 0 {
		panic("only ugnot may be sent")
	}
	return sent.AmountOf(Denom)
}

func deadlineOf(v *Vault) int64 { return v.LastHeartbeat + v.Interval }

func send(cur realm, to address, amount int64) {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amount)))
}

func formatUgnot(amount int64) string {
	return strconv.FormatInt(amount, 10) + " ugnot (" +
		strconv.FormatInt(amount/1000000, 10) + "." +
		pad6(amount%1000000) + " GNOT)"
}

func pad6(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}
