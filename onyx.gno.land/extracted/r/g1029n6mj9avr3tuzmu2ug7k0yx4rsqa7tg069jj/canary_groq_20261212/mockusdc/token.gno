package mockusdc

import "gno.land/p/nt/grc20/v0"

const Path = "gno.land/r/g1029n6mj9avr3tuzmu2ug7k0yx4rsqa7tg069jj/canary_groq_20261212/mockusdc"

var token *grc20.Token
var ledger *grc20.PrivateLedger
var teller grc20.Teller
var issuer address

func init(cur realm) {
	issuer = cur.Previous().Address()
	token, ledger = grc20.NewToken("Mock USDC", "USDCm", 6, 0, cur)
	teller = ledger.CallerTeller()
}

func Mint(cur realm, to address, amount int64) {
	if cur.Previous().Address() != issuer || amount <= 0 {
		panic("mint denied")
	}
	check(ledger.Mint(to, amount))
}

func BalanceOf(owner address) int64          { return token.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return token.Allowance(owner, spender) }
func TotalSupply() int64                     { return token.TotalSupply() }
func Approve(cur realm, spender address, amount int64) {
	check(teller.Approve(0, cur, spender, amount))
}
func Transfer(cur realm, to address, amount int64) {
	check(teller.Transfer(0, cur, to, amount))
}
func TransferFrom(cur realm, from, to address, amount int64) {
	check(teller.TransferFrom(0, cur, from, to, amount))
}
func Render(path string) string { return token.RenderHome() }

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}
