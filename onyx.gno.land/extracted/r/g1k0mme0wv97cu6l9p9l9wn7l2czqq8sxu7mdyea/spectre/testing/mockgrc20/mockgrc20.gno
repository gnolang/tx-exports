// Package mockgrc20 is a testnet-only GRC20 (testnet ticket 05): its deployer (the Onyx admin)
// mints it to test users, so wallet and UI tests never depend on a public token faucet. The
// transfer realm sends only ugnot natively, so this token does not cross the bridge.
package mockgrc20

import (
	"chain/runtime/unsafe"

	"gno.land/p/nt/grc20/v0"
)

var (
	Token  *grc20.Token
	ledger *grc20.PrivateLedger
	teller grc20.Teller
	owner  address // the deployer: the only minter
)

func init(cur realm) {
	owner = unsafe.OriginCaller()
	Token, ledger = grc20.NewToken("Spectre Mock Token", "SMT", 6, 0, cur)
	teller = ledger.CallerTeller()
}

func Owner() address                     { return owner }
func TotalSupply() int64                 { return teller.TotalSupply() }
func BalanceOf(a address) int64          { return teller.BalanceOf(a) }
func Allowance(o, spender address) int64 { return teller.Allowance(o, spender) }

func Transfer(cur realm, to address, amount int64) {
	check(teller.Transfer(0, cur, to, amount))
}

func Approve(cur realm, spender address, amount int64) {
	check(teller.Approve(0, cur, spender, amount))
}

func TransferFrom(cur realm, from, to address, amount int64) {
	check(teller.TransferFrom(0, cur, from, to, amount))
}

// Mint credits amount to `to`; only the owner may call it.
func Mint(cur realm, to address, amount int64) {
	if cur.Previous().Address() != owner {
		panic("mockgrc20: only the owner mints")
	}
	check(ledger.Mint(to, amount))
}

func Render(string) string { return Token.RenderHome() }

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}
