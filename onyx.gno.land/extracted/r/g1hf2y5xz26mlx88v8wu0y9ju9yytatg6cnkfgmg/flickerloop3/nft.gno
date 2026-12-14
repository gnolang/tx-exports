package flickerloop3

import (
	"chain"
	"strconv"

	"gno.land/p/nt/grc721/v0"
)

// The collection. The ledger stays unexported so nothing outside this realm
// can mint; holders move their tokens through the wrappers below.
var (
	Collection *grc721.Token
	ledger     *grc721.PrivateLedger
	teller     grc721.Teller
	tokenLoop  = map[string]int{} // token id -> loop id (same number, kept explicit)
)

func initCollection(cur realm) {
	Collection, ledger = grc721.NewToken("Flickerloop", "FLKR", 0, cur)
	teller = ledger.CallerTeller()
}

func checkErr(err error) {
	if err != nil {
		panic("flickerloop: " + err.Error())
	}
}

// Mint turns a published loop into a GRC721 token owned by the caller. Only
// the loop's creator (the jam host, for jams) can mint, and only once. The
// token id is the loop id; the artists stay recorded on the loop and are
// listed on its page and by Contributors.
func Mint(cur realm, id int) string {
	who := caller(cur)
	l := getLoop(id)
	if !l.published {
		panic("flickerloop: publish or complete the loop before minting")
	}
	if l.creator != who {
		panic("flickerloop: only the loop's creator can mint it")
	}
	if l.minted {
		panic("flickerloop: loop is already minted")
	}
	tid := strconv.Itoa(id)
	checkErr(ledger.Mint(who, tokenID(id)))
	l.minted = true
	tokenLoop[tid] = id
	chain.Emit(EventLoopMinted, "id", tid, "owner", who.String(), "artists", strconv.Itoa(len(l.contributors())))
	return tid
}

// TransferFrom moves a token. The caller must own it or be approved.
func TransferFrom(cur realm, from, to address, tid string) {
	caller(cur)
	checkErr(teller.TransferFrom(0, cur, from, to, grc721.TokenID(tid)))
}

// Approve lets another address transfer one of your tokens.
func Approve(cur realm, to address, tid string) {
	caller(cur)
	checkErr(teller.Approve(0, cur, to, grc721.TokenID(tid)))
}

// SetApprovalForAll lets an operator move all of your tokens.
func SetApprovalForAll(cur realm, operator address, approved bool) {
	caller(cur)
	checkErr(teller.SetApprovalForAll(0, cur, operator, approved))
}

// OwnerOf returns the owner of a minted loop.
func OwnerOf(tid string) address {
	owner, err := teller.OwnerOf(grc721.TokenID(tid))
	checkErr(err)
	return owner
}

// BalanceOf returns how many loop tokens an address holds.
func BalanceOf(owner address) int64 {
	n, err := teller.BalanceOf(owner)
	checkErr(err)
	return n
}

// TotalSupply returns how many loops are minted.
func TotalSupply() int64 { return teller.TotalSupply() }

// TokenURI points at the token's page on this realm.
func TokenURI(tid string) string {
	if _, ok := tokenLoop[tid]; !ok {
		panic("flickerloop: token does not exist")
	}
	return link("anim/" + tid)
}

func tokenID(id int) grc721.TokenID { return grc721.TokenID(strconv.Itoa(id)) }
