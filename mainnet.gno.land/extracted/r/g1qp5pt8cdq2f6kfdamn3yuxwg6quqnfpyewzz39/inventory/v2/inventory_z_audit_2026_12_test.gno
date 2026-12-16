package inventory

// Regression tests for the findings of the portfolio audit of 2026-12-04
// (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixes, and a pin for the
// one it deliberately does not.
//
// W5B-1 and W5B-3 were first written by an independent auditor as tests that
// FAILED on v1's bytes; here each asserts the fixed behaviour. W5B-4 (INFO) is
// carried as a PIN of unchanged behaviour: v2 keeps p/lots as it is, so the
// weighted-average merge still refuses at the magnitude the auditor found, and
// the test fails if that ever changes silently.
//
// This file sorts after inventory_test.gno, so the stateful suite runs first
// and its delta assertions are undisturbed. Every test here uses its own owner
// address: a register is permanent (see the harness notes in
// inventory_test.gno).

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

const au12BoundMsg = "receipt cost exceeds MaxReceiptCost"

// W5B-1. A receipt whose total cost is above the bound is refused, and it is
// refused BEFORE the pool moves.
//
// The second half is the part a unit test can prove and the chain alone could
// not: this harness does not roll realm state back on a caught abort, so if the
// refusal came after pool.Receive the pool would visibly hold the goods here.
// The figures below would then disagree with the untouched state asserted.
func TestAudit202612_W5B1_ReceiptAboveTheBoundIsRefusedBeforeThePool(cur realm, t *testing.T) {
	o := addr("au12inv_w5b1_refuse")
	openAs(cur, o)
	addFIFOAs(cur, o, "BIG", "big lot")

	// The auditor's two figures (MaxInt64/2 + 1 stranded the goods in v1;
	// MaxInt64 blocked every other item) and the first cost past the bound.
	for _, cost := range []int64{maxInt64/2 + 1, maxInt64, MaxReceiptCost + 1} {
		testing.SetRealm(testing.NewUserRealm(o))
		uassert.AbortsContains(t, cur, au12BoundMsg,
			func() { Receive(cross(cur), "BIG", 1, cost) })
	}

	uassert.Equal(t, int64(0), OnHand(o, "BIG"), "no goods entered the pool")
	uassert.Equal(t, int64(0), Receipts(o, "BIG"), "the pool counted no receipt")
	uassert.Equal(t, 0, LotCount(o, "BIG"), "the pool holds no lot")
	rq, rc := Received(o, "BIG")
	uassert.Equal(t, int64(0), rq, "received quantity unmoved")
	uassert.Equal(t, int64(0), rc, "received cost unmoved")
	posted, _, _ := InvariantReceipts(o, "BIG")
	uassert.Equal(t, int64(0), posted, "the realm's own receipt counter unmoved")
	uassert.Equal(t, 0, EntryCount(o), "nothing was posted")
	assertSound(t, o)

	// A negative cost is still p/lots' refusal, not the bound's.
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "cost must not be negative",
		func() { Receive(cross(cur), "BIG", 1, -1) })

	// The bound is published on the index page with the others.
	uassert.True(t, strings.Contains(Render(""),
		"| cost of one receipt (total) | "+strconv.FormatInt(MaxReceiptCost, 10)+" |"),
		"the index's Bounds table states the receipt bound")
}

