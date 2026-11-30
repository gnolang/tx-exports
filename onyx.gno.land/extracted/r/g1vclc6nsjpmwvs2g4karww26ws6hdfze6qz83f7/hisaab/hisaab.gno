// Package hisaab is a shared IOU ledger ("udhaar khata") for gno.land.
//
// One address records that another owes it money, the other side confirms
// or disputes, and either side can log repayments. Amounts are plain rupees
// stored as paise. The realm only keeps the record; it never holds or moves
// any coins.
package hisaab

// Record says the caller is owed `amount` rupees by `debtor`.
// amount accepts "500", "1,200" or "99.50". Returns the entry id.
func Record(cur realm, debtor address, amount string, note string) uint64 {
	id, err := record(cur.Previous().Address(), debtor, amount, note)
	if err != nil {
		panic(err)
	}
	return id
}

// Confirm is called by the debtor to agree that the entry is right.
func Confirm(cur realm, id uint64) {
	must(confirm(cur.Previous().Address(), id))
}

// Dispute is called by the debtor to reject a pending entry, with a reason.
func Dispute(cur realm, id uint64, reason string) {
	must(dispute(cur.Previous().Address(), id, reason))
}

// Cancel lets the creditor withdraw an entry or waive what is left of it.
func Cancel(cur realm, id uint64) {
	must(cancel(cur.Previous().Address(), id))
}

// Settle logs a repayment of `amount` rupees on a confirmed entry.
// The creditor's word is final. A debtor's settle waits for the creditor
// to AcceptPayment or RejectPayment.
func Settle(cur realm, id uint64, amount string) {
	must(settle(cur.Previous().Address(), id, amount))
}

// AcceptPayment is called by the creditor to accept the debtor's claim.
func AcceptPayment(cur realm, id uint64) {
	must(acceptPayment(cur.Previous().Address(), id))
}

// RejectPayment is called by the creditor when a claimed payment never arrived.
func RejectPayment(cur realm, id uint64, reason string) {
	must(rejectPayment(cur.Previous().Address(), id, reason))
}

// Read-only helpers for other realms and clients.

// NetOf returns (owed to addr, owed by addr) in paise.
func NetOf(addr address) (int64, int64) {
	b, _ := balanceOf(addr)
	return b.OwedToMe, b.IOwe
}

// PairBalance returns how many paise b owes a (negative if a owes b).
func PairBalance(a, b address) int64 {
	n, _ := pairNet(a, b)
	return n
}

// EntryCount returns how many entries exist.
func EntryCount() int { return entries.Size() }

func must(err error) {
	if err != nil {
		panic(err)
	}
}
