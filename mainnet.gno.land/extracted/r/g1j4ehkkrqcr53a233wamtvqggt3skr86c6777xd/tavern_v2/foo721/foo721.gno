// Tavern's single-token Foo NFT demo uses the reference GRC-721 caller-scoped teller.
package foo721

import "gno.land/p/nt/grc721/v0"

var token *grc721.Token
var teller grc721.Teller

func init(cur realm) {
	var ledger *grc721.PrivateLedger
	token, ledger = grc721.NewToken("Tavern Foo NFT Demo", "FNFT", 0, cur)
	teller = ledger.CallerTeller()
	if err := ledger.Mint("g1xw88mdn6yhze4kn8qa6vppjzchmd0n873fmvsv", "1"); err != nil {
		panic(err)
	}
}

func OwnerOf(id grc721.TokenID) address {
	owner, err := token.OwnerOf(id)
	if err != nil {
		panic(err)
	}
	return owner
}

func TransferFrom(cur realm, from, to address, id grc721.TokenID) {
	if err := teller.TransferFrom(0, cur, from, to, id); err != nil {
		panic(err)
	}
}

func Render(_ string) string { return token.RenderHome() }
