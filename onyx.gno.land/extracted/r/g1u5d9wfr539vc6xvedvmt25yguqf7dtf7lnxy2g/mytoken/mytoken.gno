package mytoken

import (
	"strconv"

	"chain/runtime/unsafe"
	tokens "gno.land/p/nt/grc20/v0"
)

var (
	Token         *tokens.Token
	privateLedger *tokens.PrivateLedger
)

func init(cur realm) {
	// Create the token: name, symbol, decimals, id, realm
	Token, privateLedger = tokens.NewToken("My First Token", "MFT", 6, 0, cur)

	// Mint 1,000,000 tokens (with 6 decimals) to the person deploying it
	privateLedger.Mint(unsafe.OriginCaller(), 1_000_000 * 1_000_000)
}

func Render(path string) string {
	return "# My First Token\n\n" +
		"- Symbol: **MFT**\n" +
		"- Decimals: 6\n" +
		"- Total Supply: " + strconv.Itoa(int(Token.TotalSupply())) + "\n\n" +
		"Deployed and ready!"
}

func BalanceOf(addr address) int64 {
	return Token.BalanceOf(addr)
}
