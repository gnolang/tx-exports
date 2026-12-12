// Package approved is a Parley offer rule: only people the request's owner
// has approved may send an offer.
//
// Each owner keeps one list here. It applies to every request of theirs
// that names this rule. The owner can add or remove an address at any time;
// the rule is asked at the moment someone tries to send an offer, so a
// change takes effect from the next offer on.
//
// To use it, an owner calls Approve for each person, then posts a request
// with this realm's path among its offer rules.
//
// This realm holds no coins.
package approved

import (
	"chain"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g15hukngnyq3n6fyzsty4ajn5jg2c5u8tga5q55e/parleytest/parley"
)

// MaxPerOwner caps one owner's list.
const MaxPerOwner = 256

var (
	approvals avl.Tree // "<owner>:<filler>" -> true
	counts    avl.Tree // owner -> int
)

func init(cur realm) {
	parley.RegisterOfferRule(cross(cur), Check)
}

func entry(owner, filler address) string {
	return owner.String() + ":" + filler.String()
}

func refuseCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("this call takes no coins")
	}
}

// Check is the offer rule. It reports whether the request's owner has
// approved the person trying to offer.
func Check(q parley.OfferQuery) bool {
	return IsApproved(q.Owner, q.Filler)
}

// Approve adds filler to the caller's list.
func Approve(cur realm, filler address) {
	refuseCoins()
	owner := cur.Previous().Address()
	if !filler.IsValid() {
		panic("not a valid address")
	}
	if filler == owner {
		panic("an owner cannot offer on their own request, so cannot approve themselves")
	}
	k := entry(owner, filler)
	if approvals.Has(k) {
		panic("already approved")
	}
	n := CountOf(owner)
	if n >= MaxPerOwner {
		panic("this list is full")
	}
	approvals.Set(k, true)
	counts.Set(owner.String(), n+1)
	chain.Emit("Approved", "owner", owner.String(), "filler", filler.String())
}

// Remove takes filler off the caller's list.
func Remove(cur realm, filler address) {
	refuseCoins()
	owner := cur.Previous().Address()
	k := entry(owner, filler)
	if !approvals.Has(k) {
		panic("not on your list")
	}
	approvals.Remove(k)
	n := CountOf(owner) - 1
	if n == 0 {
		counts.Remove(owner.String())
	} else {
		counts.Set(owner.String(), n)
	}
	chain.Emit("Removed", "owner", owner.String(), "filler", filler.String())
}

// IsApproved reports whether filler is on owner's list.
func IsApproved(owner, filler address) bool {
	return approvals.Has(entry(owner, filler))
}

// CountOf is how many addresses are on owner's list.
func CountOf(owner address) int {
	v := counts.Get(owner.String())
	if v == nil {
		return 0
	}
	return v.(int)
}

// ListOf returns owner's list as addresses separated by commas, in
// alphabetical order.
func ListOf(owner address) string {
	prefix := owner.String() + ":"
	var out []string
	// ";" is the character after ":", so this visits exactly the keys that
	// start with prefix.
	approvals.Iterate(prefix, owner.String()+";", func(k string, _ any) bool {
		out = append(out, k[len(prefix):])
		return false
	})
	return strings.Join(out, ",")
}

// Render shows what this realm is, or one owner's list at "<owner address>".
func Render(path string) string {
	if path == "" {
		return "# Parley offer rule: approved fillers\n\n" +
			"Only people the request's owner has approved may send an offer.\n\n" +
			"An owner adds people with `Approve` and takes them off with `Remove`. " +
			"The list applies to every request of theirs that names this rule.\n\n" +
			"Add an owner's address to this page's path to see their list.\n"
	}
	owner := address(path)
	if !owner.IsValid() {
		return "# Parley offer rule: approved fillers\n\nThat is not an address.\n"
	}
	list := ListOf(owner)
	if list == "" {
		return "# Approved by " + owner.String() + "\n\nNobody yet.\n"
	}
	var b strings.Builder
	b.WriteString("# Approved by " + owner.String() + "\n\n")
	for _, a := range strings.Split(list, ",") {
		b.WriteString("- " + a + "\n")
	}
	return b.String()
}
