package parley

import (
	"chain/banker"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

var (
	selfAddr address
	selfPath string

	requests avl.Tree // padded id -> *request
	lastID   uint64

	credits   avl.Tree // address -> int64 (ugnot the address may withdraw)
	completed avl.Tree // address -> int (deals finished as payer or payee)

	offerRules   avl.Tree // realm path -> OfferRule
	privacyRules avl.Tree // realm path -> *privacyRule

	// Tokens are booked the same way as ugnot, one set of books per token.
	tokenCredits avl.Tree // "<address>|<token>" -> int64 (tokens the address may withdraw)
	tokenHeld    avl.Tree // token -> int64 (tokens locked inside requests)
	tokenOwed    avl.Tree // token -> int64 (tokens waiting in credits)

	// held is every ugnot locked inside requests: deposits and payments.
	// owed is every ugnot waiting in credits. Together they are what this
	// realm must be holding.
	held int64
	owed int64

	// busy is set while a rule from another realm is running. Every entry
	// point refuses to run while it is set, so a rule cannot call back in.
	busy bool
)

func init(cur realm) {
	selfAddr = cur.Address()
	selfPath = cur.PkgPath()
}

func enter() {
	if busy {
		panic("parley is in the middle of a rule check")
	}
}

func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func mustRequest(id uint64) *request {
	v := requests.Get(key(id))
	if v == nil {
		panic("no such request")
	}
	return v.(*request)
}

func creditOf(a address) int64 {
	v := credits.Get(a.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

// credit moves amount from "held in a request" to "owed to a". The caller
// must have already taken amount out of the request's own fields.
func credit(a address, amount int64) {
	if amount < 0 {
		panic("negative credit")
	}
	if amount == 0 {
		return
	}
	credits.Set(a.String(), creditOf(a)+amount)
	held -= amount
	owed += amount
	if held < 0 {
		panic("books out of balance")
	}
}

func completedOf(a address) int {
	v := completed.Get(a.String())
	if v == nil {
		return 0
	}
	return v.(int)
}

func addCompleted(a address) {
	completed.Set(a.String(), completedOf(a)+1)
}

// balance is the ugnot this realm's address really holds.
func balance() int64 {
	return banker.NewReadonlyBanker().GetCoin(selfAddr, denom)
}
