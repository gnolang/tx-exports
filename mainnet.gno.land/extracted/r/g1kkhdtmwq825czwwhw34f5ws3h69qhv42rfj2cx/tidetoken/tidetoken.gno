// Package tidetoken is TIDE, the project token of the demo campaign: a GRC20
// test token with no value, used to show a funded reward drop. It registers
// itself in grc20reg so that other realms can move it with an allowance.
//
// The faucet is open on purpose: anyone testing Backed can create a campaign,
// back it and run a drop with a single wallet.
package tidetoken

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	Decimals    = 2
	FaucetGrant = 50_000 * 100 // 50,000 TIDE per address, once
)

var (
	token  *grc20.Token
	ledger *grc20.PrivateLedger
	teller grc20.Teller

	// Key is how grc20reg, and a drop, names this token.
	Key string

	granted avl.Tree // address -> true
)

func init(cur realm) {
	token, ledger = grc20.NewToken("Tidewatch test token", "TIDE", Decimals, 0, cur)
	teller = ledger.CallerTeller()
	Key = grc20reg.Register(cross(cur), token, "")
}

// Faucet mints the test grant to the caller, once.
func Faucet(cur realm) {
	caller := cur.Previous().Address()
	if granted.Has(caller.String()) {
		panic("this address has already used the faucet")
	}
	granted.Set(caller.String(), true)
	check(ledger.Mint(caller, FaucetGrant))
}

func Transfer(cur realm, to address, amount int64) { check(teller.Transfer(0, cur, to, amount)) }

// Approve lets spender move up to amount of the caller's TIDE.
func Approve(cur realm, spender address, amount int64) { check(teller.Approve(0, cur, spender, amount)) }

func TransferFrom(cur realm, from, to address, amount int64) {
	check(teller.TransferFrom(0, cur, from, to, amount))
}

func BalanceOf(owner address) int64          { return teller.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return teller.Allowance(owner, spender) }
func TotalSupply() int64                     { return teller.TotalSupply() }
func HasUsedFaucet(owner address) bool       { return granted.Has(owner.String()) }

func Render(path string) string {
	return token.RenderHome() + "\n\nA test token with no value, for the Backed demo.\n"
}

func check(err error) {
	if err != nil {
		panic(err)
	}
}
