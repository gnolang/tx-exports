// Package hlum is a testnet-only GRC20 token used by the Hearth lending
// protocol: a volatile test asset whose oracle price moves, useful for demonstrating liquidations.
//
// Anyone can call Faucet once per cooldown window to receive test tokens.
// It is registered in grc20reg so that any realm, including the Hearth pool,
// can look it up and move it with an allowance.
package hlum

import (
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	Decimals       = 6
	FaucetAmount   = int64(100) * 1_000_000
	FaucetCooldown = int64(60 * 60) // one drip per address per hour
)

var (
	Token       *grc20.Token
	ledger      *grc20.PrivateLedger
	userTeller  grc20.Teller
	Admin       = ownable.NewWithAddress("g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf")
	lastDrip    = avl.NewTree() // address -> int64 unix seconds
	RegistryKey string
)

func init(cur realm) {
	Token, ledger = grc20.NewToken("Hearth Lumen", "HLUM", Decimals, 0, cur)
	userTeller = ledger.CallerTeller()
	RegistryKey = grc20reg.Register(cross(cur), Token, "")
}

// Faucet mints FaucetAmount test tokens to the caller, at most once per hour.
func Faucet(cur realm) {
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	if v := lastDrip.Get(caller.String()); v != nil {
		if next := v.(int64) + FaucetCooldown; now < next {
			panic(ufmt.Sprintf("faucet: next drip in %d minutes", (next-now)/60+1))
		}
	}
	lastDrip.Set(caller.String(), now)
	checkErr(ledger.Mint(caller, FaucetAmount))
}

// NextDripAt returns the unix time at which addr may call Faucet again.
func NextDripAt(addr address) int64 {
	if v := lastDrip.Get(addr.String()); v != nil {
		return v.(int64) + FaucetCooldown
	}
	return 0
}

// Mint is an admin escape hatch for seeding liquidity on testnet.
func Mint(cur realm, to address, amount int64) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	checkErr(ledger.Mint(to, amount))
}

func TotalSupply() int64                     { return Token.TotalSupply() }
func BalanceOf(owner address) int64          { return Token.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return Token.Allowance(owner, spender) }

func Transfer(cur realm, to address, amount int64) {
	checkErr(userTeller.Transfer(0, cur, to, amount))
}

func Approve(cur realm, spender address, amount int64) {
	checkErr(userTeller.Approve(0, cur, spender, amount))
}

func TransferFrom(cur realm, from, to address, amount int64) {
	checkErr(userTeller.TransferFrom(0, cur, from, to, amount))
}

func Render(path string) string {
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "balance" {
		return ufmt.Sprintf("%d", Token.BalanceOf(address(parts[1])))
	}
	return Token.RenderHome() + "\n\n> Testnet token for the Hearth lending protocol. Call `Faucet` for " +
		ufmt.Sprintf("%d", FaucetAmount/1_000_000) + " HLUM per hour.\n"
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}
