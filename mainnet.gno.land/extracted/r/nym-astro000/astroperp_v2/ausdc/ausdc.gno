// Package ausdc implements the Astro USD (aUSDC) 6-decimal testnet collateral token
// backed by p/astroperp/ledger with rate-limited faucet minting and two-step Admin handover.
package ausdc

import (
	"chain"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astroperp_v2/ledger"
	"gno.land/p/nt/avl/v0"
)

const (
	DefaultInitialAdmin        = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	DefaultFaucetAmount int64  = 10_000_000_000 // 10,000.000000 aUSDC
	DefaultCooldownSec  int64  = 3600           // 1 hour
)

var (
	ErrUnauthorized   = errors.New("ausdc: unauthorized caller")
	ErrInvalidAddress = errors.New("ausdc: invalid address")
	ErrNoPendingAdmin = errors.New("ausdc: no pending admin")
	ErrFaucetDisabled = errors.New("ausdc: faucet is disabled")
	ErrFaucetCooldown = errors.New("ausdc: faucet cooldown active")
	ErrInvalidConfig  = errors.New("ausdc: invalid config")
)

var (
	tok               *ledger.Ledger
	admin             address
	pendingAdmin      address
	faucetAmount      int64
	faucetCooldownSec int64
	faucetEnabled     bool
	lastClaimAt       avl.Tree // address.String() -> int64
)

func init(cur realm) {
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	tok = ledger.New("Astro USD", "aUSDC", 6)
	faucetAmount = DefaultFaucetAmount
	faucetCooldownSec = DefaultCooldownSec
	faucetEnabled = false
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(ErrUnauthorized)
	}
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}

// --- Governance ---

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(ErrInvalidAddress)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "current", admin.String(), "pending", candidate.String())
}

func AcceptAdmin(cur realm) {
	if pendingAdmin == "" {
		panic(ErrNoPendingAdmin)
	}
	caller := cur.Previous().Address()
	if caller != pendingAdmin {
		panic(ErrUnauthorized)
	}
	prev := admin
	admin = caller
	pendingAdmin = ""
	chain.Emit("AdminAccepted", "from", prev.String(), "to", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = ""
	chain.Emit("AdminProposalCancelled", "by", admin.String())
}

func SetFaucetConfig(cur realm, amount, cooldownSec int64, enabled bool) {
	assertAdmin(cur)
	if amount < 0 || cooldownSec < 0 {
		panic(ErrInvalidConfig)
	}
	faucetAmount = amount
	faucetCooldownSec = cooldownSec
	faucetEnabled = enabled
	chain.Emit("FaucetConfigUpdated", "amount", strconv.FormatInt(amount, 10), "cooldown_sec", strconv.FormatInt(cooldownSec, 10), "enabled", strconv.FormatBool(enabled))
}

func AdminMint(cur realm, to address, amount int64) {
	assertAdmin(cur)
	checkErr(tok.Mint(to, amount))
}

func AdminBurn(cur realm, from address, amount int64) {
	assertAdmin(cur)
	if !faucetEnabled && from != admin {
		panic(ErrFaucetDisabled)
	}
	checkErr(tok.Burn(from, amount))
}

// Faucet mints testnet aUSDC to the caller subject to cooldown limits.
func Faucet(cur realm) int64 {
	if !faucetEnabled || faucetAmount <= 0 {
		panic(ErrFaucetDisabled)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(ErrInvalidAddress)
	}
	now := time.Now().Unix()
	if prevRaw := lastClaimAt.Get(caller.String()); prevRaw != nil {
		prev := prevRaw.(int64)
		if now < prev+faucetCooldownSec {
			panic(ErrFaucetCooldown)
		}
	}
	lastClaimAt.Set(caller.String(), now)
	checkErr(tok.Mint(caller, faucetAmount))
	chain.Emit("FaucetClaimed", "caller", caller.String(), "amount", strconv.FormatInt(faucetAmount, 10))
	return faucetAmount
}

// --- Standard GRC20 Surface ---

func GetName() string                  { return tok.Name() }
func GetSymbol() string                { return tok.Symbol() }
func GetDecimals() int                 { return tok.Decimals() }
func TotalSupply() int64               { return tok.TotalSupply() }
func BalanceOf(owner address) int64    { return tok.BalanceOf(owner) }
func Allowance(o, s address) int64     { return tok.Allowance(o, s) }
func Admin() address                   { return admin }
func PendingAdmin() address            { return pendingAdmin }
func FaucetAmount() int64              { return faucetAmount }
func FaucetCooldownSec() int64         { return faucetCooldownSec }
func FaucetEnabled() bool              { return faucetEnabled }

func LastFaucetClaim(addr address) int64 {
	if !addr.IsValid() {
		return 0
	}
	v := lastClaimAt.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func Transfer(cur realm, to address, amount int64) {
	checkErr(tok.Transfer(cur.Previous().Address(), to, amount))
}

func Approve(cur realm, spender address, amount int64) {
	checkErr(tok.Approve(cur.Previous().Address(), spender, amount))
}

func TransferFrom(cur realm, from, to address, amount int64) {
	checkErr(tok.TransferFrom(cur.Previous().Address(), from, to, amount))
}

func ExportFaucetJSON(addrStr string) string {
	var last int64
	var bal int64
	if addrStr != "" {
		a := address(addrStr)
		if a.IsValid() {
			last = LastFaucetClaim(a)
			bal = tok.BalanceOf(a)
		}
	}
	var b strings.Builder
	b.WriteString(`{"symbol":"aUSDC","decimals":6,"total_supply":`)
	b.WriteString(strconv.FormatInt(tok.TotalSupply(), 10))
	b.WriteString(`,"faucet_enabled":`)
	b.WriteString(strconv.FormatBool(faucetEnabled))
	b.WriteString(`,"faucet_amount":`)
	b.WriteString(strconv.FormatInt(faucetAmount, 10))
	b.WriteString(`,"faucet_cooldown_sec":`)
	b.WriteString(strconv.FormatInt(faucetCooldownSec, 10))
	b.WriteString(`,"last_claim_at":`)
	b.WriteString(strconv.FormatInt(last, 10))
	b.WriteString(`,"balance":`)
	b.WriteString(strconv.FormatInt(bal, 10))
	b.WriteString(`,"admin":"`)
	b.WriteString(types_v2.EscapeJSON(admin.String()))
	b.WriteString(`"}`)
	return b.String()
}

func Render(path string) string {
	if strings.HasPrefix(path, "balance/") {
		owner := address(strings.TrimPrefix(path, "balance/"))
		return strconv.FormatInt(tok.BalanceOf(owner), 10)
	}
	var b strings.Builder
	b.WriteString("# Astro USD (aUSDC)\n\n")
	b.WriteString("- **Decimals:** 6\n")
	b.WriteString("- **Total Supply:** " + types_v2.FormatFixed(uint64(tok.TotalSupply()), 6) + " aUSDC\n")
	b.WriteString("- **Faucet Enabled:** " + strconv.FormatBool(faucetEnabled) + "\n")
	b.WriteString("- **Faucet Drip:** " + types_v2.FormatFixed(uint64(faucetAmount), 6) + " aUSDC / " + strconv.FormatInt(faucetCooldownSec, 10) + "s\n")
	b.WriteString("- **Admin:** `" + admin.String() + "`\n")
	return b.String()
}
