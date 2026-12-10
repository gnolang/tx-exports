// Package cleancoin is a SAMPLE token for the Tapster scanner demo: a plain
// GRC20 with a fixed supply minted once at deployment and no owner powers.
// It is not a Tapster launch and has no liquidity; it exists so judges can
// scan a clean external token.
package cleancoin

import (
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

var (
	Token      *grc20.Token
	userTeller grc20.Teller
	Website    = "https://tapster-three.vercel.app"
)

// deployerFallback is only used when init has no origin caller (tests).
const deployerFallback = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

func init(cur realm) {
	var ledger *grc20.PrivateLedger
	Token, ledger = grc20.NewToken("Clean Coin (sample)", "CLEAN", 6, 0, cur)
	userTeller = ledger.CallerTeller()
	to := unsafe.OriginCaller()
	if to == "" {
		to = deployerFallback
	}
	checkErr(ledger.Mint(to, 1_000_000_000_000_000)) // fixed supply, minted once
	grc20reg.Register(cross(cur), Token, "")
}

func TotalSupply() int64            { return userTeller.TotalSupply() }
func BalanceOf(owner address) int64 { return userTeller.BalanceOf(owner) }
func Allowance(o, s address) int64  { return userTeller.Allowance(o, s) }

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
	var b strings.Builder
	b.WriteString("# Clean Coin (sample)\n\n")
	b.WriteString("> Sample token for the Tapster scanner demo. Fixed supply, no owner functions. Not a Tapster launch, no liquidity.\n\n")
	b.WriteString(Token.RenderHome())
	return b.String()
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}
