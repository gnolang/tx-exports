// Package astro_token deploys the ASTRO GRC-20 token on Gno.land Onyx testnet
// and registers it in gno.land/r/nt/grc20reg/v0 for DEX liquidity pools and AstroLock.
package astro_token

import (
	"strings"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"
)

var (
	Token       *grc20.Token
	ledger      *grc20.PrivateLedger
	userTeller  grc20.Teller
	admin       *ownable.Ownable
	RegistryKey string
)

func init(cur realm) {
	deployer := cur.Previous().Address()
	admin = ownable.NewWithAddress(deployer)

	Token, ledger = grc20.NewToken("AstroMoon Token", "ASTRO", 6, seqid.ID(0), cur)
	userTeller = ledger.CallerTeller()
	RegistryKey = grc20reg.Register(cross(cur), Token, "")

	// Mint 10,000,000 ASTRO (6 decimals) to deployer for initial liquidity & testing
	checkErr(ledger.Mint(deployer, 10_000_000_000_000))
}

func GetRegistryKey() string {
	return RegistryKey
}

func TotalSupply() int64 {
	return Token.TotalSupply()
}

func BalanceOf(owner address) int64 {
	return Token.BalanceOf(owner)
}

func Allowance(owner, spender address) int64 {
	return Token.Allowance(owner, spender)
}

func Transfer(cur realm, to address, amount int64) {
	checkErr(userTeller.Transfer(0, cur, to, amount))
}

func Approve(cur realm, spender address, amount int64) {
	checkErr(userTeller.Approve(0, cur, spender, amount))
}

func TransferFrom(cur realm, from, to address, amount int64) {
	checkErr(userTeller.TransferFrom(0, cur, from, to, amount))
}

// Faucet mints 10,000 ASTRO to caller for Onyx testnet DEX & Locker testing.
func Faucet(cur realm) {
	caller := cur.Previous().Address()
	checkErr(ledger.Mint(caller, 10_000_000_000))
}

func Mint(cur realm, to address, amount int64) {
	admin.AssertOwnedBy(cur.Previous().Address())
	checkErr(ledger.Mint(to, amount))
}

func Render(path string) string {
	parts := strings.Split(path, "/")
	if path == "" {
		return Token.RenderHome() + "\n- **grc20reg key:** `" + RegistryKey + "`\n"
	}
	if len(parts) == 2 && parts[0] == "balance" {
		return ufmt.Sprintf("%d\n", Token.BalanceOf(address(parts[1])))
	}
	return "404\n"
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
