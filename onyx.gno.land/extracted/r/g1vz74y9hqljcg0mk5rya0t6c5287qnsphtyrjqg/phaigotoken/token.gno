// Package phaigotoken is a test GRC20 (PHGT) with an open faucet. It has no
// value; it exists so Phaigo's GRC20 paths can be tried on a testnet.
package phaigotoken

import (
	"strings"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const FaucetAmount = 1_000_000_000 // 1000 PHGT (6 decimals)

var (
	Token  *grc20.Token
	ledger *grc20.PrivateLedger
)

func init(cur realm) {
	Token, ledger = grc20.NewToken("Phaigo Test Token", "PHGT", 6, 0, cur)
	grc20reg.Register(cross(cur), Token, "")
}

// Faucet mints FaucetAmount to the caller.
func Faucet(cur realm) {
	if err := ledger.Mint(cur.Previous().Address(), FaucetAmount); err != nil {
		panic(err)
	}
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

func BalanceOf(owner address) int64 { return Token.BalanceOf(owner) }

func Allowance(owner, spender address) int64 { return Token.Allowance(owner, spender) }

func TotalSupply() int64 { return Token.TotalSupply() }

func Render(path string) string {
	if path == "" {
		return Token.RenderHome()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "balance" && address(parts[1]).IsValid() {
		return Token.RenderHome() + "\n\nBalance of " + parts[1] + ": " + itoa(Token.BalanceOf(address(parts[1])))
	}
	return "404"
}

func itoa(n int64) string {
	if n == 0 {
		return "0"
	}
	var b []byte
	for n > 0 {
		b = append([]byte{byte('0' + n%10)}, b...)
		n /= 10
	}
	return string(b)
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}
