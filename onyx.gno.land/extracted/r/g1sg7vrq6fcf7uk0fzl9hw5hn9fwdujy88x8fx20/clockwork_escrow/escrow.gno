// Package clockwork_escrow is a testnet-only escrow built on the clockwork
// workflow engine. Testnet GNOT only. Not a financial product.
//
// The whole deal lifecycle is one workflow declaration: the engine supplies
// the state machine, the compare-and-set on versions, the review flow and the
// diagram. This realm adds only what an escrow needs on top: who the buyer
// is, the exact deposit check, and the pay-out.
//
// A seller opens a deal naming the buyer and the price. The buyer deposits
// exactly that many ugnot, the seller marks the goods delivered, and the
// buyer releases the coins to the seller. Before delivery the seller can
// refund the buyer instead, directly or while resolving a review.
package clockwork_escrow

import (
	"errors"
	"strconv"

	"chain"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"

	cw "gno.land/p/g1sg7vrq6fcf7uk0fzl9hw5hn9fwdujy88x8fx20/clockwork"
)

// escrow is the workflow. The seller owns each instance and the buyer is its
// one participant; deposit and release carry a guard so only the buyer fires
// them, even through the owner's review (cw.Resolve runs guards too).
var escrow = declare()

func declare() cw.Workflow {
	w, err := cw.Parse("escrow", "Escrow",
		"open=Open, funded=Funded, delivered=Delivered, released*=Released, refunded*=Refunded",
		"deposit: open > funded; deliver: funded > delivered @owner; "+
			"release: delivered > released; refund: funded > refunded @owner")
	if err != nil {
		panic(err.Error())
	}
	for i, t := range w.Transitions {
		if t.Name == "deposit" || t.Name == "release" {
			w.Transitions[i].Guard = buyerOnly
		}
	}
	return w
}

// deal is a stored escrow deal. The seller is inst.Owner.
type deal struct {
	inst   cw.Instance
	buyer  address
	amount int64
	paid   bool // set once, before the single pay-out
}

var (
	deals = avl.NewTree() // instance id -> *deal
	seq   seqid.ID
)

func buyerOnly(in cw.GuardInput) error {
	if d, ok := deals.Get(in.Instance).(*deal); ok && d.buyer == in.Caller {
		return nil
	}
	return errors.New("only the buyer")
}

// Open starts a deal as seller and returns its id. amount is in ugnot.
func Open(cur realm, buyer address, amount int) string {
	if !cur.IsCurrent() {
		panic("escrow: spoofed realm")
	}
	requireSent(cur, 0)
	if amount <= 0 {
		panic("escrow: amount must be positive")
	}
	seller := cur.Previous().Address()
	in, err := cw.Start(escrow, seq.Next().String(), seller, []address{buyer}, runtime.ChainHeight())
	if err != nil {
		panic(err.Error())
	}
	deals.Set(in.ID, &deal{inst: in, buyer: buyer, amount: int64(amount)})
	chain.Emit("DealOpened", "deal", in.ID, "seller", seller.String(), "buyer", buyer.String(),
		"amount", strconv.Itoa(amount))
	return in.ID
}

// Transition fires deposit, deliver, release or refund. expectedVersion is
// the version shown on the deal page. A deposit must come with exactly the
// deal amount in ugnot. A stale version from a member flags the deal for the
// seller's review (except on deposit, which aborts so the coins go back).
func Transition(cur realm, instanceID, name string, expectedVersion int) string {
	if !cur.IsCurrent() {
		panic("escrow: spoofed realm")
	}
	d := mustDeal(instanceID)
	want := int64(0)
	if name == "deposit" {
		want = d.amount
	}
	requireSent(cur, want)
	next, err := cw.Apply(escrow, d.inst, name, cur.Previous().Address(), version(expectedVersion), runtime.ChainHeight())
	if err != nil && name != "deposit" && errors.Is(err, cw.ErrVersionConflict) && next.NeedsReview {
		d.inst = next
		chain.Emit("Conflict", "deal", instanceID, "transition", name)
		return "conflict: deal " + instanceID + " needs review by the seller"
	}
	return commit(cur, d, next, err)
}

// Resolve clears a deal flagged for review. Only the seller can call it.
// branch is "" to stay, or a move out of the current state (refund pays the
// buyer back; deposit and release stay buyer-only through their guard).
func Resolve(cur realm, instanceID, branch string, expectedVersion int) string {
	if !cur.IsCurrent() {
		panic("escrow: spoofed realm")
	}
	d := mustDeal(instanceID)
	requireSent(cur, 0)
	next, err := cw.Resolve(escrow, d.inst, branch, cur.Previous().Address(), version(expectedVersion), runtime.ChainHeight())
	return commit(cur, d, next, err)
}

// commit stores the new instance, then pays out once if the deal just ended:
// the seller on release, the buyer on refund.
func commit(cur realm, d *deal, next cw.Instance, err error) string {
	if err != nil {
		panic(err.Error())
	}
	d.inst = next
	if escrow.IsTerminal(next) && !d.paid {
		d.paid = true
		to := d.buyer
		if next.State == "released" {
			to = next.Owner
		}
		payOut(cur, next.ID, to, d.amount)
	}
	chain.Emit("DealMoved", "deal", next.ID, "state", next.State, "version", strconv.Itoa(int(next.Version)))
	return "ok v" + strconv.Itoa(int(next.Version))
}

// DealState returns a deal's state, version and review flag.
func DealState(instanceID string) (state string, ver int, needsReview bool) {
	d := mustDeal(instanceID)
	return d.inst.State, int(d.inst.Version), d.inst.NeedsReview
}

func mustDeal(id string) *deal {
	if len(id) > 32 {
		panic("escrow: argument too long")
	}
	d, ok := deals.Get(id).(*deal)
	if !ok {
		panic("escrow: unknown deal")
	}
	return d
}

func version(v int) uint {
	if v < 0 {
		panic("escrow: negative version")
	}
	return uint(v)
}
