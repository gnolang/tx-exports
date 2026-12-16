// Package faucetgrc20 is the public test GRC20 (spec F2): anyone claims FaucetAmount() from a user
// call, once per FaucetWait() of block time per address. It is registered in grc20reg so the
// transfer realm accepts it for bridging.
package faucetgrc20

import (
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	faucetAmount int64 = 10_000_000 // 10 SGT at 6 decimals
	faucetWait   int64 = 3600       // seconds of block time
)

var (
	Token     *grc20.Token
	ledger    *grc20.PrivateLedger
	teller    grc20.Teller
	nextClaim avl.Tree // address string -> int64 unix seconds
)

func init(cur realm) {
	Token, ledger = grc20.NewToken("Spectre Test GRC20", "SGT", 6, 0, cur)
	teller = ledger.CallerTeller()
	grc20reg.Register(cross(cur), Token, "")
}

func FaucetAmount() int64                { return faucetAmount }
func FaucetWait() int64                  { return faucetWait }
func TotalSupply() int64                 { return teller.TotalSupply() }
func BalanceOf(a address) int64          { return teller.BalanceOf(a) }
func Allowance(o, spender address) int64 { return teller.Allowance(o, spender) }

// NextClaim is the unix time from which addr may claim again; 0 when it never claimed.
func NextClaim(addr address) int64 {
	if v := nextClaim.Get(addr.String()); v != nil {
		return v.(int64)
	}
	return 0
}

// Faucet mints FaucetAmount() to the calling user, at most once per FaucetWait().
func Faucet(cur realm) {
	prev := cur.Previous()
	if !prev.IsUser() {
		panic("faucet: user calls only")
	}
	caller := prev.Address()
	now := time.Now().Unix()
	if next := NextClaim(caller); now < next {
		panic("faucet: wait until " + strconv.FormatInt(next, 10))
	}
	nextClaim.Set(caller.String(), now+faucetWait)
	check(ledger.Mint(caller, faucetAmount))
}

func Transfer(cur realm, to address, amount int64) {
	check(teller.Transfer(0, cur, to, amount))
}

func Approve(cur realm, spender address, amount int64) {
	check(teller.Approve(0, cur, spender, amount))
}

func TransferFrom(cur realm, from, to address, amount int64) {
	check(teller.TransferFrom(0, cur, from, to, amount))
}

func Render(string) string { return Token.RenderHome() }

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}