// W5B-1. A receipt at EXACTLY the bound is accepted and every unit of it can be
// shipped, under all three costing methods, in one shipment or in pieces, and
// at the largest quantity p/lots accepts at that cost. The charges telescope
// to exactly the receipt's cost.
func TestAudit202612_W5B1_ReceiptAtTheBoundIsFullyShippable(cur realm, t *testing.T) {
	o := addr("au12inv_w5b1_atbound")
	openAs(cur, o)
	addFIFOAs(cur, o, "F", "fifo at the bound")
	addLIFOAs(cur, o, "L", "lifo at the bound")
	addWAVGAs(cur, o, "W", "wavg at the bound")
	addFIFOAs(cur, o, "P", "pieces at the bound")
	addFIFOAs(cur, o, "Q", "max quantity at the bound")

	// One unit, one shipment, each method.
	for _, sku := range []string{"F", "L", "W"} {
		id := receiveAs(cur, o, sku, 1, MaxReceiptCost)
		uassert.True(t, id > 0, "the receipt at the bound posted for "+sku)
		charge := shipAs(cur, o, sku, 1)
		uassert.Equal(t, MaxReceiptCost, charge, "the whole cost was charged for "+sku)
		uassert.Equal(t, int64(0), OnHand(o, sku), "nothing left on hand for "+sku)
	}

	// Seven units shipped as 3 then 4: the pieces sum to the cost exactly.
	receiveAs(cur, o, "P", 7, MaxReceiptCost)
	c1 := shipAs(cur, o, "P", 3)
	c2 := shipAs(cur, o, "P", 4)
	uassert.Equal(t, MaxReceiptCost, c1+c2, "the pieces telescope to the receipt's cost")

	// The largest quantity p/lots accepts at this cost is MaxInt64/c = 92,233
	// (its own Cost <= MaxInt64/Qty precondition). One more unit is p/lots'
	// refusal, before anything is written.
	const maxQty = int64(92233)
	uassert.True(t, MaxReceiptCost <= maxInt64/maxQty, "precondition: 92,233 units fit")
	uassert.True(t, MaxReceiptCost > maxInt64/(maxQty+1), "precondition: 92,234 units do not")
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "int64 overflow",
		func() { Receive(cross(cur), "Q", maxQty+1, MaxReceiptCost) })
	uassert.Equal(t, int64(0), OnHand(o, "Q"), "the refused quantity left nothing behind")

	receiveAs(cur, o, "Q", maxQty, MaxReceiptCost)
	q1 := shipAs(cur, o, "Q", 1)
	q2 := shipAs(cur, o, "Q", maxQty-2)
	q3 := shipAs(cur, o, "Q", 1)
	uassert.Equal(t, MaxReceiptCost, q1+q2+q3, "every unit shipped, charging exactly the cost")
	uassert.Equal(t, int64(0), OnHand(o, "Q"), "nothing left on hand")

	uassert.Equal(t, int64(0), InventoryDebit(o), "1300 is empty again")
	uassert.Equal(t, 5*MaxReceiptCost, COGSDebit(o), "5000 carries five receipts at the bound")
	assertSound(t, o)
}

// W5B-1, the auditor's second case, in the auditor's order: an attempted
// receipt at MaxInt64, then an unrelated item. In v1 the MaxInt64 receipt was
// accepted and every later costed receipt or shipment of every item refused;
// in v2 the receipt is refused and nothing else is affected. A receipt at the
// bound, which v2 admits, then blocks nothing either.
func TestAudit202612_W5B1_ABoundedReceiptBlocksNoOtherItem(cur realm, t *testing.T) {
	o := addr("au12inv_w5b1_other")
	openAs(cur, o)
	addFIFOAs(cur, o, "BIG", "big lot")
	addFIFOAs(cur, o, "OTHER", "other item")

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, au12BoundMsg,
		func() { Receive(cross(cur), "BIG", 1, maxInt64) })

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.NotAborts(t, cur, func() { Receive(cross(cur), "OTHER", 1, 1) },
		"an unrelated item can still receive")
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.NotAborts(t, cur, func() { Ship(cross(cur), "OTHER", 1) },
		"and ship")

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.NotAborts(t, cur, func() { Receive(cross(cur), "BIG", 1, MaxReceiptCost) },
		"a receipt at the bound is taken")
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.NotAborts(t, cur, func() { Receive(cross(cur), "OTHER", 1, 1) },
		"and the other item still receives after it")
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.NotAborts(t, cur, func() { Ship(cross(cur), "BIG", 1) },
		"and the big lot itself ships")
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.NotAborts(t, cur, func() { Ship(cross(cur), "OTHER", 1) },
		"and so does the other item")
	assertSound(t, o)
}

