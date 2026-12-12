package invoices

import (
	"chain"
	"chain/banker"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// This file is the ONLY code that touches stored state or moves native coins.
//
// GRC20 tokens are different: a version pulls them straight from the payer to
// each recipient through the token registry, with this realm as the approved
// spender, so they never sit here. That lives in the version on purpose: this
// file can never change, and the registry may get a new version.
//
// What belongs here: keeping records, assigning IDs, paying out, and the few
// structural checks that must hold in every version (a stored invoice is never
// malformed, and its terms never change after creation).
//
// What does not: who may call what, status transitions, deadlines, fee math,
// overpayment, cleanup windows. Those are rules, and rules live in a version.

const selfPath = "gno.land/r/g16dkfhygf8ud3r3hn30dpw3vzh2yurxmqzqtt37/invoices"

var (
	// One tree for all invoices. A tree is stored node by node, so touching
	// one invoice loads only the ~log2(n) nodes on its path, not the others.
	invoices avl.Tree // seqid.Binary() -> *Invoice
	lastID   seqid.ID
	config   Config
	denoms   avl.Tree // denom -> true: assets new invoices may use
	paused   bool     // emergency stop; see SetPaused in proxy.gno
)

// assertToken checks that rlm is this realm's own live context, which only
// this realm can hand out (and only to the active version). IsCurrent alone is
// not enough: any realm calling in here holds a live context of its own.
// (The leading `_ int` keeps this a plain function: a function whose first
// parameter is a realm is a crossing function.)
func assertToken(_ int, rlm realm) {
	if !rlm.IsCurrent() || rlm.PkgPath() != selfPath {
		panic("invoices: storage needs this realm's context")
	}
}

func key(id uint64) string { return seqid.ID(id).Binary() }

// ---- writes (token required) ----

// Insert stores a new invoice from its terms and returns its ID.
//
// It takes plain values, not an Invoice: Gno lets only the realm that
// declares a struct type construct one, and values passed between realms are
// read-only to the receiver. So a version hands over the pieces and this
// realm builds (and owns) the record. Slices and the map are copied.
func Insert(_ int, rlm realm,
	merchant address, denom string, amount, minPay int64,
	deadlineKind DeadlineKind, deadline int64,
	feeMode FeeMode, protocolBps uint16, operator address, operatorBps uint16,
	payTo []address, payBps []uint16, payers []address, details map[string]string,
) uint64 {
	assertToken(0, rlm)
	inv := clone(Invoice{
		Merchant: merchant, Denom: denom, Amount: amount, MinPay: minPay,
		DeadlineKind: deadlineKind, Deadline: deadline,
		FeeMode: feeMode, ProtocolBps: protocolBps,
		Operator: operator, OperatorBps: operatorBps,
		PayTo: payTo, PayBps: payBps, Payers: payers, Details: details,
	})
	assertWellFormed(inv)
	inv.ID = uint64(lastID.Next())
	invoices.Set(key(inv.ID), &inv)
	return inv.ID
}

// SetProgress changes the only mutable fields: Paid, Status and ClosedAt.
// There is no way to change an invoice's terms, so no future version can
// change what a payer agreed to.
func SetProgress(_ int, rlm realm, id uint64, paid int64, status Status, closedAt int64) {
	assertToken(0, rlm)
	p := mustGet(id)
	if paid < 0 || paid > p.Amount {
		panic("invoices: paid must be within 0..amount")
	}
	p.Paid, p.Status, p.ClosedAt = paid, status, closedAt
}

// Delete removes an invoice, which releases its storage deposit.
func Delete(_ int, rlm realm, id uint64) {
	assertToken(0, rlm)
	if _, removed := invoices.Remove(key(id)); !removed {
		panic("invoices: no such invoice")
	}
}

// Payout sends coins this realm holds to an address. Zero is a no-op.
func Payout(cur realm, to address, denom string, amount int64) {
	if cur.Previous().PkgPath() != selfPath {
		panic("invoices: payout needs this realm's context")
	}
	if amount < 0 {
		panic("invoices: negative payout")
	}
	if amount == 0 {
		return
	}
	if !to.IsValid() {
		panic("invoices: invalid payout address")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// Emit records an event under THIS realm's path, so the watcher can follow one
// stable address whichever version is active. (chain.Emit called from a
// version would be recorded under the version's own path.) Token required,
// so only the active version can emit events the watcher will trust.
func Emit(_ int, rlm realm, typ string, attrs ...string) {
	assertToken(0, rlm)
	chain.Emit(typ, attrs...)
}

// ---- reads (anyone; values are deep copies) ----

func Get(id uint64) (Invoice, bool) {
	v := invoices.Get(key(id))
	if v == nil {
		return Invoice{}, false
	}
	return clone(*(v.(*Invoice))), true
}

func MustGet(id uint64) Invoice { return clone(*mustGet(id)) }

// Count is the number of invoices still stored (cleaned-up ones are gone).
func Count() int { return invoices.Size() }

// LastID is the highest ID ever assigned (IDs are never reused).
func LastID() uint64 { return uint64(lastID) }

func GetConfig() Config { return config }

// IsPaused reports whether the admin has stopped all invoice actions.
func IsPaused() bool { return paused }

func IsDenomAllowed(denom string) bool { return denoms.Has(denom) }

// AllowedDenoms lists the assets new invoices may use.
func AllowedDenoms() []string {
	out := make([]string, 0, denoms.Size())
	denoms.Iterate("", "", func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return out
}
