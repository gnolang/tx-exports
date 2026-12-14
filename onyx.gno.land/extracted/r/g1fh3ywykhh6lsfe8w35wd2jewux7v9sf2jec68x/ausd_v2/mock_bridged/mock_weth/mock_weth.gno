// Package mock_weth is an onyx-1 / dev-only mock of a canonically bridged wETH GRC-20
// (8 decimals) registered in grc20reg, with a rate-limited faucet for community testing
// of the aUSD bridged-collateral branch and the por_v2 Bridge Exploit demo.
// NEVER deploy to mainnet.
package mock_weth

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v2/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	DefaultInitialAdmin       = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	Decimals                  = 8
	DefaultFaucetAmount int64 = 10 * 100_000_000 // 10 wETH
	DefaultCooldownSec  int64 = 3_600
)

var (
	Token       *grc20.Token
	ledger      *grc20.PrivateLedger
	userTeller  grc20.Teller
	RegistryKey string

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
	faucetAmount = DefaultFaucetAmount
	faucetCooldownSec = DefaultCooldownSec
	faucetEnabled = true

	Token, ledger = grc20.NewToken("Mock Wrapped Ether", "wETH", Decimals, seqid.ID(0), cur)
	userTeller = ledger.CallerTeller()
	RegistryKey = grc20reg.Register(cross(cur), Token, "")
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

// ---- GRC-20 surface

func GetName() string                        { return Token.GetName() }
func GetSymbol() string                      { return Token.GetSymbol() }
func GetDecimals() int                       { return Token.GetDecimals() }
func TotalSupply() int64                     { return Token.TotalSupply() }
func BalanceOf(owner address) int64          { return Token.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return Token.Allowance(owner, spender) }
func GetRegistryKey() string                 { return RegistryKey }

func Transfer(cur realm, to address, amount int64) {
	checkErr(userTeller.Transfer(0, cur, to, amount))
}

func Approve(cur realm, spender address, amount int64) {
	checkErr(userTeller.Approve(0, cur, spender, amount))
}

func TransferFrom(cur realm, from, to address, amount int64) {
	checkErr(userTeller.TransferFrom(0, cur, from, to, amount))
}

// ---- faucet

// Faucet mints faucetAmount to the caller, at most once per cooldown window.
func Faucet(cur realm) int64 {
	if !faucetEnabled || faucetAmount <= 0 {
		panic(types.ErrFaucetDisabled)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	now := time.Now().Unix()
	if prev := lastClaimAt.Get(caller.String()); prev != nil {
		if now < prev.(int64)+faucetCooldownSec {
			panic(types.ErrFaucetCooldown)
		}
	}
	lastClaimAt.Set(caller.String(), now)
	checkErr(ledger.Mint(caller, faucetAmount))
	chain.Emit("FaucetClaimed", "caller", caller.String(), "amount", strconv.FormatInt(faucetAmount, 10))
	return faucetAmount
}

// LastFaucetClaim returns the unix time of addr's last faucet claim (0 if never).
func LastFaucetClaim(addr address) int64 {
	if v := lastClaimAt.Get(addr.String()); v != nil {
		return v.(int64)
	}
	return 0
}

// ---- admin

func AdminMint(cur realm, to address, amount int64) {
	assertAdmin(cur)
	checkErr(ledger.Mint(to, amount))
}

func AdminBurn(cur realm, from address, amount int64) {
	assertAdmin(cur)
	checkErr(ledger.Burn(from, amount))
}

func SetFaucetConfig(cur realm, amount, cooldownSec int64, enabled bool) {
	assertAdmin(cur)
	if amount < 0 || cooldownSec < 0 {
		panic(types.ErrInvalidConfig)
	}
	faucetAmount = amount
	faucetCooldownSec = cooldownSec
	faucetEnabled = enabled
}

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	pendingAdmin = candidate
}

func AcceptAdmin(cur realm) {
	if pendingAdmin == "" {
		panic(types.ErrNoPendingAdmin)
	}
	if cur.Previous().Address() != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	admin = pendingAdmin
	pendingAdmin = ""
}

func Admin() address            { return admin }
func FaucetAmount() int64       { return faucetAmount }
func FaucetCooldownSec() int64  { return faucetCooldownSec }
func FaucetEnabled() bool       { return faucetEnabled }

func Render(path string) string {
	if strings.HasPrefix(path, "balance/") {
		return strconv.FormatInt(Token.BalanceOf(address(strings.TrimPrefix(path, "balance/"))), 10)
	}
	var b strings.Builder
	b.WriteString("# Mock Wrapped Ether (wETH) — TESTNET ONLY\n\n")
	b.WriteString(Token.RenderHome())
	b.WriteString("\n- **grc20reg key:** `" + RegistryKey + "`\n")
	b.WriteString("- **Faucet:** " + strconv.FormatInt(faucetAmount, 10) + " units / " + strconv.FormatInt(faucetCooldownSec, 10) + "s (enabled: " + strconv.FormatBool(faucetEnabled) + ")\n")
	return b.String()
}
