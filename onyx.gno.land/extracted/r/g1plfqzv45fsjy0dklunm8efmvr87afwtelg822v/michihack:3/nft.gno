package michihack

import (
	"strconv"

	"gno.land/p/nt/grc721/v0"
)

// The ledger and its token stay private: handing out the token would let
// other realms build their own teller and skip the transfer lock below.

func tokenID(id int) grc721.TokenID { return grc721.TokenID(strconv.Itoa(id)) }

func ownerOf(id int) address {
	owner, err := ledger.ReadToken().OwnerOf(tokenID(id))
	must(err)
	return owner
}

func Name() string              { return ledger.ReadToken().GetName() }
func Symbol() string            { return ledger.ReadToken().GetSymbol() }
func TotalSupply() int64        { return ledger.ReadToken().TotalSupply() }
func OwnerOf(catID int) address { return ownerOf(catID) }
func IsLocked(catID int) bool   { return mustCat(catID).lockReason() != "" }

// TokenURI is the picture of a cat: its photo portrait once the house has said
// where they are kept, and until then the drawing.
func TokenURI(catID int) string { return mustCat(catID).picture() }

// Drawing is the cat as the contract draws it, an SVG that needs nothing
// outside the chain. It is always there, whatever happens to the portraits.
func Drawing(catID int) string { return mustCat(catID).drawing() }

func BalanceOf(owner address) int64 {
	n, err := ledger.ReadToken().BalanceOf(owner)
	must(err)
	return n
}

// lockReason explains why a cat can't move, or is empty when it can.
//
// The entry belongs to the wallet that paid for it; the cat is a present that
// comes along. So it stays home while its hackathon runs: nobody sells a seat
// or a vote by selling a cat. Afterwards its money is claimed first, so nobody
// sells a cat that looks full and empties it before.
func (c *cat) lockReason() string {
	h := mustHack(c.hackID)
	switch {
	case h.status == building || h.status == judging:
		return "this cat is competing, it can move when its hackathon ends"
	case c.due(h) > 0:
		return "claim this cat's money first"
	}
	return ""
}

func TransferFrom(cur realm, from, to address, catID int) {
	noCoins(cur.Previous().IsUserCall())
	c := mustCat(catID)
	if why := c.lockReason(); why != "" {
		panic(why)
	}
	mustAddr(to)
	must(ledger.TransferFrom(cur.Previous().Address(), from, to, tokenID(catID)))
	owned.Remove(ownedKey(from, c)) // the ledger made sure from was the owner
	owned.Set(ownedKey(to, c), true)
	c.moves++
}

// Cats are filed under their owner and their hackathon, in that order.
func ownedKey(owner address, c *cat) string {
	return owner.String() + "/" + pad(c.hackID) + "/" + pad(c.id)
}

// hasCatIn tells whether a wallet holds a cat of a hackathon. While it runs,
// cats can't move, so that is whoever bought one.
func hasCatIn(who address, hackID int) bool {
	prefix, found := who.String()+"/"+pad(hackID), false
	owned.Iterate(prefix+"/", prefix+"0", func(string, any) bool { // "0" comes right after "/"
		found = true
		return true
	})
	return found
}

func Approve(cur realm, to address, catID int) {
	noCoins(cur.Previous().IsUserCall())
	if to != "" { // nobody: it takes the permission back
		mustAddr(to)
	}
	must(ledger.Approve(cur.Previous().Address(), to, tokenID(catID)))
}

func SetApprovalForAll(cur realm, operator address, approved bool) {
	noCoins(cur.Previous().IsUserCall())
	mustAddr(operator)
	must(ledger.SetApprovalForAll(cur.Previous().Address(), operator, approved))
}

// GetApproved returns the address allowed to move this one cat, or nothing.
func GetApproved(catID int) address {
	mustCat(catID)
	to, err := ledger.ReadToken().GetApproved(tokenID(catID))
	if err != nil {
		return ""
	}
	return to
}

func IsApprovedForAll(owner, operator address) bool {
	return ledger.ReadToken().IsApprovedForAll(owner, operator)
}

// CanMove tells whether an address could hand this cat over, lock aside. Shops
// use it to list only what they can deliver.
func CanMove(spender address, catID int) bool {
	owner := ownerOf(catID)
	return spender == owner || GetApproved(catID) == spender || IsApprovedForAll(owner, spender)
}
