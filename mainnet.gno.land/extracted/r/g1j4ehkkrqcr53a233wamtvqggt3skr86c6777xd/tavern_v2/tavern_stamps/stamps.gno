// An independent, freely mintable test collection with no creator royalty.
package tavern_stamps

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"gno.land/p/nt/grc721/v0"
	"strconv"
)

const maxSupply = int64(100)

var token *grc721.Token
var ledger *grc721.PrivateLedger
var teller grc721.Teller

func init(cur realm) {
	token, ledger = grc721.NewToken("Tavern Stamps", "STAMP", 0, cur)
	teller = ledger.CallerTeller()
}

func Claim(cur realm) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected payment")
	}
	id := nextClaimID(token.TotalSupply())
	if err := ledger.Mint(cur.Previous().Address(), grc721.TokenID(id)); err != nil {
		panic(err)
	}
	return id
}

func nextClaimID(supply int64) string {
	if supply >= maxSupply {
		panic("pilot supply exhausted")
	}
	return strconv.FormatInt(supply+1, 10)
}

func OwnerOf(id string) address {
	owner, err := token.OwnerOf(grc721.TokenID(id))
	if err != nil {
		panic(err)
	}
	return owner
}

func TransferFrom(cur realm, from, to address, id string) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) != 0 {
		panic("unexpected payment")
	}
	if cur.Previous().Address() != from {
		panic("owner required")
	}
	if err := teller.TransferFrom(0, cur, from, to, grc721.TokenID(id)); err != nil {
		panic(err)
	}
}