// W5B-1, the proof's worst case, measured. One register spends all 8192
// entries on receipts at exactly MaxReceiptCost and shipments of everything
// received, which drives the book's running totals as close to the proof's
// bound 2*8192*c as the entry cap allows: 126 rounds of 64 one-unit receipts
// (one lot each, the lot cap) and one 64-unit shipment, then a final receipt
// and shipment. Every shipment succeeds, the totals stay under half of
// MaxInt64, and every cross-foot holds at the cap.
//
// The fixture is non-vacuous by assertion: the totals land above 2*8000*c,
// within 2% of the bound, so this is the bound being approached and not a
// small register being checked.
func TestAudit202612_W5B1_ASaturatedRegisterShipsEverythingItHolds(cur realm, t *testing.T) {
	o := addr("au12inv_w5b1_sat")
	const sku = "SAT"
	openAs(cur, o)
	addFIFOAs(cur, o, sku, "saturating item")

	for round := 0; round < 126; round++ {
		for i := 0; i < MaxLotsPerItem; i++ {
			receiveAs(cur, o, sku, 1, MaxReceiptCost)
		}
		charge := shipAs(cur, o, sku, int64(MaxLotsPerItem))
		if charge != int64(MaxLotsPerItem)*MaxReceiptCost {
			t.Fatalf("round %d charged %d", round, charge)
		}
	}
	receiveAs(cur, o, sku, 1, MaxReceiptCost)
	uassert.Equal(t, MaxReceiptCost, shipAs(cur, o, sku, 1), "the last shipment charged the last receipt")

	uassert.Equal(t, MaxEntriesPerRegister, EntryCount(o), "the fixture spent every entry")
	uassert.Equal(t, int64(0), OnHand(o, sku), "everything received was shipped")

	// The bound is checked in division form first, so that the products
	// below are known not to wrap. c is a variable on purpose: with the
	// constant, a larger MaxReceiptCost would fail this file at type-check
	// rather than fail the assertion that states why it is wrong.
	c := MaxReceiptCost
	uassert.True(t, c <= maxInt64/(4*int64(MaxEntriesPerRegister)),
		"4*8192*c fits in int64: the proof's bound 2*8192*c is at most half of MaxInt64")

	debits, credits := Totals(o)
	want := int64(2*(126*MaxLotsPerItem+1)) * c
	uassert.Equal(t, want, debits, "total debits are receipts plus COGS")
	uassert.Equal(t, want, credits, "and equal total credits")
	bound := int64(2*MaxEntriesPerRegister) * c
	uassert.True(t, debits <= bound, "the totals are within the proof's bound 2*8192*c")
	uassert.True(t, debits > int64(2*8000)*c, "non-vacuous: within 2% of that bound")
	uassert.True(t, debits <= maxInt64/2, "and at most half of MaxInt64: 2*(R+C) fits")
	assertSound(t, o)
}

// W5B-3, the auditor's case: the all-uppercase spelling of a real owner's
// address reads that owner's register, through every read and through Render.
// The page names the register by its lowercase address, the one its owner
// signs with.
func TestAudit202612_W5B3_UppercaseOwnerReadsTheSameRegister(cur realm, t *testing.T) {
	o := addr("au12inv_w5b3_upper")
	openAs(cur, o)
	addFIFOAs(cur, o, "U1", "upper item")
	receiveAs(cur, o, "U1", 3, 300)

	up := address(strings.ToUpper(o.String()))
	uassert.True(t, up.IsValid(), "precondition: the uppercase spelling is a valid address")
	uassert.True(t, up != o, "precondition: and a different address value")

	uassert.True(t, HasRegister(up), "the uppercase spelling has the register")
	uassert.True(t, HasItem(up, "U1"), "and its item")
	uassert.Equal(t, 1, ItemCount(up))
	uassert.Equal(t, int64(3), OnHand(up, "U1"))
	uassert.Equal(t, int64(300), InventoryDebit(up))
	uassert.Equal(t, OpenedAt(o), OpenedAt(up))

	page := Render(up.String())
	uassert.False(t, strings.Contains(page, "No register exists"), "Render does not deny the register: "+page)
	uassert.True(t, strings.Contains(page, "# Register of "+o.String()), "the page names the lowercase address")
	uassert.True(t, strings.Contains(page, RealmPath+":"+o.String()+"/U1"), "and links the item under it")

	item := Render(up.String() + "/U1")
	uassert.False(t, strings.Contains(item, "No register"), "the item page finds the register: "+item)
	uassert.False(t, strings.Contains(item, "No item"), "and the item")
	uassert.True(t, strings.Contains(item, "- owner: `"+o.String()+"`"), "and names the lowercase owner")

	// Controls: an invalid string and a real address with no register still
	// read as no register, in either spelling.
	junk := address("NOT-AN-ADDRESS")
	uassert.False(t, HasRegister(junk), "an invalid string has no register")
	uassert.True(t, strings.Contains(Render(junk.String()), "No register exists"), "and Render says so")
	stranger := addr("au12inv_w5b3_none")
	uassert.False(t, HasRegister(stranger), "an address that opened nothing has no register")
	uassert.False(t, HasRegister(address(strings.ToUpper(stranger.String()))), "nor does its uppercase spelling")
}

