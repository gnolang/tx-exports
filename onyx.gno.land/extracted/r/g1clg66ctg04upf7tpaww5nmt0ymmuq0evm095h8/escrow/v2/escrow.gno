// Package escrow is a two-party escrow with a named arbiter, on Gno.land.
//
// A buyer locks GNOT against a memo and a seller. The buyer can release the
// money to the seller, the seller can hand it back, and either of them can open
// a dispute that only the arbiter can close. The realm's balance is exactly what
// open deals hold: every state change pays out in the same transaction, so no
// balance survives a deal and there is no separate pot to drain or freeze.
package escrow

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	// Denom is the only coin this realm escrows.
	Denom = "ugnot"

	// MaxMemoLen keeps the memo on one markdown line.
	MaxMemoLen = 120

	// MaxNoteLen keeps a resolution note on one markdown line.
	MaxNoteLen = 160

	// MaxDeals caps the list so rendering stays bounded forever.
	MaxDeals = 500

	Held     = "held"
	Disputed = "disputed"
	Released = "released"
	Refunded = "refunded"
)

type Deal struct {
	ID        int
	Buyer     address
	Seller    address
	Arbiter   address
	Memo      string
	Amount    int64
	State     string
	OpenedAt  time.Time
	ClosedAt  time.Time
	Reason    string // why a dispute was opened
	Note      string // how the arbiter closed it
	ClosedBy  address
}

var deals []*Deal

// assertUserCall rejects a call that did not come straight from a user account.
// Without it an intermediary realm could act with its own identity.
func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("invalid non-user call")
	}
}

// Open locks the coins attached to the call against a seller. The caller is the
// buyer and the only one who can release them; the arbiter is named up front so
// a dispute has somewhere to go. It returns the new deal's ID.
func Open(cur realm, seller string, arbiter string, memo string) int {
	assertUserCall(cur)

	buyer := cur.Previous().Address()
	amount := unsafe.OriginSend().AmountOf(Denom)
	sellerAddr, arbiterAddr, cleanMemo := checkOpen(buyer, seller, arbiter, memo, amount, len(deals))

	id := len(deals) + 1
	deals = append(deals, &Deal{
		ID:       id,
		Buyer:    buyer,
		Seller:   sellerAddr,
		Arbiter:  arbiterAddr,
		Memo:     cleanMemo,
		Amount:   amount,
		State:    Held,
		OpenedAt: time.Now(),
	})
	return id
}

// Release pays the seller. Only the buyer can do it, because releasing is the
// buyer's whole part of the bargain.
func Release(cur realm, id int) {
	assertUserCall(cur)
	d := getDeal(id)
	checkRelease(d, cur.Previous().Address())
	pay(cur, d.Seller, d.Amount)
	closeDeal(d, Released, cur.Previous().Address(), "")
}

// Refund hands the money back to the buyer. The seller does it when the deal
// cannot be delivered; the arbiter can do it as a ruling.
func Refund(cur realm, id int, note string) {
	assertUserCall(cur)
	d := getDeal(id)
	caller := cur.Previous().Address()
	checkRefund(d, caller)
	pay(cur, d.Buyer, d.Amount)
	closeDeal(d, Refunded, caller, cleanLine(note, MaxNoteLen))
}

// Dispute freezes a deal until the arbiter rules. Either party can open one.
func Dispute(cur realm, id int, reason string) {
	assertUserCall(cur)
	d := getDeal(id)
	caller := cur.Previous().Address()
	clean := checkDispute(d, caller, reason)
	d.State = Disputed
	d.Reason = clean
}

// Resolve is the arbiter's ruling: toSeller pays the seller, otherwise the buyer
// is refunded. It is the only way out of a disputed deal.
func Resolve(cur realm, id int, toSeller bool, note string) {
	assertUserCall(cur)
	d := getDeal(id)
	clean := checkResolve(d, cur.Previous().Address(), note)
	if toSeller {
		pay(cur, d.Seller, d.Amount)
		closeDeal(d, Released, d.Arbiter, clean)
		return
	}
	pay(cur, d.Buyer, d.Amount)
	closeDeal(d, Refunded, d.Arbiter, clean)
}

// checkOpen holds every rule Open enforces, so the failures can be tested
// without a chain frame.
func checkOpen(buyer address, seller string, arbiter string, memo string, amount int64, soFar int) (address, address, string) {
	sellerAddr := parseAddress(seller, "seller")
	arbiterAddr := parseAddress(arbiter, "arbiter")
	if sellerAddr == buyer {
		panic("buyer and seller are the same address")
	}
	if arbiterAddr == buyer || arbiterAddr == sellerAddr {
		panic("the arbiter must be a third address")
	}
	if soFar >= MaxDeals {
		panic("this realm holds too many deals")
	}
	if amount <= 0 {
		panic("attach the amount you want to escrow")
	}
	clean := cleanLine(memo, MaxMemoLen)
	if clean == "" {
		panic("say what the money is for")
	}
	return sellerAddr, arbiterAddr, clean
}

func checkRelease(d *Deal, caller address) {
	if caller != d.Buyer {
		panic("only the buyer can release")
	}
	if d.State != Held {
		panic("deal is " + d.State + ", not open for release")
	}
}

func checkRefund(d *Deal, caller address) {
	if caller != d.Seller && caller != d.Arbiter {
		panic("only the seller or the arbiter can refund")
	}
	if d.State == Released || d.State == Refunded {
		panic("deal is already " + d.State)
	}
}

func checkDispute(d *Deal, caller address, reason string) string {
	if caller != d.Buyer && caller != d.Seller {
		panic("only the buyer or the seller can dispute")
	}
	if d.State != Held {
		panic("deal is " + d.State + ", not open for dispute")
	}
	clean := cleanLine(reason, MaxNoteLen)
	if clean == "" {
		panic("say why you are disputing")
	}
	return clean
}

func checkResolve(d *Deal, caller address, note string) string {
	if caller != d.Arbiter {
		panic("only the arbiter can resolve")
	}
	if d.State != Disputed && d.State != Held {
		panic("deal is already " + d.State)
	}
	clean := cleanLine(note, MaxNoteLen)
	if clean == "" {
		panic("give a reason for the ruling")
	}
	return clean
}

func pay(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		to,
		chain.Coins{chain.NewCoin(Denom, amount)},
	)
}

func closeDeal(d *Deal, state string, by address, note string) {
	d.State = state
	d.ClosedAt = time.Now()
	d.ClosedBy = by
	d.Note = note
}

func getDeal(id int) *Deal {
	if id < 1 || id > len(deals) {
		panic("no such deal")
	}
	return deals[id-1]
}

// DealCount is the number of deals ever opened.
func DealCount() int { return len(deals) }

func parseAddress(raw string, label string) address {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		panic(label + " address is required")
	}
	addr := address(raw)
	if !addr.IsValid() {
		panic("invalid " + label + " address")
	}
	return addr
}

// cleanLine keeps user text inside one markdown table cell.
func cleanLine(s string, max int) string {
	s = strings.ReplaceAll(s, "\t", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "<", "(")
	s = strings.ReplaceAll(s, ">", ")")
	s = strings.TrimSpace(s)
	for strings.Contains(s, "  ") {
		s = strings.ReplaceAll(s, "  ", " ")
	}
	if len(s) > max {
		s = s[:max]
	}
	return s
}

func parseID(raw string) (int, bool) {
	id, err := strconv.Atoi(raw)
	if err != nil || id < 1 {
		return 0, false
	}
	return id, true
}
