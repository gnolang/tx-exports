// Package fusd provides FlowUSD (FUSD), a GRC20 test stablecoin registered in
// grc20reg with an open testnet faucet so builders and judges can test
// multi-asset GRC20 streaming on Flowrail immediately.
package flowusd

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	TokenName      = "FlowUSD"
	TokenSymbol    = "FUSD"
	TokenDecimals  = 6
	MaxFaucetMint  = int64(10_000_000_000) // 10,000 FUSD per faucet call
)

var (
	Token    *grc20.Token
	ledger   *grc20.PrivateLedger
	tokenKey string
)

func init(cur realm) {
	Token, ledger = grc20.NewToken(TokenName, TokenSymbol, TokenDecimals, 0, cur)
	tokenKey = grc20reg.Register(cross(cur), Token, "")
}

// TokenKey returns the canonical grc20reg registry key for FUSD.
func TokenKey() string {
	return tokenKey
}

// Faucet mints test FUSD directly to the calling user (up to 10,000 FUSD/call).
func Faucet(cur realm, amount int64) {
	runtime.AssertOriginCall()
	if amount <= 0 || amount > MaxFaucetMint {
		panic(ufmt.Sprintf("flowusd: amount must be in (0, %d]", MaxFaucetMint))
	}
	caller := cur.Previous().Address()
	if err := ledger.Mint(caller, amount); err != nil {
		panic(err)
	}
	chain.Emit("Faucet", "to", caller.String(), "amount", ufmt.Sprintf("%d", amount))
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
	teller := ledger.CallerTeller()
	if err := teller.Transfer(0, cur, to, amount); err != nil {
		panic(err)
	}
}

func Approve(cur realm, spender address, amount int64) {
	teller := ledger.CallerTeller()
	if err := teller.Approve(0, cur, spender, amount); err != nil {
		panic(err)
	}
}

func TransferFrom(cur realm, from, to address, amount int64) {
	teller := ledger.CallerTeller()
	if err := teller.TransferFrom(0, cur, from, to, amount); err != nil {
		panic(err)
	}
}

func Render(path string) string {
	if path != "" {
		parts := strings.Split(path, "/")
		if len(parts) == 2 && parts[0] == "balance" {
			return ufmt.Sprintf("%d", Token.BalanceOf(address(parts[1])))
		}
		return "404: unknown path"
	}

	faucetURL := txlink.NewLink("Faucet").AddArgs("amount", "1000000000").URL()
	return ufmt.Sprintf(
		"# FlowUSD (FUSD)\n\n"+
			"Open-faucet GRC20 demo stablecoin for multi-asset streaming on **Flowrail**.\n\n"+
			"- **Registry Key:** `%s`\n"+
			"- **Decimals:** `%d`\n"+
			"- **Total Supply:** `%d` micro-FUSD\n\n"+
			"[Mint 1,000 FUSD (Faucet)](%s)\n",
		tokenKey,
		TokenDecimals,
		Token.TotalSupply(),
		faucetURL,
	)
}