// W5B-3, writes. OpenRegister and every owner-only write look the register up
// through the same key as the reads. On chain this is a no-op, because a
// caller's address always arrives in lowercase; the harness can stage an
// uppercase caller, which is the only way to show the insertion and the
// lookups cannot disagree.
func TestAudit202612_W5B3_WritesAndReadsShareOneKey(cur realm, t *testing.T) {
	lower := addr("au12inv_w5b3_keys")
	up := address(strings.ToUpper(lower.String()))
	before := Registers()

	testing.SetRealm(testing.NewUserRealm(up))
	OpenRegister(cross(cur))
	uassert.Equal(t, before+1, Registers())
	uassert.True(t, HasRegister(lower), "the register is stored under the lowercase key")

	testing.SetRealm(testing.NewUserRealm(up))
	AddFIFO(cross(cur), "K", "key item")
	testing.SetRealm(testing.NewUserRealm(up))
	Receive(cross(cur), "K", 1, 10)
	uassert.Equal(t, int64(1), OnHand(lower, "K"), "the owner-only writes found it")

	testing.SetRealm(testing.NewUserRealm(lower))
	uassert.AbortsContains(t, cur, "already has a register",
		func() { OpenRegister(cross(cur)) })
	assertSound(t, lower)
}

// W5B-4 (INFO, not fixed): PIN of unchanged behaviour. The weighted-average
// merge keeps Cost*Qty within int64, which is quadratic in quantity, so a WAVG
// item refuses a receipt that a FIFO item takes at about 1e-9 of the ledger's
// range. v2 keeps p/lots unchanged and documents this in the package doc. The
// refusal is fail-closed: the pool keeps its one lot and those goods ship.
func TestAudit202612_W5B4_WAVGMergeRefusalIsUnchanged(cur realm, t *testing.T) {
	o := addr("au12inv_w5b4_wavg")
	openAs(cur, o)
	addFIFOAs(cur, o, "F", "fifo control")
	addWAVGAs(cur, o, "W", "wavg")

	// The auditor's figures: 100,000,000 units carried at 90,000,000,000, then
	// a further 10% at the same unit cost. Both costs are far below the bound.
	receiveAs(cur, o, "F", 100000000, 90000000000)
	receiveAs(cur, o, "F", 10000000, 9000000000)
	uassert.Equal(t, int64(110000000), OnHand(o, "F"), "FIFO takes both receipts")

	receiveAs(cur, o, "W", 100000000, 90000000000)
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "int64 overflow",
		func() { Receive(cross(cur), "W", 10000000, 9000000000) })

	uassert.Equal(t, int64(100000000), OnHand(o, "W"), "the refused receipt left the pool as it was")
	uassert.Equal(t, int64(90000000000), CostOnHand(o, "W"))
	uassert.Equal(t, 1, LotCount(o, "W"))
	uassert.Equal(t, int64(90000000000), shipAs(cur, o, "W", 100000000), "and the goods on hand ship")
	assertSound(t, o)
}
