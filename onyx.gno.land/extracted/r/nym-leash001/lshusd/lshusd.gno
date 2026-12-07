// Package lshusd is Leash Test USD, the GRC20 used by the Leash demo. It has no value.
package lshusd

import (
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	FaucetAmount   = int64(1_000_000_000) // 1,000 lshUSD at 6 decimals
	faucetCooldown = int64(24 * 60 * 60)
)

var (
	Token *grc20.Token
	// Key is the grc20reg key, which the leash vault uses as tokenKey.
	Key string

	ledger    *grc20.PrivateLedger
	lastClaim avl.Tree // address -> unix seconds of the last Faucet claim
)

func init(cur realm) {
	Token, ledger = grc20.NewToken("Leash Test USD", "lshUSD", 6, 0, cur)
	Key = grc20reg.Register(cross(cur), Token, "")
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
	checkErr(ledger.CallerTeller().Transfer(0, cur, to, amount))
}

func Approve(cur realm, spender address, amount int64) {
	checkErr(ledger.CallerTeller().Approve(0, cur, spender, amount))
}

func TransferFrom(cur realm, from, to address, amount int64) {
	checkErr(ledger.CallerTeller().TransferFrom(0, cur, from, to, amount))
}

// Faucet mints FaucetAmount to the caller, at most once per 24 hours per address.
// There is no other way to mint.
func Faucet(cur realm) {
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	if last := lastClaim.Get(caller.String()); last != nil && now-last.(int64) < faucetCooldown {
		panic("faucet already claimed in the last 24 hours")
	}
	lastClaim.Set(caller.String(), now)
	checkErr(ledger.Mint(caller, FaucetAmount))
}

func Render(path string) string {
	if path != "" {
		return "# Not found\n"
	}
	return Token.RenderHome() + "\nA test token for the Leash demo. It has no value. Call `Faucet` for 1,000 lshUSD a day.\n"
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
